import Foundation

/// Bring-your-own-key settings: which provider answers, where it lives, and
/// which model.
///
/// The same shape as `Backend` and `Profile` — serve.py owns the live value,
/// this is the seed it launches with and the memory of what was picked last.
/// The key is the exception: it lives in the Keychain and is written *through*
/// to serve.py, never read back from it.
enum DirectProvider {
    struct Kind: Codable {
        let id: String, label: String, placeholder: String, needsKey: Bool
        /// Where to go to get one. Shown as a link in the setup pane, because
        /// "paste your API key" is not useful if you do not have one yet.
        let keyURL: String

        /// The server catalog names the address field `base`; here the same
        /// string is the address field's placeholder, so it kept that name.
        enum CodingKeys: String, CodingKey {
            case id, label, needsKey, keyURL
            case placeholder = "base"
        }
    }

    /// The compile-time catalog — the same list serve.py's /api/providers
    /// answers with, minus the wire details. It stands in until the first
    /// `syncCatalog` lands, and again any time the proxy cannot be asked.
    static let builtinKinds: [Kind] = [
        Kind(id: "ollama", label: "Ollama (on this Mac)",
             placeholder: "http://127.0.0.1:11434/v1", needsKey: false, keyURL: ""),
        Kind(id: "openrouter", label: "OpenRouter",
             placeholder: "https://openrouter.ai/api/v1", needsKey: true,
             keyURL: "https://openrouter.ai/keys"),
        Kind(id: "ollama-cloud", label: "Ollama Cloud",
             placeholder: "https://ollama.com/v1", needsKey: true,
             keyURL: "https://ollama.com/settings/keys"),
        Kind(id: "xai", label: "xAI (Grok)",
             placeholder: "https://api.x.ai/v1", needsKey: true,
             keyURL: "https://console.x.ai/"),
        Kind(id: "anthropic", label: "Anthropic (Claude)",
             placeholder: "https://api.anthropic.com", needsKey: true,
             keyURL: "https://console.anthropic.com/settings/keys"),
        Kind(id: "openai", label: "OpenAI-compatible (custom)",
             placeholder: "https://api.openai.com/v1", needsKey: true,
             keyURL: "https://platform.openai.com/api-keys"),
    ]

    /// Which providers the setup pane offers. The cached copy of serve.py's
    /// catalog wins once one has been fetched; the builtin list covers first
    /// launch and every failure — there is no state in which this is empty.
    static var kinds: [Kind] { cachedCatalog ?? builtinKinds }

    /// The last catalog serve.py answered with, kept in UserDefaults as the
    /// JSON blob `kinds` decodes. A never-written or damaged blob is nil —
    /// the builtin list, then, not an error.
    static var cachedCatalog: [Kind]? {
        guard let blob = UserDefaults.standard.data(forKey: "direct.catalogCache")
        else { return nil }
        return try? JSONDecoder().decode([Kind].self, from: blob)
    }

    /// Refresh the cached catalog from the proxy. Without one, the dev
    /// server's home port — `python3 serve.py` binds 8766. Failures are
    /// quiet by design: the cache keeps whatever it had, and `kinds` falls
    /// back to the builtin list.
    static func syncCatalog(proxy: ProxyProcess? = nil) {
        guard let url = URL(string: "http://127.0.0.1:\(proxy?.port ?? 8766)/api/providers")
        else { return }
        let req = URLRequest(url: url, timeoutInterval: 3)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let providers = page["providers"],
                  // Cached as the very blob `kinds` decodes, and only after a
                  // decode of it has already succeeded once — here, now.
                  let blob = try? JSONSerialization.data(withJSONObject: providers),
                  let decoded = try? JSONDecoder().decode([Kind].self, from: blob),
                  !decoded.isEmpty
            else { return }
            UserDefaults.standard.set(blob, forKey: "direct.catalogCache")
        }.resume()
    }

    static func kind(_ id: String) -> Kind {
        // The generic entry answers for an id we do not know. It used to be
        // found by position; the hosted providers pushed it off its slot, so
        // it is found by id now.
        kinds.first { $0.id == id } ?? kinds.first { $0.id == "openai" } ?? builtinKinds[0]
    }

    static var savedKind: String {
        get { UserDefaults.standard.string(forKey: "direct.kind") ?? "openai" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.kind") }
    }

    /// Named settings slots, so more than one model can be kept set up at once.
    /// The unnamed slot ("") is the original one — it stays, so settings made
    /// before presets existed keep working.
    static var presets: [String] {
        get { UserDefaults.standard.stringArray(forKey: "direct.presets") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "direct.presets") }
    }

    static var savedPreset: String {
        get { UserDefaults.standard.string(forKey: "direct.preset") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.preset") }
    }

    /// What the per-kind settings below hang off. Still per kind, now also per
    /// preset — the key stays per kind, since two presets on one provider are
    /// the same account.
    private static var slot: String { slot(savedKind, savedPreset) }

    /// The unnamed preset's slot is the bare kind, which is where settings made
    /// before presets existed already live — so they are the Default preset
    /// without anything being migrated.
    private static func slot(_ kind: String, _ preset: String) -> String {
        preset.isEmpty ? kind : "\(kind).\(preset)"
    }

    /// Empty means "whatever the kind's default is" — serve.py fills it in, so
    /// storing the placeholder here would freeze a URL the user never chose.
    static var savedBase: String {
        get { UserDefaults.standard.string(forKey: "direct.base.\(slot)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.base.\(slot)") }
    }

    /// Per kind, like the base URL and the key: the model names have nothing in
    /// common between providers, so one shared slot would always be wrong after
    /// a switch.
    static var savedModel: String {
        get { UserDefaults.standard.string(forKey: "direct.model.\(slot)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.model.\(slot)") }
    }

    static var key: String {
        get { Keychain.key(for: savedKind) }
        set { Keychain.setKey(newValue, for: savedKind) }
    }

    /// The shell command that starts a local model server (llama-server, vllm,
    /// whatever). Per kind like everything else here — the command that serves
    /// an OpenAI-compatible endpoint is not the one that starts Ollama.
    ///
    /// Empty is the normal case: a hosted provider needs nothing launched.
    static var savedCommand: String {
        get { UserDefaults.standard.string(forKey: "direct.command.\(slot)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.command.\(slot)") }
    }

    // MARK: - Presets

    /// A new named slot holding whatever the current one holds — the common
    /// case is "same provider, different model", so cloning beats blank.
    @discardableResult
    static func addPreset(named name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !presets.contains(clean) else { return false }
        copySlot(from: slot, to: slot(savedKind, clean))
        presets.append(clean)
        savedPreset = clean
        return true
    }

    static func duplicatePreset(_ name: String, as other: String) -> Bool {
        let clean = other.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !presets.contains(clean), presets.contains(name)
        else { return false }
        copySlot(from: slot(savedKind, name), to: slot(savedKind, clean))
        presets.append(clean)
        return true
    }

    static func renamePreset(_ name: String, to other: String) -> Bool {
        guard duplicatePreset(name, as: other) else { return false }
        deletePreset(name)
        if savedPreset == name { savedPreset = other }
        return true
    }

    static func deletePreset(_ name: String) {
        presets.removeAll { $0 == name }
        for key in ["base", "model", "command"] {
            UserDefaults.standard.removeObject(forKey: "direct.\(key).\(slot(savedKind, name))")
        }
        if savedPreset == name { savedPreset = "" }
    }

    /// Key stays where it is: presets are the same account, so only the three
    /// per-slot fields move.
    private static func copySlot(from: String, to: String) {
        for key in ["base", "model", "command"] {
            let src = "direct.\(key).\(from)", dst = "direct.\(key).\(to)"
            if let v = UserDefaults.standard.string(forKey: src) {
                UserDefaults.standard.set(v, forKey: dst)
            } else {
                UserDefaults.standard.removeObject(forKey: dst)
            }
        }
    }

    /// Enough to answer with. Ollama is the one kind that needs no key.
    static var configured: Bool {
        !savedModel.isEmpty && (!kind(savedKind).needsKey || !key.isEmpty)
    }

    /// The launch environment for serve.py. The key rides in the environment of
    /// a child process we spawned rather than on disk or on the command line —
    /// argv is world-readable through `ps`, and a config file is one more place
    /// a key can be left behind.
    static func environment() -> [String: String] {
        var env = ["HERMES_DIRECT_KIND": savedKind]
        if !savedBase.isEmpty { env["HERMES_DIRECT_URL"] = savedBase }
        if !savedModel.isEmpty { env["HERMES_DIRECT_MODEL"] = savedModel }
        let secret = key
        if !secret.isEmpty { env["HERMES_DIRECT_KEY"] = secret }
        return env
    }

    /// Push the current settings to a running proxy, so a change made in the
    /// setup pane takes effect without a restart and without dropping the
    /// conversation on screen.
    static func push(proxy: ProxyProcess?, then done: ((Bool) -> Void)? = nil) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/direct")
        else { done?(false); return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The key came out of this Mac's Keychain; the header tells serve.py
        // so, and such keys live in the proxy's memory only, never its files.
        req.setValue("1", forHTTPHeaderField: "X-Vera-Keychain")
        var body: [String: String] = [
            "kind": savedKind,
            "base": savedBase,
            "model": savedModel,
            "key": key,
        ]
        // An empty base means "use the default for this kind", which serve.py
        // already applied when the kind was set. Sending "" would clear it.
        if body["base"]?.isEmpty == true { body.removeValue(forKey: "base") }

        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { _, response, _ in
            let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
            DispatchQueue.main.async { done?(ok) }
        }.resume()
    }

    /// Models the provider will admit to, for the setup pane's dropdown. Empty
    /// on any failure — the field stays typeable, which is the fallback.
    static func models(proxy: ProxyProcess?, then done: @escaping ([String]) -> Void) {
        guard let proxy,
              let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/direct/models")
        else { done([]); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let models = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["models"] as? [String] } ?? []
            DispatchQueue.main.async { done(models) }
        }.resume()
    }

    /// Is there an Ollama on the usual port? Asked through the proxy rather than
    /// directly so there is one implementation of "running" and not two.
    static func probeOllama(proxy: ProxyProcess?, then done: @escaping (Bool) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/direct")
        else { done(false); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let running = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["ollamaRunning"] as? Bool } ?? false
            DispatchQueue.main.async { done(running) }
        }.resume()
    }
}
