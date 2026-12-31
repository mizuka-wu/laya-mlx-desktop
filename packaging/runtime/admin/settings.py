"""Admin configuration: endpoints, tokens, paths.

Stored at ~/Library/Application Support/Laya/config.json.
"""

from __future__ import annotations

import json
import os
from dataclasses import asdict, dataclass, field
from pathlib import Path


def _default_config_dir() -> Path:
    """~/Library/Application Support/Laya on macOS."""
    if os.name == "nt":  # Windows, for completeness
        base = Path(os.environ.get("APPDATA", Path.home()))
        return base / "Laya"
    # macOS / Linux
    if "Library" in str(Path.home()):
        return Path.home() / "Library" / "Application Support" / "Laya"
    return Path.home() / ".config" / "laya"


def _default_model_cache() -> Path:
    """Default model cache directory."""
    return _default_config_dir() / "models"


@dataclass
class HuggingFaceSettings:
    """HuggingFace Hub configuration."""

    endpoint: str = ""  # Empty = default https://huggingface.co
    token: str = ""     # Optional, for private/gated models

    def to_dict(self) -> dict:
        return {"endpoint": self.endpoint, "token": self.token}

    @classmethod
    def from_dict(cls, data: dict) -> HuggingFaceSettings:
        return cls(
            endpoint=data.get("endpoint", ""),
            token=data.get("token", ""),
        )


@dataclass
class ModelScopeSettings:
    """ModelScope Hub configuration."""

    endpoint: str = ""  # Empty = default https://modelscope.cn

    def to_dict(self) -> dict:
        return {"endpoint": self.endpoint}

    @classmethod
    def from_dict(cls, data: dict) -> ModelScopeSettings:
        return cls(endpoint=data.get("endpoint", ""))


@dataclass
class AdminConfig:
    """Global admin configuration."""

    huggingface: HuggingFaceSettings = field(default_factory=HuggingFaceSettings)
    modelscope: ModelScopeSettings = field(default_factory=ModelScopeSettings)
    default_source: str = "huggingface"  # "huggingface" | "modelscope"
    model_cache: str = ""  # Empty = use default
    config_path: str = ""  # Where this was loaded from; not serialized

    def to_dict(self) -> dict:
        return {
            "huggingface": self.huggingface.to_dict(),
            "modelscope": self.modelscope.to_dict(),
            "default_source": self.default_source,
            "model_cache": self.model_cache,
        }

    @classmethod
    def from_dict(cls, data: dict) -> AdminConfig:
        return cls(
            huggingface=HuggingFaceSettings.from_dict(data.get("huggingface", {})),
            modelscope=ModelScopeSettings.from_dict(data.get("modelscope", {})),
            default_source=data.get("default_source", "huggingface"),
            model_cache=data.get("model_cache", ""),
        )

    def resolved_model_cache(self) -> Path:
        """Return the model cache directory, resolving empty to default."""
        if self.model_cache:
            return Path(self.model_cache).expanduser()
        return _default_model_cache()

    def hf_endpoint(self) -> str | None:
        """Return configured HF endpoint, or None to use library default."""
        return self.huggingface.endpoint or None

    def ms_endpoint(self) -> str:
        """Return configured MS endpoint, or default URL."""
        return self.modelscope.endpoint or "https://modelscope.cn"


def config_path() -> Path:
    """Return the path to config.json."""
    return _default_config_dir() / "config.json"


def load_config(path: Path | None = None) -> AdminConfig:
    """Load configuration from disk.

    Returns default config if file doesn't exist or is invalid.
    """
    path = path or config_path()
    if not path.exists():
        return AdminConfig()

    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        config = AdminConfig.from_dict(data)
        config.config_path = str(path)
        return config
    except (json.JSONDecodeError, OSError, KeyError) as e:
        # Log but don't fail: use defaults
        import logging
        logging.getLogger(__name__).warning(f"Failed to load config from {path}: {e}")
        return AdminConfig()


def save_config(config: AdminConfig, path: Path | None = None) -> None:
    """Save configuration to disk.

    Creates parent directories if needed.
    """
    path = path or config_path()
    path.parent.mkdir(parents=True, exist_ok=True)

    with open(path, "w", encoding="utf-8") as f:
        json.dump(config.to_dict(), f, indent=2, ensure_ascii=False)