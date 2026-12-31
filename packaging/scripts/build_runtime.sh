#!/usr/bin/env bash
# 构建内嵌 Python Runtime：CPython 解释器层 + service 依赖层。
#
#   packaging/scripts/build_runtime.sh [输出目录]
#
# 环境变量：
#   LAYA_PYTHON_VERSION   内嵌 CPython 版本，默认 3.13.18
#   LAYA_RUNTIME_STRIP    非 0 时裁剪非运行时文件（头文件 / Tcl-Tk / pip / 类型桩 / .pyc）
#
# 产物（默认 build/runtime）：
#   runtime/                                      内嵌 CPython（可重定位）
#   layers/service/lib/python3.13/site-packages/  依赖层（MLX + 服务依赖 + laya_mlx）
#   requirements.lock.txt                         由 uv.lock 展开出的锁定依赖
#   runtime-manifest.json                         构建输入指纹
#
# Runtime 整体搬进 .app 之后仍然可用：python-build-standalone 的解释器按
# 可执行文件自身位置解析标准库，依赖层通过 PYTHONPATH 注入，因此不需要
# 把构建机的绝对路径写进产物（INS-02 的前提）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$ROOT/build/runtime}"
MANIFEST="$ROOT/packaging/runtime"
PYTHON_VERSION="${LAYA_PYTHON_VERSION:-3.13.18}"
PYTHON_DIR="cpython-${PYTHON_VERSION}-macos-aarch64-none"
# 只支持最新的 macOS 主版本：构建机与目标系统必须同版本，默认取当前机器。
MACOS_MIN="${LAYA_MACOS_MIN:-27.0}"
PY_CACHE="$ROOT/build/pythons"

say() { printf '\033[36m[runtime]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[runtime] %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(uname -m)" = "arm64" ] || fail "Runtime 只在 Apple Silicon 上构建（当前 $(uname -m)）"
command -v uv >/dev/null 2>&1 || fail "缺少 uv：brew install uv"
[ -f "$MANIFEST/uv.lock" ] || fail "缺少 $MANIFEST/uv.lock：先在 packaging/runtime 里执行 uv lock"

export UV_PYTHON_INSTALL_DIR="$PY_CACHE"
STARTED=$(date +%s)

# 1) 解释器层：固定 CPython 小版本，不允许使用构建机上的系统 Python。
if [ ! -d "$PY_CACHE/$PYTHON_DIR" ]; then
  say "下载 CPython $PYTHON_DIR"
  uv python install "$PYTHON_VERSION" --install-dir "$PY_CACHE" --no-bin \
    || fail "CPython $PYTHON_VERSION 下载失败"
fi
[ -d "$PY_CACHE/$PYTHON_DIR" ] || fail "找不到 ${PYTHON_DIR}；用 LAYA_PYTHON_VERSION 指定 uv 支持的版本"

say "输出 $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/runtime" "$OUT/layers/service/lib/python3.13/site-packages"
cp -R "$PY_CACHE/$PYTHON_DIR/." "$OUT/runtime/"

SITE="$OUT/layers/service/lib/python3.13/site-packages"
PY="$OUT/runtime/bin/python3.13"

# 2) 依赖层：只安装 lockfile 里的内容，构建机全局 site-packages 不参与。
say "展开 uv.lock"
(cd "$MANIFEST" && uv export --frozen --format requirements.txt -o "$OUT/requirements.lock.txt") \
  || fail "uv export 失败"
say "安装依赖层"
uv pip install --quiet --python "$PY" --target "$SITE" -r "$OUT/requirements.lock.txt" \
  || fail "依赖层安装失败"

# 2.5) 复制 admin 模块（模型下载 API）
if [ -d "$MANIFEST/admin" ]; then
  say "复制 admin 模块"
  cp -R "$MANIFEST/admin" "$SITE/admin"
fi

# 3) 可选裁剪：删掉的必须是非运行时文件，裁剪后仍要能 import（由 verify 脚本验证）。
if [ "${LAYA_RUNTIME_STRIP:-0}" != "0" ]; then
  say "裁剪非运行时文件"
  rm -rf "$OUT/runtime/include" "$OUT/runtime/share" \
    "$OUT/runtime/lib/tcl"* "$OUT/runtime/lib/thread"* "$OUT/runtime/lib/itcl"* \
    "$OUT/runtime/lib/libpython3.13.tbd.in"
  rm -f "$OUT/runtime/bin/pip"* "$OUT/runtime/bin/"*-config
  find "$SITE" -type d -name '__pycache__' -prune -exec rm -rf {} +
  find "$SITE" -name '*.pyi' -delete
fi

# 4) 构建输入指纹：依赖版本 + 体积 + 原生二进制清单，供 verify 与回归对比使用。
say "写 runtime-manifest.json"
"$PY" - "$OUT" "$MANIFEST/uv.lock" "$MACOS_MIN" <<'PY' > "$OUT/runtime-manifest.json"
import hashlib
import json
import platform
import sys
from pathlib import Path

out = Path(sys.argv[1])
lock = Path(sys.argv[2])
target_macos = sys.argv[3]
site = out / "layers/service/lib/python3.13/site-packages"


def dist_key(path: Path) -> str:
    """把 numpy-2.4.6.dist-info 写成 numpy==2.4.6，便于与 lockfile 对照。"""
    name = path.name[: -len(".dist-info")]
    stem, _, version = name.rpartition("-")
    return f"{stem}=={version}" if version else name


dists = sorted(dist_key(p) for p in site.glob("*.dist-info") if p.is_dir())
files = [path for path in site.rglob("*") if path.is_file()]
natives = [path for path in site.rglob("*") if path.suffix in (".so", ".dylib")]
abi = f"cp{platform.python_version().split('.')[0]}{platform.python_version().split('.')[1]}"
print(
    json.dumps(
        {
            "schema": 1,
            "python": {
                "version": platform.python_version(),
                "abi": abi,
                "implementation": platform.python_implementation(),
                "arch": platform.machine(),
                "build": "python-build-standalone",
            },
            "target_macos": target_macos,
            "lockfile_sha256": hashlib.sha256(lock.read_bytes()).hexdigest(),
            "distributions": dists,
            "layer_files": len(files),
            "layer_bytes": sum(path.stat().st_size for path in files),
            "native_binaries": len(natives),
        },
        indent=2,
    )
)
PY

say "耗时 $(( $(date +%s) - STARTED ))s，$(du -sh "$OUT" | cut -f1)"
