import Foundation

/// One of YouTube's own playback clients.
///
/// The player endpoint returns different data depending on which client asks.
/// The TV and mobile clients hand back plain media URLs; the web client hands
/// back URLs whose signature has to be unscrambled with code from the page's
/// player JavaScript.
///
/// These identifiers are not a published API — they are what the official
/// YouTube apps send, and they change. If extraction starts failing, the
/// version strings here are the first thing to refresh (yt-dlp's
/// `_extractor/youtube/_base.py` tracks the current values).
struct InnerTubeClient: Sendable {
    var label: String
    var clientName: String
    var clientVersion: String
    var clientID: Int
    var userAgent: String
    var deviceMake: String?
    var deviceModel: String?
    var osName: String?
    var osVersion: String?
    /// True when this client's URLs may arrive scrambled.
    var mayReturnCipheredURLs: Bool

    var contextClient: [String: Any] {
        var client: [String: Any] = [
            "clientName": clientName,
            "clientVersion": clientVersion,
            "hl": "en",
            "gl": "US",
            "timeZone": "UTC",
            "utcOffsetMinutes": 0,
        ]
        if let deviceMake { client["deviceMake"] = deviceMake }
        if let deviceModel { client["deviceModel"] = deviceModel }
        if let osName { client["osName"] = osName }
        if let osVersion { client["osVersion"] = osVersion }
        return client
    }

    // MARK: - Known clients, in the order we try them
    //
    // Chosen by one criterion: whether googlevideo will serve the media URL
    // without a proof-of-origin token. YouTube now demands a `pot` parameter,
    // minted by running their obfuscated BotGuard JavaScript, for most client
    // identities -- and refuses the download with HTTP 403 without one.
    //
    // yt-dlp tracks this per client in GVS_PO_TOKEN_POLICY. As of yt-dlp
    // 2026.11.23, every client this app used before -- IOS, ANDROID_VR,
    // TVHTML5_SIMPLY_EMBEDDED_PLAYER and WEB -- is marked `required` for
    // HTTPS, which is exactly the 403 that was observed on device. The four
    // below are the ones still marked as needing no token. When extraction
    // starts failing again, that table in yt-dlp's `_extractor/youtube/_base.py`
    // is the thing to re-read, not the version strings alone.

    /// Apple Vision Pro. yt-dlp's own default when no JavaScript runtime is
    /// available, because it needs neither a token nor signature deciphering.
    static let visionOS = InnerTubeClient(
        label: "visionOS",
        clientName: "VISIONOS",
        clientVersion: "1.02",
        clientID: 101,
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        deviceMake: "Apple",
        deviceModel: "RealityDevice17,1",
        osName: "visionOS",
        osVersion: "26.5.23O471",
        mayReturnCipheredURLs: false
    )

    /// The YouTube Create/Producer iPhone app. Also needs no token and no
    /// player JavaScript.
    static let iosProducer = InnerTubeClient(
        label: "iOS Producer",
        clientName: "IOS_PRODUCER",
        clientVersion: "0.147.945",
        clientID: 92,
        userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        deviceMake: "Apple",
        deviceModel: "iPhone16,2",
        osName: "iPhone",
        osVersion: "18.3.2.22D82",
        mayReturnCipheredURLs: false
    )

    /// A Samsung smart TV. No token, but its URLs are ciphered, so it only
    /// works when the JavaScriptCore signature path succeeds.
    static let tvSamsung = InnerTubeClient(
        label: "Samsung TV",
        clientName: "TVHTML5",
        clientVersion: "5.20260707",
        clientID: 7,
        userAgent: "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1",
        deviceMake: "Samsung",
        deviceModel: "UKS9800",
        osName: "Tizen",
        osVersion: "2.4.0",
        mayReturnCipheredURLs: true
    )

    /// The generic living-room client. Same shape as the Samsung one and kept
    /// as a second chance at it.
    static let tv = InnerTubeClient(
        label: "TV",
        clientName: "TVHTML5",
        clientVersion: "7.20260707.07.00",
        clientID: 7,
        userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)",
        deviceMake: nil,
        deviceModel: nil,
        osName: nil,
        osVersion: nil,
        mayReturnCipheredURLs: true
    )

    /// Token-free clients first, and among those the ones that also avoid
    /// signature deciphering.
    static let orderedDefaults: [InnerTubeClient] = [.visionOS, .iosProducer, .tvSamsung, .tv]
}
