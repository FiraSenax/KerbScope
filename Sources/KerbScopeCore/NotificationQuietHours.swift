import Foundation

/// A recurring interval measured in local wall-clock minutes, including the start and excluding the end.
public struct NotificationQuietHours: Sendable, Equatable {
    private let start: Int
    private let end: Int

    public var label: String {
        String(format: "%02d:%02d-%02d:%02d", start / 60, start % 60, end / 60, end % 60)
    }

    init?(_ text: String) {
        func minutes(_ clock: Substring) -> Int? {
            guard clock.wholeMatch(of: #/[0-9]{2}:[0-9]{2}/#) != nil,
                  let hour = Int(clock.prefix(2)), hour < 24,
                  let minute = Int(clock.suffix(2)), minute < 60 else { return nil }
            return hour * 60 + minute
        }
        guard text.utf8.count == 11 else { return nil }
        let clocks = text.split(separator: "-", omittingEmptySubsequences: false)
        guard clocks.count == 2, let start = minutes(clocks[0]), let end = minutes(clocks[1]),
              start != end else { return nil }
        self.start = start
        self.end = end
    }

    func contains(_ date: Date, calendar: Calendar) -> Bool {
        // Deriving local components on each check also covers both occurrences of a repeated hour.
        guard date.timeIntervalSinceReferenceDate.isFinite else { return true }
        let time = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = time.hour, let minute = time.minute else { return true }
        let current = hour * 60 + minute
        if start < end { return (start..<end).contains(current) }
        return current >= start || current < end
    }
}
