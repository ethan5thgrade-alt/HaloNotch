import SwiftUI

/// "Claude buddy": the little pixel Claude critter, the spinning star, and a
/// rotating Claude Code status word, shown on the left of the notch.
struct ClaudeBuddyCompact: View {
    var height: CGFloat

    /// Width of the left flank the buddy lives in (also its click target).
    static let flankWidth: CGFloat = 170

    /// Claude's orange.
    static let orange = Color(red: 0.851, green: 0.467, blue: 0.341)

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12)) { tl in
            ClaudeBuddyRow(t: tl.date.timeIntervalSinceReferenceDate, height: height)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One frame of the buddy at time `t`.
struct ClaudeBuddyRow: View {
    var t: Double
    var height: CGFloat

    /// The star glyph frames Claude Code's spinner cycles through.
    private static let starFrames = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"]
    /// How long each word stays up.
    static let wordSeconds = 3.2

    var body: some View {
        // Fixed positions: critter, then star, then the word starting at the
        // same x every time. Only the word's right end moves.
        HStack(spacing: 0) {
            PixelClaude(t: t)
                .frame(width: 20, height: height - 12)
            Text(Self.starFrames[Int(t / 0.12) % Self.starFrames.count])
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ClaudeBuddyCompact.orange)
                .frame(width: 14)
                .padding(.leading, 6)
            Text(ClaudeVerbs.word(at: t, every: Self.wordSeconds) + "…")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(ClaudeBuddyCompact.orange)
                .lineLimit(1)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The pixel critter, drawn from a grid. Bobs and shuffles its legs, and
/// blinks every few seconds.
struct PixelClaude: View {
    var t: Double

    //  X = body, . = empty, o = eye
    private static let body: [String] = [
        ".XXXXXXX.",
        ".XoXXXoX.",
        "XXXXXXXXX",
        ".XXXXXXX.",
    ]
    private static let legsA = ".X.X.X.X."
    private static let legsB = "X.X...X.X"

    var body: some View {
        Canvas { ctx, size in
            let cols = 9.0, rows = 6.0   // 4 body rows + 1 leg row + 1 row of bob room
            let px = min(size.width / cols, size.height / rows)
            let w = px * cols
            let ox = (size.width - w) / 2
            let step = Int(t / 0.24)
            let bob = step % 2 == 0 ? 0.0 : px * 0.5
            let oy = (size.height - px * rows) / 2 + px * 0.5 - bob
            let blink = (t.truncatingRemainder(dividingBy: 4.0)) < 0.14
            let orange = ClaudeBuddyCompact.orange

            func cell(_ c: Int, _ r: Int, _ color: Color) {
                let rect = CGRect(x: ox + Double(c) * px, y: oy + Double(r) * px,
                                  width: px + 0.3, height: px + 0.3)
                ctx.fill(Path(rect), with: .color(color))
            }
            for (r, line) in Self.body.enumerated() {
                for (c, ch) in line.enumerated() {
                    switch ch {
                    case "X": cell(c, r, orange)
                    case "o": cell(c, r, blink ? orange : .black)
                    default: break
                    }
                }
            }
            let legs = step % 2 == 0 ? Self.legsA : Self.legsB
            for (c, ch) in legs.enumerated() where ch == "X" {
                cell(c, Self.body.count, orange)
            }
        }
    }
}

/// Claude Code's spinner words (pulled from the installed CLI).
enum ClaudeVerbs {
    static func word(at t: Double, every seconds: Double) -> String {
        // Deterministic shuffle so it doesn't march alphabetically.
        let i = Int(t / seconds)
        let idx = (i &* 7919 &+ 13) % all.count
        return all[(idx + all.count) % all.count]
    }

    static let all: [String] = [
        "Accomplishing", "Actioning", "Actualizing", "Architecting", "Baking", "Beaming", "Beboppin'", "Befuddling",
        "Billowing", "Blanching", "Bloviating", "Boogieing", "Boondoggling", "Booping", "Bootstrapping", "Brewing",
        "Bunning", "Burrowing", "Calculating", "Canoodling", "Caramelizing", "Cascading", "Catapulting", "Cerebrating",
        "Channeling", "Choreographing", "Churning", "Clauding", "Coalescing", "Cogitating", "Combobulating", "Composing",
        "Computing", "Concocting", "Considering", "Contemplating", "Cooking", "Crafting", "Creating", "Crunching",
        "Crystallizing", "Cultivating", "Deciphering", "Deliberating", "Determining", "Dilly-dallying", "Discombobulating", "Doing",
        "Doodling", "Drizzling", "Ebbing", "Effecting", "Elucidating", "Embellishing", "Enchanting", "Envisioning",
        "Fermenting", "Fiddle-faddling", "Finagling", "Flambéing", "Flibbertigibbeting", "Flowing", "Flummoxing", "Fluttering",
        "Forging", "Forming", "Frolicking", "Frosting", "Gallivanting", "Galloping", "Garnishing", "Generating",
        "Gesticulating", "Germinating", "Gitifying", "Grooving", "Gusting", "Harmonizing", "Hashing", "Hatching",
        "Herding", "Honking", "Hullaballooing", "Hyperspacing", "Ideating", "Imagining", "Improvising", "Incubating",
        "Inferring", "Infusing", "Ionizing", "Jitterbugging", "Julienning", "Kneading", "Leavening", "Levitating",
        "Lollygagging", "Manifesting", "Marinating", "Meandering", "Metamorphosing", "Misting", "Moonwalking", "Moseying",
        "Mulling", "Mustering", "Musing", "Nebulizing", "Nesting", "Newspapering", "Noodling", "Nucleating",
        "Orbiting", "Orchestrating", "Osmosing", "Perambulating", "Percolating", "Perusing", "Philosophising", "Photosynthesizing",
        "Pollinating", "Pondering", "Pontificating", "Pouncing", "Precipitating", "Prestidigitating", "Processing", "Proofing",
        "Propagating", "Puttering", "Puzzling", "Quantumizing", "Razzle-dazzling", "Razzmatazzing", "Recombobulating", "Reticulating",
        "Roosting", "Ruminating", "Sautéing", "Scampering", "Schlepping", "Scurrying", "Seasoning", "Shenaniganing",
        "Shimmying", "Simmering", "Skedaddling", "Sketching", "Slithering", "Smooshing", "Sock-hopping", "Spelunking",
        "Spinning", "Sprouting", "Stewing", "Sublimating", "Swirling", "Swooping", "Symbioting", "Synthesizing",
        "Tempering", "Thinking", "Thundering", "Tinkering", "Tomfoolering", "Topsy-turvying", "Transfiguring", "Transmuting",
        "Twisting", "Undulating", "Unfurling", "Unravelling", "Vibing", "Waddling", "Wandering", "Warping",
        "Whatchamacalliting", "Whirlpooling", "Whirring", "Whisking", "Wibbling", "Working", "Wrangling", "Zesting",
        "Zigzagging",
    ]
}
