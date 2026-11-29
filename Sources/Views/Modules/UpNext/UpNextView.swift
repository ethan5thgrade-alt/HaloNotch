import SwiftUI

/// "Up Next" — upcoming plans pulled from the user's texts, already reconciled
/// for reschedules and cancellations by the time they reach this JSON.
struct UpNextView: View {
    @EnvironmentObject var agenda: AgendaService

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 10, weight: .semibold))
                Text("UP NEXT")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
            }
            .foregroundStyle(.white.opacity(0.55))

            if let reason = agenda.emptyReason {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(agenda.events.prefix(5)) { EventRow(event: $0) }
            }
        }
        .onAppear { agenda.reload() }
    }
}

private struct EventRow: View {
    let event: AgendaEvent

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Day chip
            Text(event.dayLabel)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(event.isTentative ? 0.45 : 0.85))
                .frame(width: 52, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(event.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if event.needsAction != nil {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    if event.isTentative {
                        Text("tentative")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.08)))
                    }
                }

                if let sub = subtitle {
                    Text(sub)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(event.isTentative ? 0.85 : 1)
    }

    /// Prefer the action callout, then time + person, then the change note.
    private var subtitle: String? {
        if let action = event.needsAction { return action }
        var bits: [String] = []
        if let t = event.timeLabel { bits.append(t) }
        if let p = event.person { bits.append(p) }
        if bits.isEmpty, let note = event.note { return note }
        return bits.isEmpty ? event.note : bits.joined(separator: " · ")
    }
}
