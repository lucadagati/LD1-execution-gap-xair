#!/bin/bash
# Model-checks ExecGap.tla with TLC for every configuration and invariant; writes results.csv.
# Runs on the server: TLC in an eclipse-temurin container, tla2tools.jar v1.8.0 downloaded once (sha256 recorded).
set -euo pipefail
cd "$(dirname "$0")"
JAR=tla2tools.jar
[ -f $JAR ] || curl -sSL -o $JAR https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar
sha256sum $JAR > tla2tools.sha256
mkdir -p out
echo "cmd,gate,bypass,vmod,splitscan,splitrepl,sampled,maxtoggles,gripper_writes,invariant,holds,states,distinct,trace_len" > results.csv
run() { # cmd gate bypass vmod split inv
  local n="$1_$2_b$3_v$4_s$5_r${SR:-FALSE}_m${SM:-FALSE}_g${GW:-0}_$6"
  cat > out/$n.cfg <<CFG
CONSTANTS CmdMode = "$1"  GateMode = "$2"  MaxToggles = 6  Bypass = $3  VMod = $4  SplitScan = $5  SplitRepl = ${SR:-FALSE}  Sampled = ${SM:-FALSE}  GripperWrites = ${GW:-0}
SPECIFICATION Spec
INVARIANTS TypeOK $6
CFG
  sudo docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/w" -w /w eclipse-temurin:21-jre \
    java -XX:+UseParallelGC -cp $JAR tlc2.TLC -deadlock -workers 8 -config out/$n.cfg ExecGap.tla > out/$n.log 2>&1 || true
  local holds=yes; grep -q "is violated" out/$n.log && holds=no
  local st=$(grep -oE '^[0-9]+ states generated, [0-9]+ distinct' out/$n.log | tail -1)
  local len=""; [ $holds = no ] && len=$(grep -cE '^State [0-9]+:' out/$n.log)
  grep -q "Model checking completed\|is violated" out/$n.log || { echo "TLC failed: $n"; tail -20 out/$n.log; exit 1; }
  echo "$1,$2,$3,$4,$5,${SR:-FALSE},${SM:-FALSE},6,${GW:-0},$6,$holds,$(echo $st | cut -d' ' -f1),$(echo $st | cut -d' ' -f4),$len" >> results.csv
}
for inv in NoStaleEffect NoHistoryViolation; do
  for c in plain interlock vcc; do for g in predicate version; do run $c $g FALSE 100 FALSE $inv; done; done
  run vcc version TRUE 100 FALSE $inv     # C1/C2 violated: a write bypasses the version
  run vcc version FALSE 3 FALSE $inv      # C4 violated: version values reused
  run vcc version FALSE 100 TRUE $inv     # C5 violated: check and act in different steps
  run interlock version FALSE 100 TRUE $inv
  SR=TRUE run vcc version FALSE 100 FALSE $inv   # C3 violated: version reaches the replica before its state
  for c in plain interlock vcc; do SM=TRUE run $c version FALSE 100 FALSE $inv; done   # polling bridge (within C3)
done
# two owners: the controller protects only the part of the read-set it owns
for c in interlock vcc; do GW=2 run $c version FALSE 100 FALSE NoStaleEffect; GW=2 run $c version FALSE 100 FALSE NoStaleEffectBothOwners; done
# non-vacuity: every command mode can execute (NoEffect must be violated)
for c in plain interlock vcc; do for g in predicate version; do run $c $g FALSE 100 FALSE NoEffect; done; done
mkdir -p out/traces; mv -f ExecGap_TTrace_*.tla out/traces/ 2>/dev/null || true
cat results.csv
