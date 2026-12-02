import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model = PlayerModel.shared
    let rec = Recorder.shared

    @State private var chrome = true
    @State private var overControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var dropTargeted = false

    var body: some View {
        ZStack {
            Color.black

            if rec.mode != .idle {
                RecorderView()
            } else if model.hasMedia {
                stage
                chromeLayer
            } else {
                WelcomeView()
            }

            if model.isLoading { loading }
            toast

            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.06))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .background(WindowAccessor { model.attach(window: $0) })
        .onContinuousHover { phase in
            if case .active = phase { wake() }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
        .sheet(isPresented: $model.showExport) { ExportView() }
        .onChange(of: model.isPlaying) { wake() }
        .onChange(of: model.activity) { wake() }
        .onChange(of: model.hasMedia) { wake() }
    }

    // MARK: Layers

    private var stage: some View {
        ZStack {
            if model.hasVideo { PlayerSurface(model: model) }

            Color.clear
                .contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded { model.toggleFullscreen() })
                .simultaneousGesture(TapGesture().onEnded { model.togglePlay() })

            if !model.hasVideo { AudioStage(model: model) }

            if let cue = model.cueText {
                VStack {
                    Spacer()
                    Text(cue)
                        .font(.system(size: 24, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.white)
                        .shadow(color: .black, radius: 2, y: 1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.bottom, chrome ? 130 : 40)
                        .padding(.horizontal, 40)
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.2), value: chrome)
            }
        }
    }

    private var chromeLayer: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 70)
                    .overlay(alignment: .top) {
                        HStack(spacing: 8) {
                            Text(model.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            if model.queue.count > 1 {
                                Text("\(model.index + 1)/\(model.queue.count)")
                                    .font(Theme.mono(10)).foregroundStyle(Color.white.opacity(0.5))
                            }
                            if model.isPlaying, model.liveRate != model.speed, model.liveRate != 0 {
                                Text(speedLabel(model.liveRate)).font(Theme.mono(10, .bold)).foregroundStyle(Theme.accent)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.horizontal, 90)
                    }
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 150)
            }
            .allowsHitTesting(false)

            if let panel = model.panel {
                HStack {
                    Spacer()
                    SidePanelView(model: model, panel: panel)
                        .padding(.top, 40)
                        .padding(.trailing, 14)
                        .padding(.bottom, 128)
                        .onHover { overControls = $0 }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            VStack {
                Spacer()
                ControlBar(model: model)
                    .onHover { overControls = $0 }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            }
        }
        .opacity(chrome ? 1 : 0)
        .allowsHitTesting(chrome)
    }

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large).tint(Theme.accent)
            Text(model.loadingNote.uppercased())
                .font(Theme.mono(10, .semibold)).tracking(1.5)
                .foregroundStyle(Color.white.opacity(0.6))
        }
        .padding(26)
        .panel()
    }

    private var toast: some View {
        VStack {
            if let message = model.toast {
                Text(message)
                    .font(Theme.mono(12, .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .panel(radius: 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .padding(.top, 44)
            }
            Spacer()
        }
        .animation(.easeOut(duration: 0.16), value: model.toast)
        .allowsHitTesting(false)
    }

    // MARK: Behaviour

    private func wake() {
        if !chrome {
            withAnimation(.easeOut(duration: 0.15)) { chrome = true }
            model.setTitlebar(visible: true)
        }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            let idle = model.hasMedia && model.hasVideo && model.isPlaying && !overControls
                && !model.trimming && model.panel == nil && rec.mode == .idle && !model.showExport
            if idle {
                withAnimation(.easeIn(duration: 0.4)) { chrome = false }
                model.setTitlebar(visible: false)
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let box = URLBox()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = box.urls
            let enqueue = NSEvent.modifierFlags.contains(.option)
            Task { @MainActor in PlayerModel.shared.open(urls, enqueue: enqueue) }
        }
        return true
    }
}

private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func add(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
}

// MARK: - Audio

struct AudioStage: View {
    let model: PlayerModel

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Group {
                if let art = model.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(white: 0.16), Color(white: 0.07)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: "waveform").font(.system(size: 44, weight: .medium)).foregroundStyle(Theme.accent)
                    }
                }
            }
            .frame(width: 132, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
            .allowsHitTesting(false)

            Waveform(model: model)
                .frame(height: 76)
                .padding(.horizontal, 40)
            Spacer().frame(height: 128)
        }
    }
}

struct Waveform: View {
    let model: PlayerModel

    var body: some View {
        GeometryReader { geo in
            let samples = model.waveform.isEmpty ? [Float](repeating: 0.04, count: 120) : model.waveform
            let progress = model.duration > 0 ? model.currentTime / model.duration : 0
            Canvas { ctx, size in
                let step = size.width / CGFloat(samples.count)
                for (i, s) in samples.enumerated() {
                    let h = max(2, CGFloat(s) * size.height)
                    let rect = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: max(1, step - 1.5), height: h)
                    let played = Double(i) / Double(samples.count) < progress
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(played ? Theme.accent : Color.white.opacity(0.22)))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                model.seek(to: Double(min(1, max(0, g.location.x / geo.size.width))) * model.duration)
            })
        }
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    let model = PlayerModel.shared
    let rec = Recorder.shared

    var body: some View {
        ZStack {
            GridBackdrop()
            VStack(spacing: 22) {
                Spacer(minLength: 30)
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1))
                        Image(systemName: "play.fill").font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.accent)
                            .shadow(color: Theme.accent.opacity(0.8), radius: 12)
                    }
                    .frame(width: 76, height: 76)

                    Text("Drop anything to play").font(.system(size: 24, weight: .semibold))
                    Text("Video, audio, MKV, WebM, streams — or record something new.")
                        .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.5))
                }

                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.amber)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Theme.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: 460)
                }

                HStack(spacing: 10) {
                    PillButton(title: "Open File", symbol: "folder.fill", prominent: true) { model.openPanel() }
                    PillButton(title: "Open URL", symbol: "link") { model.openURLPrompt() }
                }

                HStack(spacing: 10) {
                    actionCard("Screen", "record.circle", "⌃⌘N") { rec.beginScreen() }
                    actionCard("Camera", "video.fill", "⌥⌘N") { rec.beginCamera() }
                    actionCard("Audio", "mic.fill", "⌃⌥⌘N") { rec.beginAudio() }
                }

                if !model.recents.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Caption("Recent")
                            Spacer()
                            Button("Clear") { model.clearRecents() }
                                .buttonStyle(.plain)
                                .font(Theme.mono(10)).foregroundStyle(Color.white.opacity(0.35))
                        }
                        .padding(.horizontal, 10)
                        ForEach(model.recents.prefix(5), id: \.self) { url in RecentRow(url: url) }
                    }
                    .frame(maxWidth: 420)
                }
                Spacer(minLength: 20)
                Text("SPACE play · ←/→ seek · J K L shuttle · T trim · ⌘E export · ⌘I inspector")
                    .font(Theme.mono(10)).foregroundStyle(Color.white.opacity(0.28))
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 30)
        }
    }

    private func actionCard(_ title: String, _ symbol: String, _ shortcut: String, action: @escaping () -> Void) -> some View {
        HoverCard(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.record)
                Text("Record \(title)").font(.system(size: 12, weight: .semibold))
                Text(shortcut).font(Theme.mono(10)).foregroundStyle(Color.white.opacity(0.4))
            }
            .frame(width: 128, height: 82)
        }
    }
}

struct HoverCard<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content
                .background(Color.white.opacity(hover ? 0.1 : 0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(hover ? 0.22 : 0.08), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct RecentRow: View {
    let url: URL
    @State private var hover = false

    var body: some View {
        Button { PlayerModel.shared.open([url]) } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.circle.fill").foregroundStyle(hover ? Theme.accent : Color.white.opacity(0.35))
                Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                Text(url.pathExtension.uppercased()).font(Theme.mono(9, .semibold)).foregroundStyle(Color.white.opacity(0.35))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.white.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct GridBackdrop: View {
    var body: some View {
        ZStack {
            Color(white: 0.035)
            Canvas { ctx, size in
                let spacing: CGFloat = 32
                var path = Path()
                var x: CGFloat = 0
                while x < size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += spacing }
                var y: CGFloat = 0
                while y < size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += spacing }
                ctx.stroke(path, with: .color(Color.white.opacity(0.035)), lineWidth: 1)
            }
            RadialGradient(colors: [Theme.accent.opacity(0.1), .clear], center: .center, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [.clear, .black.opacity(0.7)], center: .center, startRadius: 200, endRadius: 800)
        }
    }
}

// MARK: - Side panels

struct SidePanelView: View {
    @Bindable var model: PlayerModel
    let panel: SidePanel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Caption(panel == .inspector ? "Inspector" : panel == .queue ? "Queue" : "Adjust")
                Spacer()
                IconButton(symbol: "xmark", size: 10, help: "Close") { model.toggle(panel) }
                    .frame(width: 20, height: 20)
            }
            ScrollView {
                switch panel {
                case .inspector: inspector
                case .queue: queue
                case .adjust: adjust
                }
            }
            .scrollIndicators(.never)
        }
        .padding(14)
        .frame(width: 290)
        .panel()
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("LIVE").font(Theme.mono(10, .bold)).foregroundStyle(Theme.accent)
                row("Position", String(format: "%.3f s", model.currentTime))
                if model.hasVideo { row("Frame", "\(Int((model.currentTime * model.fps).rounded()))") }
                row("Rate", speedLabel(model.liveRate))
                row("Buffered", timecode(model.buffered))
            }
            ForEach(model.info?.sections ?? []) { section in
                VStack(alignment: .leading, spacing: 5) {
                    Text(section.id.uppercased()).font(Theme.mono(10, .bold)).foregroundStyle(Theme.accent)
                    ForEach(Array(section.rows.enumerated()), id: \.offset) { _, r in row(r.0, r.1) }
                }
            }
            if model.info == nil { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key).font(Theme.mono(11)).foregroundStyle(Color.white.opacity(0.45)).frame(width: 82, alignment: .leading)
            Text(value).font(Theme.mono(11)).foregroundStyle(Color.white.opacity(0.92)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var queue: some View {
        VStack(spacing: 2) {
            ForEach(Array(model.queue.enumerated()), id: \.offset) { i, url in
                HStack(spacing: 8) {
                    Image(systemName: i == model.index ? "play.fill" : "circle.fill")
                        .font(.system(size: i == model.index ? 9 : 4))
                        .foregroundStyle(i == model.index ? Theme.accent : Color.white.opacity(0.3))
                        .frame(width: 12)
                    Text(url.isFileURL ? url.deletingPathExtension().lastPathComponent : url.absoluteString)
                        .font(.system(size: 12, weight: i == model.index ? .semibold : .regular)).lineLimit(1)
                    Spacer()
                    if i != model.index {
                        IconButton(symbol: "minus.circle", size: 11, help: "Remove") { model.removeFromQueue(i) }
                            .frame(width: 20, height: 20)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Color.white.opacity(i == model.index ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { model.playIndex(i) }
            }
            Text("Hold ⌥ while dropping files to add them here")
                .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.35)).padding(.top, 8)
        }
    }

    private var adjust: some View {
        VStack(alignment: .leading, spacing: 14) {
            slider("Brightness", $model.brightness, -0.5...0.5, String(format: "%+.2f", model.brightness))
            slider("Contrast", $model.contrast, 0.5...1.5, String(format: "%.2f", model.contrast))
            slider("Saturation", $model.saturation, 0...2, String(format: "%.2f", model.saturation))
            HStack(spacing: 8) {
                PillButton(title: "Left", symbol: "rotate.left") { model.rotate(clockwise: false) }
                PillButton(title: "Right", symbol: "rotate.right") { model.rotate(clockwise: true) }
                PillButton(title: "Flip", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flipped.toggle() }
            }
            HStack {
                Text("Adjustments are baked into exports.").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.4))
                Spacer()
                Button("Reset") { model.resetAdjustments() }
                    .buttonStyle(.plain).font(Theme.mono(11, .semibold))
                    .foregroundStyle(model.hasAdjustments ? Theme.accent : Color.white.opacity(0.3))
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(label).font(Theme.mono(11)).foregroundStyle(Color.white.opacity(0.55))
            }
            MiniSlider(value: value, range: range, tint: Theme.accent)
        }
    }
}
