import Foundation

/// User preferences, backed by `UserDefaults`.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    @Published var defaultQuality: QualityPreference {
        didSet { defaults.set(defaultQuality.rawValue, forKey: Key.defaultQuality) }
    }

    /// Ask before downloading, so the user can change quality per video.
    @Published var confirmBeforeDownloading: Bool {
        didSet { defaults.set(confirmBeforeDownloading, forKey: Key.confirmBeforeDownloading) }
    }

    /// Use the yt-dlp that ships inside the app. Off only if you want to force
    /// the other paths for comparison.
    @Published var useEmbeddedYTDLP: Bool {
        didSet { defaults.set(useEmbeddedYTDLP, forKey: Key.useEmbeddedYTDLP) }
    }

    @Published var useRemoteResolver: Bool {
        didSet { defaults.set(useRemoteResolver, forKey: Key.useRemoteResolver) }
    }

    /// Try the yt-dlp server before the on-device extractor. Worth turning on
    /// when a server is always reachable, since yt-dlp keeps up with YouTube's
    /// changes far faster than any bundled extractor can.
    @Published var preferRemoteResolver: Bool {
        didSet { defaults.set(preferRemoteResolver, forKey: Key.preferRemoteResolver) }
    }

    @Published var remoteServerAddress: String {
        didSet { defaults.set(remoteServerAddress, forKey: Key.remoteServerAddress) }
    }

    @Published var remoteServerToken: String {
        didSet { defaults.set(remoteServerToken, forKey: Key.remoteServerToken) }
    }

    /// Let yt-dlp fetch the bytes itself, rather than handing the URL to a
    /// background URLSession.
    ///
    /// On by default because it is the path that works: googlevideo ties a
    /// media URL to the session that extracted it, and a separate request for
    /// the same URL can be refused however carefully its headers are copied.
    /// The cost is real -- such a transfer dies if iOS suspends the app, so
    /// the screen is held awake while one runs and the download will not
    /// continue in the background. Turn it off to get background downloads
    /// back.
    @Published var useYTDLPTransfer: Bool {
        didSet { defaults.set(useYTDLPTransfer, forKey: Key.useYTDLPTransfer) }
    }

    /// Fetch YouTube's captions alongside the video, when it has any.
    @Published var downloadSubtitles: Bool {
        didSet { defaults.set(downloadSubtitles, forKey: Key.downloadSubtitles) }
    }

    /// Language to ask for. yt-dlp may return a regional variant of it.
    @Published var subtitleLanguage: String {
        didSet { defaults.set(subtitleLanguage, forKey: Key.subtitleLanguage) }
    }

    /// Whether subtitles start visible when a video with them is opened.
    @Published var subtitlesOnByDefault: Bool {
        didSet { defaults.set(subtitlesOnByDefault, forKey: Key.subtitlesOnByDefault) }
    }

    /// Carried between videos, like a podcast app, rather than reset each time.
    @Published var playbackSpeed: Double {
        didSet { defaults.set(playbackSpeed, forKey: Key.playbackSpeed) }
    }

    @Published var saveToPhotos: Bool {
        didSet { defaults.set(saveToPhotos, forKey: Key.saveToPhotos) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.defaultQuality = defaults.string(forKey: Key.defaultQuality)
            .flatMap(QualityPreference.init(rawValue:)) ?? .fhd1080
        self.confirmBeforeDownloading = defaults.object(forKey: Key.confirmBeforeDownloading) as? Bool ?? true
        self.useEmbeddedYTDLP = defaults.object(forKey: Key.useEmbeddedYTDLP) as? Bool ?? true
        self.useRemoteResolver = defaults.bool(forKey: Key.useRemoteResolver)
        self.preferRemoteResolver = defaults.bool(forKey: Key.preferRemoteResolver)
        self.remoteServerAddress = defaults.string(forKey: Key.remoteServerAddress) ?? ""
        self.remoteServerToken = defaults.string(forKey: Key.remoteServerToken) ?? ""
        self.useYTDLPTransfer = defaults.object(forKey: Key.useYTDLPTransfer) as? Bool ?? true
        self.downloadSubtitles = defaults.object(forKey: Key.downloadSubtitles) as? Bool ?? true
        self.subtitleLanguage = defaults.string(forKey: Key.subtitleLanguage)
            ?? Locale.current.language.languageCode?.identifier ?? "en"
        self.subtitlesOnByDefault = defaults.object(forKey: Key.subtitlesOnByDefault) as? Bool ?? false
        // A stored 0 means "never set", not "frozen".
        let storedSpeed = defaults.double(forKey: Key.playbackSpeed)
        self.playbackSpeed = storedSpeed > 0 ? storedSpeed : 1
        self.saveToPhotos = defaults.bool(forKey: Key.saveToPhotos)
    }

    var remoteServerURL: URL? {
        let trimmed = remoteServerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        return URL(string: withScheme)
    }

    var embeddedYTDLPAvailable: Bool { EmbeddedYTDLPResolver.isAvailable }

    /// Builds the resolver chain that matches the current settings.
    ///
    /// Order matters: whichever copy of yt-dlp is enabled goes first, because
    /// it tracks YouTube's changes far better than anything hand-written. The
    /// built-in extractor stays last as the fallback that works with no server
    /// and no vendored runtime.
    func makeResolver() -> StreamResolver {
        var resolvers: [StreamResolver] = []

        var remote: RemoteResolver?
        if useRemoteResolver, let url = remoteServerURL {
            remote = RemoteResolver(
                baseURL: url,
                token: remoteServerToken.isEmpty ? nil : remoteServerToken
            )
        }

        if preferRemoteResolver, let remote { resolvers.append(remote) }
        if useEmbeddedYTDLP, EmbeddedYTDLPResolver.isAvailable {
            resolvers.append(EmbeddedYTDLPResolver())
        }
        if !preferRemoteResolver, let remote { resolvers.append(remote) }
        resolvers.append(InnerTubeResolver())

        return ResolverChain(resolvers: resolvers)
    }

    private enum Key {
        static let defaultQuality = "defaultQuality"
        static let confirmBeforeDownloading = "confirmBeforeDownloading"
        static let useEmbeddedYTDLP = "useEmbeddedYTDLP"
        static let useRemoteResolver = "useRemoteResolver"
        static let preferRemoteResolver = "preferRemoteResolver"
        static let remoteServerAddress = "remoteServerAddress"
        static let remoteServerToken = "remoteServerToken"
        static let useYTDLPTransfer = "useYTDLPTransfer"
        static let downloadSubtitles = "downloadSubtitles"
        static let subtitleLanguage = "subtitleLanguage"
        static let subtitlesOnByDefault = "subtitlesOnByDefault"
        static let playbackSpeed = "playbackSpeed"
        static let saveToPhotos = "saveToPhotos"
    }
}
