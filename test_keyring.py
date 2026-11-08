"""The web-users key store.

The widget keeps its keys in the real macOS Keychain; the web panel pushes
through /api/direct with no Keychain in the story, so its keys land in
keyring_file.KeyStore instead. Everything here is a promise the file makes
to a serve.py that may be restarted at any moment: keys survive, permissions
stay tight, and a corrupt file is a shrug, not a crash.
"""

import json
import os
import stat
import tempfile
import unittest


def test_roundtrip_and_reload():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    import keyring_file as kf
    store = kf.KeyStore(path)
    store.set("openrouter", "sk-or-secret")
    assert store.get("openrouter") == "sk-or-secret"
    # A fresh store over the same path is a serve.py restart.
    reloaded = kf.KeyStore(path)
    assert reloaded.get("openrouter") == "sk-or-secret"
    assert reloaded.has("openrouter")


def test_file_permissions_600():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    import keyring_file as kf
    kf.KeyStore(path).set("openrouter", "sk-or-secret")
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600, oct(
        stat.S_IMODE(os.stat(path).st_mode))


def test_delete():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    import keyring_file as kf
    store = kf.KeyStore(path)
    store.set("xai", "sk-xai")
    store.delete("xai")
    assert store.get("xai") == ""
    assert not store.has("xai")
    # Deleting what was never there is a no-op, not an error.
    store.delete("xai")


def test_corrupt_file_starts_empty_never_raises():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    with open(path, "w") as fh:
        fh.write("{not json")
    import keyring_file as kf
    store = kf.KeyStore(path)
    assert store.get("openrouter") == ""
    # Recovery means the next set() overwrites the garbage with real JSON.
    store.set("openrouter", "sk-or")
    assert kf.KeyStore(path).get("openrouter") == "sk-or"


def test_missing_parent_dirs_created():
    path = os.path.join(tempfile.mkdtemp(), "a", "b", "c", "keys.json")
    import keyring_file as kf
    store = kf.KeyStore(path)
    store.set("openrouter", "sk-or")
    assert os.path.isfile(path)
    assert kf.KeyStore(path).get("openrouter") == "sk-or"


def test_parent_dir_mode_is_700():
    # The directory holds keys; group/other get nothing. (makedirs' mode only
    # reaches the leaf it creates — pre-existing parents keep their mode.)
    path = os.path.join(tempfile.mkdtemp(), "vault", "keys.json")
    import keyring_file as kf
    kf.KeyStore(path).set("openrouter", "sk-or")
    mode = stat.S_IMODE(os.stat(os.path.dirname(path)).st_mode)
    assert mode == 0o700, oct(mode)


def test_empty_key_treated_as_absent():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    import keyring_file as kf
    store = kf.KeyStore(path)
    store.set("openrouter", "sk-or")
    store.set("openrouter", "")
    assert not store.has("openrouter")
    assert store.get("openrouter") == ""
    # And the emptying flush reached disk, not just the in-memory dict.
    assert not kf.KeyStore(path).has("openrouter")


def test_non_string_values_dropped_on_load():
    path = os.path.join(tempfile.mkdtemp(), "keys.json")
    with open(path, "w") as fh:
        json.dump({"good": "sk-real", "bad": 123, "worse": None}, fh)
    import keyring_file as kf
    store = kf.KeyStore(path)
    assert store.get("good") == "sk-real"
    assert not store.has("bad")
    assert not store.has("worse")


class KeyStore(unittest.TestCase):
    def test_roundtrip_and_reload(self):
        test_roundtrip_and_reload()

    def test_file_permissions_600(self):
        test_file_permissions_600()

    def test_delete(self):
        test_delete()

    def test_corrupt_file_starts_empty_never_raises(self):
        test_corrupt_file_starts_empty_never_raises()

    def test_missing_parent_dirs_created(self):
        test_missing_parent_dirs_created()

    def test_parent_dir_mode_is_700(self):
        test_parent_dir_mode_is_700()

    def test_empty_key_treated_as_absent(self):
        test_empty_key_treated_as_absent()

    def test_non_string_values_dropped_on_load(self):
        test_non_string_values_dropped_on_load()


if __name__ == "__main__":
    unittest.main(verbosity=2)
