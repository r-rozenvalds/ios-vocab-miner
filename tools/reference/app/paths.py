"""Filesystem locations and native library setup."""
from __future__ import annotations

import os
import sys
from pathlib import Path

APP_NAME = "Kagayaku"

if getattr(sys, "frozen", False):  # PyInstaller
    ROOT = Path(getattr(sys, "_MEIPASS", Path(sys.executable).parent))
else:
    ROOT = Path(__file__).resolve().parent.parent

RESOURCES = ROOT / "resources"
BIN_DIR = RESOURCES / "bin"
BUNDLED_DICTIONARIES = ROOT / "data" / "dictionaries"


def data_dir() -> Path:
    base = os.environ.get("KAGAYAKU_HOME")
    if base:
        p = Path(base)
    elif sys.platform == "win32":
        p = Path(os.environ.get("APPDATA", Path.home())) / APP_NAME
    else:
        p = Path.home() / ".local" / "share" / APP_NAME.lower()
    p.mkdir(parents=True, exist_ok=True)
    return p


def cache_dir() -> Path:
    p = data_dir() / "cache"
    p.mkdir(parents=True, exist_ok=True)
    return p


def setup_native_paths() -> None:
    """Make bundled libmpv-2.dll / ffmpeg.exe findable. Call before importing mpv."""
    if BIN_DIR.is_dir():
        os.environ["PATH"] = str(BIN_DIR) + os.pathsep + os.environ.get("PATH", "")
        if hasattr(os, "add_dll_directory"):
            os.add_dll_directory(str(BIN_DIR))


def find_executable(name: str) -> str | None:
    import shutil

    exe = name + (".exe" if sys.platform == "win32" else "")
    bundled = BIN_DIR / exe
    if bundled.is_file():
        return str(bundled)
    return shutil.which(name)
