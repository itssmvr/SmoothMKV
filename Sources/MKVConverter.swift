import SwiftUI
import AVKit
import UniformTypeIdentifiers
import ffmpegkit

enum ConvertError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        if case .failed(let log) = self { return String(log.suffix(600)) }
        return nil
    }
}

enum MKVConverter {
    private static func tempMP4(_ tag: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(tag)-\(UUID().uuidString).mp4")
    }

    private static func run(_ args: [String]) async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = FFmpegKit.execute(withArguments: args)
            let code = session?.getReturnCode()
            if ReturnCode.isCancel(code) { throw CancellationError() }
            guard ReturnCode.isSuccess(code) else {
                throw ConvertError.failed(session?.getOutput() ?? "FFmpeg failed")
            }
        }.value
    }

    private static let encode = ["-c:v", "h264_videotoolbox", "-b:v", "16M",
                                 "-allow_sw", "1"]

    private static func canPlay(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let ok = try? await track.load(.isDecodable) else { return false }
        return ok
    }

    /// Koi bhi video -> MP4, saare audio tracks ke saath
    static func makePlayable(_ input: URL) async throws -> URL {
        let output = tempMP4("play")
        // 0:V = asli video (cover art nahi), 0:a? = SAARE audio
        let base = ["-y", "-i", input.path, "-map", "0:V:0", "-map", "0:a?"]
        // iPhone par chalne wala audio seedha copy (tez), warna AAC
        let streams = FFprobeKit.getMediaInformation(input.path)?
            .getMediaInformation()?.getStreams() as? [StreamInformation] ?? []
        let codecs = streams.filter { $0.getType() == "audio" }.map { $0.getCodec() ?? "" }
        let canCopy = codecs.allSatisfy { ["aac", "ac3", "eac3", "mp3", "alac"].contains($0) }
        let audio = canCopy ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "256k"]
        let subtitles = [["-map", "0:s?", "-c:s", "mov_text"], ["-sn"]]
        let videos = [
            ["-c:v", "copy", "-tag:v", "hvc1"],
            ["-c:v", "copy"],
            ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"] + encode
        ]
        var lastError: Error = ConvertError.failed("Ye video convert nahi hui")
        for video in videos {
            for subs in subtitles {
                do {
                    try await run(base + subs + video + audio
                                  + ["-movflags", "+faststart", output.path])
                    if await canPlay(output) { return output }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                }
            }
        }
        throw lastError
    }

    /// 60 fps, saare audio aur subtitle tracks copy
    static func convertTo60(_ input: URL) async throws -> URL {
        let output = tempMP4("60fps")
        let filter = "minterpolate=fps=60:mi_mode=mci:mc_mode=obmc:me_mode=bidir:me=epzs,format=yuv420p"
        try await run(["-y", "-i", input.path,
                       "-map", "0:V:0", "-map", "0:a?", "-map", "0:s?",
                       "-vf", filter] + encode
                      + ["-c:a", "copy", "-c:s", "copy",
                         "-movflags", "+faststart", output.path])
        return output
    }
}

struct MKVView: View {
    @State private var picking = false
    @State private var source: URL?
    @State private var result: URL?
    @State private var player: AVPlayer?
    @State private var status = "Video select karo"
    @State private var busy = false

    private var types: [UTType] {
        [.item]
    }

    var body: some View {
        VStack(spacing: 16) {
            if let player { VideoPlayer(player: player).frame(height: 300) }
            Text(status).font(.footnote).multilineTextAlignment(.center)
            if busy {
                ProgressView()
                Button("Cancel") { FFmpegKit.cancel() }
            }
            Button("Select video") { picking = true }.disabled(busy)
            Button("Convert to 60 fps") { convert() }
                .disabled(busy || source == nil)
            if let result { ShareLink("Save / Share", item: result) }
        }
        .padding()
        .onAppear { try? AVAudioSession.sharedInstance().setCategory(.playback) }
        .fileImporter(isPresented: $picking, allowedContentTypes: types) { picked in
            if case .success(let url) = picked { open(url) }
        }
    }

    private func open(_ url: URL) {
        work("Video khul rahi hai…") {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let local = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(url.pathExtension)")
            try FileManager.default.copyItem(at: url, to: local)
            let playable = try await MKVConverter.makePlayable(local)
            try? FileManager.default.removeItem(at: local)
            source = playable
            result = nil
            player = AVPlayer(url: playable)
            status = "Ready"
        }
    }

    private func convert() {
        guard let source else { return }
        work("60 fps ban raha hai, app band mat karo…") {
            let out = try await MKVConverter.convertTo60(source)
            result = out
            player = AVPlayer(url: out)
            status = "Ho gaya ✅"
        }
    }

    private func work(_ message: String, _ job: @escaping @MainActor () async throws -> Void) {
        busy = true
        status = message
        UIApplication.shared.isIdleTimerDisabled = true
        Task { @MainActor in
            do { try await job() }
            catch { status = "Error: \(error.localizedDescription)" }
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
