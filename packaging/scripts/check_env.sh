#!/bin/sh
# 环境自检：这台机器 + 这份 .app 是否落在受支持的范围内（issue #3 的 INS-04）。
#
#   sh packaging/scripts/check_env.sh [--target PATH] [--quiet]
#
# 选项：
#   --target PATH  额外检查这份 .app：包内 CPython 能不能执行、Metal 后端的
#                  最低部署目标是否高于当前系统
#   --quiet        只输出失败项
#
# 退出码：0 支持 / 78 不支持（EX_CONFIG）/ 1 自检本身没跑起来
#
# 78 的语义要保住：「环境不满足」和「服务崩了」是两类故障。Swift 端（#5 / #6）
# 读到 78 应该把原因显示给用户并停住，不要进重启循环。
#
# 支持范围只有「最新的 macOS 主版本 + Apple Silicon」。下限由 LAYA_MACOS_MIN
# 给出（默认 27.0，与 Info.plist 的 LSMinimumSystemVersion 保持一致）。

set -u

MACOS_MIN="${LAYA_MACOS_MIN:-27.0}"
TARGET=""
QUIET=0

while [ $# -gt 0 ]; do
  case "$1" in
    --target)
      if [ $# -lt 2 ]; then
        printf '\033[31m[env] --target 需要一个路径\n\033[0m' >&2
        exit 1
      fi
      TARGET="$2"
      shift 2
      ;;
    --quiet) QUIET=1; shift ;;
    *)
      printf '\033[31m[env] 未知参数：%s\n\033[0m' "$1" >&2
      exit 1
      ;;
  esac
done

FAILED=0
# 两个 helper 的名字刻意避开 shell 内建命令：`reject` 与 `say` 在部分 sh 实现里
# 是内建命令，同名函数会被内建命令盖掉，检测会静默变成「永远通过」。
note() {
  if [ "$QUIET" != 1 ]; then
    printf '\033[36m[env]\033[0m %s\n' "$*"
  fi
}
deny() {
  printf '\033[31m[env] 不支持：%s\n' "$*" >&2
  FAILED=1
}

# below A B：A 严格小于 B（按版本号逐段比较）
below() {
  [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ] && [ "$1" != "$2" ]
}

# minos_of FILE：读出 Mach-O 的最低部署目标；读不到就返回空
minos_of() {
  otool -l "$1" 2>/dev/null | awk '/minos/{print $2; exit}'
}

MACOS_VERSION=$(sw_vers -productVersion 2>/dev/null)
note "环境检测：$(uname -s) $(uname -m)，macOS ${MACOS_VERSION:-未知}，支持下限 macOS ${MACOS_MIN}"

if [ "$(uname -s)" != "Darwin" ]; then
  deny "只支持 macOS（当前 $(uname -s)）"
fi

# 整台 Intel Mac 与「用 Rosetta 强行跑 arm64 包」都会落到这一支。
if [ "$(uname -m)" != "arm64" ]; then
  deny "只支持 Apple Silicon（当前架构 $(uname -m)；Intel Mac 与 Rosetta 不在范围内）"
fi

# 低于下限的机器上 dyld 会拒绝加载 MLX 的 Metal 后端，服务会在加载模型时
# 崩掉；在这里给出原因，比丢一段 dyld 堆栈给用户有用。
if [ -z "$MACOS_VERSION" ]; then
  deny "读不到 macOS 版本（sw_vers 不可用）"
elif below "$MACOS_VERSION" "$MACOS_MIN"; then
  deny "需要 macOS ${MACOS_MIN} 以上（当前 macOS ${MACOS_VERSION}）"
fi

if [ -n "$TARGET" ]; then
  PY="$TARGET/Contents/Resources/Python/runtime/bin/python3.13"
  METAL="$TARGET/Contents/Resources/Python/layers/service/lib/python3.13/site-packages/mlx/lib/libmlx.dylib"

  if [ ! -x "$PY" ]; then
    deny "包内缺少可执行的 CPython：$PY"
  elif ! "$PY" -c 'import sys' >/dev/null 2>&1; then
    # 能执行但起不来，通常是这份包是在别的系统版本或别的架构上构建的。
    deny "包内 CPython 无法执行：$PY"
  fi

  if [ -n "$MACOS_VERSION" ] && [ -f "$METAL" ]; then
    BACKEND_MIN=$(minos_of "$METAL")
    if [ -n "$BACKEND_MIN" ] && below "$MACOS_VERSION" "$BACKEND_MIN"; then
      deny "这份包是在 macOS ${BACKEND_MIN} 以上的系统上构建的，当前 macOS ${MACOS_VERSION} 加载不了它的 Metal 后端"
    fi
  fi
fi

if [ "$FAILED" = 1 ]; then
  printf '\033[33m[env] 以上问题重试也不会改变，服务不会启动（退出码 78）\n' >&2
  exit 78
fi
