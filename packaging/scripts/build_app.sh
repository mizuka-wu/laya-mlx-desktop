#!/usr/bin/env bash
# 把 Runtime 装进 .app 容器，并放入包内可执行的冒烟测试与服务启动器。
#
#   packaging/scripts/build_app.sh [输出 .app 路径]
#
# 这里只搭「容器」：Swift 客户端在 Phase 3 接入。Spike 阶段要证明的是
# App 使用自身 CPython 与依赖、不调用系统 Python（INS-02）。
#
# 环境变量：
#   LAYA_RUNTIME_DIR   已构建好的 Runtime 目录，默认 build/runtime
#   LAYA_RUNTIME_FRESH 非 0 时先重建 Runtime 再组装
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${1:-$ROOT/build/LayaSpike.app}"
RUNTIME="${LAYA_RUNTIME_DIR:-$ROOT/build/runtime}"

say() { printf '\033[36m[app]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[app] %s\n' "$*" >&2; exit 1; }

if [ "${LAYA_RUNTIME_FRESH:-0}" = "1" ] || [ ! -x "$RUNTIME/runtime/bin/python3.13" ]; then
  say "构建 Runtime（${RUNTIME}）"
  "$ROOT/packaging/scripts/build_runtime.sh" "$RUNTIME" || fail "Runtime 构建失败"
fi

say "组装 $APP"
RES="$APP/Contents/Resources"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES/bin" "$RES/Python"
cp -R "$RUNTIME/runtime" "$RES/Python/runtime"
cp -R "$RUNTIME/layers" "$RES/Python/layers"
# 构建输入指纹跟着产物一起走：产物校验与诊断包导出（#11）都要读它。
if [ -f "$RUNTIME/runtime-manifest.json" ]; then
  cp "$RUNTIME/runtime-manifest.json" "$RES/Python/runtime-manifest.json"
fi

# 冒烟测试与环境契约都放在包内执行：这样「sys.path 是否越出 .app」才是可验证的。
cp "$ROOT/packaging/spike/smoke_test.py" "$RES/bin/smoke_test.py"
cp "$ROOT/packaging/scripts/runtime_env.sh" "$RES/bin/runtime_env.sh"
cp "$ROOT/packaging/scripts/check_env.sh" "$RES/bin/check_env.sh"
chmod +x "$RES/bin/check_env.sh"

cat > "$RES/bin/laya-serve" <<'SH'
#!/bin/sh
# 服务进程启动命令的单一来源：Swift 端（Phase 2）与冒烟测试都走这条路径。
#
# 与上游默认值不同的两处（SEC-01）：
#   LAYA_HOST  上游默认 0.0.0.0，这里默认 127.0.0.1；局域网访问必须显式改写。
#   LAYA_PORT  与上游一致，但端口冲突时由 Swift 端报错，不静默换端口。
#
# 环境不满足（Intel / Rosetta / 系统版本过低 / 包内 Runtime 不完整）时以 78
# 退出并打印原因：这些机器上原生库根本加载不了，提前报错比丢一段 dyld
# 堆栈给用户有用，Swift 端也据此区分「重试没用的环境问题」与「可恢复的崩溃」。
set -eu
HERE=$(dirname "$0")
APP_ROOT=$(dirname "$(dirname "$(dirname "$HERE")")")

sh "$HERE/check_env.sh" --target "$APP_ROOT" || exit 78

. "$HERE/runtime_env.sh"
laya_prepare_runtime "$APP_ROOT/Contents/Resources/Python"
export LAYA_HOST="${LAYA_HOST:-127.0.0.1}"
export LAYA_PORT="${LAYA_PORT:-8000}"

# Use admin integration wrapper if available, otherwise fall back to plain serve
if [ -f "$HERE/laya-serve-with-admin" ]; then
  exec "$LAYA_PYTHON" "$HERE/laya-serve-with-admin" "$@"
else
  exec "$LAYA_PYTHON" -m laya_mlx.serve "$@"
fi
SH
chmod +x "$RES/bin/laya-serve"

# Copy admin integration wrapper
if [ -f "$ROOT/packaging/scripts/laya-serve-with-admin" ]; then
  cp "$ROOT/packaging/scripts/laya-serve-with-admin" "$RES/bin/laya-serve-with-admin"
  chmod +x "$RES/bin/laya-serve-with-admin"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleIdentifier</key>
	<string>dev.laya.spike</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>LayaSpike</string>
	<key>CFBundleExecutable</key>
	<string>LayaService</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.13.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>27.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST

# Phase 2 会把这个 shim 换成 Swift Process Manager；现在它只承担
# 「从 .app 里把服务进程拉起来」这一件事，用来验证 Runtime 布局本身。
cat > "$APP/Contents/MacOS/LayaService" <<'SH'
#!/bin/sh
exec "$(dirname "$0")/../Resources/bin/laya-serve" "$@"
SH
chmod +x "$APP/Contents/MacOS/LayaService"

say "完成，$(du -sh "$APP" | cut -f1)"
