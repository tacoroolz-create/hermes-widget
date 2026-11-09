import Foundation

/// The small settings that are stored here and owned live by serve.py: which
/// profile answers, which backend, and the folder the Claude Code backend may
/// work in. Pulled out of main.swift so the unit-test binary can link
/// ProxyProcess — and therefore DirectProvider — without the app delegate.

/// Which Hermes profile answers — its own home directory, key and api_server
/// port. serve.py owns the live value and the roster; this is the seed it is
/// launched with and the memory of what was picked last.
enum Profile {
    static var saved: String {
        get { UserDefaults.standard.string(forKey: "profile") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "profile") }
    }

    /// Last roster serve.py reported. The menu is drawn synchronously, so it
    /// needs *something* on disk to draw before the proxy answers.
    static var roster: [String] {
        get { UserDefaults.standard.stringArray(forKey: "profile.roster") ?? ["default"] }
        set { UserDefaults.standard.set(newValue, forKey: "profile.roster") }
    }

    static func refreshLive(proxy: ProxyProcess?, then done: @escaping (String, [String]) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/profile")
        else { done(saved, roster); return }

        let issuedAt = generation
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let live = body?["profile"] as? String
            let all = body?["available"] as? [String]
            DispatchQueue.main.async {
                guard issuedAt == generation else { done(saved, roster); return }
                if let all, !all.isEmpty { roster = all }
                if let live { saved = live }
                done(live ?? saved, roster)
            }
        }.resume()
    }

    static func select(_ name: String, proxy: ProxyProcess?,
                       then done: @escaping (_ ok: Bool, _ changed: Bool) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/profile")
        else { done(false, false); return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["profile": name])

        URLSession.shared.dataTask(with: req) { data, response, _ in
            let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
            DispatchQueue.main.async {
                let changed = ok && saved != name
                if ok {
                    saved = name
                    generation &+= 1
                }
                done(ok, changed)
            }
        }.resume()
    }

    private static var generation: UInt64 = 0
}

/// The folder the Claude Code backend is allowed to work in.
///
/// serve.py owns the live value; this is the seed it launches with and the
/// memory of what was picked last, exactly like `Backend`. Empty means serve.py
/// chooses — home, not the app bundle it happens to be running from.
enum WorkingFolder {
    static var saved: String {
        get { UserDefaults.standard.string(forKey: "claude.cwd") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "claude.cwd") }
    }
}

/// Which agent answers. serve.py owns the live value; this is only the seed it
/// is launched with and the memory of what was picked last.
enum Backend {
    static let all = [("Hermes Agent", "hermes"), ("Claude Code", "claude"),
                      ("My Own Model", "direct")]

    static var saved: String {
        get { UserDefaults.standard.string(forKey: "backend") ?? "hermes" }
        set { UserDefaults.standard.set(newValue, forKey: "backend") }
    }

    /// What serve.py says is answering *right now*.
    ///
    /// The chat window's `/backend` command changes this without going near
    /// UserDefaults, so a menu drawn from the saved value alone shows a
    /// checkmark against the wrong agent and then refuses to switch to the one
    /// actually running, on the grounds that it is already selected.
    static func refreshLive(proxy: ProxyProcess?, then done: @escaping (String) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/backend")
        else { done(saved); return }

        let issuedAt = generation
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let live = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["backend"] as? String }
            DispatchQueue.main.async {
                // Somebody switched while this was in flight, so what came back
                // describes the world before that. Reporting it would tick the
                // wrong item and, worse, persist the backend the widget starts
                // in next launch.
                guard issuedAt == generation else { done(saved); return }
                if let live { saved = live }
                done(live ?? saved)
            }
        }.resume()
    }

    /// Switch via the proxy, not by setting a local flag.
    ///
    /// The chat window's `/backend` command posts to this same endpoint. One
    /// mechanism with two front doors — a menu that flipped its own state
    /// instead would be a second source of truth, and the two would disagree
    /// the first time either was used alone.
    static func select(_ name: String, proxy: ProxyProcess?,
                       then done: @escaping (_ ok: Bool, _ changed: Bool) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/backend")
        else { done(false, false); return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["backend": name])

        URLSession.shared.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = (200..<300).contains(code)
            DispatchQueue.main.async {
                let changed = ok && saved != name
                if ok {
                    saved = name
                    // A refreshLive GET issued before this switch would
                    // otherwise land afterwards and write the old value back,
                    // which decides the backend the widget launches into.
                    generation &+= 1
                }
                done(ok, changed)
            }
        }.resume()
    }

    /// Bumped on every deliberate change so a slower in-flight read knows it
    /// is stale. All access is on the main queue.
    private static var generation: UInt64 = 0
}
