import AppKit
import Combine
import SwiftUI

/// The Claude buddy as a small floating pill in the bottom-left corner of the
/// screen. Click it for the usage card, which opens upward; click it again or
/// anywhere else to close.
final class BuddyCornerController {
    /// Same size as the Dock's battery / weather tiles.
    static let pillSize = CGSize(width: 55, height: 56)
    /// macOS won't make this panel shorter than 64pt, so size the window to
    /// that and bottom-align the tile inside it.
    private static let closedWindow = CGSize(width: 55, height: 64)
    /// Room for the usage card above the tile while it's open.
    private static let openSize = CGSize(width: 252, height: 320)
    /// Bottom-left corner, on the Dock row (tile bottom 6pt above the screen
    /// edge, like the Dock's own tiles). Far enough left that the Dock, which
    /// re-centers as apps open, never reaches it.
    private static let tileOrigin = CGPoint(x: 14, y: 6)
    private var poll: Timer?

    private var panel: NotchPanel?
    private var outsideClick: Any?
    private var bag = Set<AnyCancellable>()
    private let state = NotchState.shared

    func start() {
        Preferences.shared.$moduleClaudeBuddy
            .removeDuplicates()
            .sink { [weak self] on in on ? self?.show() : self?.hide() }
            .store(in: &bag)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.place() }
            .store(in: &bag)

        // A click anywhere outside our windows closes the card.
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self, self.state.usageOpen else { return }
            self.setOpen(false)
        }
    }

    private func show() {
        if panel == nil {
            let p = NotchPanel(contentRect: CGRect(origin: .zero, size: Self.pillSize))
            p.level = NSWindow.Level(rawValue: NSWindow.Level.dock.rawValue + 1)   // on the Dock row, above the Dock
            p.ignoresMouseEvents = false
            let host = NSHostingView(rootView: BuddyCornerView(toggle: { [weak self] in
                guard let self else { return }
                self.setOpen(!self.state.usageOpen)
            }).environmentObject(state))
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            p.contentView = host
            panel = p
        }
        place()
        panel?.orderFrontRegardless()
        // Keep the % on the tile fresh (cached value shows instantly).
        UsageService.shared.refresh()
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            UsageService.shared.refresh()
        }
    }

    private func hide() {
        setOpen(false)
        poll?.invalidate()
        poll = nil
        panel?.orderOut(nil)
    }

    func setOpen(_ open: Bool) {
        guard state.usageOpen != open else { return }
        if open {
            UsageService.shared.start()
            state.usageOpen = true
            place()   // grow the window first so the card has room to animate in
        } else {
            UsageService.shared.stop()   // stops the card's 2-min refresh; the tile's 5-min poll keeps going
            withAnimation(.easeOut(duration: 0.15)) { state.usageOpen = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, !self.state.usageOpen else { return }
                self.place()
            }
        }
    }

    /// Bottom-left of the notched screen's usable area (above the Dock).
    private func place() {
        guard let panel else { return }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.frame
        let size = state.usageOpen ? Self.openSize : Self.closedWindow
        let x = f.minX + Self.tileOrigin.x
        panel.setFrame(CGRect(x: x, y: f.minY + Self.tileOrigin.y,
                              width: size.width, height: size.height), display: true)
    }
}

/// Pill + (when open) the usage card stacked above it, pinned bottom-left.
private struct BuddyCornerView: View {
    @EnvironmentObject var state: NotchState
    var toggle: () -> Void
    @State private var cardShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)
            if cardShown {
                UsagePopdown()
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottomLeading)))
            }
            pill
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .onChange(of: state.usageOpen) { _, open in
            // Wait one tick when opening so the window has already grown.
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { cardShown = open }
            }
        }
    }

    private var pill: some View {
        ClaudeTile()
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .help("Claude usage")
    }
}

/// Glass square matching the Dock's battery / weather tiles: animated critter
/// on top, current session usage underneath.
private struct ClaudeTile: View {
    @ObservedObject var usage = UsageService.shared
    private let size = BuddyCornerController.pillSize

    private var label: String {
        guard let s = usage.limits.first(where: { $0.id == "five_hour" }) else { return "--" }
        return "\(Int(s.percent.rounded()))%"
    }

    var body: some View {
        VStack(spacing: 3) {
            TimelineView(.animation(minimumInterval: 0.12)) { tl in
                PixelClaude(t: tl.date.timeIntervalSinceReferenceDate)
            }
            .frame(width: 26, height: 21)
            Text(label)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(.top, 2)
        .frame(width: size.width, height: size.height)
        .background(
            ZStack {
                GlassSurface(cornerRadius: 14)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(0.06))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.6)
        )
        .environment(\.colorScheme, .dark)
    }
}
