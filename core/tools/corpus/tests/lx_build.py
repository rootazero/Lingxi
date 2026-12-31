import os
from pathlib import Path


_TARGET = Path(os.environ.get("CARGO_TARGET_DIR", Path(__file__).resolve().parents[3] / "target"))
LX_BUILD = Path(os.environ.get("LXB", _TARGET / "debug/lx-build"))
