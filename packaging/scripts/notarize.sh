#!/usr/bin/env bash
# 提交 Apple Notarization，并把票据钉回产物上（issue #18 的 SEC-05）。
#
#   packaging/scripts/notarize.sh <.app 或 .dmg 路径>
#
# 凭据二选一；两个都不给就跳过（本地构建不该因此失败）：
#
#   LAYA_NOTARY_PROFILE   先在开发机上做一次凭据存档：
#                         xcrun notarytool store-credentials laya \
#                           --apple-id you@example.com --team-id XXXXXXXXXX \
#                           --password <App 专用密码>
#                         之后 LAYA_NOTARY_PROFILE=laya 跑这个脚本。
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD   三元组直接给（CI 上从密钥库注入）。
#
# 为什么 submit 与 staple 必须一起做：
#
#   submit 只证明苹果看过这个包；staple 才把票据钉在产物上。没钉票据的 DMG 每次
#   被打开都要联网去问一次"这个还认不认"，问不到（没网络、票据过期）就是"无法
#   验证开发者"，用户看到的是"这个 App 打不开"。
#
# 为什么 .app 与 .dmg 要分别提交：
#
#   只提交 DMG 时，苹果扫的是镜像里的内容，票据也只钉在镜像上；用户把 App 从
#   镜像里拖到"应用程序"之后，那份副本上没有票据。所以 build_all.sh 里两个都提。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET="${1:-}"
PROFILE="${LAYA_NOTARY_PROFILE:-}"
REQUIRED="${LAYA_NOTARIZE_REQUIRED:-0}"

say() { printf '\033[36m[notary]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[notary] %s\n' "$*"; }
fail() { printf '\033[31m[notary] %s\n' "$*" >&2; exit 1; }

[ -n "$TARGET" ] || fail "用法：notarize.sh <.app 或 .dmg 路径>"
[ -e "$TARGET" ] || fail "找不到 $TARGET"

AUTH=()
if [ -n "$PROFILE" ]; then
  AUTH=(--keychain-profile "$PROFILE")
  say "用凭据存档「${PROFILE}」提交"
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  AUTH=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
  say "用 APPLE_ID / APPLE_TEAM_ID / APPLE_APP_PASSWORD 提交"
elif [ "$REQUIRED" = 1 ]; then
  fail "没有公证凭据：给 LAYA_NOTARY_PROFILE，或者 APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD"
else
  say "跳过：没有公证凭据（本地构建可以没有，发版不行）"
  exit 0
fi

say "提交 $(basename "$TARGET")（要排队，通常几十秒到几分钟）"
RESULT=$(xcrun notarytool submit --wait --output-format json "${AUTH[@]}" "$TARGET" 2>&1) \
  || { warn "提交失败：$RESULT"; fail "notarytool submit 未通过"; }

STATUS=$(printf '%s' "$RESULT" | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | tail -1)
if [ "$STATUS" != "Accepted" ]; then
  printf '%s\n' "$RESULT" | tail -20 >&2
  fail "公证结果：${STATUS:-读不到 status}。去 https://appstoreconnect.apple.com/notarizedapps 看日志"
fi
say "公证通过（Accepted）"

# 钉票据。.dmg 上 staple 到镜像本身；.app 上 staple 到 App，
# 这样从"应用程序"里直接双击时不必再联网问一次。
xcrun stapler staple "$TARGET" || fail "钉票据失败（stapler staple）"
say "票据已钉上（stapled）"

if printf '%s' "$TARGET" | grep -q '\.app$'; then
  if spctl --assess --type execute --verbose "$TARGET" 2>&1 | grep -qi accepted; then
    say "Gatekeeper 放行"
  else
    warn "Gatekeeper 还没放行：这台机器上试过，结论以干净机器为准"
  fi
fi
