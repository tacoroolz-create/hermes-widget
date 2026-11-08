"""A small persistent key store for web-only users.

The widget keeps its keys in the real macOS Keychain, and /api/direct keeps
that path — nothing here replaces it. This file exists because the settings
page is also served over HTTP, and a browser has no Keychain to hand us:
the keys it types would vanish every time serve.py restarts. So they land
here instead, in a JSON file owned by the user.

Yes, that is plaintext at rest. The mitigation is the same one a .env
offers — 0600 in a user-scope directory — and this file only ever sees keys
typed into the web panel; the widget's Keychain keys never pass through it.
"""

from __future__ import annotations

import json
import os
import threading

# Load keeps only entries like this. A hand-edited file full of numbers is
# a corrupt file wearing a valid-JSON coat.
def _clean(raw) -> dict:
    return {str(pid): key for pid, key in raw.items()
            if isinstance(pid, str) and isinstance(key, str)}


class KeyStore:
    """{provider id: key}, persisted to one JSON file. One lock covers
    reads, mutations and the flush; serve.py answers requests on threads."""

    def __init__(self, path: str):
        self._path = path
        self._lock = threading.Lock()
        self._keys: dict = {}
        try:
            with open(path, "r") as fh:
                self._keys = _clean(json.load(fh))
        except Exception:
            # Missing, unreadable, or not JSON: start empty. The UI asks
            # hasKey on boot and a crash here looks like a dead server.
            self._keys = {}

    def set(self, pid: str, key: str) -> None:
        with self._lock:
            if key == "":
                # An empty field is the user clearing the key, and the UI
                # has no other way to say it.
                self._keys.pop(pid, None)
            else:
                self._keys[pid] = key
            self._flush()

    def delete(self, pid: str) -> None:
        with self._lock:
            self._keys.pop(pid, None)
            self._flush()

    def get(self, pid: str) -> str:
        with self._lock:
            return self._keys.get(pid, "")

    def has(self, pid: str) -> bool:
        with self._lock:
            return pid in self._keys

    def as_dict(self) -> dict:
        """A copy of {provider id: key}. Seeding serve.py's slots on startup
        needs the whole map, not one get() per id somebody already knows."""
        with self._lock:
            return dict(self._keys)

    def _flush(self) -> None:
        # Caller holds the lock. Write-then-replace so a crash mid-write
        # leaves the old file whole instead of a truncated half-JSON one.
        parent = os.path.dirname(self._path)
        if parent:
            # The dir holds keys: make it traversable by the owner only. (Dirs
            # that already exist keep their mode — exist_ok means what it says.)
            os.makedirs(parent, mode=0o700, exist_ok=True)
        tmp = self._path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as fh:
            json.dump(self._keys, fh)
        os.replace(tmp, self._path)
        # os.replace keeps the source's modes — already 0o600 — so this is
        # belt and braces for the day someone edits the tempfile call.
        os.chmod(self._path, 0o600)
