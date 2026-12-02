import SwiftUI
import AVFoundation
import ScreenCaptureKit

/// Screen, camera and microphone capture. Finished recordings open straight in the player.
@MainActor @Observable
final class Recorder: NSObject {
    static let shared = Recorder()

    enum Mode { case idle, audio, camera, screen }

    var mode = Mode.idle
    var isRecording = false
    var elapsed = 0.0
    var levels: [Float] = []
    var includeMicrophone = UserDefaults.standard.bool(forKey: "screenMic") {
        didSet { UserDefaults.standard.set(includeMicrophone, forKey: "screenMic") }
    }

    @ObservationIgnored let captureSession = AVCaptureSession()
    @ObservationIgnored private let movieOutput = AVCaptureMovieFileOutput()
    @ObservationIgnored private var cameraConfigured = false
    @ObservationIgnored private var audioRecorder: AVAudioRecorder?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var recordingOutput: SCRecordingOutput?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private var startDate: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var statusItem: NSStatusItem?

    private var player: PlayerModel { PlayerModel.shared }

    // MARK: Entry points

    func beginAudio() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { denied("Microphone"); return }
            enter(.audio)
        }
    }

    func beginCamera() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else { denied("Camera"); return }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            do { try configureCamera() } catch { player.flash(error.localizedDescription); return }
            enter(.camera)
            let session = captureSession
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }
    }

    func beginScreen() {
        guard mode == .idle else { return }
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    private func enter(_ m: Mode) {
        player.player.pause()
        elapsed = 0
        levels = []
        isRecording = false
        mode = m
    }

    private func denied(_ what: String) {
        player.flash("\(what) access is off — enable it in System Settings › Privacy & Security")
    }

    /// The big round button.
    func toggleRecording() {
        if isRecording { stop() } else { start() }
    }

    func cancel() {
        let discard = isRecording ? outputURL : nil
        if isRecording {
            outputURL = nil
            audioRecorder?.stop()
            if movieOutput.isRecording { movieOutput.stopRecording() }
            if let stream { Task { try? await stream.stopCapture() } }
        }
        teardown()
        if let discard { try? FileManager.default.removeItem(at: discard) }
    }

    private func start() {
        do {
            switch mode {
            case .audio:
                let url = Storage.stampedURL("Audio Recording", ext: "m4a")
                let rec = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderAudioQualityKey: AVAudioQuality.max.rawValue,
                ])
                rec.isMeteringEnabled = true
                guard rec.record() else { throw PlayheadError("Couldn’t start the microphone") }
                audioRecorder = rec
                outputURL = url
            case .camera:
                let url = Storage.stampedURL("Movie Recording", ext: "mov")
                movieOutput.startRecording(to: url, recordingDelegate: self)
                outputURL = url
            case .screen, .idle:
                return
            }
            beginClock()
        } catch {
            player.flash(error.localizedDescription)
        }
    }

    func stop() {
        guard isRecording else { return }
        switch mode {
        case .audio:
            audioRecorder?.stop()
            audioRecorder = nil
            finish()
        case .camera:
            movieOutput.stopRecording()   // finish() arrives via the delegate
        case .screen:
            let s = stream
            Task {
                try? await s?.stopCapture()
                try? await Task.sleep(for: .seconds(2))
                self.finish()   // fallback if the delegate never reports
            }
        case .idle:
            break
        }
    }

    private func beginClock() {
        isRecording = true
        startDate = Date()
        elapsed = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.clockTick() }
        }
    }

    private func clockTick() {
        guard let startDate else { return }
        elapsed = Date().timeIntervalSince(startDate)
        if let rec = audioRecorder {
            rec.updateMeters()
            let db = rec.averagePower(forChannel: 0)
            levels.append(max(0.02, min(1, (db + 50) / 50)))
            if levels.count > 120 { levels.removeFirst(levels.count - 120) }
        }
        statusItem?.button?.title = " \(timecode(elapsed))"
    }

    private func finish() {
        guard let url = outputURL else { return }
        outputURL = nil
        teardown()
        if FileManager.default.fileExists(atPath: url.path) {
            player.open([url])
            player.flash("Saved to Movies › Playhead")
        } else {
            player.flash("Recording failed")
        }
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        startDate = nil
        isRecording = false
        audioRecorder = nil
        if mode == .camera {
            let session = captureSession
            DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
        }
        if mode == .screen {
            stream = nil
            recordingOutput = nil
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            SCContentSharingPicker.shared.isActive = false
            player.window?.deminiaturize(nil)
            NSApp.activate()
        }
        mode = .idle
    }

    // MARK: Camera

    private func configureCamera() throws {
        guard !cameraConfigured else { return }
        captureSession.beginConfiguration()
        defer { captureSession.commitConfiguration() }
        captureSession.sessionPreset = .high
        guard let cam = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: cam),
              captureSession.canAddInput(input)
        else { throw PlayheadError("No camera found") }
        captureSession.addInput(input)
        if let mic = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: mic),
           captureSession.canAddInput(input) {
            captureSession.addInput(input)
        }
        if captureSession.canAddOutput(movieOutput) { captureSession.addOutput(movieOutput) }
        cameraConfigured = true
    }

    // MARK: Screen

    private func startScreen(filter: SCContentFilter) async {
        guard mode == .idle else { return }
        enter(.screen)
        do {
            let scale = CGFloat(filter.pointPixelScale)
            let config = SCStreamConfiguration()
            config.width = Int(filter.contentRect.width * scale) / 2 * 2
            config.height = Int(filter.contentRect.height * scale) / 2 * 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.showsCursor = true
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.captureMicrophone = includeMicrophone

            let url = Storage.stampedURL("Screen Recording", ext: "mov")
            let outConfig = SCRecordingOutputConfiguration()
            outConfig.outputURL = url
            outConfig.outputFileType = .mov
            outConfig.videoCodecType = .hevc

            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            let output = SCRecordingOutput(configuration: outConfig, delegate: self)
            try stream.addRecordingOutput(output)
            try await stream.startCapture()
            self.stream = stream
            self.recordingOutput = output
            outputURL = url

            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            item.button?.imagePosition = .imageLeading
            item.button?.target = self
            item.button?.action = #selector(stopFromMenuBar)
            statusItem = item

            beginClock()
            player.window?.miniaturize(nil)
        } catch {
            teardown()
            player.flash("Screen recording failed: \(error.localizedDescription)")
        }
    }

    @objc private func stopFromMenuBar() { stop() }
}

extension Recorder: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        Task { @MainActor in self.finish() }
    }
}

extension Recorder: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            SCContentSharingPicker.shared.remove(self)
            SCContentSharingPicker.shared.isActive = false
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            SCContentSharingPicker.shared.remove(self)
            await self.startScreen(filter: filter)
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor in PlayerModel.shared.flash("Screen recording unavailable: \(message)") }
    }
}

extension Recorder: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            self.finish()
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            self.outputURL = nil
            self.teardown()
            PlayerModel.shared.flash("Recording failed: \(message)")
        }
    }
}

// MARK: - UI

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct RecorderView: View {
    let rec = Recorder.shared

    var body: some View {
        ZStack {
            if rec.mode == .camera { CameraPreview(session: rec.captureSession) } else { Theme.base }

            VStack(spacing: 18) {
                if rec.mode != .camera {
                    Spacer()
                    Text(rec.mode == .audio ? "Audio recording" : "Screen recording")
                        .font(Theme.display(22)).foregroundStyle(Theme.ink.opacity(0.7))
                    Text(clock)
                        .font(Theme.mono(64, .light))
                        .foregroundStyle(rec.isRecording ? Theme.ink : Theme.ink.opacity(0.4))
                        .contentTransition(.numericText())
                    if rec.mode == .audio { meter.frame(height: 70).padding(.horizontal, 60) }
                }
                Spacer()
                HStack(spacing: 18) {
                    PillButton(title: "Cancel") { rec.cancel() }
                    Button { rec.mode == .screen ? rec.stop() : rec.toggleRecording() } label: {
                        ZStack {
                            Circle().strokeBorder(Theme.ink.opacity(0.9), lineWidth: 3).frame(width: 58, height: 58)
                            RoundedRectangle(cornerRadius: rec.isRecording ? 6 : 24, style: .continuous)
                                .fill(Theme.record)
                                .frame(width: rec.isRecording ? 22 : 46, height: rec.isRecording ? 22 : 46)
                        }
                        .animation(.spring(duration: 0.25), value: rec.isRecording)
                    }
                    .buttonStyle(.plain)
                    .help(rec.isRecording ? "Stop" : "Record")
                    Text(rec.mode == .camera ? clock : rec.isRecording ? "Recording" : "Ready")
                        .font(Theme.mono(12, .semibold))
                        .foregroundStyle(rec.isRecording ? Theme.record : Theme.ink.opacity(0.5))
                        .frame(width: 76, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .panel(radius: 40)
                .padding(.bottom, 26)
            }
        }
    }

    private var clock: String {
        let t = rec.elapsed
        return String(format: "%@.%d", timecode(t), Int(t * 10) % 10)
    }

    private var meter: some View {
        Canvas { ctx, size in
            let count = 120
            let step = size.width / CGFloat(count)
            for (i, level) in rec.levels.enumerated() {
                let h = max(2, CGFloat(level) * size.height)
                let x = CGFloat(count - rec.levels.count + i) * step
                let rect = CGRect(x: x, y: (size.height - h) / 2, width: max(1, step - 2), height: h)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Theme.accent.opacity(0.35 + 0.65 * Double(level))))
            }
        }
    }
}
