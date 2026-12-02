import SwiftUI
import AppKit

enum Theme {
    static let accent = Color(red: 0.33, green: 1.0, blue: 0.76)
    static let amber = Color(red: 1.0, green: 0.76, blue: 0.2)
    static let record = Color(red: 1.0, green: 0.25, blue: 0.3)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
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
    func panel(radius: CGFloat = 16) -> some View {
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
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
                .foregroundStyle(active ? Theme.accent : Color.white.opacity(hover ? 1 : 0.8))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(hover ? 0.12 : 0)))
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
                Capsule().fill(Color.white.opacity(0.18)).frame(height: 4)
                Capsule().fill(tint).frame(width: max(0, geo.size.width * frac), height: 4)
                Circle().fill(Color.white).frame(width: 10, height: 10)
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

/// Small caps section label.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(Theme.mono(10, .semibold))
            .tracking(1.5)
            .foregroundStyle(Color.white.opacity(0.45))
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
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(prominent ? tint.opacity(hover ? 1 : 0.9) : Color.white.opacity(hover ? 0.2 : 0.1))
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
