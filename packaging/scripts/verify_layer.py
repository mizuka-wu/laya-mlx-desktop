#!/usr/bin/env python3
"""比对构建产物与 runtime-manifest.json：依赖集合、Python ABI、体积漂移。

用法（由 packaging/scripts/verify_runtime.sh 调用）：

    verify_layer.py <产物根目录> <期望的 macOS 部署目标>

产物根目录可以是 Runtime 目录（build/runtime）或 .app；两者的布局一样，
下面都有 `.../Python/runtime` 与 `.../Python/layers/service/lib/pythonX.Y/site-packages`
（Runtime 目录里没有 `Python/` 这一层）。

为什么需要这一步（issue #4 的验收）：光有 uv.lock 不够。锁文件只说明"构建
脚本打算装这 48 个包"，不说明"产物里装的确实是这 48 个包"。手工 cp 一个
wheel 进 layers、换了 lockfile 却没重建 Runtime、把 27 号切片换成 14 号切片
重打包——这几种漂移都会让"验证过的 Runtime"和"发出去的 Runtime"不是同一个
东西。runtime-manifest.json 记录构建输入指纹，本脚本负责核对它。

退出码：0 一致 / 1 发现不一致。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

# 允许的原生模块 ABI 标记：cpython-313 / abi3 之外的都算可疑。
ABI_TAG = re.compile(r"cpython-(?P<abi>3\d\d)[^_]*-")


def locate(root: Path) -> tuple[Path | None, Path | None]:
    """找出 manifest 与依赖层目录；找不到返回 None。"""
    manifest = next(iter(sorted(root.glob("**/runtime-manifest.json"))), None)
    site = next((path for path in sorted(root.glob("**/site-packages")) if path.is_dir()), None)
    return manifest, site


def layer_python(site: Path) -> str:
    """从 .../lib/python3.13/site-packages 这条路径里取出 3.13。"""
    match = re.search(r"python(3\.\d+)/site-packages", str(site))
    return match.group(1).replace(".", "") if match else ""


def main() -> int:
    if len(sys.argv) < 3:
        print("[verify] 用法：verify_layer.py <产物根目录> <期望 macOS 下限>", file=sys.stderr)
        return 1

    root = Path(sys.argv[1])
    want_target = sys.argv[2]
    manifest, site = locate(root)
    problems: list[str] = []

    if manifest is None or site is None:
        print(
            f"[verify] 缺少 {'manifest' if manifest is None else '依赖层'}："
            f"产物结构不完整（{root}）",
            file=sys.stderr,
        )
        return 1

    data = json.loads(manifest.read_text(encoding="utf-8"))

    # 1) 构建机与目标系统必须同版本：产物里带的是哪个 macOS 档的二进制。
    built_for = data.get("target_macos")
    if built_for != want_target:
        problems.append(
            f"产物按 macOS {built_for} 构建，当前支持范围要求 {want_target}；"
            "在别的系统版本上构建的包不在承诺范围内"
        )

    # 2) 依赖层里的包必须与 lockfile 展开结果一致，多一个少一个都算漂移。
    recorded = set(data.get("distributions", []))
    present = {
        f"{path.name[: -len('.dist-info')].rsplit('-', 1)[0]}"
        f"=={path.name[: -len('.dist-info')].rsplit('-', 1)[1]}"
        for path in site.glob("*.dist-info")
        if "-" in path.name[: -len(".dist-info")]
    }
    if recorded and present:
        missing = sorted(recorded - present)
        extra = sorted(present - recorded)
        if missing:
            problems.append(f"依赖层缺少 {len(missing)} 个包，与 lockfile 不符：{', '.join(missing[:4])}")
        if extra:
            problems.append(f"依赖层多出 {len(extra)} 个包，可能是手工塞进来的：{', '.join(extra[:4])}")

    # 3) 原生模块的 ABI 标记必须与依赖层的 Python 版本一致，否则 dlopen 失败。
    layer_abi = layer_python(site)
    if layer_abi:
        mismatched = sorted(
            path.name
            for path in site.rglob("*.so")
            if (match := ABI_TAG.search(path.name)) and match.group("abi") != layer_abi
        )
        if mismatched:
            problems.append(
                f"依赖层的 Python 是 3.{layer_abi[1:]}，但原生模块按别的 ABI 编译："
                f"{', '.join(mismatched[:4])}"
            )

    # 4) 体积漂移：文件数与字节数都记在 manifest 里，改动会被看见。
    #
    #    字节数这一条只当粗筛：签名会给每个 Mach-O 换一次 Code Directory，100 个
    #    原生文件就是几百 KB 的浮动，跟"少了一个包"不是一个量级，所以容差取 2%
    #    （325 MB 的依赖层上是 6.5 MB，比这里最小的包还大），而文件数那条才是
    #    精确判据——一个包总归是许多个文件。
    files = [path for path in site.rglob("*") if path.is_file()]
    recorded_files = data.get("layer_files")
    recorded_bytes = data.get("layer_bytes")
    if recorded_files is not None and len(files) != recorded_files:
        problems.append(f"依赖层文件数与构建时不符：{recorded_files} -> {len(files)}")
    if recorded_bytes:
        now = sum(path.stat().st_size for path in files)
        if abs(now - recorded_bytes) > recorded_bytes * 0.02:
            problems.append(
                f"依赖层体积与构建时不符：{recorded_bytes} -> {now} 字节"
            )

    for problem in problems:
        print(f"[verify] {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
