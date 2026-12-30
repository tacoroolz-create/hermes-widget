import Foundation

/// Spot lock for Vera. While locked, the autonomous chair routine stays paused
/// until Resume Calm Routine hands her back to stillness.
struct GardenLock: Equatable, Sendable {
    enum Spot: String, CaseIterable, Sendable {
        case here
        case center
        case teaChair
        case chaiseLounge
        case vintageRadio

        var menuTitle: String {
            switch self {
            case .here: return "Stay Put Here"
            case .center: return "Center Lawn"
            case .teaChair: return "Tea Chair"
            case .chaiseLounge: return "Chaise Lounge"
            case .vintageRadio: return "Vintage Radio"
            }
        }

        var waypoint: String? {
            switch self {
            case .here: return nil
            case .center: return "wp_center"
            case .teaChair: return "wp_chair"
            case .chaiseLounge: return "wp_lounge"
            case .vintageRadio: return "wp_radio"
            }
        }

        var occupyAnchor: String? {
            switch self {
            case .teaChair: return "chair_seat"
            case .chaiseLounge: return "lounge_seat"
            case .vintageRadio: return "radio_stand"
            case .here, .center: return nil
            }
        }

        var seatedClip: String? {
            switch self {
            case .teaChair: return "sit_chair_tea"
            case .chaiseLounge: return "sit_lounge_read"
            default: return nil
            }
        }
    }

    private(set) var locked = false
    private(set) var spot: Spot?

    var isLocked: Bool { locked }
    var pausesRoutine: Bool { locked }
    var locksToChair: Bool {
        locked && (spot == .teaChair || spot == .chaiseLounge)
    }

    mutating func lock(_ spot: Spot) {
        locked = true
        self.spot = spot
    }

    mutating func stayPut() {
        lock(.here)
    }

    mutating func unlock() {
        locked = false
        spot = nil
    }

    /// After chat, focus, or radio, a locked Vera returns to her spot instead
    /// of restarting the autonomous routine.
    func handback() -> Spot? {
        locked ? (spot ?? .here) : nil
    }
}
