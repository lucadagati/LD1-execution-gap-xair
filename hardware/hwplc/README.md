# Hardware cell controller (E4-HW)

`hwplc.v` implements the register map and the program of `docker/openplc/cell_ctl.st` in Verilog for the Digilent
USB104 A7 (Artix-7 XC7A100T). The scan runs every 10 ms and executes the program in one clock cycle at 100 MHz.
Only the request registers are writable from the bus, so the state and the version are written by the scan alone
(assumption C1); the version epoch can be written once after configuration (clock-derived boot epoch, C4).
Registers 12/13 latch the version and 14 counts rejected writes; register 16 counts the pauses the scan applied
and 17 latches that count in the scan of the last effect: the ground truth of history violations, never read by the
program. The conveyor and the line state drive LEDs and Pmod JA pins; BTN0/BTN1 request a pause/resume.

- `tb.v`, `sim.sh`: RTL testbench (iverilog), 32 checks of the cell_ctl.st semantics through the UART protocol.
- `hwplc.xdc`: pins. Build with the openXC7 flow (`SYNTH_EXTRA=-nodsp ./build.sh hwplc hwplc.v` in the board
  project); `hwplc.bit` is the bitstream used in the paper, `nextpnr_log.txt` its place-and-route log (1394 LUTs, 107.2 MHz with `NEXTPNR_EXTRA="--seed 5"`; hwplc_scan1ms.bit: 1 ms scan, 103.9 MHz).
- `hwplc_modbus.py`: Modbus TCP gateway (function codes 3, 6, 16) that forwards each request to the FPGA over the
  USB serial link (1 Mbaud), so `scripts/plc_modbus.py` and `experiments/run_e21_cell.py --backend openplc` run
  unchanged.
- Campaigns: `scripts/run_hwplc.sh` (VisionFive 2 with the FPGA attached), results in `experiments/results/hwplc/` (`aba_gap*`, `aba_scan1ms_gap*`: sweep of the pause-resume gap);
  the per-trial data of the paper are published in `data/execution-gap/hwplc/`.
  Earlier runs, kept for reference (`data/execution-gap/hwplc_archive/`): `hwplc_v1_poll_version` (history judged on a version read after completion,
  wrong on the 1 ms scan) and `hwplc_v2_effect_version` (history judged on the latched effect version).
