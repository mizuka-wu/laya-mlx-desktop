"""FastAPI routes for admin API: model downloads, settings.

Mounted at /admin/ prefix in the main serve app.
"""

from __future__ import annotations

import logging
from typing import Any

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field

from .model_downloader import DownloadManager, DownloadStatus, DownloadTask, MS_AVAILABLE
from .settings import AdminConfig, load_config, save_config

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/admin", tags=["admin"])

# Global download manager (initialized on first use)
_download_manager: DownloadManager | None = None


def get_download_manager() -> DownloadManager:
    """Get or create the global download manager."""
    global _download_manager
    if _download_manager is None:
        config = load_config()
        _download_manager = DownloadManager(config)
    return _download_manager


def set_download_manager(manager: DownloadManager) -> None:
    """Set the download manager (for testing or custom initialization)."""
    global _download_manager
    _download_manager = manager


# ============================================================================
# Request/Response models
# ============================================================================


class DownloadRequest(BaseModel):
    """Request to start a download."""
    repo_id: str = Field(..., description="Model repository ID (e.g., 'mlx-community/Qwen2.5-7B-Instruct-4bit')")
    source: str | None = Field(None, description="'huggingface' or 'modelscope'. Defaults to config.")
    files: list[str] | None = Field(None, description="Specific files to download. None = all files.")
    token: str | None = Field(None, description="HF token (overrides config).")


class TaskResponse(BaseModel):
    """Download task status."""
    task_id: str
    repo_id: str
    source: str
    status: str
    progress: float
    total_size: int
    downloaded_size: int
    speed_bps: float
    eta_seconds: int | None
    error: str
    files: list[str] | None
    created_at: float
    started_at: float
    completed_at: float


class TaskListResponse(BaseModel):
    """List of download tasks."""
    tasks: list[TaskResponse]


class CancelResponse(BaseModel):
    """Cancel download response."""
    task_id: str
    status: str


class ConfigResponse(BaseModel):
    """Current configuration."""
    huggingface: dict[str, Any]
    modelscope: dict[str, Any]
    default_source: str
    model_cache: str


class ConfigUpdateRequest(BaseModel):
    """Update configuration."""
    huggingface: dict[str, Any] | None = None
    modelscope: dict[str, Any] | None = None
    default_source: str | None = None
    model_cache: str | None = None


# ============================================================================
# Download endpoints
# ============================================================================


@router.post("/download/hf", response_model=TaskResponse)
async def start_hf_download(request: DownloadRequest) -> TaskResponse:
    """Start a HuggingFace model download."""
    manager = get_download_manager()

    try:
        task = manager.start_download(
            repo_id=request.repo_id,
            source="huggingface",
            files=request.files,
            token=request.token,
        )
        return TaskResponse(**task.to_dict())

    except Exception as e:
        logger.exception("Failed to start HF download")
        raise HTTPException(status_code=500, detail=str(e))


@router.post("/download/ms", response_model=TaskResponse)
async def start_ms_download(request: DownloadRequest) -> TaskResponse:
    """Start a ModelScope model download."""
    manager = get_download_manager()

    try:
        task = manager.start_download(
            repo_id=request.repo_id,
            source="modelscope",
            files=request.files,
        )
        return TaskResponse(**task.to_dict())

    except RuntimeError as e:
        # ModelScope not available
        raise HTTPException(status_code=501, detail=str(e))

    except Exception as e:
        logger.exception("Failed to start MS download")
        raise HTTPException(status_code=500, detail=str(e))


@router.get("/download/tasks", response_model=TaskListResponse)
async def list_download_tasks() -> TaskListResponse:
    """List all download tasks."""
    manager = get_download_manager()
    tasks = manager.list_tasks()
    return TaskListResponse(tasks=[TaskResponse(**task.to_dict()) for task in tasks])


@router.get("/download/tasks/{task_id}", response_model=TaskResponse)
async def get_download_task(task_id: str) -> TaskResponse:
    """Get a specific download task."""
    manager = get_download_manager()
    task = manager.get_task(task_id)

    if not task:
        raise HTTPException(status_code=404, detail="Task not found")

    return TaskResponse(**task.to_dict())


@router.post("/download/cancel/{task_id}", response_model=CancelResponse)
async def cancel_download(task_id: str) -> CancelResponse:
    """Cancel a download task."""
    manager = get_download_manager()

    if not manager.cancel(task_id):
        raise HTTPException(status_code=400, detail="Task not found or already completed")

    task = manager.get_task(task_id)
    return CancelResponse(task_id=task_id, status=task.status.value if task else "unknown")


# ============================================================================
# Config endpoints
# ============================================================================


@router.get("/config", response_model=ConfigResponse)
async def get_config() -> ConfigResponse:
    """Get current configuration."""
    config = load_config()
    return ConfigResponse(
        huggingface=config.huggingface.to_dict(),
        modelscope=config.modelscope.to_dict(),
        default_source=config.default_source,
        model_cache=str(config.resolved_model_cache()),
    )


@router.post("/config", response_model=ConfigResponse)
async def update_config(request: ConfigUpdateRequest) -> ConfigResponse:
    """Update configuration."""
    config = load_config()

    # Update fields
    if request.huggingface is not None:
        from .settings import HuggingFaceSettings
        config.huggingface = HuggingFaceSettings.from_dict(request.huggingface)

    if request.modelscope is not None:
        from .settings import ModelScopeSettings
        config.modelscope = ModelScopeSettings.from_dict(request.modelscope)

    if request.default_source is not None:
        if request.default_source not in ("huggingface", "modelscope"):
            raise HTTPException(status_code=400, detail="default_source must be 'huggingface' or 'modelscope'")
        config.default_source = request.default_source

    if request.model_cache is not None:
        config.model_cache = request.model_cache

    # Save
    try:
        save_config(config)
    except OSError as e:
        raise HTTPException(status_code=500, detail=f"Failed to save config: {e}")

    return ConfigResponse(
        huggingface=config.huggingface.to_dict(),
        modelscope=config.modelscope.to_dict(),
        default_source=config.default_source,
        model_cache=str(config.resolved_model_cache()),
    )


# ============================================================================
# Health check
# ============================================================================


@router.get("/health")
async def admin_health() -> dict[str, Any]:
    """Admin API health check."""
    return {
        "status": "ok",
        "modelscope_available": MS_AVAILABLE,
    }