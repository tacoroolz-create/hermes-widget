import Foundation

/// One focus session. Ticks on the main run loop, freezes while paused, and
/// fires `onFinished` once when the time is up. No sound of its own — the
/// caller speaks and plays the outro.
final class FocusController {
    /// Countdown text, or nil when the session is gone and the label should hide.
    var onTick: ((String?) -> Void)?
    /// The planned length, in seconds, when the clock hits zero.
    var onFinished: ((Int) -> Void)?

    private var clock: FocusClock?
    private var timer: Timer?
    private(set) var activity: String?

    var isActive: Bool { clock != nil }
    var isRunning: Bool { clock?.isRunning == true }

    func start(seconds: Int, activity: String?) {
        self.activity = activity
        var clock = FocusClock(duration: TimeInterval(max(1, seconds)))
        clock.start(at: Date())
        self.clock = clock
        arm()
        tick()
    }

    @discardableResult
    func pause() -> Bool {
        guard var clock, clock.isRunning else { return false }
        clock.pause(at: Date())
        self.clock = clock
        tick()
        return true
    }

    @discardableResult
    func resume() -> Bool {
        guard var clock, !clock.isRunning else { return false }
        clock.resume(at: Date())
        self.clock = clock
        tick()
        return true
    }

    /// End it without the finishing line. The outro is the caller's.
    func cancel() {
        timer?.invalidate()
        timer = nil
        clock = nil
        activity = nil
        onTick?(nil)
    }

    func statusLine() -> String {
        guard let clock else { return "You're not in a focus session." }
        return FocusTime.remainingSpeech(clock.remaining(at: Date()), paused: !clock.isRunning)
    }

    private func arm() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let clock else { return }
        let now = Date()
        if clock.finished(at: now) {
            let planned = Int(clock.duration)
            timer?.invalidate()
            timer = nil
            self.clock = nil
            activity = nil
            onTick?("0:00")
            onFinished?(planned)
            return
        }
        onTick?(FocusTime.countdown(clock.remaining(at: now)))
    }
}
