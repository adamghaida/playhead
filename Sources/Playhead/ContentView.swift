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
        .onChange(of: model.panel) { wake() }
        .onChange(of: model.trimming) { wake() }
    }

    // MARK: Layers

    private var stage: some View {
        ZStack {
            if model.hasVideo { PlayerSurface(model: model) } else { Theme.base }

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
                LinearGradient(colors: [.black.opacity(model.hasVideo ? 0.6 : 0), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 70)
                    .overlay(alignment: .top) {
                        HStack(spacing: 8) {
                            Text(model.title).font(Theme.display(15)).lineLimit(1)
                            if model.queue.count > 1 {
                                Text("\(model.index + 1) of \(model.queue.count)").font(Theme.mono(11)).opacity(0.6)
                            }
                            if model.isPlaying, model.liveRate != model.speed, model.liveRate != 0 {
                                Text(speedLabel(model.liveRate)).font(Theme.mono(11, .semibold)).opacity(0.8)
                            }
                        }
                        .foregroundStyle(model.hasVideo ? Color.white : Theme.ink)
                        .padding(.top, 8)
                        .padding(.horizontal, 90)
                    }
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(model.hasVideo ? 0.5 : 0)], startPoint: .top, endPoint: .bottom)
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
            Text(model.loadingNote)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.7))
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
                        Theme.ink.opacity(0.08)
                        Image(systemName: "waveform").font(.system(size: 40, weight: .regular)).foregroundStyle(Theme.ink.opacity(0.7))
                    }
                }
            }
            .frame(width: 132, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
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
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(played ? Theme.accent : Theme.ink.opacity(0.22)))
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
            LinearGradient(colors: [Theme.base, Theme.base2], startPoint: .top, endPoint: .bottom)

            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Playhead")
                        .font(Theme.display(76))
                        .tracking(Theme.palette.tracking)
                        .foregroundStyle(Theme.ink)
                    Text("Drop a file anywhere in this window to play it.")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.ink.opacity(0.65))
                        .padding(.top, 2)

                    if let error = model.errorMessage {
                        Text(error)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 14)
                    }

                    VStack(spacing: 0) {
                        ActionRow(title: "Open file…", shortcut: "⌘O") { model.openPanel() }
                        ActionRow(title: "Open link…", shortcut: "⌘U") { model.openURLPrompt() }
                        ActionRow(title: "Record screen", shortcut: "⌃⌘N") { rec.beginScreen() }
                        ActionRow(title: "Record camera", shortcut: "⌥⌘N") { rec.beginCamera() }
                        ActionRow(title: "Record audio", shortcut: "⌃⌥⌘N") { rec.beginAudio() }
                    }
                    .frame(maxWidth: 340)
                    .padding(.top, 30)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 0) {
                    if !model.recents.isEmpty {
                        HStack {
                            Caption("Recently played")
                            Spacer()
                            Button("Clear") { model.clearRecents() }
                                .buttonStyle(.plain)
                                .font(.system(size: 12)).foregroundStyle(Theme.ink.opacity(0.4))
                        }
                        .padding(.bottom, 6)
                        ForEach(model.recents.prefix(6), id: \.self) { url in RecentRow(url: url) }
                    }
                    Spacer(minLength: 0)
                    ThemeSwatches()
                }
                .frame(width: 230)
                .padding(.top, 22)
            }
            .padding(.horizontal, 48)
            .padding(.top, 64)
            .padding(.bottom, 34)
            .frame(maxWidth: 1000, maxHeight: 620)
        }
    }
}

struct ActionRow: View {
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(hover ? Theme.accent : Theme.ink)
                    Spacer()
                    Text(shortcut).font(.system(size: 13)).foregroundStyle(Theme.ink.opacity(0.4))
                }
                .padding(.vertical, 11)
                Rectangle().fill(Theme.ink.opacity(0.14)).frame(height: 1)
            }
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
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .foregroundStyle(hover ? Theme.accent : Theme.ink)
                Spacer()
                Text(url.pathExtension.lowercased()).font(.system(size: 12)).foregroundStyle(Theme.ink.opacity(0.4))
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct ThemeSwatches: View {
    @Bindable var store = ThemeStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption("Theme: \(store.palette.name)")
            HStack(spacing: 8) {
                ForEach(ThemeStore.all) { p in
                    Button { withAnimation(.easeInOut(duration: 0.25)) { store.paletteID = p.id } } label: {
                        ZStack {
                            Circle().fill(p.base)
                            Circle().fill(p.accent).frame(width: 9, height: 9)
                            Circle().strokeBorder(Theme.ink.opacity(p.id == store.paletteID ? 0.9 : 0.25),
                                                  lineWidth: p.id == store.paletteID ? 2 : 1)
                        }
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(p.name)
                }
            }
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
                Text(panel == .inspector ? "Inspector" : panel == .queue ? "Queue" : "Adjust")
                    .font(Theme.display(20)).foregroundStyle(Theme.ink)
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
                Text("Now").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink.opacity(0.5))
                row("Position", String(format: "%.3f s", model.currentTime))
                if model.hasVideo { row("Frame", "\(Int((model.currentTime * model.fps).rounded()))") }
                row("Rate", speedLabel(model.liveRate))
                row("Buffered", timecode(model.buffered))
            }
            ForEach(model.info?.sections ?? []) { section in
                VStack(alignment: .leading, spacing: 5) {
                    Text(section.id).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink.opacity(0.5)).padding(.top, 2)
                    ForEach(Array(section.rows.enumerated()), id: \.offset) { _, r in row(r.0, r.1) }
                }
            }
            if model.info == nil { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key).font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.45)).frame(width: 82, alignment: .leading)
            Text(value).font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.92)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var queue: some View {
        VStack(spacing: 2) {
            ForEach(Array(model.queue.enumerated()), id: \.offset) { i, url in
                HStack(spacing: 8) {
                    Image(systemName: i == model.index ? "play.fill" : "circle.fill")
                        .font(.system(size: i == model.index ? 9 : 4))
                        .foregroundStyle(i == model.index ? Theme.accent : Theme.ink.opacity(0.3))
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
                .background(Theme.ink.opacity(i == model.index ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { model.playIndex(i) }
            }
            Text("Hold ⌥ while dropping files to add them here")
                .font(.system(size: 10)).foregroundStyle(Theme.ink.opacity(0.35)).padding(.top, 8)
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
                Text("Adjustments are baked into exports.").font(.system(size: 10)).foregroundStyle(Theme.ink.opacity(0.4))
                Spacer()
                Button("Reset") { model.resetAdjustments() }
                    .buttonStyle(.plain).font(Theme.mono(11, .semibold))
                    .foregroundStyle(model.hasAdjustments ? Theme.accent : Theme.ink.opacity(0.3))
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(label).font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.55))
            }
            MiniSlider(value: value, range: range, tint: Theme.accent)
        }
    }
}
