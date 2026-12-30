#!/usr/bin/env bash
# 签名：把 .app 里每一个 Mach-O 都签上，最后再签 .app 本身（issue #18 的 SEC-04）。
#
#   packaging/scripts/sign_app.sh [.app 路径]
#
# 环境变量：
#   LAYA_SIGN_IDENTITY  签名身份。默认 "-"，也就是 ad-hoc：本机能跑，但既不能公证
#                       也不能分发。发版与 CI 必须给 "Developer ID Application: …"。
#   LAYA_SIGN_STRICT    非 0 时，没有真身份就失败：ad-hoc 产物不该被当成 release。
#   LAYA_ENTITLEMENTS   entitlements 文件，默认 packaging/entitlements 下那一份。
#
# 为什么要逐个文件签，而不是对 .app 来一次 --deep：
#
#   1. --deep 只覆盖 codesign 自己走得到的地方。站点包里的 .so 与 framework 里的
#      dylib 在它看来是"数据"，会整批漏掉；而在 Apple Silicon 上，一个没有签名
#      的原生库在 dlopen 时就是会被系统拒掉。
#   2. 按后缀找也会漏。这个包里唯一没有 .so/.dylib 后缀的 Mach-O 是
#      `Python/runtime/bin/python3.13`——内嵌解释器本身。所以这里按**内容**找：
#      `file` 认魔数，不认后缀。
#
# 签完还要复扫一遍：签名是"这一步做过了"，不是"这一步做对了"。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${1:-$ROOT/build/LayaSpike.app}"
IDENTITY="${LAYA_SIGN_IDENTITY:--}"
STRICT="${LAYA_SIGN_STRICT:-0}"
ENTITLEMENTS="${LAYA_ENTITLEMENTS:-$ROOT/packaging/entitlements/LayaService.entitlements}"

say() { printf '\033[36m[sign]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[sign] %s\n' "$*"; }
fail() { printf '\033[31m[sign] %s\n' "$*" >&2; exit 1; }

[ -d "$APP" ] || fail "找不到 $APP"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LIST="$TMP/macho"

if [ "$IDENTITY" = "-" ]; then
  if [ "$STRICT" = 1 ]; then
    fail "没有签名身份：LAYA_SIGN_IDENTITY 没设置，而这次要求真身份（ad-hoc 不算）"
  fi
  say "用 ad-hoc 签名（LAYA_SIGN_IDENTITY 未设置）：产物只能在本机跑，不能公证也不能分发"
elif ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
  fail "钥匙串里没有「${IDENTITY}」这个签名身份（security find-identity -v -p codesigning 可查）"
else
  say "用 $IDENTITY 签名"
fi

[ -f "$ENTITLEMENTS" ] || fail "找不到 entitlements：$ENTITLEMENTS"

# 按内容找出包内所有 Mach-O。`file` 一次处理一批，比逐个 fork 便宜得多。
say "扫描 $APP 里的 Mach-O"
find "$APP" -type f -exec file {} + 2>/dev/null \
  | grep -a ': .*Mach-O' | sed -e 's/: .*Mach-O.*$//' > "$LIST" || true

TOTAL=$(grep -c . "$LIST" || true)
say "共 $TOTAL 个原生二进制，按目录深度从深到浅签（外层封签要把里面的算进去）"

# 深的那一层先签：外层 bundle 的封签里含它下面每一层的哈希，顺序反了就得重来。
sign_one() {
  local file="$1"
  if [ "$IDENTITY" = "-" ]; then
    codesign --force --sign - --timestamp=none --identifier "laya.leaf.$(basename "$file")" \
      "$file" >/dev/null 2>&1
  else
    codesign --force --sign "$IDENTITY" --timestamp --identifier "laya.leaf.$(basename "$file")" \
      "$file" >/dev/null 2>&1
  fi
}

SIGNED=0
SKIPPED=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  if sign_one "$file"; then
    SIGNED=$((SIGNED + 1))
  else
    # 已经签过名的文件（PyPI 的 wheel 多数自带 ad-hoc 签名）重签失败不是事故：
    # 它本来就有合法封签，dlopen 不会因此失败。
    if codesign --verify --strict "$file" >/dev/null 2>&1; then
      SKIPPED=$((SKIPPED + 1))
    else
      warn "签不上也验不过：$file"
      SKIPPED=$((SKIPPED + 1))
    fi
  fi
done < <(awk -F/ '{ print gsub(/\//, "/") "\t" $0 }' "$LIST" | sort -rn | cut -f2-)

say "逐个签名：$SIGNED 个，跳过 $SKIPPED 个"

BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null \
  || echo dev.laya.spike)
if [ "$IDENTITY" = "-" ]; then
  codesign --force --sign - --timestamp=none --identifier "$BUNDLE_ID" \
    --entitlements "$ENTITLEMENTS" "$APP" || fail "签名 .app 失败"
else
  codesign --force --sign "$IDENTITY" --timestamp --options runtime --identifier "$BUNDLE_ID" \
    --entitlements "$ENTITLEMENTS" "$APP" || fail "签名 .app 失败"
fi
say "已签名 .app（${BUNDLE_ID}）"

# 复核：整包一次 + 每个原生文件一次。这里不放水——SEC-04 的验收就是"过签名验证"。
BAD=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  codesign --verify --strict "$file" >/dev/null 2>&1 || { warn "  仍未通过验证：$file"; BAD=$((BAD + 1)); }
done < <(find "$APP" -type f -exec file {} + 2>/dev/null \
  | grep -a ': .*Mach-O' | sed -e 's/: .*Mach-O.*$//' || true)
[ "$BAD" = 0 ] || fail "$BAD 个原生文件仍然过不了 codesign --verify"

if codesign --verify --deep --strict --verbose=1 "$APP" >/dev/null 2>&1; then
  say "整包验证通过（--deep --strict）"
else
  warn "整包验证没过；--deep 的结论只作参考，逐文件那一遍才是判据"
fi

# Gatekeeper 只认 Developer ID + 公证过的东西，所以 ad-hoc 时这一条必然为假，
# 不必拿它当失败；真身份时它是"这台机器上还会直接放行吗"的唯一答案。
if [ "$IDENTITY" != "-" ]; then
  if spctl --assess --type execute --verbose "$APP" 2>&1 | grep -qi accepted; then
    say "Gatekeeper 放行（还没公证的话，下一步 notarize.sh 会把它钉上票据）"
  else
    warn "Gatekeeper 还没放行：公证 + staple 之后才会放行（notarize.sh）"
  fi
fi

say "完成：$APP"
