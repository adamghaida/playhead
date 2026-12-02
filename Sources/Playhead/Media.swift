import AVFoundation
import AppKit
import CoreImage

// MARK: - Live video effect state (read from the render thread)

final class FXState: @unchecked Sendable {
    struct Values: Equatable {
        var brightness = 0.0
        var contrast = 1.0
        var saturation = 1.0
        var turns = 0          // clockwise quarter turns
        var flipped = false
        var isIdentity: Bool { self == Values() }
    }

    private let lock = NSLock()
    private var stored = Values()

    var values: Values {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

// MARK: - ffmpeg bridge for containers AVFoundation can't open

enum FFmpeg {
    static let path: String? = locate("ffmpeg")
    static let probePath: String? = locate("ffprobe")

    static let foreignExtensions: Set<String> = [
        "mkv", "webm", "avi", "flv", "wmv", "ogv", "ogg", "opus", "wma", "asf", "rmvb", "vob", "divx", "f4v",
    ]

    static func needsConversion(_ url: URL) -> Bool {
        foreignExtensions.contains(url.pathExtension.lowercased())
    }

    private static func locate(_ tool: String) -> String? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ tool: String, _ args: [String]) async throws -> (status: Int32, out: String, err: String) {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                cont.resume(returning: (proc.terminationStatus, o, e))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    private static func codecs(_ url: URL, stream: String) async -> [String] {
        guard let probe = probePath,
              let r = try? await run(probe, ["-v", "error", "-select_streams", stream,
                                             "-show_entries", "stream=codec_name", "-of", "csv=p=0", url.path])
        else { return [] }
        return r.out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func cacheKey(_ url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let seed = "\(url.path)|\(attrs?[.size] ?? 0)|\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        var h: UInt64 = 5381
        for b in seed.utf8 { h = (h &* 33) ^ UInt64(b) }
        return String(h, radix: 16)
    }

    /// Remux (or, when the codecs are foreign too, hardware-transcode) into a .mov AVFoundation can play.
    static func convert(_ url: URL) async throws -> URL {
        guard let ffmpeg = path else {
            throw PlayheadError("“\(url.lastPathComponent)” needs ffmpeg to play. Install it with: brew install ffmpeg")
        }
        let out = Storage.cacheDir.appendingPathComponent("\(cacheKey(url)).mov")
        if FileManager.default.fileExists(atPath: out.path) { return out }

        let v = await codecs(url, stream: "v:0")
        let a = await codecs(url, stream: "a")
        let videoCopy: Set<String> = ["h264", "hevc", "prores"]
        let audioCopy: Set<String> = ["aac", "mp3", "alac", "ac3", "eac3", "pcm_s16le", "pcm_s24le"]

        var args = ["-y", "-v", "error", "-i", url.path, "-map", "0:v:0?", "-map", "0:a?", "-sn", "-dn"]
        if let codec = v.first {
            if videoCopy.contains(codec) {
                args += ["-c:v", "copy"]
                if codec == "hevc" { args += ["-tag:v", "hvc1"] }
            } else {
                args += ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p"]
            }
        }
        if !a.isEmpty {
            args += a.allSatisfy(audioCopy.contains) ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        }
        let tmp = Storage.cacheDir.appendingPathComponent("\(UUID().uuidString).mov")
        args += ["-movflags", "+faststart", tmp.path]

        let r = try await run(ffmpeg, args)
        guard r.status == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            let reason = r.err.split(whereSeparator: \.isNewline).last.map(String.init) ?? "unknown error"
            throw PlayheadError("ffmpeg couldn’t convert this file: \(reason)")
        }
        try? FileManager.default.moveItem(at: tmp, to: out)
        return out
    }
}

// MARK: - External subtitles (.srt / .vtt)

struct SubtitleCue {
    let start: Double
    let end: Double
    let text: String
}

enum Subtitles {
    static let extensions: Set<String> = ["srt", "vtt"]

    static func isSubtitle(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func load(_ url: URL) -> [SubtitleCue] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return parse(text)
    }

    static func parse(_ raw: String) -> [SubtitleCue] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0])
            else { continue }
            let body = lines[(ti + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: #"<[^>]+>|\{\\[^}]+\}"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// "01:02:03,456", "02:03.456" …
    static func time(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            total = total * 60 + v
        }
        return total
    }
}

// MARK: - Inspector metadata

struct MediaInfo {
    struct Section: Identifiable {
        let id: String
        var rows: [(String, String)]
    }
    var sections: [Section] = []

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return (String(bytes: bytes, encoding: .macOSRoman) ?? "????").trimmingCharacters(in: .whitespaces)
    }

    static func codecName(_ cc: String) -> String {
        let names = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "Dolby Vision HEVC",
            "av01": "AV1", "vp09": "VP9", "mp4v": "MPEG-4", "jpeg": "Motion JPEG",
            "apch": "ProRes 422 HQ", "apcn": "ProRes 422", "apcs": "ProRes 422 LT", "apco": "ProRes 422 Proxy",
            "ap4h": "ProRes 4444", "ap4x": "ProRes 4444 XQ",
            "aac": "AAC", "mp4a": "AAC", ".mp3": "MP3", "lpcm": "Linear PCM", "alac": "Apple Lossless",
            "ac-3": "Dolby Digital", "ec-3": "Dolby Digital Plus", "opus": "Opus", "flac": "FLAC",
        ]
        return names[cc].map { "\($0) (\(cc))" } ?? cc
    }

    static func bitrate(_ bps: Float) -> String {
        bps >= 1_000_000 ? String(format: "%.2f Mbps", bps / 1_000_000) : String(format: "%.0f kbps", bps / 1000)
    }

    static func load(asset: AVAsset, source: URL, converted: Bool) async -> MediaInfo {
        var info = MediaInfo()
        var file: [(String, String)] = [("Name", source.lastPathComponent)]
        if source.isFileURL {
            file.append(("Container", source.pathExtension.uppercased()))
            if let size = (try? FileManager.default.attributesOfItem(atPath: source.path))?[.size] as? Int64 {
                file.append(("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
            }
        } else {
            file.append(("Source", source.host ?? "stream"))
        }
        if let d = try? await asset.load(.duration), d.seconds.isFinite {
            file.append(("Duration", String(format: "%@ (%.3f s)", timecode(d.seconds), d.seconds)))
        }
        if converted { file.append(("Pipeline", "ffmpeg → AVFoundation")) }
        if source.isFileURL { file.append(("Path", source.deletingLastPathComponent().path)) }
        info.sections.append(Section(id: "File", rows: file))

        for (i, track) in ((try? await asset.loadTracks(withMediaType: .video)) ?? []).enumerated() {
            var rows: [(String, String)] = []
            let desc = (try? await track.load(.formatDescriptions))?.first
            if let desc { rows.append(("Codec", codecName(fourCC(desc.mediaSubType.rawValue)))) }
            if let size = try? await track.load(.naturalSize) {
                rows.append(("Resolution", "\(Int(size.width)) × \(Int(size.height))"))
            }
            if let fps = try? await track.load(.nominalFrameRate), fps > 0 {
                rows.append(("Frame rate", String(format: "%.3f fps", fps).replacingOccurrences(of: ".000", with: "")))
            }
            if let rate = try? await track.load(.estimatedDataRate), rate > 0 { rows.append(("Bitrate", bitrate(rate))) }
            if let desc {
                let ext = { (key: CFString) in CMFormatDescriptionGetExtension(desc, extensionKey: key) as? String }
                if let p = ext(kCMFormatDescriptionExtension_ColorPrimaries) { rows.append(("Primaries", pretty(p))) }
                if let t = ext(kCMFormatDescriptionExtension_TransferFunction) {
                    let hdr = t.contains("PQ") ? " · HDR10" : t.contains("HLG") ? " · HLG" : ""
                    rows.append(("Transfer", pretty(t) + hdr))
                }
                if let depth = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int {
                    rows.append(("Bit depth", "\(depth)-bit"))
                }
            }
            info.sections.append(Section(id: i == 0 ? "Video" : "Video \(i + 1)", rows: rows))
        }

        for (i, track) in ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).enumerated() {
            var rows: [(String, String)] = []
            if let desc = (try? await track.load(.formatDescriptions))?.first {
                rows.append(("Codec", codecName(fourCC(desc.mediaSubType.rawValue))))
                if let asbd = desc.audioStreamBasicDescription {
                    rows.append(("Sample rate", String(format: "%.1f kHz", asbd.mSampleRate / 1000)))
                    let ch = Int(asbd.mChannelsPerFrame)
                    rows.append(("Channels", ch == 1 ? "Mono" : ch == 2 ? "Stereo" : ch == 6 ? "5.1" : "\(ch)"))
                }
            }
            if let rate = try? await track.load(.estimatedDataRate), rate > 0 { rows.append(("Bitrate", bitrate(rate))) }
            if let lang = try? await track.load(.languageCode), lang != "und" { rows.append(("Language", lang)) }
            info.sections.append(Section(id: i == 0 ? "Audio" : "Audio \(i + 1)", rows: rows))
        }
        return info
    }

    private static func pretty(_ s: String) -> String {
        s.replacingOccurrences(of: "ITU_R_", with: "BT.").replacingOccurrences(of: "_", with: " ")
    }

    /// Peak-per-bucket waveform for audio files.
    static func waveform(asset: AVAsset, bins: Int = 240) async -> [Float] {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let reader = try? AVAssetReader(asset: asset)
        else { return [] }
        let rate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: rate,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        let perBin = max(1, Int(duration * rate) / bins)
        var peaks = [Float](repeating: 0, count: bins)
        var index = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            if Task.isCancelled { reader.cancelReading(); return [] }
            let length = CMBlockBufferGetDataLength(block)
            var data = [Int16](repeating: 0, count: length / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &data)
            for s in data {
                let bin = min(bins - 1, index / perBin)
                let v = Float(abs(Int32(s))) / 32768
                if v > peaks[bin] { peaks[bin] = v }
                index += 1
            }
        }
        let top = peaks.max() ?? 0
        return top > 0 ? peaks.map { $0 / top } : peaks
    }
}
