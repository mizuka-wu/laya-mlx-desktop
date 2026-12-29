#!/usr/bin/env bash
# 一条命令跑完整链路：Runtime 构建 → .app 组装 → 产物校验 → 包内冒烟 → Swift 自检。
#
#   packaging/scripts/build_all.sh [选项]
#
# 选项：
#   --fresh             强制重建 Runtime（正式构建必须加，见下）
#   --stripped          构建时裁剪非运行时文件
#   --python VERSION    内嵌 CPython 版本，默认 3.13.18
#   --app PATH          输出 .app，默认 build/LayaSpike.app
#   --model-root DIR    测试 checkpoint 目录；不给则跳过模型层
#
# 为什么正式构建要 --fresh：默认复用 build/runtime 是为了让改 Swift/UI 的
# 同学少等 6 分钟，但复用的代价是"验证过的 Runtime"可能不是这次构建产出的
# 那一套。发版与 CI 必须重建，让依赖层、签名与冒烟结果三者对应同一份输入。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="$ROOT/packaging/scripts"
APP="$ROOT/build/LayaSpike.app"
RUNTIME_DIR="$ROOT/build/runtime"
MODEL_ROOT=""
FRESH=0
STRIP=0
PYTHON_VERSION=""

say() { printf '\033[36m[build]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[build] %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --fresh) FRESH=1; shift ;;
    --stripped) STRIP=1; shift ;;
    --python) PYTHON_VERSION="$2"; shift 2 ;;
    --app) APP="$2"; shift 2 ;;
    --model-root) MODEL_ROOT="$2"; shift 2 ;;
    *) fail "未知参数：$1" ;;
  esac
done

# 故意不把 Runtime 路径放进环境：子进程环境里出现 PYTHONPATH / LAYA_RUNTIME_DIR
# 这类键，就意味着"用哪个 Python"取决于这台机器（#5 的验收）。
[ -n "$PYTHON_VERSION" ] && export LAYA_PYTHON_VERSION="$PYTHON_VERSION"
export LAYA_RUNTIME_STRIP="$STRIP"

if [ "$FRESH" = 1 ] || [ ! -x "$RUNTIME_DIR/runtime/bin/python3.13" ]; then
  say "1/5 构建 Runtime（${PYTHON_VERSION:-默认版本}，裁剪 ${STRIP}）"
  "$SCRIPTS/build_runtime.sh" "$RUNTIME_DIR" || fail "Runtime 构建失败"
else
  say "1/5 复用已有 Runtime（开发构建；发版请加 --fresh）"
fi

say "2/5 组装 .app"
LAYA_RUNTIME_FRESH=0 "$SCRIPTS/build_app.sh" "$APP" || fail ".app 组装失败"

say "3/5 校验产物"
"$SCRIPTS/verify_runtime.sh" "$APP" || fail "产物校验未通过"

say "4/5 包内冒烟"
if [ -n "$MODEL_ROOT" ]; then
  "$SCRIPTS/run_spike.sh" --app "$APP" --model-root "$MODEL_ROOT" || fail "包内冒烟未通过"
else
  "$SCRIPTS/run_spike.sh" --app "$APP" --skip-http || fail "包内冒烟未通过"
fi

# 5) Swift 侧：确认 Tray 侧的 resolver 解析到的就是上面组装出来的那份 Runtime。
#    没有 Swift 工具链时跳过（Runtime 链路本身不依赖它）。
say "5/5 Swift 侧自检"
if command -v swift >/dev/null 2>&1 && [ -f "$ROOT/apps/laya-mac/Package.swift" ]; then
  (
    cd "$ROOT/apps/laya-mac"
    swift build -c release >/dev/null 2>&1 || { say "Swift 包编译失败"; exit 1; }
    ./.build/release/LayaRuntimeChecks
    ./.build/release/ServiceCoreChecks
    ./.build/release/laya-ctl doctor runtime --bundle "$APP"
  ) || fail "Swift 侧自检未通过"
else
  say "跳过（没有 swift 工具链，或没有 apps/laya-mac）"
fi

say "完成：$APP"
