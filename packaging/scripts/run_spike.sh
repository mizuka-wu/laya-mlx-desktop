#!/usr/bin/env bash
# 在 .app 内跑 Phase 0 Spike：包内 import → Metal → 本地 checkpoint 推理 → HTTP/MCP 服务。
#
#   packaging/scripts/run_spike.sh [选项]
#
# 选项：
#   --app PATH        默认 build/LayaSpike.app
#   --model-root DIR  测试 checkpoint 目录（其下需有 laya/ 子目录）；缺省则跳过模型层
#   --device gpu|cpu  默认 gpu
#   --port PORT       HTTP 检查端口，默认 8765
#   --skip-http       不启动 HTTP 服务
#
# 退出条件（issue #2）：包内 Python 完成 import mlx、Metal 初始化、
# 加载测试 checkpoint 并完成推理。附加验证（issue #1 验收）：HTTP 与 MCP
# 两个服务入口都能在「没有系统 Python」的包内环境里启动。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/LayaSpike.app"
MODEL_ROOT=""
DEVICE="gpu"
PORT=8765
SKIP_HTTP=0

while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --model-root) MODEL_ROOT="$2"; shift 2 ;;
    --device) DEVICE="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --skip-http) SKIP_HTTP=1; shift ;;
    *) printf '\033[31m[spike] 未知参数：%s\n' "$1" >&2; exit 2 ;;
  esac
done

RES="$APP/Contents/Resources"
# 与包内启动器共用同一份 Runtime 布局，避免「验证的布局」与「产品用的布局」漂移。
. "$ROOT/packaging/scripts/runtime_env.sh"
laya_prepare_runtime "$RES/Python"
PYTHON="$LAYA_PYTHON"
SITE="$LAYA_SITE"
STAMP="$(date +%Y%m%d-%H%M%S)"
REPORT="$ROOT/build/spike-$STAMP.json"
LOG="$ROOT/build/spike-$STAMP.log"

say() { printf '\033[36m[spike] %s\n' "$*"; }
fail() { printf '\033[31m[spike] %s\n' "$*"; exit 1; }

[ -x "$PYTHON" ] || fail "找不到包内 Python：${PYTHON}（先跑 build_app.sh）"

# 不在支持范围内的机器上跑出来的结论不算数：Intel / Rosetta / 低版本系统
# 会得到「Metal 后端加载失败」这类假故障，先挡掉。
sh "$ROOT/packaging/scripts/check_env.sh" --target "$APP" --quiet \
  || fail "环境不在支持范围内，Spike 终止"

mkdir -p "$ROOT/build"
# 签名后的 .app 不接受包内写入（SEC-04），因此记录运行前的 __pycache__ 数量。
PYCACHE_BEFORE=$(find "$APP" -type d -name '__pycache__' | wc -l | tr -d ' ')

ARGS=(--device "$DEVICE" --json "$REPORT")
if [ -n "$MODEL_ROOT" ]; then
  [ -d "$MODEL_ROOT/laya" ] || fail "找不到 $MODEL_ROOT/laya 测试 checkpoint"
  ARGS+=(--model-root "$MODEL_ROOT")
fi

say "包内冒烟测试（报告：${REPORT}）"
# 判定依据是 sys.executable 与 sys.path 是否越出 .app，见 smoke_test.py 的
# environment 检查；PATH 里保留 /usr/bin 不影响该结论。
"$PYTHON" "$RES/bin/smoke_test.py" "${ARGS[@]}" < /dev/null || fail "包内冒烟测试未通过"

# ---- MCP：stdio 服务入口（issue #1 验收要求 HTTP 与 MCP 都要验证）----
say "MCP stdio 握手"
MCP=$(printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"laya-spike","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  | PYTHONPATH="$SITE" LAYA_PRELOAD=0 "$PYTHON" -m laya_mlx.mcp.server 2>"$LOG")
case "$MCP" in
  *'"serverInfo"'*) say "MCP 握手成功：$(printf '%s' "$MCP" | head -1 | cut -c1-120)" ;;
  *) fail "MCP 握手没有返回 serverInfo：$(printf '%s' "$MCP" | head -1)" ;;
esac

if [ "$SKIP_HTTP" = "1" ] || [ -z "$MODEL_ROOT" ]; then
  say "跳过 HTTP 服务检查"
  exit 0
fi

# ---- HTTP：服务入口 + 一次真实推理（API-01 / API-02）----
say "HTTP 服务检查（127.0.0.1:${PORT}）"
export LAYA_HOST=127.0.0.1 LAYA_PORT="$PORT" LAYA_MODELS=laya LAYA_PRELOAD=1
export LAYA_EXTRA_MODELS="{\"laya\": \"$MODEL_ROOT/laya\"}"
STARTED=$SECONDS
"$RES/bin/laya-serve" > "$LOG" 2>&1 &
SERVER=$!

health=""
for _ in $(seq 1 240); do
  kill -0 "$SERVER" 2>/dev/null || break
  health=$(curl -fsS --max-time 3 "http://127.0.0.1:$PORT/health" 2>/dev/null) && break
  health=""
  sleep 0.5
done
[ -n "$health" ] || { tail -20 "$LOG"; fail "/health 在 120s 内没有响应"; }
say "启动到健康：$((SECONDS - STARTED))s（含 preload）"
say "/health $health"

BODY=$(printf '{"state":"The customer requests a refund for a duplicate charge.","questions":{"department":{"type":"choice","instructions":"Which team should handle this?","criteria":["billing","technical","other"]}},"model":"laya"}')
ANSWER=$(curl -fsS --max-time 120 -X POST "http://127.0.0.1:$PORT/v1/systemone" \
  -H 'Content-Type: application/json' -d "$BODY") || { tail -20 "$LOG"; fail "/v1/systemone 请求失败"; }
say "/v1/systemone $ANSWER"
kill "$SERVER" 2>/dev/null
wait "$SERVER" 2>/dev/null || true

# 构建产物里本来就有 pbs 自带的 .pyc，因此判断依据是运行前后有没有新增。
PYCACHE_AFTER=$(find "$APP" -type d -name '__pycache__' | wc -l | tr -d ' ')
if [ "$PYCACHE_BEFORE" != "$PYCACHE_AFTER" ]; then
  fail "服务运行期间往 .app 内写了 __pycache__（${PYCACHE_BEFORE} -> ${PYCACHE_AFTER}），签名密封范围会被破坏"
fi

say "通过：HTTP 与 MCP 均可用，且没有在 .app 内留下写入副作用"
