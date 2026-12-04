// Self-check for the model presets: which slot a setting lands in, and what
// rename, duplicate and delete move between slots.
//
//   swiftc -o /tmp/test_presets tests/presets/main.swift \
//       Widget/Sources/DirectProvider.swift Widget/Sources/Keychain.swift && /tmp/test_presets
//
// The Keychain here is the real one, under this app's service — so every name
// below is a preset of its own and the *unnamed* preset is never a source. A
// rename out of the unnamed slot would move the key the widget itself uses.
import Foundation

/// Stand-in for the real one, which drags AppKit in behind it. Nothing here
/// starts a proxy — only the settings storage is under test.
final class ProxyProcess { let port = 0 }

let a = "Test Alpha", b = "Test Beta", c = "Test Gamma"

func cleanUp() {
    for name in [a, b, c] { DirectProvider.removePreset(name) }
    DirectProvider.savedPreset = ""
}
cleanUp()

DirectProvider.savedKind = "openai"

// A named preset writes somewhere else than the unnamed one.
DirectProvider.savedPreset = ""
DirectProvider.savedModel = "default-model"
DirectProvider.presets = [a]
DirectProvider.savedPreset = a
DirectProvider.savedModel = "alpha-model"
DirectProvider.savedBase = "https://alpha.example"
DirectProvider.key = "alpha-key"
DirectProvider.savedPreset = ""
assert(DirectProvider.savedModel == "default-model", "named preset overwrote the unnamed one")

// Two presets on one provider keep their own key — the whole point of this.
DirectProvider.savedPreset = a
assert(DirectProvider.key == "alpha-key", "key did not come back: \(DirectProvider.key)")
DirectProvider.duplicate(a, as: b)
DirectProvider.savedPreset = b
assert(DirectProvider.savedModel == "alpha-model", "duplicate lost the model")
assert(DirectProvider.savedBase == "https://alpha.example", "duplicate lost the address")
assert(DirectProvider.key == "alpha-key", "duplicate lost the key")
DirectProvider.key = "beta-key"
DirectProvider.savedPreset = a
assert(DirectProvider.key == "alpha-key", "the copy's key wrote through to its source")

// The source survives a duplicate, and does not survive a rename.
assert(DirectProvider.presets.contains(a) && DirectProvider.presets.contains(b))
DirectProvider.rename(b, to: c)
assert(!DirectProvider.presets.contains(b), "renamed preset still in the roster")
assert(DirectProvider.presets.contains(c), "new name missing from the roster")
DirectProvider.savedPreset = c
assert(DirectProvider.savedModel == "alpha-model", "rename lost the model")
assert(DirectProvider.key == "beta-key", "rename lost the key")
DirectProvider.savedPreset = b
assert(DirectProvider.savedModel.isEmpty, "rename left the old slot behind")
assert(DirectProvider.key.isEmpty, "rename left the old key behind")

// Renaming the selected preset follows it; deleting it falls back to Default.
DirectProvider.savedPreset = c
DirectProvider.rename(c, to: b)
assert(DirectProvider.savedPreset == b, "selection did not follow the rename")
DirectProvider.removePreset(b)
assert(DirectProvider.savedPreset.isEmpty, "deleting the selected preset left it selected")
assert(DirectProvider.savedModel == "default-model", "delete reached into the unnamed preset")
assert(!DirectProvider.presets.contains(b))

// A preset is one row per provider, so a rename has to carry the other kinds.
DirectProvider.presets = [a]
DirectProvider.savedPreset = a
DirectProvider.savedKind = "ollama"
DirectProvider.savedModel = "alpha-ollama"
DirectProvider.rename(a, to: c)
DirectProvider.savedPreset = c
assert(DirectProvider.savedModel == "alpha-ollama", "rename only carried the selected kind")
DirectProvider.savedKind = "openai"
assert(DirectProvider.savedModel == "alpha-model", "rename dropped the other kind's model")

cleanUp()
DirectProvider.savedKind = "openai"
DirectProvider.savedPreset = ""
assert(DirectProvider.savedModel == "default-model", "cleanup ate the unnamed preset")
UserDefaults.standard.removeObject(forKey: "direct.model.openai")
UserDefaults.standard.removeObject(forKey: "direct.presets")
print("presets ok")
