#!/usr/bin/env python3
"""Markup contract for the CONFIGURATION panel — run: python3 test_config_ids.py

README.md ("For agents automating this UI") documents a set of element ids as
STABLE hooks; any panel rebuild must keep every one of them in the DOM exactly
once, and the provider-driven panel (Phase 1, Task 5) adds new ids the settings
logic will drive. Nothing at runtime notices a missing or duplicated id — the
app just reads null — so this parses index.html and counts `id=` attributes,
which is exactly what a browser/automation client sees. Stdlib only.
"""

from collections import Counter
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parent

# Documented hooks in README.md — must survive every panel rebuild.
DOCUMENTED = [
    "cfg-name", "cfg-endpoint", "cfg-key", "cfg-model-select", "cfg-model",
    "cfg-context", "cfg-system", "cfg-maxtokens", "cfg-activity",
    "cfg-timestamps",
    "settings-btn", "test-settings", "save-settings", "reset-settings",
    "close-settings", "clear-btn", "send-btn",
]

# Phase 1 Task 5 additions: provider cards, key row, status, voice, advanced.
# Phase 1 Task 8 additions: the header quick switcher and its dropdown menu.
NEW = [
    "cfg-providers", "provider-cards", "provider-key-row", "cfg-provider-key",
    "provider-key-url", "provider-test", "provider-status",
    "cfg-model-row",
    "cfg-voice", "cfg-voice-engine", "cfg-voice-id", "cfg-voice-test",
    "cfg-advanced",
    "quick-switch", "quick-switch-menu",
]

REQUIRED_ONCE = DOCUMENTED + NEW


class IdCounter(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.ids: Counter = Counter()

    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if name == "id" and value:
                self.ids[value] += 1

    handle_startendtag = handle_starttag  # self-closing tags count too


def main() -> int:
    parser = IdCounter()
    parser.feed((ROOT / "index.html").read_text(encoding="utf-8"))
    parser.close()

    fails = []
    for el_id in REQUIRED_ONCE:
        n = parser.ids.get(el_id, 0)
        if n != 1:
            fails.append(f"#{el_id}: found {n}x, want exactly 1")
    if fails:
        print("FAIL — id contract broken:")
        for f in fails:
            print("  " + f)
        return 1
    print(f"OK — {len(REQUIRED_ONCE)} required ids each present exactly once "
          f"in index.html ({len(DOCUMENTED)} documented + {len(NEW)} new)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
