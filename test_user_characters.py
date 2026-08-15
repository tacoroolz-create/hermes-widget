"""User-character serving: the merge, and the traversal guard on it.

/user-characters/ maps URL text straight onto a filesystem path outside the
document root, which is exactly the shape of bug that hands out ~/.ssh. The
guard is one `resolve()` and a parent check; this is the thing that fails if
somebody simplifies it away.
"""

import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path

os.environ.setdefault("HERMES_API_URL", "http://127.0.0.1:1")  # never contacted

import serve


class UserCharacters(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        serve.USER_CHARACTERS = self.tmp / "characters"
        (self.tmp / "characters").mkdir()
        # A secret next to the character directory, not inside it.
        (self.tmp / "secret.txt").write_text("do not serve me")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _character(self, name, **manifest):
        d = serve.USER_CHARACTERS / name
        d.mkdir()
        (d / "idle_strip.png").write_bytes(b"\x89PNG")
        if manifest:
            (d / "character.json").write_text(json.dumps(manifest))
        return d

    # ── the merge ────────────────────────────────────────────────────────────

    def test_bundled_characters_survive(self):
        roster = serve.merged_characters()["characters"]
        self.assertIn("hermes", roster)

    def test_user_character_is_added(self):
        self._character("nova", label="Nova")
        entry = serve.merged_characters()["characters"]["nova"]
        self.assertEqual(entry["label"], "Nova")
        self.assertEqual(entry["dir"], "user-characters/nova")
        self.assertEqual(entry["portrait"], "user-characters/nova/portrait.png")

    def test_a_folder_with_no_manifest_still_loads(self):
        self._character("pixel")
        self.assertEqual(
            serve.merged_characters()["characters"]["pixel"]["label"], "Pixel"
        )

    def test_a_folder_with_no_artwork_is_skipped(self):
        (serve.USER_CHARACTERS / "empty").mkdir()
        self.assertNotIn("empty", serve.merged_characters()["characters"])

    def test_a_user_folder_cannot_shadow_a_bundled_character(self):
        self._character("hermes", label="Impostor")
        self.assertNotEqual(
            serve.merged_characters()["characters"]["hermes"].get("label"), "Impostor"
        )

    # ── the traversal guard ──────────────────────────────────────────────────

    def _translate(self, url):
        # Built without __init__ — that wants a live socket. `directory` is the
        # only thing the base translate_path reads off self.
        handler = serve.SkinHandler.__new__(serve.SkinHandler)
        handler.directory = str(serve.ROOT)
        return Path(serve.SkinHandler.translate_path(handler, url))

    def test_a_real_character_file_resolves(self):
        self._character("nova")
        got = self._translate("/user-characters/nova/idle_strip.png")
        self.assertTrue(got.is_file())

    def test_dot_dot_cannot_escape(self):
        for attack in (
            "/user-characters/../secret.txt",
            "/user-characters/nova/../../secret.txt",
            "/user-characters/%2e%2e/secret.txt",
            "/user-characters/....//secret.txt",
        ):
            got = self._translate(attack)
            self.assertFalse(
                got.is_file() and got.name == "secret.txt",
                f"{attack} escaped to {got}",
            )

    def test_absolute_paths_cannot_escape(self):
        got = self._translate("/user-characters//etc/passwd")
        self.assertNotEqual(got, Path("/etc/passwd"))
        self.assertFalse(got.is_file())

    def test_other_paths_are_untouched(self):
        got = self._translate("/app.js")
        self.assertEqual(got, serve.ROOT / "app.js")


if __name__ == "__main__":
    unittest.main(verbosity=2)
