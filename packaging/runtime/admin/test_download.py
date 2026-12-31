#!/usr/bin/env python3
"""Quick test for admin download API.

Run from packaging/runtime/:
    python3 admin/test_download.py
"""

import sys
import time
from pathlib import Path

# Add current dir to path
sys.path.insert(0, str(Path(__file__).parent.parent))

from admin.settings import AdminConfig, HuggingFaceSettings, load_config, save_config
from admin.model_downloader import DownloadManager, DownloadStatus


def test_config():
    """Test config load/save."""
    print("=== Test: Config ===")

    config = AdminConfig()
    config.huggingface.endpoint = "https://hf-mirror.com"
    config.huggingface.token = "test_token"
    config.default_source = "huggingface"

    print(f"Config: {config}")
    print(f"HF endpoint: {config.hf_endpoint()}")
    print(f"MS endpoint: {config.ms_endpoint()}")
    print(f"Model cache: {config.resolved_model_cache()}")

    # Test save/load
    config_path = Path("/tmp/test_laya_config.json")
    save_config(config, config_path)
    loaded = load_config(config_path)

    assert loaded.huggingface.endpoint == "https://hf-mirror.com"
    assert loaded.huggingface.token == "test_token"
    print("✓ Config save/load works")

    config_path.unlink()  # Cleanup


def test_download_manager():
    """Test download manager (without actual download)."""
    print("\n=== Test: DownloadManager ===")

    config = AdminConfig()
    config.model_cache = "/tmp/test_laya_models"

    manager = DownloadManager(config)
    print(f"Cache dir: {manager.cache_dir}")
    print(f"ModelScope available: {manager.ms is not None}")

    # Test task creation (don't actually download)
    task = manager.start_download(
        repo_id="test/model",
        source="huggingface",
        files=["config.json"],
    )

    print(f"Task created: {task.task_id}")
    print(f"Task status: {task.status}")
    print(f"Task repo_id: {task.repo_id}")

    # Test cancel
    cancelled = manager.cancel(task.task_id)
    print(f"Cancel requested: {cancelled}")

    # Wait a bit for thread to finish
    time.sleep(1)

    # Test task listing
    tasks = manager.list_tasks()
    print(f"Total tasks: {len(tasks)}")

    # Cleanup
    import shutil
    shutil.rmtree("/tmp/test_laya_models", ignore_errors=True)


def test_status_enum():
    """Test DownloadStatus enum."""
    print("\n=== Test: DownloadStatus ===")

    for status in DownloadStatus:
        print(f"  {status.value}: {status.name}")

    print("✓ DownloadStatus enum works")


if __name__ == "__main__":
    try:
        test_config()
        test_download_manager()
        test_status_enum()
        print("\n✅ All tests passed!")
    except Exception as e:
        print(f"\n❌ Test failed: {e}")
        import traceback
        traceback.print_exc()
        sys.exit(1)