#!/usr/bin/env bash
# 性能与稳定性门槛（issue #19 的 §10.6）：把"能跑"变成"跑得出数"。
#
#   packaging/scripts/perf.sh [选项]
#
# 选项：
#   --app PATH        默认 build/LayaSpike.app
#   --model-root DIR  测试 checkpoint 的父目录（其下有 <模型名>/ 子目录）；
#                     不给就跳过要模型的那两段，只跑服务侧的门槛
#   --model NAME      预载的模型名，默认 laya
#   --requests N      推理请求数，默认 100（--quick 时 5）
#   --restarts N      重启次数，默认 20（--quick 时 2）
#   --quick           每段只跑一遍，用来确认脚本自己没写错。门槛结论以全量为准。
#   --soak SECONDS    额外跑一段长时间运行（默认 0；8 小时门槛填 28800）
#   --port PORT       默认 8765
#   --out FILE        报告，默认 build/perf-<时间戳>.md
#
# 测量边界，写在这里是因为 #19 的验收要求"记录测量边界"：
#
#   冷启动 = 从 fork 服务进程到 /health 第一次返回 200。**不含**模型加载，
#            也不含首次下载。
#   预载 = 从 fork 到 /health 的 loaded 数组非空。与冷启动分开记：混在一起就会
#          把"这台机器加载 3.6 MB 权重很快"当成"服务启动很快"。
#   健康检查延迟 = curl 自己计时的往返时间，不含 curl 启动。
#   推理请求 = 请求体是固定的一段客服工单文本；每 10 次采一次 RSS 看有没有
#              持续上涨（涨一段之后不动是正常的，Metal 缓存要占那么一块）。
#
# 有门槛不满足时非 0 退出，所以 CI 可以直接用它。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/LayaSpike.app"
MODEL_ROOT=""
MODEL=laya
REQUESTS=100
RESTARTS=20
SOAK=0
PORT="${LAYA_PERF_PORT:-8765}"
DEVICE=gpu
OUT=""
QUICK=0

while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --model-root) MODEL_ROOT="$2"; shift 2 ;;
    --model) MODEL="$2"; shift 2 ;;
    --requests) REQUESTS="$2"; shift 2 ;;
    --restarts) RESTARTS="$2"; shift 2 ;;
    --soak) SOAK="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --quick) QUICK=1; shift ;;
    *) printf '\033[31m[perf] 未知参数：%s\n' "$1" >&2; exit 1 ;;
  esac
done

if [ "$QUICK" = 1 ]; then
  REQUESTS=5
  RESTARTS=2
fi

say() { printf '\033[36m[perf]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[perf] %s\n' "$*"; }
fail() { printf '\033[31m[perf] %s\n' "$*" >&2; exit 1; }

[ -d "$APP" ] || fail "找不到 $APP"
RES="$APP/Contents/Resources"
[ -x "$RES/bin/laya-serve" ] || fail "找不到 $RES/bin/laya-serve"

TS=$(date +%Y%m%d-%H%M%S)
[ -n "$OUT" ] || OUT="$ROOT/build/perf-$TS.md"

# 设备与版本。#19 要求"记录设备型号、macOS 版本、Python/MLX 版本、模型版本、
# 输入规模与测量边界"，少一项这份数就只能当故事讲。
CHIP=$(sysctl -n hw.model 2>/dev/null || echo unknown)
MACOS=$(sw_vers -productVersion 2>/dev/null || echo unknown)
# 版本探测要走包内那套布局。直接执行内嵌解释器而不设 PYTHONPATH，`import mlx`
# 一定失败（MLX 在依赖层里，不在解释器层里），于是报告里会写一个假的 unknown。
. "$RES/bin/runtime_env.sh"
laya_prepare_runtime "$RES/Python"
PY_VERSION=$("$LAYA_PYTHON" -c 'import sys; print(".".join(map(str, sys.version_info[:3])))' 2>/dev/null || echo unknown)
MLX_VERSION=$("$LAYA_PYTHON" -c 'from importlib.metadata import version; print(version("mlx"))' 2>/dev/null \
  || echo unknown)

BODY='{"state":"The customer requests a refund for a duplicate charge.","questions":{"department":{"type":"choice","instructions":"Which team should handle this?","criteria":["billing","technical","other"]}},"model":"'"$MODEL"'"}'
BODY_BYTES=${#BODY}

GATES=()
FAILED=0

# gate <名称> <门槛> <实测> <判定>：0 = 通过，1 = 未通过，n = 这一条没测。
#
# "没测"要单独记，也不能算通过：没有模型的时候推理门槛根本没法测，把它写成
# 通过等于在报告里编一个绿勾。
gate() {
  if [ "$4" = n ]; then
    GATES+=("没测 | $1 | 门槛 $2 | 实测 $3")
  elif [ "$4" = 0 ]; then
    GATES+=("通过 | $1 | 门槛 $2 | 实测 $3")
  else
    GATES+=("未通过 | $1 | 门槛 $2 | 实测 $3")
    FAILED=$((FAILED + 1))
  fi
}

# ---- 起停与探测 ----

# 服务进程树里的 PID，每个只出现一次。单 worker 池干活的是子进程，只数父进程
# 就会把"子进程还占着显存"读成"服务已经停了"。
tree_pids() {
  local kids="" grand="" pid
  kids=$(pgrep -P "$1" 2>/dev/null || true)
  for pid in $kids; do
    grand="$grand $(pgrep -P "$pid" 2>/dev/null || true)"
  done
  printf '%s' "$1 $kids $grand"
}

tree_rss() {  # 单位 KB
  local total=0 pid r
  for pid in $(tree_pids "$1"); do
    r=$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -n "$r" ] && total=$((total + r))
  done
  printf '%s' "$total"
}

# 端口上还有没有监听者。端口冲突时不静默换端口（#8），所以"上一次没退干净"
# 必须看得出来。
port_busy() {
  lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | grep -q .
}

stop_server() {  # $1 = 主 PID
  local pid="${1:-}"
  [ -n "$pid" ] || return 0
  pkill -P "$pid" 2>/dev/null || true
  kill "$pid" 2>/dev/null || true
  for _ in $(seq 1 40); do
    pgrep -P "$pid" >/dev/null 2>&1 || break
    sleep 0.25
  done
  pkill -P "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

wait_healthy() {  # $1 = 主 PID，$2 = 最长等多久（秒）
  local deadline=$(( $(date +%s) + $2 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    kill -0 "$1" 2>/dev/null || return 1
    if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" 2>/dev/null | grep -q '"status"'; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

# 没有 LAYA_API_KEY 时 /health 带 loaded 键，所以"键在但数组是空的"是真的
# 还没加载，不是看不出来。
wait_loaded() {  # $1 = 主 PID，$2 = 最长等多久（秒）
  local deadline=$(( $(date +%s) + $2 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    kill -0 "$1" 2>/dev/null || return 1
    if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" 2>/dev/null \
        | grep -Eq '"loaded"[[:space:]]*:[[:space:]]*\[[^]]'; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

# 起服务之前先看端口是不是还被上一次的进程占着。#8 的约定是端口冲突时不静默
# 换端口，所以这里必须报错而不是接着跑：接着跑测的是"端口被占着的服务"。
require_free_port() {
  if port_busy; then
    warn "端口 $PORT 上还有监听者，这一轮的数不可信（上一次没退干净，或者有别的服务占着）"
    return 1
  fi
  return 0
}

start_server() {  # 起服务，主 PID 落在 $SERVER
  export LAYA_HOST=127.0.0.1 LAYA_PORT="$PORT" LAYA_DEVICE="$DEVICE"
  if [ -n "$MODEL_ROOT" ]; then
    export LAYA_MODELS="$MODEL" LAYA_PRELOAD=1
    export LAYA_EXTRA_MODELS="{\"$MODEL\": \"$MODEL_ROOT/$MODEL\"}"
  else
    unset LAYA_MODELS LAYA_PRELOAD LAYA_EXTRA_MODELS
  fi
  "$RES/bin/laya-serve" >"$LOG" 2>&1 &
  SERVER=$!
}

WORK=$(mktemp -d)
LOG="$WORK/perf.log"
trap 'pkill -f "laya_mlx.serve" 2>/dev/null || true' EXIT

say "设备 ${CHIP} / macOS ${MACOS} / Python ${PY_VERSION} / MLX ${MLX_VERSION}"
say "端口 ${PORT}；推理 ${REQUESTS} 次；重启 ${RESTARTS} 次；模型 ${MODEL_ROOT:-（不给，跳过要模型的两段）}"

# ---- 门槛 1：冷启动 ≤ 15s；门槛 2：健康检查 ≤ 2s ----
say "冷启动与健康检查延迟"
SERVER=""
COLD=""
if ! require_free_port; then
  COLD=端口被占
else
  START=$(date +%s)
  start_server
  if wait_healthy "$SERVER" 120; then
    COLD=$(( $(date +%s) - START ))
    say "冷启动 ${COLD}s（门槛 15s）"
  else
    COLD=没到健康态
    warn "120s 内没到健康态"; tail -20 "$LOG" >&2
  fi
fi
case "$COLD" in
  端口被占 | 没到健康态)
    gate "冷启动（不含模型加载）" "<=15s" "${COLD}" 1 ;;
  *)
    if [ "$COLD" -le 15 ]; then COLD_OK=0; else COLD_OK=1; fi
    gate "冷启动（不含模型加载）" "<=15s" "${COLD}s" "$COLD_OK" ;;
esac

# 健康检查延迟：20 次采样，只采服务还活着的时候。curl 自己计时，所以这里不含
# curl 启动；连不上时的那一条不算样本——那是一条失败的连接，不是一条快的。
LATENCIES=""
if [ -n "$SERVER" ] && kill -0 "$SERVER" 2>/dev/null; then
  for _ in $(seq 1 20); do
    ONE=$(curl -fsS -o /dev/null --max-time 5 -w '%{time_total}' "http://127.0.0.1:$PORT/health" 2>/dev/null || true)
    [ -n "$ONE" ] && LATENCIES="$LATENCIES $ONE"
    sleep 0.1
  done
else
  warn "服务没起来，健康检查延迟测不了"
fi
# 这一段用的服务要停干净：不然后一段（预载、重启循环）是在一个"上一段没退干净"
# 的端口上测的，测出来的数不属于这一段。
stop_server "$SERVER"
sleep 2
P95=读不到
# 0 = 通过。下面 gate 的第四个参数就是这个约定，别写反。
HEALTH_BAD=1
if [ -n "$LATENCIES" ]; then
  STATS=$(printf '%s\n' $LATENCIES | sort -n | awk '{a[NR]=$1} END {
    p95 = int(NR * 0.95) + 1; if (p95 > NR) p95 = NR;
    printf "p50=%.3f p95=%.3f max=%.3f（%d 次）", a[int(NR * 0.5) + 1], a[p95], a[NR], NR}')
  P95=$(printf '%s' "$STATS" | sed -n 's/.*p95=\([0-9.]*\).*/\1/p')
  say "健康检查 ${STATS}（门槛 2s）"
  # 让 awk 的退出码直接表示"超了没有"：超过 2s 时以 1 退出。
  if awk -v p="$P95" 'BEGIN { exit (p > 2) }'; then HEALTH_BAD=0; else HEALTH_BAD=1; fi
else
  warn "健康检查一次都没采到"
fi
gate "健康检查 p95" "<=2s" "${P95}s" "$HEALTH_BAD"

# ---- 门槛 3：首次模型加载（只记录，不设门槛）----
LOAD=跳过
if [ -n "$MODEL_ROOT" ] && [ -n "$SERVER" ]; then
  say "首次模型加载（单独记录，不与服务启动混算）"
  stop_server "$SERVER"
  sleep 2
  START=$(date +%s)
  start_server
  if wait_loaded "$SERVER" 300; then
    LOAD=$(( $(date +%s) - START ))
    say "预载 $MODEL 用了 ${LOAD}s（含服务启动，所以不能与冷启动相加）"
  else
    LOAD="300s 内没完成"
    warn "预载没在 300s 内完成"
  fi
fi

# ---- 门槛 4：连续 N 次推理，无崩溃、无资源持续上涨 ----
say "推理请求 ${REQUESTS} 次"
CRASH=0
CRASH_AT=""
RSS_SAMPLES=""
if [ -n "$MODEL_ROOT" ] && [ -n "$SERVER" ]; then
  # 采样间隔：跑 100 次就采 10 个点，跑 5 次也采 5 个点。固定每 10 次采一次
  # 会让短跑一个点都采不到，于是"看不出趋势"与"没有趋势"分不开。
  STEP=$((REQUESTS / 10))
  [ "$STEP" -lt 1 ] && STEP=1
  for i in $(seq 1 "$REQUESTS"); do
    if ! kill -0 "$SERVER" 2>/dev/null; then
      CRASH=1
      CRASH_AT="第 $i 次请求之前服务进程已经不在了"
      warn "$CRASH_AT"
      break
    fi
    if ! curl -fsS --max-time 120 -X POST "http://127.0.0.1:$PORT/v1/systemone" \
        -H 'Content-Type: application/json' -d "$BODY" >/dev/null 2>&1; then
      CRASH=1
      CRASH_AT="第 $i 次请求失败"
      warn "$CRASH_AT"
      break
    fi
    if [ $((i % STEP)) = 0 ]; then
      RSS_SAMPLES="$RSS_SAMPLES $i:$(tree_rss "$SERVER")"
    fi
  done
  stop_server "$SERVER"
fi
if [ -z "$RSS_SAMPLES" ]; then
  say "跳过推理门槛：没给 --model-root，没有模型就跑不出推理"
  gate "推理请求" "$REQUESTS 次无崩溃" "没给 --model-root" n
else
  # 前后两半各取一半样本求均值。样本太少时这个比值没有意义，所以至少要有 4 个。
  SAMPLES=$(printf '%s\n' $RSS_SAMPLES | wc -l | tr -d ' ')
  if [ "$SAMPLES" -lt 4 ]; then
    say "只有 $SAMPLES 个内存样本，看不出趋势（至少要有 4 个；--quick 之外不会出现）"
    gate "推理请求" "$REQUESTS 次无崩溃" "无崩溃，内存样本不足" "$CRASH"
  else
    HALF=$((SAMPLES / 2))
    FIRST_HALF=$(printf '%s\n' $RSS_SAMPLES | head -n "$HALF" | awk -F: '{s += $2} END {printf "%.0f", s / NR}')
    LAST_HALF=$(printf '%s\n' $RSS_SAMPLES | tail -n "$HALF" | awk -F: '{s += $2} END {printf "%.0f", s / NR}')
    GROWTH=$(awk -v a="$FIRST_HALF" -v b="$LAST_HALF" 'BEGIN { printf "%.1f", b / a * 100 }')
    say "RSS 前段均值 ${FIRST_HALF} KB，后段均值 ${LAST_HALF} KB，后段是前段的 ${GROWTH}%"
    # 只看持续上涨。涨一段之后不动是正常的（Metal 缓存要占那么一块）；一直涨才是漏。
    if [ "$CRASH" != 0 ]; then
      warn "$CRASH_AT"
      gate "推理请求" "$REQUESTS 次无崩溃，且内存不持续上涨" "$CRASH_AT" 1
    elif awk -v g="$GROWTH" 'BEGIN { exit !(g > 110) }'; then
      warn "内存在持续上涨（${GROWTH}%）"
      gate "推理请求" "$REQUESTS 次无崩溃，且内存不持续上涨" "涨到 ${GROWTH}%" 1
    else
      gate "推理请求" "$REQUESTS 次无崩溃，且内存不持续上涨" "无崩溃，内存 ${GROWTH}%" 0
    fi
  fi
fi

# ---- 门槛 5：重启 N 次，无残留进程、无端口占用 ----
say "重启 ${RESTARTS} 次"
LEFTOVER=0
BUSY=0
FAILED_START=0
ROUNDS=0
for i in $(seq 1 "$RESTARTS"); do
  if ! require_free_port; then
    warn "第 $i 次重启之前端口就是占着的，剩下的不测了"
    BUSY=$((BUSY + 1))
    break
  fi
  ROUNDS=$((ROUNDS + 1))
  start_server
  if ! wait_healthy "$SERVER" 120; then
    warn "第 $i 次重启后起不来"
    FAILED_START=$((FAILED_START + 1))
    stop_server "$SERVER"
    continue
  fi
  stop_server "$SERVER"
  sleep 1
  if pgrep -f "laya_mlx.serve" >/dev/null 2>&1; then
    warn "第 $i 次重启之后还有残留进程"
    LEFTOVER=$((LEFTOVER + 1))
  fi
  if port_busy; then
    warn "第 $i 次重启之后端口还被占着"
    BUSY=$((BUSY + 1))
  fi
done
say "重启结束：跑了 ${ROUNDS} 轮，起不来 ${FAILED_START} 次，残留进程 ${LEFTOVER} 次，端口占用 ${BUSY} 次"
# 跑不满轮数就不算通过：一轮都没跑成与二十轮都干净，在报告里不能长成一个样子。
if [ "$ROUNDS" = "$RESTARTS" ] && [ "$FAILED_START" = 0 ] && [ "$LEFTOVER" = 0 ] && [ "$BUSY" = 0 ]; then
  RESTART_OK=0
else
  RESTART_OK=1
fi
gate "重启 $RESTARTS 次" "每轮都起得来，且 0 残留进程、0 端口占用" \
  "跑了 ${ROUNDS} 轮：起不来 ${FAILED_START}，残留 ${LEFTOVER}，占端口 ${BUSY}" "$RESTART_OK"

# ---- 门槛 6：长时间运行（可选，默认不跑）----
if [ "$SOAK" -gt 0 ]; then
  say "连续运行 ${SOAK}s"
  start_server
  if wait_healthy "$SERVER" 120; then
    BEAT=""
    BEGIN=$(date +%s)
    END=$(( BEGIN + SOAK ))
    while [ "$(date +%s)" -lt "$END" ]; do
      sleep 30
      kill -0 "$SERVER" 2>/dev/null || { BEAT="跑了 $(( $(date +%s) - BEGIN ))s 之后退出"; break; }
    done
    if [ -n "$BEAT" ]; then warn "非预期退出：$BEAT"; else say "全程没有非预期退出"; fi
    gate "连续运行 ${SOAK}s" "0 非预期退出" "${BEAT:-无}" "$([ -z "$BEAT" ] && echo 0 || echo 1)"
  else
    warn "开始长时间运行之前就没起来"
    gate "连续运行 ${SOAK}s" "0 非预期退出" "起不来" 1
  fi
  stop_server "$SERVER"
fi

# ---- 报告 ----
{
  echo "# 性能与稳定性门槛报告"
  echo
  echo "- 时间：$(date '+%Y-%m-%d %H:%M:%S')"
  echo "- 设备：${CHIP}，macOS ${MACOS}"
  echo "- 内嵌 Python：${PY_VERSION}；MLX：${MLX_VERSION}"
  echo "- 模型：${MODEL_ROOT:-未使用}（预载 ${MODEL}）"
  echo "- 输入规模：${BODY_BYTES} 字节的一段客服工单文本"
  echo "- 规模：推理 ${REQUESTS} 次，重启 ${RESTARTS} 次，长时间运行 ${SOAK}s"
  echo
  echo "## 测量边界"
  echo
  echo "- 冷启动：fork 服务进程 → /health 第一次返回 200，不含模型加载，不含首次下载。"
  echo "- 预载：fork → /health 的 loaded 数组非空。与冷启动分开，两者不可相加。"
  echo "- 健康检查延迟：curl 自己计时的往返时间，不含 curl 启动。"
  echo "- 内存：每 10 次请求采一次进程树 RSS 总和，比较前后两半的均值。"
  echo
  echo "## 门槛"
  echo
  for line in ${GATES[@]+"${GATES[@]}"}; do
    echo "- $line"
  done
  echo
  UNTESTED=$(printf '%s\n' ${GATES[@]+"${GATES[@]}"} | grep -c '^没测' || true)
  echo "共 ${#GATES[@]} 项：未通过 $FAILED 项，没测 $UNTESTED 项。**没测不等于通过**。"
  echo
  echo "以上结论只在这台机器上成立。换设备、换 macOS 版本、换模型，都要重跑。"
} > "$OUT"

say "报告：$OUT"
if [ "$FAILED" = 0 ]; then
  say "门槛全部满足"
else
  say "$FAILED 项门槛没满足"
  exit 1
fi
