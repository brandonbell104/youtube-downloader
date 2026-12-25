#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const YTDLPBridgeErrorDomain;

typedef NS_ERROR_ENUM(YTDLPBridgeErrorDomain, YTDLPBridgeErrorCode) {
    YTDLPBridgeErrorRuntimeUnavailable = 1,
    YTDLPBridgeErrorInitializationFailed = 2,
    YTDLPBridgeErrorCallFailed = 3,
};

/// Hosts an embedded CPython interpreter and calls yt-dlp inside it.
///
/// iOS forbids spawning subprocesses, so yt-dlp cannot be run as a program.
/// It can, however, be imported as a library: the interpreter and yt-dlp's
/// pure-Python source both ship inside the app bundle, signed as part of the
/// app, and `resolve` calls straight into them. Nothing is downloaded or
/// executed at runtime beyond what shipped with the build.
///
/// Every call is serialised onto one queue and takes the GIL, so this is safe
/// to call from anywhere but will not run two extractions at once.
@interface YTDLPBridge : NSObject

@property (class, nonatomic, readonly) YTDLPBridge *shared;

/// YES when the runtime and the bundled packages are all present. NO means the
/// build was made without running `Scripts/fetch-python.sh`; callers should
/// fall back to another resolver rather than showing an error.
@property (nonatomic, readonly) BOOL available;

/// The bundled yt-dlp version, or nil if it can't be determined.
- (nullable NSString *)ytDlpVersion;

/// Runs `ytdlp_bridge.resolve(url)` and returns the JSON string it produced.
/// The JSON itself may describe a failure via an `error` key — that is yt-dlp
/// declining the link, not a bridge fault, and is reported through the JSON
/// rather than through `error`.
- (nullable NSString *)resolveJSONForURL:(NSString *)url error:(NSError **)error;

/// Runs `ytdlp_bridge.download(url, format, destination)`, letting yt-dlp
/// fetch the bytes itself rather than handing the URL to URLSession.
///
/// Blocks for the whole transfer and holds the interpreter, so call it from a
/// thread of its own. The transfer dies if iOS suspends the app, so the caller
/// is responsible for keeping the screen awake.
///
/// Cancel with `requestCancelOfDownloadTo:`; the lock is held here for the
/// duration, so cancellation cannot come through another call.
/// `format` is a yt-dlp format selector, not a bare id: downloading runs its
/// own extraction, and an id captured during resolve may not exist in it.
- (nullable NSString *)downloadJSONForURL:(NSString *)url
                                   format:(NSString *)format
                              destination:(NSString *)destination
                                    error:(NSError **)error;

/// Runs `ytdlp_bridge.subtitles(...)`, saving one WebVTT track beside the
/// video. `destinationStem` carries no extension: yt-dlp appends the language
/// and format, and the result says where the file actually landed.
///
/// A video with no captions is not a failure; the JSON then carries a null
/// `subtitles` and the caller carries on without them.
- (nullable NSString *)subtitlesJSONForURL:(NSString *)url
                           destinationStem:(NSString *)destinationStem
                                  language:(NSString *)language
                                     error:(NSError **)error;

/// Asks an in-flight download to stop, by writing the sentinel the Python side
/// checks on each progress callback. Safe to call from any thread.
- (void)requestCancelOfDownloadTo:(NSString *)destination;

@end

NS_ASSUME_NONNULL_END
