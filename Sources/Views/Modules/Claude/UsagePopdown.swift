import SwiftUI

/// Small glass card that drops down under the Claude buddy with plan usage.
struct UsagePopdown: View {
    @ObservedObject var usage = UsageService.shared

    static let size = CGSize(width: 244, height: 0)   // height is content-driven
    private let orange = ClaudeBuddyCompact.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let error = usage.error, usage.limits.isEmpty {
                Text(error)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            } else if usage.limits.isEmpty {
                Text("Loading…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ForEach(usage.limits) { row($0) }
            }

            footer
        }
        .padding(14)
        .frame(width: Self.size.width, alignment: .leading)
        .background(
            ZStack {
                GlassSurface(cornerRadius: 18)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.black.opacity(0.55))   // smoked tint, same as the tray
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 7) {
            PixelClaude(t: 0)
                .frame(width: 16, height: 13)
            Text("Claude usage")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            if let plan = usage.plan {
                Text(plan)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(orange)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(orange.opacity(0.18)))
            }
        }
    }

    private func row(_ l: UsageService.Limit) -> some View {
        let pct = min(max(l.percent, 0), 100)
        let tint = pct >= 90 ? Color.red : pct >= 75 ? Color.yellow : orange
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(l.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 6)
                Text("\(Int(pct.rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(tint)
                        .frame(width: max(pct > 0 ? 4 : 0, g.size.width * pct / 100))
                }
            }
            .frame(height: 5)
            Group {
                if let r = l.resetsAt {
                    Text("Resets \(Self.resetLabel(r))")
                } else if l.id == "five_hour" {
                    Text("Not started. Begins with your next message")
                }
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.5))
        }
    }

    private var footer: some View {
        HStack {
            if let spent = usage.extraSpent {
                Text("Extra usage \(spent)")
            }
            Spacer(minLength: 0)
            if let at = usage.updatedAt {
                Text("Updated \(at.formatted(date: .omitted, time: .shortened))")
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.4))
    }

    /// "in 2h 14m" when it's under a day away, else "Fri 3:00 PM".
    static func resetLabel(_ d: Date) -> String {
        let secs = d.timeIntervalSinceNow
        if secs <= 0 { return "now" }
        if secs < 24 * 3600 {
            let h = Int(secs) / 3600, m = (Int(secs) % 3600) / 60
            return h > 0 ? "in \(h)h \(m)m" : "in \(m)m"
        }
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f.string(from: d)
    }
}
