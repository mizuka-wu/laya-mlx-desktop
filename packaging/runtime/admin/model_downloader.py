"""Model download core: HuggingFace + ModelScope with progress tracking.

Downloads run in background threads; progress is polled from filesystem.
Tasks persist to disk so interrupted downloads can resume after restart.
"""

from __future__ import annotations

import asyncio
import enum
import json
import logging
import os
import threading
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Callable

from .settings import AdminConfig

logger = logging.getLogger(__name__)

# Check if modelscope SDK is available
MS_AVAILABLE = False
try:
    from modelscope import snapshot_download as ms_snapshot_download
    from modelscope.hub.api import HubApi as MSHubApi
    MS_AVAILABLE = True
except ImportError:
    ms_snapshot_download = None
    MSHubApi = None


class DownloadStatus(str, enum.Enum):
    """Download task status."""
    PENDING = "pending"
    DOWNLOADING = "downloading"
    COMPLETED = "completed"
    FAILED = "failed"
    CANCELLED = "cancelled"


@dataclass
class DownloadTask:
    """A single model download task."""

    task_id: str
    repo_id: str
    source: str  # "huggingface" | "modelscope"
    status: DownloadStatus = DownloadStatus.PENDING
    progress: float = 0.0  # 0-100
    total_size: int = 0
    downloaded_size: int = 0
    speed_bps: float = 0.0  # bytes/sec
    eta_seconds: int | None = None
    error: str = ""
    files: list[str] | None = None  # None = download all
    created_at: float = field(default_factory=time.time)
    started_at: float = 0.0
    completed_at: float = 0.0

    def to_dict(self) -> dict:
        """Serialize to JSON-compatible dict."""
        return {
            "task_id": self.task_id,
            "repo_id": self.repo_id,
            "source": self.source,
            "status": self.status.value,
            "progress": round(self.progress, 1),
            "total_size": self.total_size,
            "downloaded_size": self.downloaded_size,
            "speed_bps": round(self.speed_bps, 1),
            "eta_seconds": self.eta_seconds,
            "error": self.error,
            "files": self.files,
            "created_at": self.created_at,
            "started_at": self.started_at,
            "completed_at": self.completed_at,
        }

    @classmethod
    def from_dict(cls, data: dict) -> DownloadTask:
        """Rebuild from persisted dict."""
        return cls(
            task_id=data["task_id"],
            repo_id=data["repo_id"],
            source=data["source"],
            status=DownloadStatus(data["status"]),
            progress=float(data.get("progress", 0.0)),
            total_size=int(data.get("total_size", 0)),
            downloaded_size=int(data.get("downloaded_size", 0)),
            speed_bps=float(data.get("speed_bps", 0.0)),
            eta_seconds=data.get("eta_seconds"),
            error=data.get("error", ""),
            files=data.get("files"),
            created_at=float(data.get("created_at", time.time())),
            started_at=float(data.get("started_at", 0.0)),
            completed_at=float(data.get("completed_at", 0.0)),
        )


class _SpeedMeter:
    """Sliding-window bytes/second over cumulative byte samples."""

    def __init__(self, window: float = 1.0):
        self.window = window
        self._samples: list[tuple[float, float]] = []

    def add(self, total: float, now: float | None = None) -> float:
        """Record cumulative sample, return mean rate over window."""
        now = now or time.monotonic()
        self._samples.append((now, float(total)))
        # Keep samples within window + one anchor
        while len(self._samples) > 2 and self._samples[1][0] < now - self.window:
            self._samples.pop(0)
        if len(self._samples) < 2:
            return 0.0
        start_t, start_b = self._samples[0]
        end_t, end_b = self._samples[-1]
        span = end_t - start_t
        if span <= 0:
            return 0.0
        return (end_b - start_b) / span


class _DownloadCancelled(Exception):
    """Raised to interrupt a cancelled download."""
    pass


class HFDownloader:
    """HuggingFace model downloader using huggingface_hub."""

    def __init__(self, config: AdminConfig, cache_dir: Path):
        self.config = config
        self.cache_dir = cache_dir
        self.endpoint = config.hf_endpoint()
        self.token = config.huggingface.token or None

    def download(self, task: DownloadTask, cancel_event: threading.Event) -> None:
        """Download model from HuggingFace.

        Raises:
            _DownloadCancelled: If cancel_event is set.
            Exception: On download failure.
        """
        from huggingface_hub import snapshot_download

        task.status = DownloadStatus.DOWNLOADING
        task.started_at = time.time()

        # Progress tracking via filesystem polling
        speed_meter = _SpeedMeter(window=1.0)
        last_size = 0
        start_time = time.time()

        def progress_callback(progress: float, total: int | None = None, completed: int | None = None):
            """Called by snapshot_download progress callback."""
            if cancel_event.is_set():
                raise _DownloadCancelled()

            task.progress = progress
            if total:
                task.total_size = total
            if completed is not None:
                task.downloaded_size = completed

                # Speed calculation
                now = time.time()
                speed = speed_meter.add(completed, now)
                task.speed_bps = speed

                # ETA
                if speed > 0 and total:
                    remaining = total - completed
                    task.eta_seconds = int(remaining / speed)

        try:
            # Build kwargs for snapshot_download.
            #
            # 不设 `local_dir`：让 huggingface_hub 走默认的 HF_HOME 缓存布局
            # （`$HF_HOME/hub/models--<org>--<name>/`），那正是 Swift 侧
            # ModelCache 认得的结构（`hubCache = modelCache/hub`）。设了
            # `local_dir` 会把文件写到别处，模型面板就看不到它。
            kwargs: dict[str, Any] = {
                "repo_id": task.repo_id,
                "token": self.token,
            }

            if self.endpoint:
                kwargs["endpoint"] = self.endpoint

            if task.files:
                kwargs["allow_patterns"] = task.files

            # Download
            snapshot_download(**kwargs)

            task.status = DownloadStatus.COMPLETED
            task.completed_at = time.time()
            task.progress = 100.0

        except _DownloadCancelled:
            task.status = DownloadStatus.CANCELLED
            task.completed_at = time.time()
            raise

        except Exception as e:
            task.status = DownloadStatus.FAILED
            task.error = str(e)
            task.completed_at = time.time()
            logger.exception(f"HF download failed for {task.repo_id}")
            raise


class MSDownloader:
    """ModelScope model downloader (optional dependency)."""

    def __init__(self, config: AdminConfig, cache_dir: Path):
        if not MS_AVAILABLE:
            raise RuntimeError(
                "modelscope SDK not installed. "
                "Install with: pip install modelscope"
            )
        self.config = config
        self.cache_dir = cache_dir
        self.endpoint = config.ms_endpoint()

    def download(self, task: DownloadTask, cancel_event: threading.Event) -> None:
        """Download model from ModelScope.

        Raises:
            _DownloadCancelled: If cancel_event is set.
            Exception: On download failure.
        """
        task.status = DownloadStatus.DOWNLOADING
        task.started_at = time.time()

        speed_meter = _SpeedMeter(window=1.0)
        start_time = time.time()

        try:
            # ModelScope's snapshot_download doesn't have progress callback
            # We'll poll filesystem size instead
            local_dir = self.cache_dir / task.repo_id.replace("/", "--")

            kwargs: dict[str, Any] = {
                "model_id": task.repo_id,
                "local_dir": str(local_dir),
            }

            if task.files:
                kwargs["allow_patterns"] = task.files

            # Start download in thread
            def do_download():
                ms_snapshot_download(**kwargs)

            thread = threading.Thread(target=do_download)
            thread.start()

            # Poll progress
            while thread.is_alive():
                if cancel_event.is_set():
                    # ModelScope doesn't support cancellation cleanly
                    # We'll just stop polling and let it finish in background
                    task.status = DownloadStatus.CANCELLED
                    task.completed_at = time.time()
                    return

                # Calculate progress from filesystem
                current_size = _dir_size(local_dir)
                task.downloaded_size = current_size

                # Try to get total size from API
                if task.total_size == 0:
                    task.total_size = self._fetch_model_size(task.repo_id)

                if task.total_size > 0:
                    task.progress = min(100.0, (current_size / task.total_size) * 100)

                    # Speed
                    now = time.time()
                    speed = speed_meter.add(current_size, now)
                    task.speed_bps = speed

                    # ETA
                    if speed > 0:
                        remaining = task.total_size - current_size
                        task.eta_seconds = int(remaining / speed)

                time.sleep(0.5)

            thread.join()

            task.status = DownloadStatus.COMPLETED
            task.completed_at = time.time()
            task.progress = 100.0

        except Exception as e:
            task.status = DownloadStatus.FAILED
            task.error = str(e)
            task.completed_at = time.time()
            logger.exception(f"MS download failed for {task.repo_id}")
            raise

    def _fetch_model_size(self, model_id: str) -> int:
        """Fetch model size from ModelScope API."""
        try:
            import requests
            url = f"{self.endpoint}/api/v1/models/{model_id}"
            resp = requests.get(url, timeout=10)
            if resp.status_code == 200:
                data = resp.json().get("Data", {})
                size = data.get("StorageSize", 0)
                return int(size) if isinstance(size, (int, float, str)) else 0
        except Exception as e:
            logger.debug(f"Failed to fetch model size for {model_id}: {e}")
        return 0


def _dir_size(path: Path) -> int:
    """Calculate total size of directory in bytes."""
    if not path.exists():
        return 0
    total = 0
    for entry in path.rglob("*"):
        if entry.is_file():
            try:
                total += entry.stat().st_size
            except OSError:
                pass
    return total


class DownloadManager:
    """Manages download tasks: queue, progress, persistence."""

    def __init__(self, config: AdminConfig):
        self.config = config
        self.cache_dir = config.resolved_model_cache()
        self.cache_dir.mkdir(parents=True, exist_ok=True)

        # HF_HOME 决定 huggingface_hub 把缓存写到哪。服务进程里 Swift 已经
        # 设好了（指向 modelCache），这里只在没设时补一个，保证 Admin API
        # 独立使用时也落在 Swift ModelCache 认得的位置（`<cache>/hub/`）。
        if not os.environ.get("HF_HOME"):
            os.environ["HF_HOME"] = str(self.cache_dir)

        self.tasks: dict[str, DownloadTask] = {}
        self.cancel_events: dict[str, threading.Event] = {}
        self.threads: dict[str, threading.Thread] = {}

        self.hf = HFDownloader(config, self.cache_dir)
        self.ms = MSDownloader(config, self.cache_dir) if MS_AVAILABLE else None

        # Load persisted tasks
        self._load_tasks()

    def start_download(
        self,
        repo_id: str,
        source: str | None = None,
        files: list[str] | None = None,
        token: str | None = None,
    ) -> DownloadTask:
        """Start a new download task.

        Args:
            repo_id: Model repository ID (e.g., "mlx-community/Qwen2.5-7B-Instruct-4bit")
            source: "huggingface" or "modelscope". Defaults to config.default_source.
            files: Optional list of specific files to download.
            token: Optional HF token (overrides config).

        Returns:
            DownloadTask with status=pending.
        """
        source = source or self.config.default_source

        # Validate source
        if source == "modelscope" and not MS_AVAILABLE:
            raise RuntimeError("ModelScope SDK not installed")

        task = DownloadTask(
            task_id=str(uuid.uuid4()),
            repo_id=repo_id,
            source=source,
            files=files,
        )

        self.tasks[task.task_id] = task
        self.cancel_events[task.task_id] = threading.Event()

        # Start download in background thread
        thread = threading.Thread(
            target=self._run_download,
            args=(task, source, token),
            daemon=True,
        )
        self.threads[task.task_id] = thread
        thread.start()

        self._save_tasks()
        return task

    def cancel(self, task_id: str) -> bool:
        """Cancel a download task.

        Returns True if task was found and cancellation requested.
        """
        task = self.tasks.get(task_id)
        if not task:
            return False

        if task.status in (DownloadStatus.COMPLETED, DownloadStatus.FAILED, DownloadStatus.CANCELLED):
            return False

        event = self.cancel_events.get(task_id)
        if event:
            event.set()

        return True

    def get_task(self, task_id: str) -> DownloadTask | None:
        """Get task by ID."""
        return self.tasks.get(task_id)

    def list_tasks(self) -> list[DownloadTask]:
        """List all tasks, sorted by creation time (newest first)."""
        return sorted(self.tasks.values(), key=lambda t: t.created_at, reverse=True)

    def _run_download(self, task: DownloadTask, source: str, token: str | None = None) -> None:
        """Run download in background thread."""
        event = self.cancel_events[task.task_id]

        try:
            if source == "huggingface":
                # Override token if provided
                if token:
                    original_token = self.hf.token
                    self.hf.token = token
                    try:
                        self.hf.download(task, event)
                    finally:
                        self.hf.token = original_token
                else:
                    self.hf.download(task, event)

            elif source == "modelscope":
                if not self.ms:
                    raise RuntimeError("ModelScope not available")
                self.ms.download(task, event)

        except _DownloadCancelled:
            logger.info(f"Download cancelled: {task.repo_id}")
        except Exception as e:
            logger.error(f"Download failed: {task.repo_id}: {e}")
        finally:
            self._save_tasks()

    def _save_tasks(self) -> None:
        """Persist tasks to disk."""
        tasks_file = self.cache_dir / ".download_tasks.json"
        try:
            data = [task.to_dict() for task in self.tasks.values()]
            with open(tasks_file, "w", encoding="utf-8") as f:
                json.dump(data, f, indent=2, ensure_ascii=False)
        except OSError as e:
            logger.warning(f"Failed to save tasks: {e}")

    def _load_tasks(self) -> None:
        """Load persisted tasks from disk."""
        tasks_file = self.cache_dir / ".download_tasks.json"
        if not tasks_file.exists():
            return

        try:
            with open(tasks_file, encoding="utf-8") as f:
                data = json.load(f)

            for item in data:
                task = DownloadTask.from_dict(item)
                # Mark incomplete tasks as failed (they were interrupted)
                if task.status in (DownloadStatus.PENDING, DownloadStatus.DOWNLOADING):
                    task.status = DownloadStatus.FAILED
                    task.error = "Interrupted by restart"
                self.tasks[task.task_id] = task

        except (json.JSONDecodeError, OSError, KeyError) as e:
            logger.warning(f"Failed to load tasks: {e}")