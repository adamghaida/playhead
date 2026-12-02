import AppKit

/// Headless smoke test used by scripts/selftest.sh:
///   PLAYHEAD_SELFTEST=<out dir> PLAYHEAD_SELFTEST_FILES=a.mp4:b.webm Playhead
/// Loads each file, then runs every export path on the first one and prints a report.
@MainActor
enum SelfTest {
    static func run(outputDir: URL) async {
        let model = PlayerModel.shared
        let files = (ProcessInfo.processInfo.environment["PLAYHEAD_SELFTEST_FILES"] ?? "")
            .split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL")  \(name)  \(detail)")
            if !ok { failures += 1 }
        }

        model.muted = true   // not persisted, unlike volume
        for url in files {
            await model.load(url, autoplay: true)
            try? await Task.sleep(for: .seconds(1.5))
            check("load \(url.lastPathComponent)", model.hasMedia && model.duration > 0,
                  "duration=\(model.duration) video=\(model.hasVideo) size=\(model.naturalSize) t=\(model.currentTime) err=\(model.errorMessage ?? "-")")
            check("plays \(url.lastPathComponent)", model.currentTime > 0.3, "t=\(model.currentTime)")
            if !model.hasVideo {
                try? await Task.sleep(for: .seconds(1.5))
                check("waveform \(url.lastPathComponent)", model.waveform.count > 10, "bins=\(model.waveform.count)")
            }
            check("info \(url.lastPathComponent)", (model.info?.sections.count ?? 0) >= 2, "sections=\(model.info?.sections.map(\.id) ?? [])")
        }
        guard model.hasMedia, model.hasVideo else { print("RESULT failures=\(failures + 1)"); exit(1) }

        check("subtitles sidecar", !model.cues.isEmpty, "cues=\(model.cues.count)")
        check("thumbnail", await model.thumbnail(at: model.duration / 2) != nil)
        model.player.pause()
        model.toggleTrim()
        model.trimIn = 2
        model.trimOut = 6

        func export(_ preset: ExportPreset, _ name: String) async {
            let ok = await Exporter.shared.export(preset, destination: outputDir.appendingPathComponent(name))
            check("export \(name)", ok, ok ? "" : (Exporter.shared.lastError ?? "?"))
        }
        await export(.original, "trim-passthrough")
        await export(.audio, "trim-audio")
        model.turns = 1
        model.saturation = 0
        try? await Task.sleep(for: .seconds(1))
        check("live composition", model.player.currentItem?.videoComposition != nil)
        if let frame = await model.currentFrame() {
            check("frame rotated", frame.height > frame.width, "\(frame.width)x\(frame.height)")
        } else { check("frame rotated", false, "no frame") }
        await export(.p720, "rotated-720")
        await export(.original, "rotated-original")
        await export(.gif, "rotated")
        model.resetAdjustments()
        try? await Task.sleep(for: .seconds(0.5))
        check("composition cleared", model.player.currentItem?.videoComposition == nil)
        print("RESULT failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}
