#!/usr/bin/env bash
# 产物校验：架构 / 最低部署目标 / 签名 / 测试依赖混入 / 体积。
#
#   packaging/scripts/verify_runtime.sh [.app 或 runtime 目录]
#
# 检查项（issue #4 的「产物校验」，同时给 issue #19 当回归门禁）：
#   1. 每个 Mach-O 都含 arm64 切片（x86_64-only 才算失败，universal2 只提示）；
#   2. 每个 Mach-O 的最低部署目标不高于 LAYA_MACOS_MIN（默认 27.0，与
#      「只支持最新 macOS 主版本」一致）：构建机与目标系统同版本时这条天然
#      通过，它拦的是在更新的系统上构建、或混进了跨版本 wheel 的产物；
#   3. 每个 Mach-O 都有签名（Apple Silicon 上未签名的原生库 dlopen 会失败，
#      Notarization 也会被拒）；
#   4. 依赖层里没有 torch / transformers / safetensors / pytest 等测试依赖。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET="${1:-$ROOT/build/LayaSpike.app}"
MACOS_MIN="${LAYA_MACOS_MIN:-27.0}"
FORBIDDEN=(torch transformers safetensors pytest matplotlib pyarrow ruff)

say() { printf '\033[36m[verify]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[verify] %s\n' "$*"; }
fail() { printf '\033[31m[verify] %s\n' "$*"; FAILED=1; }

[ -d "$TARGET" ] || { printf '\033[31m[verify] 找不到 %s\n' "$TARGET" >&2; exit 1; }
FAILED=0

say "目标 ${TARGET}，允许的最高部署目标 ${MACOS_MIN}（只支持最新 macOS 主版本）"

NATIVE=$(find "$TARGET" -type f \( -name '*.so' -o -name '*.dylib' \) | sort)
COUNT=$(printf '%s\n' "$NATIVE" | grep -c . || true)
say "扫描 ${COUNT} 个 Mach-O 文件"

PROBLEMS=()
UNSIGNED=()
while IFS= read -r file; do
  [ -n "$file" ] || continue

  archs=$(lipo -archs "$file" 2>/dev/null || echo unknown)
  case "$archs" in
    *arm64*) : ;;
    *) PROBLEMS+=("$file: 非 arm64 切片（${archs}）") ;;
  esac

  # minos 低于承诺下限是好事（覆盖更广）；高于下限才意味着产品跑不到承诺的机器上。
  minos=$(otool -l "$file" 2>/dev/null | awk '/minos/{print $2; exit}')
  if [ -n "$minos" ] && [ "$minos" != "$MACOS_MIN" ] &&
     [ "$(printf '%s\n%s\n' "$MACOS_MIN" "$minos" | sort -V | tail -1)" = "$minos" ]; then
    PROBLEMS+=("$file: 最低部署目标 $minos 高于承诺的 $MACOS_MIN")
  fi

  if ! codesign --verify --strict "$file" >/dev/null 2>&1; then
    UNSIGNED+=("$file")
  fi
done <<EOF
$NATIVE
EOF

for problem in ${PROBLEMS[@]+"${PROBLEMS[@]}"}; do
  fail "$problem"
done

if [ "${#UNSIGNED[@]}" -gt 0 ]; then
  warn "${#UNSIGNED[@]} 个原生文件未通过 codesign --verify，分发前必须签名（SEC-04）"
  for file in ${UNSIGNED[@]+"${UNSIGNED[@]}"}; do
    warn "  未签名：$file"
  done
else
  say "原生二进制全部已签名"
fi

SITE=$(find "$TARGET" -type d -name site-packages | head -1)
if [ -z "$SITE" ]; then
  fail "找不到 site-packages 目录"
else
  MIXED=()
  for package in "${FORBIDDEN[@]}"; do
    if find "$SITE" -maxdepth 1 -iname "$package*" | grep -q .; then
      MIXED+=("$package")
    fi
  done
  if [ "${#MIXED[@]}" -gt 0 ]; then
    fail "测试/参考依赖混入产品包：${MIXED[*]}"
  else
    say "依赖层未混入测试依赖"
  fi
  say "依赖层 $(du -sh "$SITE" | cut -f1)，$(find "$SITE" -type f | wc -l | tr -d ' ') 个文件"
fi

# 构建输入指纹比对：产物里装的必须就是 lockfile 里那批包（issue #4 的验收）。
LAYER_CHECK="$ROOT/packaging/scripts/verify_layer.py"
if [ -f "$LAYER_CHECK" ]; then
  EMBEDDED="$TARGET/Contents/Resources/Python/runtime/bin/python3.13"
  [ -x "$EMBEDDED" ] || EMBEDDED="$TARGET/runtime/bin/python3.13"
  say "比对构建指纹与 Python ABI"
  if [ -x "$EMBEDDED" ]; then
    "$EMBEDDED" "$LAYER_CHECK" "$TARGET" "$MACOS_MIN" || FAILED=1
  elif command -v python3 >/dev/null 2>&1; then
    warn "内嵌解释器不可用，改用开发机 python3 比对（正式构建不应依赖它）"
    python3 "$LAYER_CHECK" "$TARGET" "$MACOS_MIN" || FAILED=1
  else
    fail "既没有内嵌解释器也没有 python3，无法比对构建指纹"
  fi
fi

if [ "$FAILED" = 0 ]; then
  say "通过"
else
  say "未通过"
  exit 1
fi
