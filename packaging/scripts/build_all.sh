#!/usr/bin/env bash
# 一条命令跑完整链路：Runtime 构建 → .app 组装 → 签名 → 产物校验 → 冒烟 →
# Swift 自检 → DMG 与公证。
#
#   packaging/scripts/build_all.sh [选项]
#
# 选项：
#   --fresh             强制重建 Runtime（正式构建必须加，见下）
#   --stripped          构建时裁剪非运行时文件
#   --python VERSION    内嵌 CPython 版本，默认 3.13.18
#   --app PATH          输出 .app，默认 build/LayaSpike.app
#   --model-root DIR    测试 checkpoint 目录；不给则跳过模型层
#   --release           发版链路：强制 --fresh，用真身份签名，打 DMG 并提交公证
#
# 为什么正式构建要 --fresh：默认复用 build/runtime 是为了让改 Swift/UI 的
# 同学少等 6 分钟，但复用的代价是"验证过的 Runtime"可能不是这次构建产出的
# 那一套。发版与 CI 必须重建，让依赖层、签名与冒烟结果三者对应同一份输入。
#
# 为什么签名排在产物校验之前：校验里有一条是"每个 Mach-O 都有签名"，签名排在
# 后面就等于每次都验一遍"还没签名的状态"。冒烟也排在签名之后——用户拿到的是
# 签过名的包，在开发机上跑一遍未签名的产物不算验证过它。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="$ROOT/packaging/scripts"
APP="$ROOT/build/LayaSpike.app"
RUNTIME_DIR="$ROOT/build/runtime"
MODEL_ROOT=""
FRESH=0
STRIP=0
RELEASE=0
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
    --release) RELEASE=1; FRESH=1; shift ;;
    *) fail "未知参数：$1" ;;
  esac
done

# 故意不把 Runtime 路径放进环境：子进程环境里出现 PYTHONPATH / LAYA_RUNTIME_DIR
# 这类键，就意味着"用哪个 Python"取决于这台机器（#5 的验收）。
[ -n "$PYTHON_VERSION" ] && export LAYA_PYTHON_VERSION="$PYTHON_VERSION"
export LAYA_RUNTIME_STRIP="$STRIP"

if [ "$FRESH" = 1 ] || [ ! -x "$RUNTIME_DIR/runtime/bin/python3.13" ]; then
  say "1/7 构建 Runtime（${PYTHON_VERSION:-默认版本}，裁剪 ${STRIP}）"
  "$SCRIPTS/build_runtime.sh" "$RUNTIME_DIR" || fail "Runtime 构建失败"
else
  say "1/7 复用已有 Runtime（开发构建；发版请加 --fresh）"
fi

say "2/7 组装 .app"
LAYA_RUNTIME_FRESH=0 "$SCRIPTS/build_app.sh" "$APP" || fail ".app 组装失败"

# 3) 签名。开发构建用 ad-hoc：本机能跑，但 Gatekeeper 不认，也不能拿去分发。
#    --release 必须有真身份，否则这条链路等于没跑（issue #18 的 SEC-04）。
if [ "$RELEASE" = 1 ]; then
  [ -n "${LAYA_SIGN_IDENTITY:-}" ] \
    || fail "--release 需要 LAYA_SIGN_IDENTITY（Developer ID Application: …），ad-hoc 不能分发"
  export LAYA_SIGN_STRICT=1
  say "3/7 签名（${LAYA_SIGN_IDENTITY}）"
else
  say "3/7 签名（ad-hoc：本机能跑，不能分发）"
fi
"$SCRIPTS/sign_app.sh" "$APP" || fail "签名失败"

say "4/7 校验产物"
"$SCRIPTS/verify_runtime.sh" "$APP" || fail "产物校验未通过"

say "5/7 包内冒烟"
if [ -n "$MODEL_ROOT" ]; then
  "$SCRIPTS/run_spike.sh" --app "$APP" --model-root "$MODEL_ROOT" || fail "包内冒烟未通过"
else
  "$SCRIPTS/run_spike.sh" --app "$APP" --skip-http || fail "包内冒烟未通过"
fi

# 6) Swift 侧：确认 Tray 侧的 resolver 解析到的就是上面组装出来的那份 Runtime。
#    没有 Swift 工具链时跳过（Runtime 链路本身不依赖它）。
say "6/7 Swift 侧自检"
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

# 7) DMG 与公证。镜像挂回来还要在只读挂载里跑一次冒烟：用户双击打开的就是镜像
#    里那一份，不是 build 目录里那一份。
say "7/7 DMG 与公证"
if [ "$RELEASE" = 1 ]; then
  say "打 DMG"
  "$SCRIPTS/build_dmg.sh" "$APP" || fail "DMG 打包失败"
  say "提交公证：.app"
  "$SCRIPTS/notarize.sh" "$APP" || fail "App 公证未通过"
  say "提交公证：.dmg"
  "$SCRIPTS/notarize.sh" "${APP%.app}.dmg" || fail "DMG 公证未通过"
else
  say "跳过（--release 才打 DMG 与提交公证）"
fi

say "完成：$APP"
