import Foundation
import Combine

struct SessionResult {
    let reps: Int
    let duration: TimeInterval
    let photo: Data?
}

/// Keeps the reward box's daily rotation count on this device.
final class SessionStore: ObservableObject {
    static let dailyLimit = 3

    @Published private(set) var rotationDays: [String]

    private let defaults = UserDefaults.standard

    init() {
        rotationDays = defaults.stringArray(forKey: "rotationDays") ?? []
    }

    var todayCount: Int {
        let today = Self.dayString(Date())
        return rotationDays.filter { $0 == today }.count
    }

    var canRotateToday: Bool { todayCount < Self.dailyLimit }

    func recordRotation() {
        rotationDays.append(Self.dayString(Date()))
        rotationDays = Array(rotationDays.suffix(30))
        defaults.set(rotationDays, forKey: "rotationDays")
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar.current
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
