#!/usr/bin/env bash
# E4-HW: the E4-PLC protocol against a hardware cell controller (hardware/hwplc/hwplc.v on a Digilent USB104 A7,
# Artix-7) attached by USB to a VisionFive 2 (RISC-V) edge board, which runs Redis, XAIR, the actuator gateway,
# the Modbus polling bridge, the Modbus TCP -> UART gateway of the controller, and the harness, over loopback.
#   BOARD_SSH="sshpass -e ssh -o PubkeyAuthentication=no visionfive2" CAMPAIGN=1 ./scripts/run_hwplc.sh
#   ABA_GAP_MS=20 ... : pause followed by a resume 20 ms later (E4-ABA on hardware)
# The bitstream must already be loaded (openFPGALoader -c digilent hardware/hwplc/hwplc.bit).
set -euo pipefail
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_resolve_layout.sh"
CAMP="${CAMPAIGN:-1}"; ABA="${ABA_GAP_MS:-}"
SCAN_MS="${SCAN_MS:-10}"   # scan period of the loaded bitstream (hwplc.bit: 10 ms; hwplc_scan1ms.bit: 1 ms)
SUB=$([ -n "$ABA" ] && echo "aba" || echo "pause"); [ "$SCAN_MS" = 10 ] || SUB="${SUB}_scan${SCAN_MS}ms"
SUB="${SUBDIR:-$SUB}"   # e.g. aba_scan1ms_gap10 for the sweep of the gap
OUT="$REPO_ROOT/experiments/results/hwplc/$SUB/c$CAMP"; mkdir -p "$OUT"
B=${BOARD_SSH:-"ssh vf2"}; SCP=${BOARD_SCP:-"scp"}; HOST=${BOARD_HOST:-vf2}
EMB=xair-emb
DEV=/dev/serial/by-id/usb-Digilent_Digilent_Adept_USB_Device_210398AE9360-if01-port0
XPORT=18481; GPORT=19494; WPORT=19493; RPORT=6396; MB=15020
tmp="$(mktemp -d)"
tar czf "$tmp/hw.tgz" -C "$REPO_ROOT" xair scripts experiments/*.py schemas hardware/hwplc/hwplc_modbus.py
retry0() { for i in 1 2 3 4 5 6; do "$@" && return 0; sleep 30; done; return 1; }
retry0 $SCP -q "$tmp/hw.tgz" "$HOST:$EMB/"
rm -rf "$tmp"
OFFS="0 10 20 30 40 50 60 80 100"; EXTRA=""
[ -n "$ABA" ] && { OFFS="0 5 10 15 20 25 30 40 50"; EXTRA="--aba-gap-ms $ABA"; }
RS="$(mktemp)"
cat > "$RS" <<EOS
set -euo pipefail
cd \$HOME/$EMB && rm -rf hwrepo && mkdir hwrepo && tar xzf hw.tgz -C hwrepo
PY=\$PWD/venv/bin/python; mkdir -p hwout hwrun; rm -f hwout/*
cleanup() { for f in \$HOME/$EMB/hwrun/*.pid; do [ -f \$f ] && kill \$(cat \$f) 2>/dev/null || true; done
  for f in \$HOME/$EMB/hwrun/*.pid; do [ -f \$f ] || continue; p=\$(cat \$f); for _ in \$(seq 50); do kill -0 \$p 2>/dev/null || break; sleep 0.1; done; rm -f \$f; done; }
trap cleanup EXIT; cleanup
# core 3: Redis, Modbus gateway, bridge; core 2: XAIR; core 1: actuator gateway; core 0: harness
for _ in \$(seq 50); do ss -ltn | grep -q ':$RPORT ' || break; sleep 0.2; done
taskset -c 3 redis/src/redis-server --port $RPORT --bind 127.0.0.1 --save '' --appendonly no > hwrun/redis.log 2>&1 & echo \$! > hwrun/redis.pid
taskset -c 3 python3 -I hwrepo/hardware/hwplc/hwplc_modbus.py --dev $DEV --port $MB > hwout/modbus_gw.log 2>&1 & echo \$! > hwrun/mb.pid
sleep 2
redis-cli -p $RPORT ping 2>/dev/null | grep -q PONG || redis/src/redis-cli -p $RPORT ping | grep -q PONG || { echo 'redis not up'; exit 1; }
(cd hwrepo; XAIR_STOP_FENCE=1 REDIS_URL=redis://127.0.0.1:$RPORT/0 PYTHONPATH=\$PWD taskset -c 2 \$PY -m uvicorn xair.adapters.http_server:app --host 127.0.0.1 --port $XPORT --log-level warning > ../hwout/xair.log 2>&1 & echo \$! > ../hwrun/xair.pid)
for _ in \$(seq 240); do curl -sf http://127.0.0.1:$XPORT/v1/metrics >/dev/null && break; sleep 0.5; done
(cd hwrepo; PLC_ADDR=127.0.0.1:$MB XAIR_URL=http://127.0.0.1:$XPORT PYTHONPATH=\$PWD:\$PWD/scripts taskset -c 1 \$PY scripts/actuator_gateway.py $WPORT $GPORT > ../hwout/gw.log 2>&1 & echo \$! > ../hwrun/gw.pid)
for _ in \$(seq 240); do curl -sf http://127.0.0.1:$GPORT/health >/dev/null && break; sleep 0.5; done
(cd hwrepo; PYTHONPATH=\$PWD taskset -c 3 \$PY scripts/plc_modbus.py bridge --plc 127.0.0.1:$MB --xair http://127.0.0.1:$XPORT --poll-ms 5 > ../hwout/bridge.log 2>&1 & echo \$! > ../hwrun/bridge.pid)
sleep 3
curl -s http://127.0.0.1:$XPORT/v1/context/snapshot | grep -q '"context_trusted":true' || { echo 'XAIR store not trusted'; exit 1; }
cat > hwout/environment.txt <<ENV
{"controller": "hwplc.v on Digilent USB104 A7 (XC7A100T), scan $SCAN_MS ms in one clock cycle at 100 MHz, UART 1 Mbaud, FTDI latency timer \$(cat /sys/bus/usb-serial/devices/ttyUSB2/latency_timer) ms",
 "gateway": "Modbus TCP -> UART (hwplc_modbus.py)", "bridge": "Modbus polling every 5 ms -> XAIR",
 "board": "\$(tr -d '\0' < /proc/device-tree/model), \$(nproc) cores", "kernel": "\$(uname -r)", "loadavg": "\$(cut -d' ' -f1-3 /proc/loadavg)",
 "campaign": $CAMP, "aba_gap_ms": "$ABA"}
ENV
cd hwrepo/experiments
PLC_ADDR=127.0.0.1:$MB XAIR_URL=http://127.0.0.1:$XPORT ADAPTER_URL=http://127.0.0.1:$GPORT XAIR_RESULTS_DIR=\$HOME/$EMB/hwout \
  taskset -c 0 \$PY run_e21_cell.py --backend openplc --seed \$((60 + $CAMP)) --runs 20 --controls 20 \
  --offsets-ms $OFFS $EXTRA --out \$HOME/$EMB/hwout/e4_hwplc.csv
EOS
retry() { for i in 1 2 3 4 5 6; do "$@" && return 0; echo "retry $i: $*" >&2; sleep 30; done; return 1; }
retry $SCP -q "$RS" "$HOST:$EMB/hwrun_script.sh"; rm -f "$RS"
$B "bash $EMB/hwrun_script.sh" > "$OUT/run.log" 2>&1 || { grep -q "Permission denied" "$OUT/run.log" && sleep 30 && $B "bash $EMB/hwrun_script.sh" > "$OUT/run.log" 2>&1; }
retry $SCP -q "$HOST:$EMB/hwout/*" "$OUT/"
tail -8 "$OUT/run.log"
echo "hwplc campaign $CAMP ($SUB) -> $OUT"
