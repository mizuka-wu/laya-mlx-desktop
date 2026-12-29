#!/usr/bin/env python3
"""Phase 0 Spike 门槛：在 App Bundle 内嵌的 CPython 里完成 MLX 加载与推理。

用法（由 packaging/scripts/run_spike.sh 在 .app 内调用）：

    smoke_test.py [--model-root DIR] [--model-name laya] [--device gpu] [--json OUT]

三条退出条件（issue #2）：

  1. 不依赖系统 Python：解释器、标准库与第三方依赖全部来自 App 包内；
  2. MLX 动态库可加载，Metal 后端可用；
  3. 从本地目录加载测试 checkpoint 并完成一次真实推理。

带 `--model-root` 时会在禁止 connect 的套接字下加载 checkpoint，
因此同时验证「模型权重不进安装包」与「本地模型目录可用」两条约束
（报告 §10.1 INS-02 / INS-05、§10.3 MOD-06）。
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
import platform
import socket
import sys
import time
from pathlib import Path

# 这些包要么属于上游的参考实现（torch / transformers / safetensors），
# 要么是测试工具；产品 Runtime 只需要 MLX 自己的 Metal 后端。
TEST_ONLY_PACKAGES = ("torch", "transformers", "safetensors")

# 支持范围只有「最新的 macOS 主版本 + Apple Silicon」。下限与 check_env.sh、
# Info.plist 的 LSMinimumSystemVersion 同源，可用 LAYA_MACOS_MIN 覆盖。
MIN_MACOS = os.environ.get("LAYA_MACOS_MIN", "27.0")


def below(left: str, right: str) -> bool:
    """按版本号逐段比较；left 严格小于 right 时为真。"""

    def key(value: str) -> tuple[int, ...]:
        return tuple(int(part) for part in value.split(".") if part.isdigit())

    return key(left) < key(right)


# 与上游 scripts/wheel_smoke.py 使用同一题面，便于与 CLI 基线对比结果（MOD-05）。
STATE = "The customer requests a refund for a duplicate charge."
QUESTIONS = {
    "department": {
        "type": "choice",
        "instructions": "Which team should handle this?",
        "criteria": ["billing", "technical", "other"],
    }
}
SCHEMA = {
    "type": "object",
    "properties": {"department": {"enum": ["billing", "technical", "other"]}},
}


class Report:
    """逐项记录检查结果；任何一项失败都会让进程以非 0 退出。"""

    def __init__(self) -> None:
        self.items: list[dict] = []

    def record(self, name: str, passed: bool, seconds: float, **fields) -> None:
        entry = {"name": name, "passed": bool(passed), "seconds": round(seconds, 3)}
        entry.update(fields)
        self.items.append(entry)
        print(f"[{'PASS' if passed else 'FAIL'}] {name} {seconds:.3f}s {fields}", flush=True)

    @property
    def failures(self) -> list[str]:
        return [item["name"] for item in self.items if not item["passed"]]


def app_bundle() -> Path | None:
    """返回当前解释器所在的 `.app` 根目录；在 .app 之外运行时返回 None。"""
    parts = Path(sys.executable).resolve().parts
    for index, part in enumerate(parts):
        if part.endswith(".app"):
            return Path(*parts[: index + 1])
    return None


def within(path: Path, root: Path) -> bool:
    return path == root or root in path.parents


def check_environment(report: Report, bundle: Path | None) -> None:
    """INS-02 / INS-05：确认平台在支持范围内，且解释器、标准库与依赖都来自包内。"""
    started = time.perf_counter()

    # 平台不在支持范围内时这一项直接判失败：在 Intel 或低版本系统上跑出来的
    # 结论不算数，不能让报告把它们当成一次通过的 Spike。
    unsupported: list[str] = []
    if platform.machine() != "arm64":
        unsupported.append(f"非 Apple Silicon：{platform.machine()}")
    macos = platform.mac_ver()[0]
    if not macos:
        unsupported.append(f"非 macOS：{sys.platform}")
    elif below(macos, MIN_MACOS):
        unsupported.append(f"macOS {macos} 低于支持下限 {MIN_MACOS}")

    absent = {name: importlib.util.find_spec(name) is None for name in TEST_ONLY_PACKAGES}
    outside = []
    if bundle is not None:
        outside = sorted(
            str(Path(entry).resolve())
            for entry in sys.path
            if entry and Path(entry).is_dir() and not within(Path(entry).resolve(), bundle)
        )
    report.record(
        "environment",
        not unsupported and all(absent.values()) and not outside,
        time.perf_counter() - started,
        arch=platform.machine(),
        macos=macos,
        min_macos=MIN_MACOS,
        python=platform.python_version(),
        executable=str(Path(sys.executable).resolve()),
        prefix=sys.prefix,
        in_app_bundle=bundle is not None,
        unsupported=unsupported,
        test_only_packages=absent,
        sys_path_outside_bundle=outside,
    )


def check_metal(report: Report, device: str) -> None:
    """Spike 条件 2：MLX 动态库加载 + Metal 后端初始化 + 一次设备上的矩阵乘。"""
    started = time.perf_counter()
    import mlx.core as mx

    # --device cpu 用于对照：Metal 不可用时也要能给出明确失败，而不是静默回退。
    target = mx.DeviceType.gpu if device == "gpu" else mx.DeviceType.cpu
    available = mx.is_available(target)
    mx.set_default_device(target)
    left = mx.random.normal((2048, 2048), stream=target)
    right = mx.random.normal((2048, 2048), stream=target)
    product = mx.matmul(left, right, stream=target)
    mx.eval(product)
    mx.synchronize()
    checksum = float(product.sum().item())
    report.record(
        "metal",
        available and checksum == checksum,  # NaN 视为 Metal 初始化失败
        time.perf_counter() - started,
        backend_available=available,
        default_device=str(mx.default_device()),
        checksum=round(checksum, 3),
        device_info={key: str(value) for key, value in mx.device_info(target).items()},
    )


def check_inference(
    report: Report, model_root: Path, name: str, device: str, offline: bool
) -> None:
    """Spike 条件 3：从本地目录加载 checkpoint，并完成一次真实推理。"""
    import laya_mlx

    attempts: list[str] = []
    original_connect = socket.socket.connect

    def refuse_connect(*args, **kwargs):
        attempts.append(str(args[1] if len(args) > 1 else args))
        raise RuntimeError("推理过程中不应访问网络")

    if offline:
        socket.socket.connect = refuse_connect
    try:
        started = time.perf_counter()
        with laya_mlx.Agent(model_root / name, device=device, cache_prompts=True) as agent:
            warmup = agent.warmup()
            report.record(
                "model_load",
                warmup >= 0,
                time.perf_counter() - started,
                model=name,
                device=device,
                warmup_seconds=round(warmup, 3),
                offline=offline,
            )

            started = time.perf_counter()
            single = agent.predict(STATE, QUESTIONS)
            repeats = [agent.predict(STATE, QUESTIONS) for _ in range(3)]
            batch = agent.predict_batch([STATE, STATE], QUESTIONS, batch_size=2)
            decided = agent.decide(STATE, SCHEMA)
            answer = single["answers"]["department"]
            stable = all(value == single for value in repeats)
            consistent = all(
                value["answers"]["department"]["choice"] == answer["choice"] for value in batch
            )
            report.record(
                "inference",
                answer["choice"] in QUESTIONS["department"]["criteria"]
                and stable
                and consistent
                and decided["department"] in SCHEMA["properties"]["department"]["enum"]
                and not attempts,
                time.perf_counter() - started,
                choice=answer["choice"],
                confidence=round(float(answer.get("confidence", -1.0)), 4),
                repeat_calls=3,
                deterministic=stable,
                batch_consistent=consistent,
                decided=decided["department"],
                network_attempts=attempts,
            )
    finally:
        if offline:
            socket.socket.connect = original_connect


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-root", type=Path, help="存放测试 checkpoint 的目录")
    parser.add_argument("--model-name", default="laya", help="checkpoint 子目录名，默认 laya")
    parser.add_argument("--device", choices=("cpu", "gpu"), default="gpu")
    parser.add_argument("--json", type=Path, help="把结果写成 JSON 报告")
    parser.add_argument(
        "--no-offline",
        dest="offline",
        action="store_false",
        help="允许推理期间访问网络（仅用于排查）",
    )
    args = parser.parse_args()

    report = Report()
    bundle = app_bundle()
    check_environment(report, bundle)
    check_metal(report, args.device)
    if args.model_root is not None:
        check_inference(report, args.model_root, args.model_name, args.device, args.offline)

    if args.json is not None:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        report_json = {key: str(value) for key, value in vars(args).items()} | {
            "checks": report.items
        }
        args.json.write_text(json.dumps(report_json, indent=2) + "\n")
    print(f"failed: {report.failures or 'none'}", flush=True)
    return 1 if report.failures else 0


if __name__ == "__main__":
    sys.exit(main())
