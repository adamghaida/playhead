import SwiftUI
import AVKit

// MARK: - Video surface

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerSurface: NSViewRepresentable {
    let model: PlayerModel

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.playerLayer.player = model.player
        if AVPictureInPictureController.isPictureInPictureSupported() {
            model.pip = AVPictureInPictureController(playerLayer: view.playerLayer)
        }
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {}
}

struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.player = PlayerModel.shared.player
        return v
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(NSColor(Theme.ink).withAlphaComponent(0.8), for: .normal)
        nsView.setRoutePickerButtonColor(NSColor(Theme.accent), for: .active)
    }
}

// MARK: - Timeline

struct Scrubber: View {
    let model: PlayerModel

    private enum Target { case playhead, trimIn, trimOut }

    @State private var hoverX: CGFloat?
    @State private var thumb: CGImage?
    @State private var target: Target?
    @State private var dragX: CGFloat?
    @State private var wanted: Double?
    @State private var loading = false

    private let bubbleWidth: CGFloat = 232

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let d = max(model.duration, 0.001)
            let x = { (t: Double) in CGFloat(min(1, max(0, t / d))) * w }
            let active = hoverX != nil || target != nil
            let h: CGFloat = active ? 6 : 4

            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.16)).frame(height: h)
                Capsule().fill(Theme.ink.opacity(0.2)).frame(width: x(model.buffered), height: h)
                Capsule().fill(Theme.accent).frame(width: x(model.currentTime), height: h)

                if let a = model.loopA {
                    let end = model.loopB ?? a
                    Rectangle().fill(Theme.ink.opacity(0.35)).frame(width: max(2, x(end) - x(a)), height: 12)
                        .offset(x: x(a)).allowsHitTesting(false)
                }

                if model.trimming {
                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: x(model.trimIn), height: 8)
                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: w - x(model.trimOut), height: 8).offset(x: x(model.trimOut))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Theme.amber, lineWidth: 2)
                        .frame(width: max(12, x(model.trimOut) - x(model.trimIn) + 12), height: 20)
                        .offset(x: x(model.trimIn) - 6)
                    ForEach([model.trimIn, model.trimOut], id: \.self) { t in
                        RoundedRectangle(cornerRadius: 2).fill(Theme.amber).frame(width: 6, height: 20).offset(x: x(t) - 3)
                    }
                }

                if let hx = hoverX, target == nil {
                    Rectangle().fill(Theme.ink.opacity(0.6)).frame(width: 1, height: 14).offset(x: hx)
                }
                Circle().fill(Theme.accent).frame(width: 12, height: 12)
                    .offset(x: x(model.currentTime) - 6)
                    .opacity(active ? 1 : 0)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let t = Double(min(1, max(0, g.location.x / w))) * model.duration
                        dragX = min(max(0, g.location.x), w)
                        requestThumb(t)
                        if target == nil {
                            if model.trimming, abs(g.startLocation.x - x(model.trimIn)) < 9 { target = .trimIn }
                            else if model.trimming, abs(g.startLocation.x - x(model.trimOut)) < 9 { target = .trimOut }
                            else { target = .playhead }
                            model.beginScrub()
                        }
                        switch target {
                        case .trimIn: model.trimIn = min(t, model.trimOut - 0.1); model.seek(to: model.trimIn)
                        case .trimOut: model.trimOut = max(t, model.trimIn + 0.1); model.seek(to: model.trimOut)
                        default: model.seek(to: t)
                        }
                    }
                    .onEnded { _ in
                        if target == .playhead { model.endScrub() }
                        target = nil
                        dragX = nil
                        if hoverX == nil { wanted = nil; thumb = nil }
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hoverX = min(max(0, p.x), w)
                    requestThumb(Double(hoverX! / w) * model.duration)
                case .ended:
                    hoverX = nil
                    if dragX == nil { wanted = nil; thumb = nil }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let hx = dragX ?? hoverX, model.duration > 0 {
                    bubble(time: Double(hx / w) * model.duration)
                        .offset(x: min(max(0, hx - bubbleWidth / 2), max(0, w - bubbleWidth)), y: -28)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .frame(height: 22)
    }

    private func bubble(time: Double) -> some View {
        VStack(spacing: 4) {
            if model.canPeek {
                let size = model.naturalSize
                let width = bubbleWidth - 8
                let height = min(width, width * size.height / max(size.width, 1))
                ZStack {
                    Theme.ink.opacity(0.06)
                    if let thumb {
                        Image(decorative: thumb, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Text(timecode(time, forceHours: model.duration >= 3600))
                .font(Theme.mono(11, .semibold))
                .padding(.bottom, model.canPeek ? 2 : 0)
        }
        .padding(4)
        .frame(width: bubbleWidth)
        .panel(radius: 9)
    }

    private func requestThumb(_ time: Double) {
        // Latest wins: never cancel a frame in flight, just queue the newest position,
        // so the peek keeps refreshing while the pointer is moving.
        wanted = time
        guard !loading, model.canPeek else { return }
        loading = true
        Task {
            while let t = wanted {
                wanted = nil
                if let image = await model.thumbnail(at: t), hoverX != nil || dragX != nil { thumb = image }
            }
            loading = false
        }
    }
}

// MARK: - Control bar

struct ControlBar: View {
    @Bindable var model: PlayerModel

    var body: some View {
        VStack(spacing: 4) {
            if model.trimming { trimRow }

            HStack(spacing: 10) {
                Button { model.showFrames.toggle() } label: {
                    Text(leftLabel).font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.9))
                        .frame(minWidth: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help("Click to switch between time and frame number")

                Scrubber(model: model)

                Button { model.showRemaining.toggle() } label: {
                    Text(rightLabel).font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.55))
                        .frame(minWidth: 44, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .help("Click to switch between duration and time remaining")
            }

            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    IconButton(symbol: volumeSymbol, help: "Mute (M)") { model.toggleMute() }
                    MiniSlider(value: $model.volume, tint: model.muted ? Theme.ink.opacity(0.3) : .white)
                        .frame(width: 72)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 2) {
                    if model.queue.count > 1 {
                        IconButton(symbol: "backward.end.fill", size: 12, help: "Previous") { model.previous() }
                    }
                    IconButton(symbol: "gobackward.10", size: 15, help: "Back 10 seconds") { model.skip(-10) }
                    Button { model.togglePlay() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 42, height: 36)
                            .contentShape(Rectangle())
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                    .help("Play / Pause (Space)")
                    IconButton(symbol: "goforward.10", size: 15, help: "Forward 10 seconds") { model.skip(10) }
                    if model.queue.count > 1 {
                        IconButton(symbol: "forward.end.fill", size: 12, help: "Next") { model.next() }
                    }
                }

                HStack(spacing: 2) {
                    speedMenu
                    tracksMenu
                    AirPlayButton().frame(width: 28, height: 28).help("AirPlay")
                    IconButton(symbol: "scissors", active: model.trimming, help: "Trim (T)") { model.toggleTrim() }
                    moreMenu
                    IconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Full screen (F)") {
                        model.toggleFullscreen()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: 760)
        .panel(radius: 18)
    }

    private var leftLabel: String {
        model.showFrames
            ? "f\(Int((model.currentTime * model.fps).rounded()))"
            : timecode(model.currentTime, forceHours: model.duration >= 3600)
    }

    private var rightLabel: String {
        guard model.duration > 0 else { return "LIVE" }
        return model.showRemaining
            ? "−" + timecode(model.duration - model.currentTime, forceHours: model.duration >= 3600)
            : timecode(model.duration)
    }

    private var volumeSymbol: String {
        if model.muted || model.volume == 0 { return "speaker.slash.fill" }
        return model.volume < 0.34 ? "speaker.wave.1.fill" : model.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private var trimRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "scissors").foregroundStyle(Theme.amber)
            Text("\(timecode(model.trimIn)) – \(timecode(model.trimOut))")
                .font(Theme.mono(11, .semibold))
            Text(String(format: "%.1f s", model.trimOut - model.trimIn))
                .font(Theme.mono(11)).foregroundStyle(Theme.ink.opacity(0.5))
            Text("Drag the yellow handles, or press I and O")
                .font(.system(size: 11)).foregroundStyle(Theme.ink.opacity(0.45)).lineLimit(1)
            Spacer()
            PillButton(title: "Cancel") { model.trimming = false }
            PillButton(title: "Export clip", symbol: "square.and.arrow.up", prominent: true, tint: Theme.amber) {
                model.showExport = true
            }
        }
        .padding(.bottom, 4)
    }

    private var speedMenu: some View {
        Menu {
            ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4] as [Float], id: \.self) { s in
                Button { model.setSpeed(s) } label: {
                    if abs(model.speed - s) < 0.001 { Label(speedLabel(s), systemImage: "checkmark") } else { Text(speedLabel(s)) }
                }
            }
        } label: {
            Text(speedLabel(model.speed))
                .font(Theme.mono(12, .semibold))
                .foregroundStyle(model.speed == 1 ? Theme.ink.opacity(0.8) : Theme.accent)
                .frame(width: 44, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Playback speed ([ and ])")
    }

    private var tracksMenu: some View {
        Menu {
            Section("Subtitles") {
                Button { model.selectSubtitle(nil) } label: {
                    check("Off", model.selectedSubtitle == nil && model.externalSubtitleName == nil)
                }
                ForEach(model.subtitleOptions, id: \.self) { opt in
                    Button { model.selectSubtitle(opt) } label: { check(opt.displayName, model.selectedSubtitle == opt) }
                }
                if let name = model.externalSubtitleName { check(name, true) }
                Button("Add Subtitle File…") { model.chooseSubtitleFile() }
            }
            if model.audioOptions.count > 1 {
                Section("Audio") {
                    ForEach(model.audioOptions, id: \.self) { opt in
                        Button { model.selectAudio(opt) } label: { check(opt.displayName, model.selectedAudio == opt) }
                    }
                }
            }
        } label: {
            menuIcon("captions.bubble", active: model.selectedSubtitle != nil || model.externalSubtitleName != nil)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Subtitles and audio tracks")
    }

    private var moreMenu: some View {
        Menu {
            Button { model.toggle(.inspector) } label: { Label("Inspector", systemImage: "info.circle") }
            Button { model.toggle(.adjust) } label: { Label("Adjust Video", systemImage: "slider.horizontal.3") }
            Button { model.toggle(.queue) } label: { Label("Queue", systemImage: "list.bullet") }
            Divider()
            Button { model.togglePiP() } label: { Label("Picture in Picture", systemImage: "pip.enter") }
            Button { model.floatOnTop.toggle() } label: {
                Label(model.floatOnTop ? "Stop Floating on Top" : "Float on Top", systemImage: "pin")
            }
            Button { model.cycleLoop() } label: {
                Label(model.loopMode == .off ? "Loop" : model.loopMode == .one ? "Loop: This File" : "Loop: Queue", systemImage: "repeat")
            }
            Menu("Theme") {
                ForEach(ThemeStore.all) { p in
                    Button { ThemeStore.shared.paletteID = p.id } label: { check(p.name, Theme.palette.id == p.id) }
                }
            }
            Button { model.cycleABLoop() } label: {
                Label(model.loopA == nil ? "Set A–B Loop Start" : model.loopB == nil ? "Set A–B Loop End" : "Clear A–B Loop",
                      systemImage: "repeat.1")
            }
            Divider()
            Button { model.saveFrame() } label: { Label("Save Frame", systemImage: "camera") }
            Button { model.copyFrame() } label: { Label("Copy Frame", systemImage: "doc.on.doc") }
            Button { model.showExport = true } label: { Label("Export…", systemImage: "square.and.arrow.up") }
        } label: {
            menuIcon("ellipsis", active: model.loopMode != .off || model.loopB != nil || model.floatOnTop)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("More")
    }

    private func menuIcon(_ symbol: String, active: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(active ? Theme.accent : Theme.ink.opacity(0.8))
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func check(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}
