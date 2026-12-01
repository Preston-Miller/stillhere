"""Where Stillhere reads and writes. The Mac and Windows apps set these through environment variables; development
uses the defaults, which point inside this repository.

  STILLHERE_RESOURCES  read-only: Final_Sources/ (the files sources link to)   default: packages/library
  STILLHERE_LIBRARY    read-only: the built library index                     default: packages/library/library.sqlite
  STILLHERE_DATA       writable: chats, pins, maps, added documents           default: apps/desktop/server/data
                       (the Mac app uses ~/Library/Application Support/Stillhere, so updates never touch it)
  STILLHERE_OLLAMA     host:port of the Ollama server                         default: 127.0.0.1:11434
STATIC is the shared UI: packages/ui in development, bundled next to the code in frozen (PyInstaller) builds.
"""
import os,sys
from pathlib import Path

APP=Path(__file__).resolve().parent
FROZEN=getattr(sys,'frozen',False)
REPO=APP if FROZEN else APP.parents[2]   # apps/desktop/server -> repository root (development only)
STATIC=APP/'static' if FROZEN else REPO/'packages'/'ui'
RESOURCES=Path(os.environ.get('STILLHERE_RESOURCES') or REPO/'packages'/'library')
LIBRARY_DB=Path(os.environ.get('STILLHERE_LIBRARY') or REPO/'packages'/'library'/'library.sqlite')
DATA=Path(os.environ.get('STILLHERE_DATA') or APP/'data')
DATA.mkdir(parents=True,exist_ok=True)
_host,_,_port=(os.environ.get('STILLHERE_OLLAMA') or '127.0.0.1:11434').rpartition(':')
OLLAMA=(_host or '127.0.0.1',int(_port))
