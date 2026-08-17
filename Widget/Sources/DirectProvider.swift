import Foundation

/// Bring-your-own-key settings: which provider answers, where it lives, and
/// which model.
///
/// The same shape as `Backend` and `Profile` — serve.py owns the live value,
/// this is the seed it launches with and the memory of what was picked last.
/// The key is the exception: it lives in the Keychain and is written *through*
/// to serve.py, never read back from it.
enum DirectProvider {
    struct Kind {
        let id: String, label: String, placeholder: String, needsKey: Bool
        /// Where to go to get one. Shown as a link in the setup pane, because
        /// "paste your API key" is not useful if you do not have one yet.
        let keyURL: String
    }

    static let kinds: [Kind] = [
        Kind(id: "ollama", label: "Ollama (on this Mac)",
             placeholder: "http://127.0.0.1:11434/v1", needsKey: false, keyURL: ""),
        Kind(id: "anthropic", label: "Anthropic (Claude)",
             placeholder: "https://api.anthropic.com", needsKey: true,
             keyURL: "https://console.anthropic.com/settings/keys"),
        Kind(id: "openai", label: "OpenAI-compatible",
             placeholder: "https://api.openai.com/v1", needsKey: true,
             keyURL: "https://platform.openai.com/api-keys"),
    ]

    static func kind(_ id: String) -> Kind { kinds.first { $0.id == id } ?? kinds[2] }

    static var savedKind: String {
        get { UserDefaults.standard.string(forKey: "direct.kind") ?? "openai" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.kind") }
    }

    /// Empty means "whatever the kind's default is" — serve.py fills it in, so
    /// storing the placeholder here would freeze a URL the user never chose.
    static var savedBase: String {
        get { UserDefaults.standard.string(forKey: "direct.base.\(savedKind)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.base.\(savedKind)") }
    }

    /// Per kind, like the base URL and the key: the model names have nothing in
    /// common between providers, so one shared slot would always be wrong after
    /// a switch.
    static var savedModel: String {
        get { UserDefaults.standard.string(forKey: "direct.model.\(savedKind)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.model.\(savedKind)") }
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
        get { UserDefaults.standard.string(forKey: "direct.command.\(savedKind)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "direct.command.\(savedKind)") }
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
