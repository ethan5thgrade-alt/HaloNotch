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
    /// Fallback spot on the Dock row (tile bottom 6pt above the screen edge,
    /// like the Dock's own tiles) when the Dock can't be read.
    private static let tileOrigin = CGPoint(x: 14, y: 6)
    /// Space between the tile and the Dock, same as between the Dock's own tiles.
    private static let gap: CGFloat = 10
    private var poll: Timer?
    private var dockWatch: Timer?

    private var panel: NotchPanel?
    private var enabled = false
    private var outsideClick: Any?
    private var bag = Set<AnyCancellable>()
    private let state = NotchState.shared
    private let layout = CornerLayout()

    func start() {
        Preferences.shared.$moduleClaudeBuddy
            .removeDuplicates()
            .sink { [weak self] on in on ? self?.show() : self?.hide() }
            .store(in: &bag)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.place() }
            .store(in: &bag)

        // The Dock re-centers as apps open and quit; follow it once its
        // slide animation settles.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.publisher(for: name)
                .sink { [weak self] _ in self?.place() }
                .store(in: &bag)
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.publisher(for: name)
                .sink { [weak self] _ in
                    for d in [0.4, 1.2] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + d) { self?.place() }
                    }
                }
                .store(in: &bag)
        }
        // Backup for Dock changes that post no notification (minimizing, pinning, resizing).
        dockWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.place() }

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
            let host = FirstClickHostingView(rootView: BuddyCornerView(toggle: { [weak self] in
                guard let self else { return }
                self.setOpen(!self.state.usageOpen)
            }).environmentObject(state).environmentObject(layout))
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            // A plain container as the content view, so SwiftUI never tries to
            // resize the panel itself (that raced our setFrame and crashed).
            let container = NSView(frame: CGRect(origin: .zero, size: Self.pillSize))
            host.frame = container.bounds
            container.addSubview(host)
            p.contentView = container
            panel = p
        }
        enabled = true
        place()   // orders the panel in unless a full-screen app is in front
        // Keep the % on the tile fresh (cached value shows instantly).
        UsageService.shared.refresh()
        poll?.invalidate()
        // 2 min: about as live as the usage endpoint allows without 429s.
        poll = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in
            UsageService.shared.refresh()
        }
    }

    private func hide() {
        enabled = false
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
            UsageService.shared.stop()   // stops the card's refresh; the tile's 2-min poll keeps going
            withAnimation(.easeOut(duration: 0.15)) { state.usageOpen = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, !self.state.usageOpen else { return }
                self.place()
            }
        }
    }

    /// Bottom-left of the notched screen's usable area (above the Dock).
    private func place() {
        guard let panel, enabled else { return }
        // Full-screen apps hide the Dock; the tile goes with it.
        let hidden = Self.frontWindowIsFullScreen()
        if hidden {
            if state.usageOpen { setOpen(false) }
            if panel.isVisible { panel.orderOut(nil) }
            return
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.frame
        let size = state.usageOpen ? Self.openSize : Self.closedWindow
        var x = f.minX + Self.tileOrigin.x
        if let dock = Self.dockGeometry() {
            // Always just left of the Dock, one tile gap from its edge.
            x = max(x, f.minX + dock.listX - Self.gap - Self.pillSize.width)
        }
        // On the right of the Dock the card would run off screen, so it grows
        // leftward from the tile's right edge instead.
        let trailing = x - f.minX > f.width / 2
        if layout.trailing != trailing { layout.trailing = trailing }
        if trailing { x += Self.pillSize.width - size.width }
        let frame = CGRect(x: x, y: f.minY + Self.tileOrigin.y, width: size.width, height: size.height)
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    /// Left and right edges of the Dock's item list
    /// (screen points from the left), read through Accessibility. nil if that
    /// isn't allowed or the Dock is on the side.
    private static var lastTrusted: Bool?
    private static func dockGeometry() -> (listX: CGFloat, listMaxX: CGFloat)? {
        let trusted = AXIsProcessTrusted()
        if trusted != lastTrusted {
            if lastTrusted == nil && !trusted {
                // Ask once per launch; macOS shows its own Accessibility prompt.
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
            lastTrusted = trusted
        }
        guard trusted,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &kids) == .success,
              let list = (kids as? [AXUIElement])?.first else { return nil }
        guard let listX = point(list)?.x,
              let listW = size(list)?.width else { return nil }
        return (listX, listX + listW)
    }

    /// True when the frontmost app's focused window is in full screen (its own
    /// Space, Dock hidden).
    private static func frontWindowIsFullScreen() -> Bool {
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication else { return false }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let win else { return false }
        var fs: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, "AXFullScreen" as CFString, &fs) == .success
        else { return false }
        return (fs as? Bool) ?? false
    }

    private static func point(_ el: AXUIElement) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &pt)
        return pt
    }

    private static func size(_ el: AXUIElement) -> CGSize? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        AXValueGetValue(v as! AXValue, .cgSize, &sz)
        return sz
    }
}

/// Which side of the tile the card lines up with.
private final class CornerLayout: ObservableObject {
    @Published var trailing = false
}

/// Takes the first click even though the panel never becomes key, so a single
/// click always opens the card.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pill + (when open) the usage card stacked above it, pinned bottom-left.
private struct BuddyCornerView: View {
    @EnvironmentObject var state: NotchState
    @EnvironmentObject var layout: CornerLayout
    var toggle: () -> Void
    @State private var cardShown = false

    var body: some View {
        VStack(alignment: layout.trailing ? .trailing : .leading, spacing: 8) {
            Spacer(minLength: 0)
            if cardShown {
                UsagePopdown()
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: layout.trailing ? .bottomTrailing : .bottomLeading)))
            }
            pill
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: layout.trailing ? .bottomTrailing : .bottomLeading)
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
            .help("Claude weekly usage")
    }
}

/// Glass square matching the Dock's battery / weather tiles: animated critter
/// on top, weekly usage underneath.
private struct ClaudeTile: View {
    @ObservedObject var usage = UsageService.shared
    private let size = BuddyCornerController.pillSize

    private var label: String {
        guard let s = usage.limits.first(where: { $0.id == "seven_day" }) else { return "--" }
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
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)   // keeps white text readable on light wallpaper
        .frame(width: size.width, height: size.height)
        .background(GlassSurface(cornerRadius: 14, clear: true))
    }
}
