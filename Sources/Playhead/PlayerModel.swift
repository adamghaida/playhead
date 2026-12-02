import SwiftUI
import AVFoundation
import AVKit
import CoreImage

enum LoopMode: String { case off, one, all }
enum SidePanel { case inspector, queue, adjust }

@MainActor @Observable
final class PlayerModel {
    static let shared = PlayerModel()

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored let fx = FXState()
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var pip: AVPictureInPictureController?

    // Media
    var queue: [URL] = []
    var index = 0
    var currentURL: URL?
    var asset: AVAsset?
    var title = ""
    var hasMedia = false
    var hasVideo = false
    var isLoading = false
    var loadingNote = ""
    var errorMessage: String?
    var info: MediaInfo?
    var naturalSize = CGSize(width: 1280, height: 720)
    var fps = 30.0
    var waveform: [Float] = []
    var artwork: NSImage?
    var recents: [URL] = []

    // Transport
    var duration = 0.0
    var currentTime = 0.0
    var buffered = 0.0
    var isPlaying = false
    var liveRate: Float = 0
    var speed: Float = 1 {
        didSet {
            player.defaultRate = speed
            player.currentItem?.audioTimePitchAlgorithm = (speed > 2 || speed < 0.5) ? .spectral : .timeDomain
            if player.rate != 0 { player.rate = speed }
        }
    }
    var volume: Double = 1 {
        didSet {
            player.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    var muted = false { didSet { player.isMuted = muted } }
    var loopMode = LoopMode.off
    var loopA: Double?
    var loopB: Double?
    var showFrames = false
    var showRemaining = false

    // Trim
    var trimming = false
    var trimIn = 0.0
    var trimOut = 0.0

    // Video adjustments
    var brightness = 0.0 { didSet { fxChanged() } }
    var contrast = 1.0 { didSet { fxChanged() } }
    var saturation = 1.0 { didSet { fxChanged() } }
    var turns = 0 { didSet { fxChanged(); fitWindow() } }
    var flipped = false { didSet { fxChanged() } }

    // Tracks
    var audioOptions: [AVMediaSelectionOption] = []
    var subtitleOptions: [AVMediaSelectionOption] = []
    var selectedAudio: AVMediaSelectionOption?
    var selectedSubtitle: AVMediaSelectionOption?
    var cues: [SubtitleCue] = []
    var cueText: String?
    var externalSubtitleName: String?

    // UI
    var panel: SidePanel?
    var showExport = false
    var toast: String?
    var activity = 0   // bumps on keyboard activity so the chrome wakes up
    var floatOnTop = false { didSet { window?.level = floatOnTop ? .floating : .normal } }

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var converted = false
    @ObservationIgnored private var pendingSeek: (Double, Bool)?
    @ObservationIgnored private var seekInFlight = false
    @ObservationIgnored private var scrubWasPlaying = false
    @ObservationIgnored private var compTurns: Int?
    @ObservationIgnored private var thumbGenerator: AVAssetImageGenerator?
    @ObservationIgnored private var audioGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var legibleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var waveTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [Any] = []

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "volume") != nil { volume = defaults.double(forKey: "volume") }
        player.volume = Float(volume)
        recents = (defaults.stringArray(forKey: "recents") ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }

        let token = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            let t = time.seconds
            Task { @MainActor in self?.tick(t) }
        }
        observers.append(token)
        observers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.syncPlaying() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.itemEnded() }
        })
    }

    // MARK: Opening

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.message = "Choose video, audio or subtitle files"
        if p.runModal() == .OK { open(p.urls) }
    }

    func openURLPrompt() {
        let alert = NSAlert()
        alert.messageText = "Open URL"
        alert.informativeText = "Paste a link to a video, audio file or HLS stream (.m3u8)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "https://"
        if let clip = NSPasteboard.general.string(forType: .string), clip.hasPrefix("http") { field.stringValue = clip }
        alert.accessoryView = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let url = URL(string: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.hasPrefix("http") == true
        else { return }
        open([url])
    }

    func open(_ urls: [URL], enqueue: Bool = false) {
        let media = urls.filter { !Subtitles.isSubtitle($0) }
        if media.isEmpty {
            if hasMedia, let sub = urls.first(where: Subtitles.isSubtitle) { loadSubtitles(sub) }
            return
        }
        if enqueue && hasMedia {
            queue.append(contentsOf: media)
            flash("Added \(media.count) to queue")
            return
        }
        queue = media.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        index = 0
        let first = queue[0]
        Task { await load(first) }
    }

    func playIndex(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        let url = queue[i]
        Task { await load(url) }
    }

    func next() { if index + 1 < queue.count { playIndex(index + 1) } }

    func previous() {
        if currentTime > 3 || index == 0 { seek(to: 0) } else { playIndex(index - 1) }
    }

    func removeFromQueue(_ i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    func closeMedia() {
        saveResume()
        generation += 1
        player.replaceCurrentItem(with: nil)
        hasMedia = false
        asset = nil
        currentURL = nil
        queue = []
        title = ""
        panel = nil
        resetPerFileState()
        window?.title = "Playhead"
    }

    private func resetPerFileState() {
        duration = 0; currentTime = 0; buffered = 0
        loopA = nil; loopB = nil
        trimming = false
        info = nil; waveform = []; artwork = nil
        audioOptions = []; subtitleOptions = []; selectedAudio = nil; selectedSubtitle = nil
        cues = []; cueText = nil; externalSubtitleName = nil
        compTurns = nil
        waveTask?.cancel()
        if brightness != 0 { brightness = 0 }
        if contrast != 1 { contrast = 1 }
        if saturation != 1 { saturation = 1 }
        if turns != 0 { turns = 0 }
        if flipped { flipped = false }
    }

    func load(_ url: URL, autoplay: Bool = true) async {
        saveResume()
        generation += 1
        let gen = generation
        player.pause()
        errorMessage = nil
        isLoading = true
        loadingNote = "Opening"
        title = url.isFileURL ? url.deletingPathExtension().lastPathComponent : (url.host ?? url.absoluteString)
        resetPerFileState()

        do {
            var playURL = url
            var didConvert = false
            if url.isFileURL, FFmpeg.needsConversion(url) {
                loadingNote = "Converting with ffmpeg"
                playURL = try await FFmpeg.convert(url)
                didConvert = true
            }
            var asset = AVURLAsset(url: playURL)
            var playable = (try? await asset.load(.isPlayable)) ?? false
            if !playable, url.isFileURL, !didConvert, FFmpeg.path != nil {
                loadingNote = "Converting with ffmpeg"
                playURL = try await FFmpeg.convert(url)
                didConvert = true
                asset = AVURLAsset(url: playURL)
                playable = (try? await asset.load(.isPlayable)) ?? false
            }
            guard gen == generation else { return }
            guard playable else {
                throw PlayheadError(FFmpeg.path == nil
                    ? "This file can’t be played. Installing ffmpeg (brew install ffmpeg) unlocks MKV, WebM and more."
                    : "This file can’t be played.")
            }

            let seconds = ((try? await asset.load(.duration)) ?? .zero).seconds
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            if let v = videoTracks.first, let size = try? await v.load(.naturalSize) {
                let transform = (try? await v.load(.preferredTransform)) ?? .identity
                let rate = (try? await v.load(.nominalFrameRate)) ?? 0
                let r = CGRect(origin: .zero, size: size).applying(transform)
                if r.width != 0, r.height != 0 { naturalSize = CGSize(width: abs(r.width), height: abs(r.height)) }
                fps = rate > 0 ? Double(rate) : 30
            } else {
                naturalSize = CGSize(width: 1280, height: 720)
                fps = 30
            }
            guard gen == generation else { return }

            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = (speed > 2 || speed < 0.5) ? .spectral : .timeDomain
            player.replaceCurrentItem(with: item)
            player.defaultRate = speed
            self.asset = asset
            converted = didConvert
            currentURL = url
            duration = seconds.isFinite ? seconds : 0
            hasVideo = !videoTracks.isEmpty || !url.isFileURL
            hasMedia = true
            isLoading = false
            window?.title = title
            window?.representedURL = url.isFileURL ? url : nil

            let gen2 = AVAssetImageGenerator(asset: asset)
            gen2.appliesPreferredTrackTransform = true
            gen2.maximumSize = CGSize(width: 480, height: 480)
            let tol = CMTime(seconds: min(2, max(0.25, duration / 400)), preferredTimescale: 600)
            gen2.requestedTimeToleranceBefore = tol
            gen2.requestedTimeToleranceAfter = tol
            thumbGenerator = hasVideo && url.isFileURL ? gen2 : nil

            if let resume = resumePosition(for: url) { seek(to: resume, precise: false) }
            if autoplay { player.play() }
            fitWindow()
            noteRecent(url)

            await loadTracks(asset: asset, item: item)
            guard gen == generation else { return }
            if url.isFileURL {
                let base = url.deletingPathExtension()
                let candidates: [URL] = Subtitles.extensions.map { base.appendingPathExtension($0) }
                if let sidecar = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    loadSubtitles(sidecar, announce: false)
                }
            }
            info = await MediaInfo.load(asset: asset, source: url, converted: didConvert)
            if !hasVideo {
                waveTask = Task { [weak self] in
                    let wave = await MediaInfo.waveform(asset: asset)
                    let art = await Self.loadArtwork(asset)
                    guard !Task.isCancelled, let self, gen == self.generation else { return }
                    self.waveform = wave
                    self.artwork = art
                }
            }
        } catch {
            guard gen == generation else { return }
            isLoading = false
            player.replaceCurrentItem(with: nil)
            hasMedia = false
            errorMessage = error.localizedDescription
        }
    }

    private static func loadArtwork(_ asset: AVAsset) async -> NSImage? {
        guard let meta = try? await asset.load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue)
        else { return nil }
        return NSImage(data: data)
    }

    private func loadTracks(asset: AVAsset, item: AVPlayerItem) async {
        if let g = try? await asset.loadMediaSelectionGroup(for: .audible) {
            audioGroup = g
            audioOptions = g.options
            selectedAudio = item.currentMediaSelection.selectedMediaOption(in: g)
        }
        if let g = try? await asset.loadMediaSelectionGroup(for: .legible) {
            legibleGroup = g
            subtitleOptions = AVMediaSelectionGroup.playableMediaSelectionOptions(from: g.options)
                .filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
            selectedSubtitle = item.currentMediaSelection.selectedMediaOption(in: g)
        }
    }

    func selectAudio(_ option: AVMediaSelectionOption) {
        guard let g = audioGroup else { return }
        player.currentItem?.select(option, in: g)
        selectedAudio = option
    }

    func selectSubtitle(_ option: AVMediaSelectionOption?) {
        if let g = legibleGroup { player.currentItem?.select(option, in: g) }
        selectedSubtitle = option
        if option != nil || externalSubtitleName != nil {
            cues = []; cueText = nil; externalSubtitleName = nil
        }
    }

    func chooseSubtitleFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = Subtitles.extensions.compactMap { UTType(filenameExtension: $0) }
        if p.runModal() == .OK, let url = p.url { loadSubtitles(url) }
    }

    func loadSubtitles(_ url: URL, announce: Bool = true) {
        let parsed = Subtitles.load(url)
        guard !parsed.isEmpty else { flash("Couldn’t read subtitles"); return }
        if let g = legibleGroup { player.currentItem?.select(nil, in: g) }
        selectedSubtitle = nil
        cues = parsed
        externalSubtitleName = url.lastPathComponent
        if announce { flash("Subtitles: \(url.lastPathComponent)") }
    }

    // MARK: Transport

    private func tick(_ t: Double) {
        guard t.isFinite, hasMedia else { return }
        if !seekInFlight && pendingSeek == nil { currentTime = t }
        if liveRate != player.rate { liveRate = player.rate }
        if let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue {
            let end = range.end.seconds
            if end.isFinite, abs(end - buffered) > 0.25 { buffered = end }
        }
        if duration == 0, let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if player.rate > 0 {
            if trimming, t >= trimOut { seek(to: trimIn) }
            else if let a = loopA, let b = loopB, t >= b { seek(to: a) }
        }
        if !cues.isEmpty {
            let text = cues.first { t >= $0.start && t <= $0.end }?.text
            if text != cueText { cueText = text }
        }
    }

    private func syncPlaying() {
        let playing = player.timeControlStatus != .paused
        if playing != isPlaying { isPlaying = playing }
        liveRate = player.rate
    }

    private func itemEnded() {
        guard hasMedia, duration == 0 || currentTime >= duration - 1 else { return }
        if trimming { seek(to: trimIn); player.play(); return }
        if loopMode == .one || (loopMode == .all && queue.count <= 1) {
            seek(to: 0); player.play()
        } else if index + 1 < queue.count {
            playIndex(index + 1)
        } else if loopMode == .all {
            playIndex(0)
        }
    }

    func togglePlay() {
        guard hasMedia else { return }
        if player.rate != 0 {
            player.pause()
        } else {
            if duration > 0, currentTime >= duration - 0.05 { seek(to: 0) }
            player.play()
        }
    }

    func seek(to time: Double, precise: Bool = true) {
        let upper = duration > 0 ? duration : time
        let t = max(0, min(time, upper))
        currentTime = t
        pendingSeek = (t, precise)
        if !seekInFlight { runSeek() }
    }

    private func runSeek() {
        guard let (t, precise) = pendingSeek else { return }
        pendingSeek = nil
        seekInFlight = true
        let tol = precise ? CMTime.zero : CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                self?.seekInFlight = false
                self?.runSeek()
            }
        }
    }

    func beginScrub() {
        scrubWasPlaying = player.rate != 0
        player.pause()
    }

    func endScrub() {
        if scrubWasPlaying { player.play() }
    }

    func skip(_ delta: Double) {
        seek(to: currentTime + delta)
        flash(delta > 0 ? "+\(Int(delta))s" : "−\(Int(-delta))s")
    }

    func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    func shuttle(forward: Bool) {
        guard let item = player.currentItem else { return }
        let r = player.rate
        let target: Float = forward ? (r <= 0 ? 1 : min(r * 2, 8)) : (r >= 0 ? -1 : max(r * 2, -8))
        if target < 0 && !(target < -1 ? item.canPlayFastReverse : item.canPlayReverse) {
            skip(-10)
            return
        }
        item.audioTimePitchAlgorithm = .spectral
        player.rate = target
        flash(speedLabel(target))
    }

    func setSpeed(_ s: Float) {
        speed = min(4, max(0.25, s))
        flash("Speed \(speedLabel(speed))")
    }

    func nudgeSpeed(_ direction: Int) {
        let steps: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4]
        let i = steps.firstIndex { $0 >= speed - 0.001 } ?? 3
        setSpeed(steps[max(0, min(steps.count - 1, i + direction))])
    }

    func nudgeVolume(_ delta: Double) {
        volume = max(0, min(1, volume + delta))
        if muted && delta > 0 { muted = false }
        flash("Volume \(Int((volume * 100).rounded()))%")
    }

    func toggleMute() {
        muted.toggle()
        flash(muted ? "Muted" : "Unmuted")
    }

    func cycleLoop() {
        loopMode = loopMode == .off ? .one : loopMode == .one ? .all : .off
        flash(loopMode == .off ? "Loop off" : loopMode == .one ? "Loop this file" : "Loop queue")
    }

    func cycleABLoop() {
        if loopA == nil {
            loopA = currentTime; flash("Loop A set — press B again for the end")
        } else if loopB == nil {
            if currentTime > loopA! + 0.2 { loopB = currentTime; seek(to: loopA!); flash("Looping A–B") }
            else { loopA = currentTime }
        } else {
            loopA = nil; loopB = nil; flash("A–B loop cleared")
        }
    }

    // MARK: Trim

    func toggleTrim() {
        guard hasMedia, duration > 0 else { return }
        if trimming { trimming = false; return }
        trimIn = 0
        trimOut = duration
        trimming = true
    }

    func markIn() {
        guard hasMedia, duration > 0 else { return }
        if !trimming { toggleTrim() }
        trimIn = min(currentTime, trimOut - 0.1)
        flash("In \(timecode(trimIn))")
    }

    func markOut() {
        guard hasMedia, duration > 0 else { return }
        if !trimming { toggleTrim() }
        trimOut = max(currentTime, trimIn + 0.1)
        flash("Out \(timecode(trimOut))")
    }

    /// What Export will write: the trim selection, else the A–B loop, else everything.
    var selection: (start: Double, end: Double, isPartial: Bool) {
        if trimming, trimOut - trimIn < duration - 0.05 { return (trimIn, trimOut, true) }
        if let a = loopA, let b = loopB { return (a, b, true) }
        return (0, duration, false)
    }

    // MARK: Video effects

    var displaySize: CGSize {
        turns % 2 == 0 ? naturalSize : CGSize(width: naturalSize.height, height: naturalSize.width)
    }

    var hasAdjustments: Bool { !fx.values.isIdentity }

    func rotate(clockwise: Bool) { turns = (turns + (clockwise ? 1 : 3)) % 4 }

    func resetAdjustments() {
        brightness = 0; contrast = 1; saturation = 1; turns = 0; flipped = false
    }

    private func fxChanged() {
        fx.values = .init(brightness: brightness, contrast: contrast, saturation: saturation, turns: turns, flipped: flipped)
        Task { await applyFX() }
    }

    private func applyFX() async {
        guard let item = player.currentItem, hasVideo, currentURL?.isFileURL == true else { return }
        let v = fx.values
        if v.isIdentity {
            if item.videoComposition != nil { item.videoComposition = nil }
            compTurns = nil
            return
        }
        if compTurns == v.turns, let existing = item.videoComposition {
            // Same geometry: the handler reads live values. Nudge a redraw when paused.
            if player.rate == 0 { item.videoComposition = existing.mutableCopy() as? AVVideoComposition }
            return
        }
        guard let comp = await buildComposition(), player.currentItem === item else { return }
        item.videoComposition = comp
        compTurns = v.turns
    }

    /// Composition that bakes in color, rotation and flip. nil when nothing is adjusted.
    func buildComposition() async -> AVVideoComposition? {
        guard let asset, hasVideo else { return nil }
        let state = fx
        let snapshot = state.values
        guard !snapshot.isIdentity else { return nil }
        guard let comp = try? await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let v = state.values
                var image = request.sourceImage.applyingFilter("CIColorControls", parameters: [
                    kCIInputBrightnessKey: v.brightness,
                    kCIInputContrastKey: v.contrast,
                    kCIInputSaturationKey: v.saturation,
                ])
                if v.flipped { image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
                if v.turns != 0 { image = image.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(v.turns) * .pi / 2)) }
                image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
                request.finish(with: image, context: nil)
            })
        else { return nil }
        if snapshot.turns % 2 != 0 {
            comp.renderSize = CGSize(width: comp.renderSize.height, height: comp.renderSize.width)
        }
        return comp
    }

    // MARK: Frames

    var canPeek: Bool { thumbGenerator != nil }

    func thumbnail(at time: Double) async -> CGImage? {
        guard let g = thumbGenerator else { return nil }
        return try? await g.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }

    func currentFrame() async -> CGImage? {
        guard let asset, hasVideo else { return nil }
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.videoComposition = player.currentItem?.videoComposition
        return try? await g.image(at: player.currentTime()).image
    }

    func saveFrame() {
        Task {
            guard let cg = await currentFrame(),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
            else { flash("No frame to save"); return }
            let stamp = timecode(currentTime, forceHours: true).replacingOccurrences(of: ":", with: ".")
            let safe = title.replacingOccurrences(of: "/", with: "-")
            let url = Storage.outputDir.appendingPathComponent("\(safe) @ \(stamp).png")
            do {
                try png.write(to: url)
                flash("Frame saved to Movies › Playhead")
            } catch { flash("Couldn’t save frame") }
        }
    }

    func copyFrame() {
        Task {
            guard let cg = await currentFrame() else { flash("No frame to copy"); return }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            flash("Frame copied")
        }
    }

    // MARK: Window

    func attach(window w: NSWindow) {
        window = w
        w.backgroundColor = .black
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.level = floatOnTop ? .floating : .normal
        if hasMedia { w.title = title; fitWindow() }
    }

    func fitWindow() {
        guard let w = window, hasMedia, !w.styleMask.contains(.fullScreen), let screen = w.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        var size = hasVideo ? displaySize : CGSize(width: 760, height: 440)
        let fit = min(1, area.width * 0.82 / size.width, area.height * 0.82 / size.height)
        let grow = max(1, 720 / (size.width * fit))
        size = CGSize(width: size.width * fit * grow, height: max(440, size.height * fit * grow))
        var frame = NSRect(x: w.frame.midX - size.width / 2, y: w.frame.midY - size.height / 2, width: size.width, height: size.height)
        frame.origin.x = max(area.minX, min(frame.origin.x, area.maxX - frame.width))
        frame.origin.y = max(area.minY, min(frame.origin.y, area.maxY - frame.height))
        w.setFrame(frame, display: true, animate: true)
    }

    func toggleFullscreen() { window?.toggleFullScreen(nil) }

    func setTitlebar(visible: Bool) {
        guard let container = window?.standardWindowButton(.closeButton)?.superview else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            container.animator().alphaValue = visible ? 1 : 0
        }
    }

    func togglePiP() {
        guard hasVideo, let pip else { flash("Picture in Picture isn’t available"); return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    func toggle(_ p: SidePanel) {
        withAnimation(.spring(duration: 0.3)) { panel = panel == p ? nil : p }
    }

    func revealInFinder() {
        if let url = currentURL, url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func flash(_ message: String) {
        activity += 1
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: Persistence

    private func noteRecent(_ url: URL) {
        guard url.isFileURL else { return }
        let url = url.resolvingSymlinksInPath()
        recents.removeAll { $0.resolvingSymlinksInPath() == url }
        recents.insert(url, at: 0)
        recents = Array(recents.prefix(8))
        UserDefaults.standard.set(recents.map(\.path), forKey: "recents")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    func clearRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: "recents")
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    func saveResume() {
        guard let url = currentURL, url.isFileURL, duration > 120 else { return }
        var map = UserDefaults.standard.dictionary(forKey: "resume") as? [String: Double] ?? [:]
        if map.count > 300 { map.removeAll() }
        if currentTime > 10, currentTime < duration - 15 { map[url.path] = currentTime } else { map[url.path] = nil }
        UserDefaults.standard.set(map, forKey: "resume")
    }

    private func resumePosition(for url: URL) -> Double? {
        guard url.isFileURL else { return nil }
        return (UserDefaults.standard.dictionary(forKey: "resume") as? [String: Double])?[url.path]
    }
}
