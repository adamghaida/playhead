import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// One look: a palette plus the typeface used for titles.
struct Palette: Identifiable, Equatable {
    let id: String
    let name: String
    let base: Color       // window background, top
    let base2: Color      // window background, bottom
    let panel: Color      // tint of floating chrome
    let ink: Color        // text and icons
    let accent: Color     // progress, selection
    let onAccent: Color   // text on an accent fill
    let mark: Color       // trim handles, warnings
    let isLight: Bool
    let displayFont: String
    let tracking: CGFloat
}

@Observable
final class ThemeStore: @unchecked Sendable {
    static let shared = ThemeStore()

    static let all: [Palette] = [
        Palette(id: "marais", name: "Marais",
                base: Color(hex: 0x4A1C2C), base2: Color(hex: 0x32101D), panel: Color(hex: 0x3A1522),
                ink: Color(hex: 0xFBEDE8), accent: Color(hex: 0xF6B5C3), onAccent: Color(hex: 0x3A1522),
                mark: Color(hex: 0xEBCB7A), isLight: false, displayFont: "Didot", tracking: -1),
        Palette(id: "brera", name: "Brera",
                base: Color(hex: 0x14463A), base2: Color(hex: 0x0C3229), panel: Color(hex: 0x0F392F),
                ink: Color(hex: 0xF3ECDC), accent: Color(hex: 0xE2B34C), onAccent: Color(hex: 0x0C3229),
                mark: Color(hex: 0xF08A5D), isLight: false, displayFont: "BodoniSvtyTwoITCTT-Book", tracking: -0.5),
        Palette(id: "shibuya", name: "Shibuya",
                base: Color(hex: 0x1F2FD0), base2: Color(hex: 0x1622A6), panel: Color(hex: 0x1420A0),
                ink: Color(hex: 0xFFFFFF), accent: Color(hex: 0xFFE84A), onAccent: Color(hex: 0x10187A),
                mark: Color(hex: 0xFF8FB0), isLight: false, displayFont: "Futura-Bold", tracking: -2),
        Palette(id: "vesterbro", name: "Vesterbro",
                base: Color(hex: 0xE4E7EA), base2: Color(hex: 0xD3D8DD), panel: Color(hex: 0xF3F5F6),
                ink: Color(hex: 0x14181C), accent: Color(hex: 0xD92B2B), onAccent: Color(hex: 0xFFFFFF),
                mark: Color(hex: 0x1D3FCC), isLight: true, displayFont: "AvenirNext-DemiBold", tracking: -2),
        Palette(id: "tribeca", name: "Tribeca",
                base: Color(hex: 0x000000), base2: Color(hex: 0x000000), panel: Color(hex: 0x1D1D1F),
                ink: Color(hex: 0xFFFFFF), accent: Color(hex: 0xFFFFFF), onAccent: Color(hex: 0x000000),
                mark: Color(hex: 0xFFD23F), isLight: false, displayFont: "HelveticaNeue-Bold", tracking: -3),
    ]

    var paletteID: String {
        didSet { UserDefaults.standard.set(paletteID, forKey: "theme") }
    }

    var palette: Palette { Self.all.first { $0.id == paletteID } ?? Self.all[0] }

    private init() {
        paletteID = UserDefaults.standard.string(forKey: "theme") ?? Self.all[0].id
    }
}

/// Shorthand for the current theme. Reading these inside a view body tracks theme changes.
enum Theme {
    static var palette: Palette { ThemeStore.shared.palette }
    static var base: Color { palette.base }
    static var base2: Color { palette.base2 }
    static var panel: Color { palette.panel }
    static var ink: Color { palette.ink }
    static var accent: Color { palette.accent }
    static var onAccent: Color { palette.onAccent }
    static var amber: Color { palette.mark }
    static var scheme: ColorScheme { palette.isLight ? .light : .dark }
    static let record = Color(hex: 0xF0353F)

    /// Title typeface of the current theme.
    static func display(_ size: CGFloat) -> Font { .custom(palette.displayFont, size: size) }

    /// Interface text with fixed-width digits, for timecodes and readouts.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
}

/// Where recordings, snapshots and converted files live.
enum Storage {
    static var outputDir: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        let dir = movies.appendingPathComponent("Playhead", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var cacheDir: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Playhead", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func stampedURL(_ prefix: String, ext: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return outputDir.appendingPathComponent("\(prefix) \(f.string(from: Date())).\(ext)")
    }
}

struct PlayheadError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func timecode(_ seconds: Double, forceHours: Bool = false) -> String {
    guard seconds.isFinite else { return "--:--" }
    let t = Int(max(0, seconds).rounded(.down))
    let h = t / 3600, m = (t % 3600) / 60, s = t % 60
    return (h > 0 || forceHours)
        ? String(format: "%d:%02d:%02d", h, m, s)
        : String(format: "%02d:%02d", m, s)
}

func speedLabel(_ rate: Float) -> String {
    let s = String(format: "%.2f", rate)
        .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    return "\(s)×"
}

extension View {
    /// Floating dark glass panel used for every piece of chrome.
    func panel(radius: CGFloat = 12) -> some View {
        self
            .background(Theme.panel.opacity(0.78), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 14
    var active = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Theme.accent : Theme.ink.opacity(hover ? 1 : 0.8))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.ink.opacity(hover ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct MiniSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var tint: Color = .white

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let frac = CGFloat((value - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.18)).frame(height: 4)
                Capsule().fill(tint).frame(width: max(0, geo.size.width * frac), height: 4)
                Circle().fill(Theme.ink).frame(width: 10, height: 10)
                    .offset(x: (geo.size.width - 10) * frac)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = Double(min(1, max(0, g.location.x / geo.size.width)))
                value = range.lowerBound + f * span
            })
        }
        .frame(height: 16)
    }
}

/// Quiet secondary label.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.ink.opacity(0.55))
    }
}

struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    var tint: Color = Theme.accent
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(prominent ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(prominent ? tint.opacity(hover ? 0.88 : 1) : Theme.ink.opacity(hover ? 0.18 : 0.1))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
