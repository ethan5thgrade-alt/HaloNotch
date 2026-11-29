import Foundation

/// Reads your Claude plan usage (the same numbers Claude Code's /usage shows).
/// Uses the Claude Code login already in the Keychain, read through
/// /usr/bin/security so there's no Keychain prompt. The token never leaves
/// this process except as the auth header to api.anthropic.com.
final class UsageService: ObservableObject {
    static let shared = UsageService()

    struct Limit: Identifiable {
        let id: String
        let title: String
        let percent: Double        // 0...100
        let resetsAt: Date?
    }

    @Published private(set) var plan: String?
    @Published private(set) var limits: [Limit] = []
    @Published private(set) var extraSpent: String?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var error: String?
    @Published private(set) var loading = false

    private var timer: Timer?
    /// Don't hit the API again until this time (set after a 429).
    private var backoffUntil = Date.distantPast

    /// Last good response, so the card fills instantly (also across relaunches).
    private static let cacheURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HaloNotch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("claude-usage.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: Self.cacheURL),
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let resp = j["response"] as? [String: Any] {
            let at = (j["savedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            parse(resp, plan: j["plan"] as? String, at: at, save: false)
        }
    }

    /// Fetch (unless the data is fresh), then every 2 min until `stop()`.
    func start() {
        if let at = updatedAt, Date().timeIntervalSince(at) < 60 {
            // fresh enough: show what we have
        } else {
            refresh()
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard !loading, Date() >= backoffUntil else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.fetch()
        }
    }

    // MARK: - Fetch

    private func fetch() {
        guard let creds = Self.readCredentials() else {
            finish(error: "Sign in to Claude Code first")
            return
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.timeoutInterval = 10

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if err != nil { return self.finish(error: "Offline") }
            if code == 401 { return self.finish(error: "Login expired. Run claude once to refresh.") }
            if code == 429 {
                // Rate-limited: keep the last numbers on screen, try again later.
                let wait = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")
                    .flatMap(Double.init) ?? 300
                self.backoffUntil = Date().addingTimeInterval(max(wait, 60))
                return self.finish(error: "Usage checks are rate-limited. Try again in a few minutes.")
            }
            guard code == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return self.finish(error: "Couldn't load usage (\(code))")
            }
            self.parse(json, plan: creds.plan, at: Date(), save: true)
        }.resume()
    }

    private func parse(_ j: [String: Any], plan: String?, at: Date?, save: Bool) {
        if save, let data = try? JSONSerialization.data(withJSONObject: [
            "response": j, "plan": plan ?? NSNull(), "savedAt": Date().timeIntervalSince1970,
        ]) {
            try? data.write(to: Self.cacheURL, options: .atomic)
        }
        var out: [Limit] = []

        func window(_ key: String, _ title: String) {
            guard let w = j[key] as? [String: Any],
                  let u = (w["utilization"] as? NSNumber)?.doubleValue else { return }
            out.append(Limit(id: key, title: title, percent: u,
                             resetsAt: Self.date(w["resets_at"])))
        }
        window("five_hour", "Session (5h)")
        if !out.contains(where: { $0.id == "five_hour" }) {
            // No window running yet: the 5h clock starts with your next message.
            out.append(Limit(id: "five_hour", title: "Session (5h)", percent: 0, resetsAt: nil))
        }
        window("seven_day", "Weekly")
        window("seven_day_opus", "Weekly · Opus")
        window("seven_day_sonnet", "Weekly · Sonnet")

        // Model-scoped weekly limits that are switched on (e.g. "Weekly · Fable").
        if let limits = j["limits"] as? [[String: Any]] {
            for l in limits where (l["kind"] as? String) == "weekly_scoped" && (l["is_active"] as? Bool) == true {
                let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let id = "scoped-\(model ?? "?")"
                guard !out.contains(where: { $0.id == id }) else { continue }
                out.append(Limit(id: id, title: "Weekly · \(model ?? "model")",
                                 percent: (l["percent"] as? NSNumber)?.doubleValue ?? 0,
                                 resetsAt: Self.date(l["resets_at"])))
            }
        }

        var spent: String?
        if let ex = j["extra_usage"] as? [String: Any],
           let used = (ex["used_credits"] as? NSNumber)?.doubleValue, used > 0 {
            let places = (ex["decimal_places"] as? NSNumber)?.intValue ?? 2
            let dollars = used / pow(10, Double(places))
            spent = String(format: "$%.2f", dollars)
        }

        DispatchQueue.main.async {
            self.limits = out
            self.plan = plan.map(Self.planName)
            self.extraSpent = spent
            self.updatedAt = at
            self.error = nil
            self.loading = false
        }
    }

    private func finish(error: String) {
        DispatchQueue.main.async {
            self.error = error
            self.loading = false
        }
    }

    // MARK: - Helpers

    private static func readCredentials() -> (token: String, plan: String?)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let o = j["claudeAiOauth"] as? [String: Any],
              let token = o["accessToken"] as? String, !token.isEmpty else { return nil }
        return (token, o["subscriptionType"] as? String)
    }

    private static func planName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "max": return "Max"
        case "pro": return "Pro"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        default: return raw.capitalized
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }
}
