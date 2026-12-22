import AVFoundation
import SwiftUI
import WebKit

/// The player that can open a media file: AVFoundation first, WebKit for WebM, the system synthesizer for MIDI.
enum PreviewMediaSource: Sendable {
    case native(URL)
    case web(URL)
    case midi(URL)

    static func resolve(_ url: URL) async -> PreviewMediaSource? {
        let ext = url.pathExtension.lowercased()
        if ext == "mid" || ext == "midi" {
            return (try? AVMIDIPlayer(contentsOf: url, soundBankURL: nil)) != nil ? .midi(url) : nil
        }
        if (try? await AVURLAsset(url: url).load(.isPlayable)) == true { return .native(url) }
        if ext == "webm" || ext == "weba" {
            // Name aside, only real Matroska data goes to WebKit.
            let handle = try? FileHandle(forReadingFrom: url)
            defer { try? handle?.close() }
            return (try? handle?.read(upToCount: 4)) == Data([0x1A, 0x45, 0xDF, 0xA3]) ? .web(url) : nil
        }
        if let mp3 = PreviewMediaSupport.unwrappedMP3(fromWAV: url),
           (try? await AVURLAsset(url: mp3).load(.isPlayable)) == true { return .native(mp3) }
        return nil
    }
}

/// WebKit's own media page for WebM (VP8 / VP9 / AV1, Opus / Vorbis), which AVFoundation cannot open.
struct WebMediaPreviewView: NSViewRepresentable {
    let url: URL

    final class Coordinator { var currentURL: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        return WKWebView(frame: .zero, configuration: configuration)
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.currentURL = url
        view.loadFileURL(url, allowingReadAccessTo: url)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.pauseAllMediaPlayback()
        view.loadHTMLString("", baseURL: nil)
        coordinator.currentURL = nil
    }
}

/// Plays Standard MIDI Files with the system sound bank.
struct MIDIPreviewView: View {
    let url: URL
    let fileName: String

    @State private var player: AVMIDIPlayer?
    @State private var isPlaying = false
    @State private var position: TimeInterval = 0

    var body: some View {
        VStack(spacing: 14) {
            Button(action: toggle) {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(player == nil)
            .accessibilityLabel(fileName)
            Text(fileName)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text("\(Self.clock(position)) / \(Self.clock(player?.duration ?? 0))")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
        .task(id: url) {
            stop()
            let loaded = try? AVMIDIPlayer(contentsOf: url, soundBankURL: nil)
            loaded?.prepareToPlay()
            player = loaded
            // Polled rather than using play()'s completion handler, which runs on an audio thread.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let player, isPlaying else { continue }
                position = player.currentPosition
                if !player.isPlaying { isPlaying = false }
            }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() {
        guard let player else { return }
        if isPlaying {
            player.stop()
            isPlaying = false
            return
        }
        if player.currentPosition >= player.duration { player.currentPosition = 0 }
        player.play(nil)
        isPlaying = true
    }

    private func stop() {
        player?.stop()
        player = nil
        isPlaying = false
        position = 0
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
