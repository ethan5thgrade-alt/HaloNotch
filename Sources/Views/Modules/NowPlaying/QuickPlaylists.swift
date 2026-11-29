import SwiftUI
import AppKit

/// A user-pinned Spotify playlist shown as a one-click chip in the tray.
struct QuickPlaylist: Codable, Identifiable, Equatable {
    let id: String            // Spotify playlist ID (base62)
    var name: String
    var artworkURL: String?
}

/// Pinned playlists, persisted to UserDefaults. Add by copying a Spotify
/// share link and clicking the + chip; name + cover art are filled in from
/// Spotify's public oEmbed endpoint (no auth, no API key).
final class QuickPlaylistsStore: ObservableObject {
    static let shared = QuickPlaylistsStore()

    @Published private(set) var playlists: [QuickPlaylist] = []
    @Published private(set) var artwork: [String: NSImage] = [:]

    private let key = "quickPlaylists"
    private let d = UserDefaults.standard

    private init() {
        if let data = d.data(forKey: key),
           let saved = try? JSONDecoder().decode([QuickPlaylist].self, from: data) {
            playlists = saved
        }
        playlists.forEach(refreshMetadata)
    }

    // MARK: - Parsing

    /// Accepts `https://open.spotify.com/playlist/<id>?si=…` (any locale path
    /// prefix) and `spotify:playlist:<id>`. IDs are restricted to base62 so the
    /// value is always safe to splice into AppleScript.
    static func playlistID(from string: String) -> String? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate: String?
        if s.lowercased().hasPrefix("spotify:playlist:") {
            candidate = String(s.dropFirst("spotify:playlist:".count))
        } else if let url = URL(string: s), url.host?.hasSuffix("spotify.com") == true {
            let parts = url.pathComponents
            if let i = parts.lastIndex(of: "playlist"), i + 1 < parts.count {
                candidate = parts[i + 1]
            }
        }
        guard let id = candidate, !id.isEmpty,
              id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return id
    }

    // MARK: - Add / remove

    /// Reads the clipboard and pins the playlist it links to.
    /// Returns false when the clipboard holds no Spotify playlist link.
    @discardableResult
    func addFromPasteboard() -> Bool {
        guard let raw = NSPasteboard.general.string(forType: .string),
              let id = Self.playlistID(from: raw) else { return false }
        add(id: id)
        return true
    }

    func add(id: String) {
        guard !playlists.contains(where: { $0.id == id }) else { return }
        let p = QuickPlaylist(id: id, name: "Playlist", artworkURL: nil)
        playlists.append(p)
        save()
        refreshMetadata(p)
    }

    func remove(_ p: QuickPlaylist) {
        playlists.removeAll { $0.id == p.id }
        artwork[p.id] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(playlists) { d.set(data, forKey: key) }
    }

    // MARK: - Metadata

    private func refreshMetadata(_ p: QuickPlaylist) {
        // Cached cover URL from a previous run: just refetch the image.
        if let cached = p.artworkURL, let url = URL(string: cached) {
            loadImage(url, for: p.id)
            return
        }
        guard let url = URL(string: "https://open.spotify.com/oembed?url=https://open.spotify.com/playlist/\(p.id)") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let title = json["title"] as? String
            let thumb = json["thumbnail_url"] as? String
            DispatchQueue.main.async {
                guard let i = self.playlists.firstIndex(where: { $0.id == p.id }) else { return }
                if let title, !title.isEmpty { self.playlists[i].name = title }
                self.playlists[i].artworkURL = thumb
                self.save()
            }
            if let thumb, let thumbURL = URL(string: thumb) {
                self.loadImage(thumbURL, for: p.id)
            }
        }.resume()
    }

    private func loadImage(_ url: URL, for id: String) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self, let data, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async { self.artwork[id] = img }
        }.resume()
    }
}

/// Starts a pinned playlist in Spotify (launching it first if needed).
enum SpotifyLauncher {
    private static let queue = DispatchQueue(label: "halonotch.spotify.launch")

    static func play(_ p: QuickPlaylist) {
        let id = p.id
        queue.async {
            let script = """
            if application "Spotify" is not running then
                tell application "Spotify" to launch
                delay 2
            end if
            tell application "Spotify" to play track "spotify:playlist:\(id)"
            """
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            if error != nil, let url = URL(string: "spotify:playlist:\(id)") {
                // Worst case: surface the playlist in Spotify for a manual play.
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }
    }
}

/// The chip row: one round cover per pinned playlist, plus a + chip that pins
/// whatever Spotify playlist link is on the clipboard. Right-click to remove.
struct QuickPlaylistsRow: View {
    @ObservedObject private var store = QuickPlaylistsStore.shared
    @State private var addRejected = false

    var chipSize: CGFloat = 26

    var body: some View {
        // Adaptive grid so a long collection wraps instead of clipping.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: chipSize, maximum: chipSize), spacing: 7)],
                  alignment: .leading, spacing: 7) {
            ForEach(store.playlists) { p in
                PlaylistChip(playlist: p, artwork: store.artwork[p.id], size: chipSize)
            }
            addChip
        }
    }

    private var addChip: some View {
        Button(action: attemptAdd) {
            Image(systemName: "plus")
                .font(.system(size: chipSize * 0.42, weight: .semibold))
                .foregroundStyle(addRejected ? Color.red : .white.opacity(0.55))
                .frame(width: chipSize, height: chipSize)
                .overlay(
                    Circle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                        .foregroundStyle(addRejected ? Color.red : .white.opacity(0.35))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Pin a playlist: in Spotify, ⋯ → Share → Copy link, then click +")
    }

    private func attemptAdd() {
        if store.addFromPasteboard() { return }
        // No playlist link on the clipboard — flash the chip red as a nudge.
        withAnimation(.easeIn(duration: 0.12)) { addRejected = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            withAnimation(.easeOut(duration: 0.4)) { addRejected = false }
        }
    }
}

private struct PlaylistChip: View {
    let playlist: QuickPlaylist
    let artwork: NSImage?
    let size: CGFloat

    @State private var hovering = false

    var body: some View {
        Button(action: { SpotifyLauncher.play(playlist) }) {
            cover
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(hovering ? 0.7 : 0.25), lineWidth: 1))
                .scaleEffect(hovering ? 1.12 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h }
        }
        .help("Play “\(playlist.name)” on Spotify")
        .contextMenu {
            Button("Remove “\(playlist.name)”") { QuickPlaylistsStore.shared.remove(playlist) }
        }
    }

    @ViewBuilder private var cover: some View {
        if let artwork {
            Image(nsImage: artwork).resizable().scaledToFill()
        } else {
            Circle().fill(.white.opacity(0.12))
                .overlay(Image(systemName: "music.note.list")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.white.opacity(0.65)))
        }
    }
}
