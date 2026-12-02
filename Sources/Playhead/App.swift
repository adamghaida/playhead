import SwiftUI
import AppKit

@main
struct PlayheadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Playhead", id: "main") {
            ContentView()
                .frame(minWidth: 720, minHeight: 440)
                .preferredColorScheme(Theme.scheme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 600)
        .commands { PlayheadCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Self.handle(event) } ? nil : event
        }
        // Paths given on the command line: Playhead movie.mp4
        let files = CommandLine.arguments.dropFirst()
            .filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !files.isEmpty, PlayerModel.shared.queue.isEmpty { PlayerModel.shared.open(files) }
        if let dir = ProcessInfo.processInfo.environment["PLAYHEAD_SELFTEST"] {
            Task { @MainActor in await SelfTest.run(outputDir: URL(fileURLWithPath: dir)) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        PlayerModel.shared.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        PlayerModel.shared.saveResume()
    }

    /// Single-key shortcuts. Returns true when the event was consumed.
    @MainActor private static func handle(_ event: NSEvent) -> Bool {
        let model = PlayerModel.shared
        guard let window = NSApp.keyWindow, window === model.window, window.attachedSheet == nil,
              !(window.firstResponder is NSText),
              event.modifierFlags.intersection([.command, .control]).isEmpty
        else { return false }

        if Recorder.shared.mode != .idle {
            switch event.keyCode {
            case 49: Recorder.shared.mode == .screen ? Recorder.shared.stop() : Recorder.shared.toggleRecording(); return true
            case 53: Recorder.shared.cancel(); return true
            default: return false
            }
        }
        guard model.hasMedia else { return false }
        let big = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option)

        switch event.keyCode {
        case 49: model.togglePlay(); model.activity += 1
        case 123: model.skip(big ? -30 : -5)
        case 124: model.skip(big ? 30 : 5)
        case 126: model.nudgeVolume(0.05)
        case 125: model.nudgeVolume(-0.05)
        case 53:
            if model.trimming { model.trimming = false }
            else if model.panel != nil { model.panel = nil }
            else if window.styleMask.contains(.fullScreen) { model.toggleFullscreen() }
            else { return false }
        default:
            guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch key {
            case "k": model.togglePlay(); model.activity += 1
            case "j": model.shuttle(forward: false)
            case "l": model.shuttle(forward: true)
            case ",": model.step(-1); model.activity += 1
            case ".": model.step(1); model.activity += 1
            case "f": model.toggleFullscreen()
            case "m": model.toggleMute()
            case "t": model.toggleTrim()
            case "i": model.markIn()
            case "o": model.markOut()
            case "b": model.cycleABLoop()
            case "r": model.cycleLoop()
            case "[": model.nudgeSpeed(-1)
            case "]": model.nudgeSpeed(1)
            case "\\": model.setSpeed(1)
            case "p": model.togglePiP()
            case "s": model.saveFrame()
            case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
                model.seek(to: model.duration * Double(Int(key)!) / 10)
                model.activity += 1
            default: return false
            }
        }
        return true
    }
}

struct PlayheadCommands: Commands {
    @Bindable var model = PlayerModel.shared
    @Bindable var rec = Recorder.shared
    @Bindable var themes = ThemeStore.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open File…") { model.openPanel() }.keyboardShortcut("o")
            Button("Open URL…") { model.openURLPrompt() }.keyboardShortcut("u")
            Menu("Open Recent") {
                ForEach(model.recents, id: \.self) { url in
                    Button(url.lastPathComponent) { model.open([url]) }
                }
                Divider()
                Button("Clear Menu") { model.clearRecents() }
            }
            Divider()
            Button("New Screen Recording") { rec.beginScreen() }.keyboardShortcut("n", modifiers: [.control, .command])
            Button("New Movie Recording") { rec.beginCamera() }.keyboardShortcut("n", modifiers: [.option, .command])
            Button("New Audio Recording") { rec.beginAudio() }.keyboardShortcut("n", modifiers: [.control, .option, .command])
            Toggle("Record Microphone with Screen", isOn: $rec.includeMicrophone)
            Divider()
            Button("Close File") { model.closeMedia() }.keyboardShortcut("w", modifiers: [.shift, .command]).disabled(!model.hasMedia)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Export…") { model.showExport = true }.keyboardShortcut("e").disabled(!model.hasMedia)
            Button("Save Frame") { model.saveFrame() }.keyboardShortcut("s", modifiers: [.shift, .command]).disabled(!model.hasVideo)
            Button("Copy Frame") { model.copyFrame() }.keyboardShortcut("c", modifiers: [.shift, .command]).disabled(!model.hasVideo)
            Button("Show in Finder") { model.revealInFinder() }.keyboardShortcut("r", modifiers: [.shift, .command]).disabled(!model.hasMedia)
        }
        CommandMenu("Playback") {
            Button(model.isPlaying ? "Pause" : "Play") { model.togglePlay() }.keyboardShortcut("p")
            Button("Skip Forward 10 s") { model.skip(10) }.keyboardShortcut(.rightArrow)
            Button("Skip Back 10 s") { model.skip(-10) }.keyboardShortcut(.leftArrow)
            Button("Next in Queue") { model.next() }.keyboardShortcut(.rightArrow, modifiers: [.shift, .command])
            Button("Previous in Queue") { model.previous() }.keyboardShortcut(.leftArrow, modifiers: [.shift, .command])
            Divider()
            Button("Faster") { model.nudgeSpeed(1) }.keyboardShortcut("=")
            Button("Slower") { model.nudgeSpeed(-1) }.keyboardShortcut("-")
            Button("Normal Speed") { model.setSpeed(1) }.keyboardShortcut("0")
            Divider()
            Button("Cycle Loop Mode") { model.cycleLoop() }.keyboardShortcut("l")
            Button("A–B Loop Point") { model.cycleABLoop() }.keyboardShortcut("b")
            Divider()
            Button("Volume Up") { model.nudgeVolume(0.1) }.keyboardShortcut(.upArrow)
            Button("Volume Down") { model.nudgeVolume(-0.1) }.keyboardShortcut(.downArrow)
        }
        CommandMenu("Edit Video") {
            Button(model.trimming ? "Stop Trimming" : "Trim…") { model.toggleTrim() }.keyboardShortcut("t")
            Button("Set Trim Start") { model.markIn() }.keyboardShortcut("i", modifiers: [.option, .command])
            Button("Set Trim End") { model.markOut() }.keyboardShortcut("o", modifiers: [.option, .command])
            Divider()
            Button("Rotate Left") { model.rotate(clockwise: false) }.keyboardShortcut("l", modifiers: [.shift, .command])
            Button("Rotate Right") { model.rotate(clockwise: true) }.keyboardShortcut("r")
            Button("Flip Horizontal") { model.flipped.toggle() }.keyboardShortcut("h", modifiers: [.shift, .command])
            Button("Adjust Color…") { model.toggle(.adjust) }.keyboardShortcut("k")
            Button("Reset Adjustments") { model.resetAdjustments() }
            Divider()
            Button("Add Subtitle File…") { model.chooseSubtitleFile() }
        }
        CommandGroup(before: .sidebar) {
            Button("Inspector") { model.toggle(.inspector) }.keyboardShortcut("i")
            Button("Queue") { model.toggle(.queue) }.keyboardShortcut("y")
            Button("Picture in Picture") { model.togglePiP() }.keyboardShortcut("p", modifiers: [.shift, .command])
            Toggle("Float on Top", isOn: $model.floatOnTop).keyboardShortcut("t", modifiers: [.option, .command])
            Button("Fit Window to Video") { model.fitWindow() }.keyboardShortcut("1")
            Picker("Theme", selection: $themes.paletteID) {
                ForEach(ThemeStore.all) { Text($0.name).tag($0.id) }
            }
            Divider()
        }
    }
}
