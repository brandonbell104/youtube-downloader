import AVKit
import Combine
import SwiftUI

/// Full-screen playback for a library item, straight off the local file.
struct PlayerView: View {
    let item: LibraryItem

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var cues: [SubtitleCue] = []
    @State private var currentCue: String?
    @State private var showSubtitles = true
    @State private var speed: Double = 1
    @State private var observer: Any?
    @State private var resumedFrom: Double?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                    Text("This file is no longer on the device.")
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.white)
            }

            subtitleLayer
            controlsLayer
        }
        .offset(y: dragOffset)
        // Simultaneous, so AVKit still gets its own taps and scrubs. Only
        // downward drags that are clearly vertical count, which keeps the
        // scrubber -- a horizontal drag -- out of it.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard isDismissDrag(value.translation) else { return }
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    let farEnough = value.translation.height > 140
                    let flicked = value.predictedEndTranslation.height > 320
                    if isDismissDrag(value.translation), farEnough || flicked {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .statusBarHidden()
        .onAppear(perform: start)
        .onDisappear(perform: stop)
    }

    /// Downward, and more vertical than horizontal. The ratio is what stops a
    /// slightly sloped scrub from throwing the player away mid-video.
    private func isDismissDrag(_ translation: CGSize) -> Bool {
        translation.height > 0 && translation.height > abs(translation.width) * 1.5
    }

    // MARK: - Overlays

    /// Drawn by the app rather than by AVFoundation, which will not take a
    /// sidecar .vtt against a local file. Sat above the system controls'
    /// resting place so it stays readable while they are hidden.
    @ViewBuilder
    private var subtitleLayer: some View {
        if showSubtitles, let currentCue, !currentCue.isEmpty {
            VStack {
                Spacer()
                Text(currentCue)
                    .font(.system(size: 20, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 96)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var controlsLayer: some View {
        VStack {
            // Centred, non-interactive, and purely a hint that the view can be
            // pulled down -- a gesture nobody finds unless it is advertised.
            Capsule()
                .fill(.white.opacity(0.5))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .allowsHitTesting(false)

            // Leading edge on purpose. These used to sit top-right, on top of
            // AVKit's own volume and routing controls, so the two fought for
            // the same corner.
            HStack(spacing: 16) {
                if !cues.isEmpty {
                    Button {
                        showSubtitles.toggle()
                    } label: {
                        Image(systemName: showSubtitles ? "captions.bubble.fill" : "captions.bubble")
                    }
                    .accessibilityLabel(showSubtitles ? "Hide subtitles" : "Show subtitles")
                }

                Menu {
                    Picker("Speed", selection: $speed) {
                        ForEach(Self.speeds, id: \.self) { value in
                            Text(Self.label(for: value)).tag(value)
                        }
                    }
                } label: {
                    Text(Self.label(for: speed))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                }
                .accessibilityLabel("Playback speed")

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel("Close")

                Spacer()
            }
            .font(.title2)
            .foregroundStyle(.white)
            .padding()

            Spacer()

            if let resumedFrom {
                resumeNotice(resumedFrom)
            }
        }
        .onChange(of: speed) { _, newValue in
            apply(speed: newValue)
            settings.playbackSpeed = newValue
        }
    }

    /// Says where playback picked up, and offers to go back to the start --
    /// resuming silently is disorienting when it is not what you wanted.
    private func resumeNotice(_ seconds: Double) -> some View {
        HStack(spacing: 12) {
            Text("Resumed at \(Formatters.duration(seconds: seconds))")
            Button("Start over") {
                player?.seek(to: .zero)
                library.clearPlaybackPosition(for: item.id)
                withAnimation { resumedFrom = nil }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .font(.footnote)
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(.bottom, 140)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task {
            // Long enough to notice, short enough not to sit over the video.
            try? await Task.sleep(for: .seconds(6))
            withAnimation { resumedFrom = nil }
        }
    }

    // MARK: - Playback

    private static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    private static func label(for speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%g×", speed)
    }

    private func start() {
        guard item.exists else { return }
        // Without this, playback is silenced by the ring/silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let playerItem = AVPlayerItem(url: item.fileURL)
        // Keeps speech intelligible well past 2×, where the default algorithm
        // starts to sound artificial.
        playerItem.audioTimePitchAlgorithm = .timeDomain

        let player = AVPlayer(playerItem: playerItem)
        player.allowsExternalPlayback = true
        self.player = player

        if item.hasSubtitles, let url = item.subtitleURL {
            cues = WebVTT.load(url)
        }
        showSubtitles = settings.subtitlesOnByDefault
        speed = settings.playbackSpeed

        if let target = item.resumeTarget {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { _ in
                apply(speed: speed)
                player.play()
            }
            resumedFrom = target
        } else {
            apply(speed: speed)
            player.play()
        }

        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            tick(seconds: time.seconds)
        }
    }

    private func apply(speed: Double) {
        guard let player else { return }
        // defaultRate is what play() resumes at; rate only bites while playing.
        player.defaultRate = Float(speed)
        if player.timeControlStatus == .playing {
            player.rate = Float(speed)
        }
    }

    private func tick(seconds: Double) {
        guard seconds.isFinite else { return }

        if showSubtitles || !cues.isEmpty {
            let match = cues.first { $0.covers(seconds) }?.text
            if match != currentCue { currentCue = match }
        }

        // Near the end there is nothing worth resuming into, so the position
        // is forgotten rather than parking the next play on the credits.
        if let duration = item.duration, duration > 0, seconds >= duration - 15 {
            library.clearPlaybackPosition(for: item.id)
        } else {
            library.updatePlaybackPosition(seconds, for: item.id)
        }
    }

    private func stop() {
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        if let current = player?.currentTime().seconds, current.isFinite {
            tick(seconds: current)
        }
        player?.pause()
        player = nil
        // Hand audio back to whatever was playing before.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
