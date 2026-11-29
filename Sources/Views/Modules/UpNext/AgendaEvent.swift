import Foundation

/// The on-disk agenda written by the text-scan pipeline (Claude reads the
/// user's iMessages, reconciles reschedules/cancellations, and emits this).
/// Stored at ~/.halonotch/agenda.json. Nothing here is computed natively —
/// the reasoning lives upstream; the app just renders the result.
struct Agenda: Codable {
    var generatedAt: String?
    var events: [AgendaEvent]
}

struct AgendaEvent: Codable, Identifiable {
    var id: String
    var title: String
    /// ISO day, "yyyy-MM-dd". Nil for undated/tentative plans.
    var date: String?
    /// 24h "HH:mm". Nil when no time was pinned.
    var time: String?
    var person: String?
    /// "confirmed" | "tentative"
    var status: String?
    /// Short call-to-action, e.g. "RSVP" or "Reserve ferry tickets".
    var needsAction: String?
    /// One-line context on a change, e.g. "moved from today → Monday".
    var note: String?
    /// Human fallback for undated plans, e.g. "next week".
    var whenText: String?
}

extension AgendaEvent {
    private static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    var parsedDate: Date? {
        guard let date else { return nil }
        return Self.isoDay.date(from: date)
    }

    var isTentative: Bool { (status ?? "").lowercased() == "tentative" }

    /// Used to drop events that have already passed and to sort the list.
    var sortDate: Date { parsedDate ?? .distantFuture }

    /// "Today" / "Tomorrow" / "Mon" / "Jun 26" / whenText fallback.
    var dayLabel: String {
        guard let d = parsedDate else { return whenText ?? "TBD" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now),
                                      to: cal.startOfDay(for: d)).day ?? 0
        let f = DateFormatter()
        f.locale = .current
        f.dateFormat = (days >= 0 && days < 7) ? "EEE" : "MMM d"
        return f.string(from: d)
    }

    /// "3:00 PM" when a time is present.
    var timeLabel: String? {
        guard let time, let t = Self.isoTime.date(from: time) else { return nil }
        let f = DateFormatter()
        f.locale = .current
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: t)
    }
}
