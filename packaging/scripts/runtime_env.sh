#!/bin/sh
# Runtime 布局的单一来源：内嵌解释器路径、依赖层位置与字节码写入策略。
#
# 冒烟测试（run_spike.sh）与包内启动器（build_app.sh 生成的 laya-serve）
# 都 source 这个文件，保证「被验证过的 Runtime」与「产品实际使用的
# Runtime」是同一套布局；Phase 2 的 Swift Runtime resolver（issue #5）
# 以本文件为对照实现。
#
# 用法：
#   . runtime_env.sh
#   laya_prepare_runtime "$APP/Contents/Resources/Python"
#   "$LAYA_PYTHON" ...
#
# 约定：
#   PYTHONPATH 指向依赖层的 site-packages，不依赖 venv 的绝对路径，
#   因此 .app 从 DMG 挂载点搬到 /Applications 之后仍然可用。
#   不设 PYTHONHOME：python-build-standalone 的解释器按可执行文件自身
#   位置解析标准库，多设一个环境变量只会让「包内路径解析」多一个失败点。
#   PYTHONDONTWRITEBYTECODE 避免往已签名的 .app 里写 __pycache__（SEC-04）。
laya_prepare_runtime() {
  LAYA_RUNTIME_ROOT="$1"
  LAYA_PYTHON="$LAYA_RUNTIME_ROOT/runtime/bin/python3.13"
  LAYA_SITE="$LAYA_RUNTIME_ROOT/layers/service/lib/python3.13/site-packages"
  PYTHONPATH="$LAYA_SITE"
  export LAYA_RUNTIME_ROOT LAYA_PYTHON LAYA_SITE
  export PYTHONPATH PYTHONDONTWRITEBYTECODE=1
}
