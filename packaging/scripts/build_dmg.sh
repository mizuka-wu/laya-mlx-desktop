#!/usr/bin/env bash
# 把 .app 打成 DMG，并把镜像挂回来验一遍（issue #18 的 SEC-05 / INS-01）。
#
#   packaging/scripts/build_dmg.sh [.app 路径] [输出 .dmg 路径]
#
# 环境变量：
#   LAYA_SIGN_IDENTITY  给镜像本身也签名。默认 "-"：ad-hoc 签镜像买不到任何东西
#                       （Gatekeeper 从不认它），而里面的文件在 sign_app.sh 里已经签过了。
#                       要发版就填 "Developer ID Application: …"。
#   LAYA_DMG_SMOKE      0 = 不挂载复核。默认挂回来并在镜像里跑一次冒烟。
#
# 三个不显然的决定：
#
#   1. 镜像里放一个指向 /Applications 的软链接。用户解开镜像后要自己开 Finder 把
#      App 拖进"应用程序"；有这条链接，他在镜像窗口里拖一下就行。
#   2. 压缩用 UDZO。模型权重不随包分发，但内嵌 Python 与依赖层仍有几百 MB，
#      不压就等于把下载体积翻一倍。
#   3. 打完要挂回来跑一次冒烟。"在开发机上能跑"与"用户从只读镜像里双击打开能跑"
#      是两件事：只读挂载会暴露"想往包里写临时文件"这类问题，而那正是 INS-01
#      要的东西。所以这里数的不只是体积，还有"镜像里的文件数与源目录一致吗"。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${1:-$ROOT/build/LayaSpike.app}"
DMG="${2:-${APP%.app}.dmg}"
IDENTITY="${LAYA_SIGN_IDENTITY:--}"
SMOKE="${LAYA_DMG_SMOKE:-1}"

say() { printf '\033[36m[dmg]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[dmg] %s\n' "$*"; }
fail() { printf '\033[31m[dmg] %s\n' "$*" >&2; exit 1; }

[ -d "$APP" ] || fail "找不到 $APP"
NAME=$(basename "$APP" .app)
WORK=$(mktemp -d)
STAGING="$WORK/staging"
MOUNT="$WORK/mount"
trap 'hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

mkdir -p "$STAGING" "$MOUNT"
say "镜像内容：$NAME.app + Applications 软链接"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

BEFORE=$(find "$STAGING/$NAME.app" -type f | wc -l | tr -d ' ')
rm -f "$DMG"
say "压缩成 UDZO（$(du -sh "$STAGING/$NAME.app" | cut -f1)）"
hdiutil create -volname "$NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null \
  || fail "生成 DMG 失败"
say "${DMG}：$(du -sh "$DMG" | cut -f1)"

if [ "$IDENTITY" != "-" ]; then
  say "签名镜像本身"
  codesign --force --sign "$IDENTITY" --timestamp "$DMG" || fail "签名 DMG 失败"
fi

if [ "$SMOKE" = 0 ]; then
  say "完成（跳过了挂载复核：LAYA_DMG_SMOKE=0）"
  exit 0
fi

say "挂回来复核"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" >/dev/null \
  || fail "挂载失败：$DMG"

INSIDE="$MOUNT/$NAME.app"
[ -d "$INSIDE" ] || fail "镜像里没有 $NAME.app"
AFTER=$(find "$INSIDE" -type f | wc -l | tr -d ' ')
if [ "$BEFORE" != "$AFTER" ]; then
  hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
  fail "镜像里只有 $AFTER 个文件，源目录有 $BEFORE 个"
fi
say "文件数一致（$AFTER 个）"

# 从只读挂载点里跑一遍：这是"干净机器安装测试"里唯一能在这台机器上做完的那一半。
if [ -x "$ROOT/packaging/scripts/run_spike.sh" ]; then
  say "在镜像里跑冒烟（只读挂载）"
  "$ROOT/packaging/scripts/run_spike.sh" --app "$INSIDE" --skip-http \
    || fail "镜像里的 .app 跑不起来：用户双击打开的就是这个"
fi

hdiutil detach "$MOUNT" >/dev/null || warn "卸载失败，请手动弹出 $NAME"
say "完成：$DMG"
