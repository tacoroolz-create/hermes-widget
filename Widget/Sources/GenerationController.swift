import AppKit
import Foundation

/// Coordinates explicit and conversational image generation. OpenRouterImages
/// performs I/O; GenerationLedger reserves budget first; GenerationPolicy owns
/// frequency. Model proposals cannot bypass any of those native boundaries.
final class GenerationController {
    private let images: OpenRouterImages
    private let ledger: GenerationLedger
    private let viewer = ImageWindowController()
    private var pendingOffer: MemoryEngine.ImageProposal?
    private var requestInFlight = false
    private var conversationToken = 0

    var onMessage: ((String) -> Void)?
    var onSpeak: ((String) -> Void)?
    var onSettingsChange: (() -> Void)?

    var selectedModel: String {
        get { UserDefaults.standard.string(forKey: "generation.imageModel") ?? "google/gemini-2.5-flash-image" }
        set { UserDefaults.standard.set(newValue, forKey: "generation.imageModel") }
    }
    var monthlyCap: Decimal {
        get {
            let value = UserDefaults.standard.object(forKey: "generation.monthlyCap") == nil
                ? 5.0 : UserDefaults.standard.double(forKey: "generation.monthlyCap")
            return Decimal(value)
        }
        set {
            UserDefaults.standard.set(max(0, (newValue as NSDecimalNumber).doubleValue),
                                      forKey: "generation.monthlyCap")
            onSettingsChange?()
        }
    }
    /// Explicit per-request reservation. OpenRouter's pricing.image is token
    /// pricing, not a reliable whole-image estimate, so it is never used here.
    var reservationPerImage: Decimal {
        get {
            let value = UserDefaults.standard.object(forKey: "generation.reservation") == nil
                ? 0.50 : UserDefaults.standard.double(forKey: "generation.reservation")
            return Decimal(value)
        }
        set {
            UserDefaults.standard.set(max(0.01, (newValue as NSDecimalNumber).doubleValue),
                                      forKey: "generation.reservation")
        }
    }
    var proactiveEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "generation.proactive") == nil
            ? true : UserDefaults.standard.bool(forKey: "generation.proactive") }
        set { UserDefaults.standard.set(newValue, forKey: "generation.proactive") }
    }

    private var lastAutomatic: Date? { UserDefaults.standard.object(forKey: "generation.lastAutomatic") as? Date }
    private var lastOffer: Date? { UserDefaults.standard.object(forKey: "generation.lastOffer") as? Date }
    private let outputDirectory = Support.root.appendingPathComponent("Generation/Images", isDirectory: true)

    init(images: OpenRouterImages = OpenRouterImages()) throws {
        self.images = images
        ledger = try GenerationLedger()
    }

    var spentText: String {
        "\(money(ledger.spentThisMonth)) of \(money(monthlyCap)) this month"
    }

    /// A new turn invalidates stale offers and suppresses delivery of a proactive
    /// image started for an older topic. Explicit paid work is never cancelled.
    func noteNewUserTurn() {
        conversationToken += 1
        pendingOffer = nil
    }

    func generateExplicit(_ prompt: String) {
        guard let prompt = GenerationPolicy.boundedPrompt(prompt) else {
            onMessage?("◆ Give Vera a non-empty image prompt (4000 characters or fewer).")
            return
        }
        pendingOffer = nil
        start(prompt: prompt, caption: "Your image", proactive: false, token: conversationToken)
    }

    func acceptPendingOffer() {
        guard let offer = pendingOffer else {
            onMessage?("◆ Vera has no pending image offer right now.")
            return
        }
        pendingOffer = nil
        start(prompt: offer.prompt, caption: offer.caption, proactive: false, token: conversationToken)
    }

    func handle(_ proposal: MemoryEngine.ImageProposal) {
        guard let prompt = GenerationPolicy.boundedPrompt(proposal.prompt) else { return }
        let now = Date()
        if GenerationPolicy.allowsAutomatic(lane: proposal.lane, confidence: proposal.confidence,
            enabled: proactiveEnabled, requestInFlight: requestInFlight,
            now: now, lastAutomatic: lastAutomatic) {
            UserDefaults.standard.set(now, forKey: "generation.lastAutomatic")
            start(prompt: prompt, caption: proposal.caption, proactive: true, token: conversationToken)
            return
        }
        if GenerationPolicy.allowsOffer(lane: proposal.lane, confidence: proposal.confidence,
            enabled: proactiveEnabled, requestInFlight: requestInFlight,
            now: now, lastOffer: lastOffer) {
            pendingOffer = proposal
            UserDefaults.standard.set(now, forKey: "generation.lastOffer")
            let caption = proposal.caption.isEmpty ? "Vera has an image idea." : proposal.caption
            onMessage?("◇ \(caption) Say “generate that image” if you would like Vera to make it.")
            onSpeak?("I have an image idea. Say generate that image if you would like to see it.")
        }
    }

    private func start(prompt: String, caption: String, proactive: Bool, token: Int) {
        guard !requestInFlight else {
            onMessage?("◆ Vera is already generating an image. Let that request finish first.")
            return
        }
        let estimate = reservationPerImage
        guard let reservation = ledger.reserve(kind: "image", model: selectedModel,
                                                prompt: prompt, estimatedCost: estimate,
                                                cap: monthlyCap) else {
            onMessage?("◆ Image request stopped by the monthly budget: \(spentText). "
                       + "Raise the cap in Agent ▸ Generation if you want another.")
            return
        }
        requestInFlight = true
        onMessage?(proactive ? "◇ Vera is making one visual interpretation…"
                             : "◆ Generating an image with \(selectedModel)…")
        images.generate(model: selectedModel, prompt: prompt, directory: outputDirectory) {
            [weak self] result in
            guard let self else { return }
            self.requestInFlight = false
            switch result {
            case .failure(let error):
                self.ledger.fail(id: reservation.id)
                self.onMessage?("◆ Image generation failed: \(error.localizedDescription) "
                                + "The reservation was released.")
            case .success(let generated):
                self.ledger.complete(id: reservation.id, actualCost: generated.actualCost,
                                     filePath: generated.fileURL.path)
                let now = Date()
                UserDefaults.standard.set(now, forKey: "generation.lastOffer")
                if !proactive { UserDefaults.standard.set(now, forKey: "generation.lastAutomatic") }
                let cost = generated.actualCost.map { " Cost: \(self.money($0))." } ?? ""
                self.onMessage?("◆ Image ready: \(generated.fileURL.path).\(cost)")
                self.onSettingsChange?()
                // A stale proactive image remains saved and accounted for, but
                // does not interrupt the newer conversation that replaced it.
                if !proactive || token == self.conversationToken {
                    self.viewer.show(url: generated.fileURL, caption: caption)
                    self.onSpeak?("Your image is ready.")
                }
            }
        }
    }

    private func money(_ value: Decimal) -> String {
        String(format: "$%.2f", (value as NSDecimalNumber).doubleValue)
    }
}
