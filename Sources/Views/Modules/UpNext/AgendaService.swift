import Foundation
import Combine

/// Loads ~/.halonotch/agenda.json and keeps it fresh. The file is rewritten
/// on demand (when the user asks Claude to scan their texts), so a light poll
/// on the file's modification date is enough to pick up changes live — no
/// permissions, no network, nothing leaves the machine.
final class AgendaService: ObservableObject {
    static let shared = AgendaService()

    @Published var events: [AgendaEvent] = []
    @Published var generatedAt: String?
    /// nil = file present & parsed; non-nil = why we have nothing to show.
    @Published var emptyReason: String? = "No agenda yet"

    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".halonotch/agenda.json")
    private var timer: Timer?
    private var lastModified: Date?

    private init() {}

    func start() {
        reload()
        // Cheap poll; the file only changes when Claude regenerates it.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.reloadIfChanged()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func reloadIfChanged() {
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        if mod != lastModified { reload() }
    }

    func reload() {
        lastModified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date

        guard let data = try? Data(contentsOf: url) else {
            events = []
            emptyReason = "No agenda yet — ask Claude to scan your texts"
            return
        }
        guard let agenda = try? JSONDecoder().decode(Agenda.self, from: data) else {
            events = []
            emptyReason = "Agenda file couldn't be read"
            return
        }

        let todayStart = Calendar.current.startOfDay(for: .now)
        // Keep undated plans and anything not in the past; sort soonest-first.
        events = agenda.events
            .filter { $0.parsedDate == nil || $0.parsedDate! >= todayStart }
            .sorted { $0.sortDate < $1.sortDate }
        generatedAt = agenda.generatedAt
        emptyReason = events.isEmpty ? "Nothing coming up" : nil
    }
}
