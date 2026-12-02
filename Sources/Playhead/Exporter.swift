import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum ExportPreset: String, CaseIterable, Identifiable {
    case original, hevc4k, p1080, p720, p480, audio, gif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .hevc4k: "4K HEVC"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        case .audio: "Audio only"
        case .gif: "GIF"
        }
    }

    var detail: String {
        switch self {
        case .original: "Lossless · instant"
        case .hevc4k: "3840 × 2160 · H.265"
        case .p1080: "1920 × 1080 · H.264"
        case .p720: "1280 × 720 · H.264"
        case .p480: "640 × 480 · H.264"
        case .audio: "M4A · AAC"
        case .gif: "640 px · 12 fps"
        }
    }

    var symbol: String {
        switch self {
        case .original: "bolt.fill"
        case .hevc4k: "4k.tv"
        case .audio: "waveform"
        case .gif: "square.stack.3d.down.right"
        default: "film"
        }
    }

    var avPreset: String {
        switch self {
        case .original: AVAssetExportPresetPassthrough
        case .hevc4k: AVAssetExportPresetHEVC3840x2160
        case .p1080: AVAssetExportPreset1920x1080
        case .p720: AVAssetExportPreset1280x720
        case .p480: AVAssetExportPreset640x480
        case .audio: AVAssetExportPresetAppleM4A
        case .gif: ""
        }
    }
}

@MainActor @Observable
final class Exporter {
    static let shared = Exporter()

    var isExporting = false
    var progress = 0.0
    @ObservationIgnored var lastError: String?
    @ObservationIgnored private var session: AVAssetExportSession?
    @ObservationIgnored private var cancelled = false

    func cancel() {
        cancelled = true
        session?.cancelExport()
    }

    /// Returns true when a file was written. `destination` (no extension) skips the save panel.
    func export(_ preset: ExportPreset, destination: URL? = nil) async -> Bool {
        let model = PlayerModel.shared
        guard let asset = model.asset else { return false }
        let sel = model.selection
        let range = CMTimeRange(start: CMTime(seconds: sel.start, preferredTimescale: 600),
                                end: CMTime(seconds: sel.end, preferredTimescale: 600))
        let base = model.title.replacingOccurrences(of: "/", with: "-") + (sel.isPartial ? " (clip)" : "")
        cancelled = false
        progress = 0

        do {
            let url: URL
            if preset == .gif {
                guard let dest = destination?.appendingPathExtension("gif") ?? savePanel(name: base, ext: "gif") else { return false }
                url = dest
                isExporting = true
                defer { isExporting = false }
                try await writeGIF(asset: asset, range: range, composition: await model.buildComposition(), to: url)
            } else {
                let composition = preset == .audio ? nil : await model.buildComposition()
                let presetName = preset == .original && composition != nil ? AVAssetExportPresetHighestQuality : preset.avPreset
                guard let s = AVAssetExportSession(asset: asset, presetName: presetName) else {
                    throw PlayheadError("This format isn’t available for this file.")
                }
                let type = fileType(for: preset, session: s, source: model.currentURL)
                let ext = UTType(type.rawValue)?.preferredFilenameExtension ?? "mov"
                guard let dest = destination?.appendingPathExtension(ext) ?? savePanel(name: base, ext: ext) else { return false }
                url = dest
                try? FileManager.default.removeItem(at: url)

                s.outputURL = url
                s.outputFileType = type
                s.timeRange = range
                s.videoComposition = composition
                session = s
                isExporting = true
                defer { isExporting = false; session = nil }

                let poll = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.progress = Double(s.progress)
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                await s.export()
                poll.cancel()
                if s.status == .cancelled { return false }
                guard s.status == .completed else {
                    throw s.error ?? PlayheadError("Export failed.")
                }
            }
            model.flash("Exported \(url.lastPathComponent)")
            if destination == nil { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return true
        } catch {
            lastError = error.localizedDescription
            if !cancelled { model.flash(error.localizedDescription) }
            return false
        }
    }

    private func fileType(for preset: ExportPreset, session: AVAssetExportSession, source: URL?) -> AVFileType {
        let supported = session.supportedFileTypes
        if preset == .audio { return .m4a }
        if preset == .original {
            let ext = source?.pathExtension.lowercased() ?? ""
            if ["mp4", "m4v"].contains(ext), supported.contains(.mp4) { return .mp4 }
            if ext == "m4a", supported.contains(.m4a) { return .m4a }
            return supported.contains(.mov) ? .mov : (supported.first ?? .mov)
        }
        return supported.contains(.mp4) ? .mp4 : (supported.first ?? .mov)
    }

    private func savePanel(name: String, ext: String) -> URL? {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(name).\(ext)"
        if let type = UTType(filenameExtension: ext) { p.allowedContentTypes = [type] }
        p.canCreateDirectories = true
        return p.runModal() == .OK ? p.url : nil
    }

    private func writeGIF(asset: AVAsset, range: CMTimeRange, composition: AVVideoComposition?, to url: URL) async throws {
        let fps = 12.0
        let seconds = min(range.duration.seconds, 20)
        let count = max(1, Int(seconds * fps))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.videoComposition = composition
        let tol = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw PlayheadError("Couldn’t create the GIF file.")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary

        for i in 0..<count {
            if cancelled { throw PlayheadError("Cancelled") }
            let t = range.start + CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let image = try? await generator.image(at: t).image {
                CGImageDestinationAddImage(dest, image, frameProps)
            }
            progress = Double(i + 1) / Double(count)
        }
        guard CGImageDestinationFinalize(dest) else { throw PlayheadError("Couldn’t write the GIF.") }
    }
}

struct ExportView: View {
    @Bindable var model = PlayerModel.shared
    let exporter = Exporter.shared
    @State private var preset = ExportPreset.original

    private var presets: [ExportPreset] {
        model.hasVideo ? ExportPreset.allCases : [.original, .audio]
    }

    var body: some View {
        let sel = model.selection
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Caption("Export")
                Text(model.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            }

            HStack(spacing: 8) {
                Image(systemName: sel.isPartial ? "scissors" : "arrow.left.and.right")
                    .foregroundStyle(sel.isPartial ? Theme.amber : Color.white.opacity(0.6))
                Text(sel.isPartial
                     ? "Selection  \(timecode(sel.start)) → \(timecode(sel.end))  ·  \(String(format: "%.1f", sel.end - sel.start)) s"
                     : "Entire file  ·  \(timecode(model.duration))")
                    .font(Theme.mono(11))
                if model.hasAdjustments {
                    Text("+ adjustments").font(Theme.mono(11)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(presets) { p in
                    Button { preset = p } label: {
                        HStack(spacing: 10) {
                            Image(systemName: p.symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(preset == p ? Theme.accent : Color.white.opacity(0.6))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title).font(.system(size: 13, weight: .semibold))
                                Text(p.detail).font(Theme.mono(10)).foregroundStyle(Color.white.opacity(0.5))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(Color.white.opacity(preset == p ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(preset == p ? Theme.accent.opacity(0.8) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(exporter.isExporting)
                }
            }

            if exporter.isExporting {
                HStack(spacing: 12) {
                    ProgressView(value: exporter.progress).tint(Theme.accent)
                    Text("\(Int(exporter.progress * 100))%").font(Theme.mono(11)).frame(width: 38, alignment: .trailing)
                    PillButton(title: "Stop") { exporter.cancel() }
                }
            } else {
                HStack {
                    Spacer()
                    PillButton(title: "Cancel") { model.showExport = false }
                        .keyboardShortcut(.cancelAction)
                    PillButton(title: "Export…", symbol: "square.and.arrow.up", prominent: true) {
                        Task { if await exporter.export(preset) { model.showExport = false } }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(Color(white: 0.09))
        .preferredColorScheme(.dark)
    }
}
