#!/bin/bash
# RTL simulation of hwplc in the usb104-litex container (on the server).
set -e
cd "$(dirname "$0")"
sudo docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/w" -w /w usb104-litex bash -c "iverilog -g2012 -o tb.vvp tb.v hwplc.v && vvp -n tb.vvp"
