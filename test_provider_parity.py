#!/usr/bin/env python3
"""The provider catalog lives in two files that must agree.

direct_backend.PROVIDERS is what serve.py answers on /api/providers;
Widget/Sources/DirectProvider.swift's builtinKinds is the compile-time copy
the widget falls back on until the first catalog sync lands (and whenever the
proxy cannot be asked). Two hand-maintained copies of one list drift — a
renamed label here, a rotted keyURL there — so this compares them field by
field: ids, labels, needsKey, keyURL, and base against placeholder (the one
renamed key — the server calls the address `base`, the widget shows it as the
address field's placeholder).

    python3 test_provider_parity.py
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

import direct_backend  # noqa: E402


def swift_builtin_kinds() -> list:
    """The entries of DirectProvider.builtinKinds, as dicts.

    Not a Swift parser — the entries are literals of one fixed shape, each
    ending `<last field>"),` on its own line, and a label contains
    parentheses ("Ollama (on this Mac)"), so the block ends at a `)` that
    closes a line, not the first `)` seen. If the literal format ever changes
    this breaks loudly, which is a decent failure mode: silent mis-parsing
    is not.
    """
    text = (ROOT / "Widget" / "Sources" / "DirectProvider.swift").read_text()
    m = re.search(r"static let builtinKinds[^=]*=\s*\[(.*?)\n\s*\]", text, re.S)
    assert m, "builtinKinds block not found in DirectProvider.swift"
    kinds = []
    for block in re.findall(r"Kind\((.*?)\)\s*,?(?=\n|$)", m.group(1), re.S):
        fields = dict(re.findall(r'(\w+):\s*"([^"]*)"', block))
        needs = re.search(r"needsKey:\s*(true|false)", block)
        for key in ("id", "label", "placeholder", "keyURL"):
            assert key in fields, f"{key} missing from {block!r}"
        assert needs, f"needsKey missing from {block!r}"
        kinds.append({
            "id": fields["id"], "label": fields["label"],
            "placeholder": fields["placeholder"],
            "needsKey": needs.group(1) == "true",
            "keyURL": fields["keyURL"],
        })
    return kinds


def main() -> int:
    swift = {k["id"]: k for k in swift_builtin_kinds()}
    catalog = {p["id"]: p for p in direct_backend.provider_catalog()}

    assert len(swift) == len(swift_builtin_kinds()), "a duplicate id in builtinKinds"
    assert set(swift) == set(catalog), (
        f"id drift: only in Swift {sorted(set(swift) - set(catalog))}, "
        f"only in PROVIDERS {sorted(set(catalog) - set(swift))}")

    for pid, entry in catalog.items():
        s = swift[pid]
        assert s["label"] == entry["label"], \
            f"{pid}: label {s['label']!r} != {entry['label']!r}"
        assert s["needsKey"] == entry["needsKey"], \
            f"{pid}: needsKey {s['needsKey']} != {entry['needsKey']}"
        assert s["keyURL"] == entry["keyURL"], \
            f"{pid}: keyURL {s['keyURL']!r} != {entry['keyURL']!r}"
        if entry["base"]:
            assert s["placeholder"] == entry["base"], \
                f"{pid}: placeholder {s['placeholder']!r} != base {entry['base']!r}"
        else:
            # The generic "openai" entry is deliberately base-less server-side
            # (compatible providers vary too much to guess); the widget's
            # builtin keeps api.openai.com as a hint. The one licensed gap —
            # and it must stay the only one.
            assert s["placeholder"], f"{pid}: blank base, blank placeholder"

    blank = sorted(pid for pid, p in catalog.items() if not p["base"])
    assert blank == ["openai"], f"blank-base entries beyond openai: {blank}"

    print(f"ok — {len(catalog)} providers agree: ids, labels, needsKey, "
          f"keyURL, base ↔ placeholder")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
