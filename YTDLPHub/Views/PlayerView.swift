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
    @State private var observer: Any?
    @State private var resumedFrom: Double?
    @State private var dragOffset: CGFloat = 0
    @State private var message: String?
    @State private var controlsVisible = true
    @State private var hideControls: Task<Void, Never>?
    @State private var hasPlayed = false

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
            messageLayer
        }
        .offset(y: dragOffset)
        // Simultaneous so AVKit still toggles its own controls on the same
        // tap; the two then appear and disappear together.
        .simultaneousGesture(TapGesture().onEnded { toggleControls() })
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
        .onDisappear {
            hideControls?.cancel()
            stop()
        }
    }

    private func toggleControls() {
        hideControls?.cancel()
        controlsVisible.toggle()
        if controlsVisible { scheduleHide() }
    }

    /// Fades the overlay out after a few idle seconds, the way the system's
    /// controls behave.
    ///
    /// AVKit does not publish whether its own controls are showing, so this
    /// mirrors them rather than following them: both toggle on the same tap,
    /// which keeps them together -- but only if they start together. They did
    /// not. This timer used to start when the view appeared while AVKit's
    /// starts when playback does, and a resume seek puts those seconds apart.
    /// Once apart, every tap flips both and they stay apart, which is why a
    /// stray extra tap appeared to fix it. It is now armed from the first
    /// frame actually played.
    private func scheduleHide() {
        hideControls?.cancel()
        hideControls = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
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
                    // Lifted clear of the transport bar while it is showing,
                    // and dropped back down to the bottom the moment it goes,
                    // rather than holding a gap for something not there.
                    .padding(.bottom, controlsVisible ? 96 : 24)
                    .animation(.easeInOut(duration: 0.25), value: controlsVisible)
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

            // Beside AVKit's AirPlay button, at the same height. That
            // button sits roughly 8-50pt in from the leading edge, so this
            // starts past it rather than on it -- the collision that moved
            // this control twice already.
            HStack(spacing: 20) {
                Spacer().frame(width: 64)
                // Always rendered. Hiding it when a video has no captions
                // left nothing to find and no way to tell whether subtitles
                // were off or simply absent.
                Button {
                    if cues.isEmpty {
                        show(item.hasSubtitles
                             ? "This video's subtitle file couldn't be read."
                             : "No subtitles were downloaded for this video. Library → hold the video → Get subtitles.")
                    } else {
                        showSubtitles.toggle()
                        show(showSubtitles ? "Subtitles on" : "Subtitles off")
                    }
                } label: {
                    Image(systemName: captionSymbol)
                }
                .opacity(cues.isEmpty ? 0.45 : 1)
                .accessibilityLabel(cues.isEmpty
                                    ? "No subtitles available"
                                    : (showSubtitles ? "Hide subtitles" : "Show subtitles"))

                Spacer()
            }
            .padding(.top, 2)
            .font(.title2)
            .foregroundStyle(.white)
            .padding()

            Spacer()

            if let resumedFrom {
                resumeNotice(resumedFrom)
            }
        }
        // Comes and goes with a tap, as the system's own controls do, so it
        // is not permanently parked over the picture.
        .opacity(controlsVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
        .allowsHitTesting(controlsVisible)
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

    private var captionSymbol: String {
        if cues.isEmpty { return "captions.bubble" }
        return showSubtitles ? "captions.bubble.fill" : "captions.bubble"
    }

    /// A short line over the video. Used for things the player would
    /// otherwise answer with silence, like a captions button that appears to
    /// do nothing because the video has none.
    private func show(_ text: String) {
        withAnimation { message = text }
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            withAnimation { if message == text { message = nil } }
        }
    }

    @ViewBuilder
    private var messageLayer: some View {
        if let message {
            VStack {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.7), in: Capsule())
                    .padding(.horizontal, 32)
                    .padding(.top, 72)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: - Playback

    private func start() {
        guard item.exists else { return }
        // Without this, playback is silenced by the ring/silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let player = AVPlayer(url: item.fileURL)
        player.allowsExternalPlayback = true
        self.player = player

        if item.hasSubtitles, let url = item.subtitleURL {
            cues = WebVTT.load(url)
        }
        showSubtitles = settings.subtitlesOnByDefault

        if let target = item.resumeTarget {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { _ in
                player.play()
            }
            resumedFrom = target
        } else {
            player.play()
        }

        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            tick(seconds: time.seconds)
        }
    }

    private func tick(seconds: Double) {
        guard seconds.isFinite else { return }

        if !hasPlayed, player?.timeControlStatus == .playing {
            hasPlayed = true
            scheduleHide()
        }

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
