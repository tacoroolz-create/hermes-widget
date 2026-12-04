import Foundation

/// OpenRouter's image-capable model catalog and image generation endpoint.
/// All callbacks are delivered on the main queue; keys and image bytes are never logged.
final class OpenRouterImages {
    struct Model: Equatable {
        let id: String
        let name: String
        /// OpenRouter's image token price, NOT a per-generation estimate.
        let imageTokenPrice: Decimal?
    }

    struct GeneratedImage: Equatable {
        let fileURL: URL
        let actualCost: Decimal?
    }

    enum Error: LocalizedError {
        case missingAPIKey
        case transport(String)
        case http(status: Int, message: String?)
        case invalidResponse(String)
        case insecureImageURL
        case unsupportedImage
        case fileSave(String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return "Add an OpenRouter API key in settings before generating images."
            case .transport(let message):
                return "OpenRouter could not be reached: \(message)"
            case .http(let status, let message):
                return message.map { "OpenRouter returned HTTP \(status): \($0)" }
                    ?? "OpenRouter returned HTTP \(status)."
            case .invalidResponse(let message):
                return "OpenRouter returned an invalid response: \(message)"
            case .insecureImageURL:
                return "OpenRouter returned an image URL that was not HTTPS."
            case .unsupportedImage:
                return "OpenRouter returned data that was not a PNG or JPEG image."
            case .fileSave(let message):
                return "The generated image could not be saved: \(message)"
            }
        }
    }

    struct ParsedImageResponse {
        enum Source: Equatable {
            case data(Data)
            case url(URL)
        }
        let source: Source
        let actualCost: Decimal?
    }

    private let session: URLSession
    private let key: () -> String

    init(session: URLSession = .shared,
         key: @escaping () -> String = { storedOrHermesKey() }) {
        self.session = session
        self.key = key
    }

    /// Reuse the existing Hermes image-generation credential when the native
    /// provider pane has never stored one. Import it once into this app's
    /// Keychain; never log it or copy it into UserDefaults / proxy settings.
    static func storedOrHermesKey() -> String {
        let stored = Keychain.key(for: "openrouter")
        if !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return stored }
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".hermes/.env")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let key = environmentKey(named: "OPENROUTER_API_KEY", in: text),
              !key.isEmpty else { return "" }
        Keychain.setKey(key, for: "openrouter")
        return key
    }

    static func environmentKey(named name: String, in text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let equals = line.firstIndex(of: "=") else { continue }
            guard line[..<equals].trimmingCharacters(in: .whitespaces) == name else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) ||
               (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        return nil
    }

    func fetchModels(completion: @escaping (Swift.Result<[Model], Error>) -> Void) {
        guard let apiKey = apiKey() else {
            return finish(.failure(.missingAPIKey), completion)
        }
        var request = URLRequest(url: Self.modelsURL, timeoutInterval: 20)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            if let error {
                return self.finish(.failure(.transport(error.localizedDescription)), completion)
            }
            if let failure = Self.statusError(response, data: data) {
                return self.finish(.failure(failure), completion)
            }
            guard let data else {
                return self.finish(.failure(.invalidResponse("The model list was empty.")), completion)
            }
            do {
                let models = try Self.parseModels(data)
                self.finish(.success(models), completion)
            } catch let error as Error {
                self.finish(.failure(error), completion)
            } catch {
                self.finish(.failure(.invalidResponse("The model list could not be decoded.")), completion)
            }
        }.resume()
    }

    func generate(model: String, prompt: String, directory: URL,
                  completion: @escaping (Swift.Result<GeneratedImage, Error>) -> Void) {
        guard let apiKey = apiKey() else {
            return finish(.failure(.missingAPIKey), completion)
        }
        var request = URLRequest(url: Self.imagesURL, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: Self.generationBody(model: model,
                                                                                               prompt: prompt))
        } catch {
            return finish(.failure(.invalidResponse("The generation request could not be encoded.")), completion)
        }

        session.dataTask(with: request) { data, response, error in
            if let error {
                return self.finish(.failure(.transport(error.localizedDescription)), completion)
            }
            if let failure = Self.statusError(response, data: data) {
                return self.finish(.failure(failure), completion)
            }
            guard let data else {
                return self.finish(.failure(.invalidResponse("The image response was empty.")), completion)
            }
            do {
                let parsed = try Self.parseImageResponse(data)
                switch parsed.source {
                case .data(let bytes):
                    let file = try Self.saveImage(bytes, to: directory)
                    self.finish(.success(GeneratedImage(fileURL: file,
                                                        actualCost: parsed.actualCost)), completion)
                case .url(let url):
                    self.download(url, actualCost: parsed.actualCost,
                                  directory: directory, completion: completion)
                }
            } catch let error as Error {
                self.finish(.failure(error), completion)
            } catch {
                self.finish(.failure(.invalidResponse("The image response could not be decoded.")), completion)
            }
        }.resume()
    }

    // MARK: - Parsing helpers (kept separate so tests never need a network)

    static func parseModels(_ data: Data) throws -> [Model] {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let page = object as? [String: Any], let rows = page["data"] as? [[String: Any]]
        else { throw Error.invalidResponse("The model list had no data array.") }
        let models = rows.compactMap { row -> Model? in
            guard let id = row["id"] as? String, !id.isEmpty,
                  !id.hasPrefix("openrouter/auto"),
                  let architecture = row["architecture"], isImageArchitecture(architecture)
            else { return nil }
            let name = (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let pricing = row["pricing"] as? [String: Any]
            return Model(id: id, name: name, imageTokenPrice: decimal(pricing?["image"]))
        }
        return models.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func parseImageResponse(_ data: Data) throws -> ParsedImageResponse {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let page = object as? [String: Any],
              let first = (page["data"] as? [[String: Any]])?.first
        else { throw Error.invalidResponse("The image response had no data entry.") }
        let usage = page["usage"] as? [String: Any]
        let cost = decimal(usage?["cost"])
        if let encoded = first["b64_json"] as? String,
           let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) {
            return ParsedImageResponse(source: .data(bytes), actualCost: cost)
        }
        if let address = first["url"] as? String, let url = URL(string: address) {
            guard url.scheme?.lowercased() == "https", url.host != nil
            else { throw Error.insecureImageURL }
            return ParsedImageResponse(source: .url(url), actualCost: cost)
        }
        throw Error.invalidResponse("The first image had neither b64_json nor a URL.")
    }

    static func generationBody(model: String, prompt: String) -> [String: Any] {
        var body: [String: Any] = ["model": model, "prompt": prompt, "n": 1]
        if model.lowercased().contains("seedream") {
            body["size"] = "1920x1920"
            body["quality"] = "high"
        }
        return body
    }

    @discardableResult
    static func saveImage(_ data: Data, to directory: URL) throws -> URL {
        let ext: String
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
            ext = "png"
        } else if data.starts(with: [0xff, 0xd8, 0xff]) {
            ext = "jpg"
        } else {
            throw Error.unsupportedImage
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            throw Error.fileSave(error.localizedDescription)
        }
    }

    // MARK: - Network plumbing

    private static let modelsURL = URL(string: "https://openrouter.ai/api/v1/models")!
    private static let imagesURL = URL(string: "https://openrouter.ai/api/v1/images")!

    private func apiKey() -> String? {
        let value = key().trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func download(_ url: URL, actualCost: Decimal?, directory: URL,
                          completion: @escaping (Swift.Result<GeneratedImage, Error>) -> Void) {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("image/png,image/jpeg", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            if let error {
                return self.finish(.failure(.transport(error.localizedDescription)), completion)
            }
            if let failure = Self.statusError(response, data: data) {
                return self.finish(.failure(failure), completion)
            }
            guard let data else {
                return self.finish(.failure(.invalidResponse("The image download was empty.")), completion)
            }
            do {
                let file = try Self.saveImage(data, to: directory)
                self.finish(.success(GeneratedImage(fileURL: file, actualCost: actualCost)), completion)
            } catch let error as Error {
                self.finish(.failure(error), completion)
            } catch {
                self.finish(.failure(.fileSave(error.localizedDescription)), completion)
            }
        }.resume()
    }

    private static func statusError(_ response: URLResponse?, data: Data?) -> Error? {
        guard let http = response as? HTTPURLResponse else {
            return .invalidResponse("There was no HTTP response.")
        }
        guard !(200..<300).contains(http.statusCode) else { return nil }
        return .http(status: http.statusCode, message: errorMessage(data))
    }

    private static func errorMessage(_ data: Data?) -> String? {
        guard let data,
              let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let error = page["error"] as? [String: Any] { return error["message"] as? String }
        return (page["error"] as? String) ?? (page["message"] as? String)
    }

    private static func isImageArchitecture(_ value: Any) -> Bool {
        if let architecture = value as? String {
            return architecture.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "image"
        }
        guard let architecture = value as? [String: Any] else { return false }
        if let outputs = architecture["output_modalities"] as? [String],
           outputs.contains(where: { $0.lowercased() == "image" }) {
            return true
        }
        if let modality = architecture["modality"] as? String,
           modality.lowercased().contains("->image") {
            return true
        }
        return false
    }

    private static func decimal(_ value: Any?) -> Decimal? {
        if let string = value as? String {
            return Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))
        }
        if let number = value as? NSNumber, !(number is Bool) { return number.decimalValue }
        return nil
    }

    private func finish<T>(_ result: Swift.Result<T, Error>,
                           _ completion: @escaping (Swift.Result<T, Error>) -> Void) {
        DispatchQueue.main.async { completion(result) }
    }
}
