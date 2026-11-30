import Foundation
import os

/// Read with: log show --last 1h --predicate 'subsystem == "com.ethanstrauss.halonotch"'
private let usageLog = Logger(subsystem: "com.ethanstrauss.halonotch", category: "usage")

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
    /// Two-word version of `error` for the card's footer ("Login expired").
    @Published private(set) var errorShort: String?
    @Published private(set) var loading = false

    /// Why the numbers on screen are old, or nil while they're current.
    var staleReason: String? {
        guard let at = updatedAt, Date().timeIntervalSince(at) > 10 * 60 else { return nil }
        return errorShort
    }

    /// Dev aid: `--demo-usage-renew` treats the saved login as expired on the
    /// first fetch, to exercise the renewal path without waiting for a real expiry.
    private var forceRenew = CommandLine.arguments.contains("--demo-usage-renew")

    private var timer: Timer?
    /// Don't hit the API again until this time (set after a 429).
    private var backoffUntil = Date.distantPast
    /// Last time the CLI was asked to renew the login (at most once per 15 min).
    private var lastRenewAttempt = Date.distantPast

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

    /// Runs off the main thread. `allowRenew` is false on the retry after a
    /// renewal, so a login that stays rejected can't loop.
    private func fetch(allowRenew: Bool = true) {
        guard var creds = Self.readCredentials() else {
            finish(error: "Sign in to Claude Code first", short: "Not signed in")
            return
        }
        // The saved login lasts about 8 hours and only the terminal `claude`
        // renews it; sessions in the desktop app don't. Renew it here instead
        // of asking with a dead token (which also earns long 429s).
        if creds.isExpired || forceRenew {
            forceRenew = false
            usageLog.notice("Saved Claude login expired, renewing")
            guard allowRenew, renewLogin(),
                  let fresh = Self.readCredentials(), !fresh.isExpired else {
                finish(error: Self.expiredMessage, short: "Login expired")
                return
            }
            creds = fresh
        }
        let plan = creds.plan
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.timeoutInterval = 10

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if err != nil { return self.finish(error: "Offline", short: "Offline") }
            if code == 401 {
                // Rejected before its expiry time: renew once and ask again.
                // Off this queue, since the renewal blocks for a few seconds.
                DispatchQueue.global(qos: .utility).async {
                    if allowRenew, self.renewLogin() {
                        self.fetch(allowRenew: false)
                    } else {
                        self.finish(error: Self.expiredMessage, short: "Login expired")
                    }
                }
                return
            }
            if code == 429 {
                // Rate-limited: keep the last numbers on screen, try again later.
                let wait = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")
                    .flatMap(Double.init) ?? 300
                self.backoffUntil = Date().addingTimeInterval(max(wait, 60))
                return self.finish(error: "Usage checks are rate-limited. Try again in a few minutes.",
                                   short: "Rate-limited")
            }
            guard code == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return self.finish(error: "Couldn't load usage (\(code))", short: "Error \(code)")
            }
            self.parse(json, plan: plan, at: Date(), save: true)
        }.resume()
    }

    private static let expiredMessage = "Login expired. Run claude once to refresh."

    /// Has the Claude Code CLI renew its own saved login by making one tiny
    /// no-tools Haiku call (about 700 tokens, ~5 s). The CLI does the token
    /// refresh and the Keychain write, so this app never touches the refresh
    /// token. Blocks; call off the main thread. At most once per 15 minutes.
    private func renewLogin() -> Bool {
        guard Date().timeIntervalSince(lastRenewAttempt) > 15 * 60 else { return false }
        lastRenewAttempt = Date()
        guard let cli = Self.claudeCLI else {
            usageLog.error("Can't renew the login: no claude CLI found")
            return false
        }
        let home = NSHomeDirectory()
        let p = Process()
        p.executableURL = cli
        p.arguments = [
            "-p", "ok", "--model", "haiku", "--tools", "", "--strict-mcp-config",
            "--no-session-persistence", "--disable-slash-commands", "--setting-sources", "",
            "--system-prompt", "Reply with the single word ok.", "--max-turns", "1",
        ]
        // Clean environment: no hooks, plugins or host-session settings ride along.
        p.environment = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:\(home)/.local/bin",
        ]
        p.currentDirectoryURL = Self.cacheURL.deletingLastPathComponent()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            usageLog.error("claude CLI failed to launch: \(error.localizedDescription, privacy: .public)")
            return false
        }
        let giveUp = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: giveUp)
        p.waitUntilExit()
        giveUp.cancel()
        let ok = p.terminationStatus == 0
        usageLog.notice("Login renewal \(ok ? "succeeded" : "failed (exit \(p.terminationStatus))", privacy: .public)")
        return ok
    }

    /// The terminal Claude Code CLI, wherever it's installed.
    private static var claudeCLI: URL? {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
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
        // No 5-hour session row: that limit doesn't apply on this plan.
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
            self.errorShort = nil
            self.loading = false
        }
    }

    private func finish(error: String, short: String) {
        usageLog.notice("Fetch failed: \(error, privacy: .public)")
        DispatchQueue.main.async {
            self.error = error
            self.errorShort = short
            self.loading = false
        }
    }

    // MARK: - Helpers

    private struct Credentials {
        let token: String
        let plan: String?
        let expiresAt: Date?
        /// Expired, or about to be within the next minute.
        var isExpired: Bool {
            guard let expiresAt else { return false }
            return expiresAt.timeIntervalSinceNow < 60
        }
    }

    private static func readCredentials() -> Credentials? {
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
        // `expiresAt` is milliseconds since 1970.
        let expires = (o["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Credentials(token: token, plan: o["subscriptionType"] as? String, expiresAt: expires)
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
