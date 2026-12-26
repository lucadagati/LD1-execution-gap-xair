#!/usr/bin/env python3
"""Modbus TCP gateway in front of the hardware cell controller (hwplc.v), as a protocol gateway in front of a PLC.

Serves holding registers 0..17 (function codes 3, 6 and 16) and forwards each request to the FPGA over the UART as one
transaction: a read is one register snapshot taken in a single clock cycle, a multi-register write is applied in a
single clock cycle between two scans. Writes to registers that only the scan may write are refused by the FPGA
(exception 02 "illegal data address" on the Modbus side).

    python3 -I hwplc_modbus.py --dev /dev/serial/by-id/...-if01-port0 --port 15020 [--boot-epoch auto]
"""
from __future__ import annotations

import argparse
import socketserver
import struct
import threading
import time

import serial


class FPGA:
    def __init__(self, dev: str, baud: int) -> None:
        self.s = serial.Serial(dev, baud, timeout=0.5)
        self.lock = threading.Lock()
        time.sleep(0.05)
        self.s.reset_input_buffer()

    def _rx(self, n: int) -> bytes:
        b = self.s.read(n)
        if len(b) != n:
            raise IOError(f"short read {len(b)}/{n}")
        return b

    def read(self, start: int, count: int) -> list[int]:
        with self.lock:
            self.s.write(bytes([ord("R"), start, count]))
            if self._rx(1) != b"R":
                raise IOError("bad reply")
            return list(struct.unpack(f">{count}H", self._rx(2 * count)))

    def write(self, start: int, values: list[int]) -> bool:
        with self.lock:
            self.s.write(bytes([ord("W"), start, len(values)]) + struct.pack(f">{len(values)}H", *[v & 0xFFFF for v in values]))
            r = self._rx(1)
        if r not in (b"W", b"w"):
            raise IOError("bad reply")
        return r == b"W"


def serve(fpga: FPGA, host: str, port: int) -> None:
    class H(socketserver.BaseRequestHandler):
        def handle(self) -> None:
            sock = self.request
            sock.setsockopt(6, 1, 1)  # TCP_NODELAY
            buf = b""
            while True:
                while len(buf) < 7:
                    d = sock.recv(512)
                    if not d:
                        return
                    buf += d
                tid, pid, ln, uid = struct.unpack(">HHHB", buf[:7])
                while len(buf) < 6 + ln:
                    d = sock.recv(512)
                    if not d:
                        return
                    buf += d
                pdu, buf = buf[7:6 + ln], buf[6 + ln:]
                fc = pdu[0]
                try:
                    if fc == 3:
                        a, n = struct.unpack(">HH", pdu[1:5])
                        if a + n > 18 or n == 0:
                            raise ValueError
                        regs = fpga.read(a, n)
                        out = bytes([3, 2 * n]) + struct.pack(f">{n}H", *regs)
                    elif fc == 6:
                        a, v = struct.unpack(">HH", pdu[1:5])
                        if a > 17 or not fpga.write(a, [v]):
                            raise ValueError
                        out = pdu[:5]
                    elif fc == 16:
                        a, n, nb = struct.unpack(">HHB", pdu[1:6])
                        vals = list(struct.unpack(f">{n}H", pdu[6:6 + nb]))
                        if a + n > 18 or not fpga.write(a, vals):
                            raise ValueError
                        out = pdu[:5]
                    else:
                        out = bytes([fc | 0x80, 1])
                except ValueError:
                    out = bytes([fc | 0x80, 2])
                sock.sendall(struct.pack(">HHHB", tid, pid, len(out) + 1, uid) + out)

    class S(socketserver.ThreadingTCPServer):
        allow_reuse_address = True
        daemon_threads = True

    with S((host, port), H) as srv:
        srv.serve_forever()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--dev", required=True)
    ap.add_argument("--baud", type=int, default=1_000_000)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=15020)
    ap.add_argument("--boot-epoch", default="auto", help="'auto': minutes since 2026-01-01 mod 32768; 'none' to skip")
    a = ap.parse_args()
    f = FPGA(a.dev, a.baud)
    regs = f.read(0, 16)
    assert regs[15] == 0x4C44, f"no hwplc on {a.dev}: {regs}"
    if a.boot_epoch != "none":
        ep = int((time.time() - 1767225600) // 60) % 32768 if a.boot_epoch == "auto" else int(a.boot_epoch)
        print("boot epoch", ep, "accepted" if f.write(10, [ep]) else "refused (already set)", flush=True)
    print("hwplc registers", f.read(0, 16), flush=True)
    serve(f, a.host, a.port)
