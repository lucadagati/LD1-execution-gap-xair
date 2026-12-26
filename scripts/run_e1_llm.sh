#!/usr/bin/env bash
# E1-llm: language-model producers (local Ollama) against XAIR. Redis in Docker, XAIR and the gateway on the host.
#   MODELS="llama3.1:8b qwen2.5:14b-instruct" TRIALS=60 ./scripts/run_e1_llm.sh
set -euo pipefail
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_resolve_layout.sh"
OUT="$REPO_ROOT/experiments/results/e1_llm"; mkdir -p "$OUT"
RPORT=6397; XPORT=18182; GPORT=19196; WSPORT=19195
DOCKER="docker"; docker ps >/dev/null 2>&1 || DOCKER="sudo docker"
cleanup() { for p in ${PIDS:-}; do kill "$p" 2>/dev/null || true; done; $DOCKER rm -f xair-llm-redis >/dev/null 2>&1 || true; }
trap cleanup EXIT
$DOCKER rm -f xair-llm-redis >/dev/null 2>&1 || true
$DOCKER run -d --name xair-llm-redis -p 127.0.0.1:$RPORT:6379 redis:7-alpine@sha256:520775a41a63e77e06c73e35d2fd9cc15921a609516818796b4ecbb813078bc7 redis-server --save "" --appendonly no >/dev/null
sleep 1
XAIR_STOP_FENCE=1 REDIS_URL=redis://127.0.0.1:$RPORT/0 "$PY" -m uvicorn xair.adapters.http_server:app --host 127.0.0.1 --port $XPORT --log-level warning > "$OUT/xair.log" 2>&1 &
PIDS="$!"
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$XPORT/v1/metrics" >/dev/null && break; sleep 0.2; done
XAIR_URL=http://127.0.0.1:$XPORT "$PY" "$REPO_ROOT/scripts/actuator_gateway.py" $WSPORT $GPORT > "$OUT/gw.log" 2>&1 &
PIDS="$PIDS $!"
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$GPORT/health" >/dev/null && break; sleep 0.2; done
nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu --format=csv,noheader > "$OUT/gpu_before.txt" 2>/dev/null || true
curl -s http://127.0.0.1:11434/api/version > "$OUT/ollama_version.json" || true
cd "$REPO_ROOT/experiments"
XAIR_URL=http://127.0.0.1:$XPORT ADAPTER_URL=http://127.0.0.1:$GPORT XAIR_RESULTS_DIR="$OUT" \
  "$PY" run_e1_llm.py --models ${MODELS:-llama3.1:8b qwen2.5:14b-instruct} --trials ${TRIALS:-60} \
  --seed ${SEED:-31} --out "$OUT/e1_llm.csv"
echo "E1-llm complete -> $OUT"
