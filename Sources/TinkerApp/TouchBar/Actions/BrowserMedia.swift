import AppKit
import TouchBarCore

/// Controls video in a browser tab (YouTube, Netflix, anything with a <video>) by injecting
/// JavaScript via AppleScript.
///
/// This needs two things the user must enable once, documented in the README:
///   • Automation permission for MyTouchBar → the browser (prompted on first use).
///   • "Allow JavaScript from Apple Events" in the browser's Develop/Developer menu.
/// If either is missing the injection errors; we log and no-op rather than disrupt anything.
enum BrowserMedia {
    /// Sends a play/pause/skip to the front tab. Queued on `ScriptRunner.mediaQueue`, so a read the
    /// caller queues right after runs after the command and sees its effect. A read already there
    /// is cancelled first (`ScriptRunner.cancelMediaReads`) so the tap doesn't wait behind it.
    static func perform(_ command: MediaCommand, browser: BrowserChoice) {
        let js = javaScript(for: command)
        ScriptRunner.cancelMediaReads()
        ScriptRunner.mediaQueue.async(qos: .userInitiated) {
            for app in browsers(for: browser) where isRunning(app.bundleID) {
                if run(appleScript: script(app: app, js: js), label: "browser.\(command)") { return }
            }
        }
    }

    /// Seeks the front tab's `<video>` to a fraction (0…1) of its duration.
    static func seek(toFraction fraction: Double, browser: BrowserChoice = .auto) {
        let f = min(1, max(0, fraction))
        let js = "var v=document.querySelector('video'); if(v&&isFinite(v.duration)){v.currentTime=v.duration*\(f);}"
        ScriptRunner.cancelMediaReads()
        ScriptRunner.mediaQueue.async(qos: .userInitiated) {
            for app in browsers(for: browser) where isRunning(app.bundleID) {
                if run(appleScript: script(app: app, js: js), label: "browser.seek") { return }
            }
        }
    }

    /// Reads the `<video>` and page metadata of the given browsers, returning a
    /// `state␟artist␟title␟…␟rate␟app` string in the shape parseNowPlaying expects. For Netflix
    /// the fields carry artist=show, title=episode, album=season/episode marker (e.g. "S1:E1"),
    /// and the site (e.g. "Netflix"/"YouTube") is the sourceSite field; `app` is the browser the
    /// video is in. Returns nil when none of them has a playable video, or JS-from-Apple-Events is
    /// disabled.
    ///
    /// Prefers an actively PLAYING video: the front tab if it's playing, else (for a browser in
    /// `sweep`) a playing video in any media tab, so Netflix/YouTube keeps showing while you're
    /// on another tab, and a paused tab never hijacks the one that's actually playing. Only if
    /// nothing is playing does a paused front-tab video win. Sweep only a browser producing
    /// audio: a background tab can't be playing without it, and the sweep is the expensive part.
    ///
    /// One osascript per browser (front tab and sweep in the same script). Synchronous: call it
    /// on `ScriptRunner.mediaQueue`. Once `ticket` is cancelled (a command was sent) it returns nil
    /// without reading the rest; the caller checks the ticket and reads again.
    nonisolated static func readNowPlaying(from targets: [MediaBrowser], sweep: Set<MediaBrowser>,
                                           ticket: MediaReadTicket) -> String? {
        var pausedFallback: String?
        for app in targets where isRunning(app.bundleID) {
            if ticket.isCancelled { return nil }
            let source = readScript(app: app, sweep: sweep.contains(app))
            guard let raw = nonEmpty(runReturning(appleScript: source, label: "browser.read \(app.appName)",
                                                  ticket: ticket)) else {
                continue
            }
            let tagged = raw + nowPlayingDelimiter + app.appName
            if raw.hasPrefix("playing") { return tagged }
            if pausedFallback == nil { pausedFallback = tagged }
        }
        return pausedFallback
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    /// Reports the current `<video>` as
    /// `state␟show␟episodeName␟artwork␟position␟duration␟seasonEpisode␟site␟rate`.
    /// Netflix: the video-title node holds the show (`h4`) plus season/episode + episode-name
    /// spans; we split them so the widget can stack "Show · S1:E1" over the episode name. When
    /// that node isn't present (browse page / ads) we return empty rather than the bare site
    /// name, so the widget never flips to a meaningless "Netflix".
    /// YouTube (and other single-video sites): no episode structure — the title comes from the
    /// watch page's title text node (`h1.ytd-watch-metadata yt-formatted-string`, scoped to the
    /// node itself so a SponsorBlock chapter label injected as a *sibling* inside the `<h1>` can't
    /// leak in; then the bare `h1`, the miniplayer title, and `document.title` minus its
    /// " - YouTube" suffix, as fallbacks — parseNowPlaying also drops any leading chapter line as a
    /// backstop), and the uploader's channel goes in the show
    /// slot, read from the owner renderer (`ytd-video-owner-renderer`/`#owner`) — scoped there on
    /// purpose so the recommendations sidebar's channel names can't leak in — so the widget shows
    /// "YouTube · channel" above the title. Artwork is left empty on purpose; the widget shows
    /// the site's brand icon (the YouTube play glyph / the Netflix mark) instead of a thumbnail.
    /// `rate` is the video's playbackRate, so the playhead extrapolates at 1.5× when it plays at 1.5×.
    /// Empty string when there is no seekable video, so the caller falls back to the music players.
    private static let readJavaScript = """
    (function(){var v=document.querySelector('video');\
    if(!v||!isFinite(v.duration)||v.duration<=0)return '';\
    var d=String.fromCharCode(31);var s=v.paused?'paused':'playing';\
    var h=location.hostname.replace('www.','');\
    var site=h.indexOf('netflix')>=0?'Netflix':(h.indexOf('youtube')>=0?'YouTube':h);\
    var show='',ep='',se='';\
    if(site==='Netflix'){\
      if(location.pathname.indexOf('/watch')<0)return '';\
      var box=document.querySelector('[data-uia=video-title]');\
      if(box){\
        var hh=box.querySelector('h4');show=hh?hh.innerText.trim():'';\
        var sp=box.querySelectorAll('span');\
        if(sp.length>=2){se=sp[0].innerText.trim();ep=sp[1].innerText.trim();}\
        else if(sp.length===1){ep=sp[0].innerText.trim();}\
        if(!ep){ep=show;show='';}\
      }\
    } else {\
      var t=document.querySelector('h1.ytd-watch-metadata yt-formatted-string')||document.querySelector('h1.ytd-watch-metadata');\
      if(!t){t=document.querySelector('.video-title, h4.ellipsize-text');}\
      ep=(t?t.innerText:'' ).trim();\
      if(!ep){ep=(document.title||site).replace(/ - YouTube$/,'');}\
      if(site==='YouTube'){\
        var cl=document.querySelector('ytd-video-owner-renderer ytd-channel-name a, #owner #channel-name a');\
        show=cl?cl.innerText.trim():'';\
      }\
    }\
    var art='';\
    return s+d+show+d+ep+d+art+d+v.currentTime+d+v.duration+d+se+d+site+d+(v.playbackRate||1);})();
    """

    private static func browsers(for choice: BrowserChoice) -> [MediaBrowser] {
        switch choice {
        case .safari: return [.safari]
        case .chrome: return [.chrome]
        case .auto: return [.chrome, .safari]   // try Chrome first; either may be closed
        }
    }

    /// The JS run inside the tab. YouTube/Netflix expose a <video>; skipping uses the site's
    /// own buttons where a raw <video> can't seek chapters.
    private static func javaScript(for command: MediaCommand) -> String {
        switch command {
        case .playPause:
            return "var v=document.querySelector('video'); if(v){v.paused?v.play():v.pause();}"
        case .next:
            return """
            (function(){var b=document.querySelector('.ytp-next-button, [data-uia=\\'next-episode-seamless-button\\']');\
            if(b){b.click();}else{var v=document.querySelector('video');if(v){v.currentTime+=10;}}})();
            """
        case .previous:
            return """
            (function(){var b=document.querySelector('.ytp-prev-button');\
            if(b){b.click();}else{var v=document.querySelector('video');if(v){v.currentTime-=10;}}})();
            """
        }
    }

    /// Escapes JavaScript for embedding in an AppleScript string literal.
    private static func escaped(_ js: String) -> String {
        js.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func script(app: MediaBrowser, js: String) -> String {
        let quoted = escaped(js)
        if app == .chrome {
            return """
            tell application "Google Chrome"
              if (count of windows) is 0 then return
              tell active tab of front window to execute javascript "\(quoted)"
            end tell
            """
        }
        return """
        tell application "Safari"
          if (count of windows) is 0 then return
          do JavaScript "\(quoted)" in current tab of front window
        end tell
        """
    }

    /// Hosts worth injecting into when sweeping BACKGROUND tabs.
    ///
    /// Reading `URL of t` is a cheap property fetch; `execute javascript` is an Apple Event that
    /// also has to wake a frozen background tab. Measured on a 28-tab window that cost seconds per
    /// tab — a full unfiltered sweep ran well past `ScriptRunner`'s 15s watchdog and was killed
    /// every single time, so a background video was never found and the poller burned its whole
    /// duty cycle retrying. Filtering by URL first keeps the sweep to the handful of tabs that
    /// could plausibly be playing something.
    ///
    /// This bounds only the background sweep. The ACTIVE tab is always read unfiltered (see
    /// `readScript(app:sweep:)`), so a video on any site still works on the tab you're looking at.
    private static let mediaHosts = [
        "netflix.com", "youtube.com", "youtu.be", "primevideo.com", "disneyplus.com",
        "max.com", "hbomax.com", "twitch.tv", "vimeo.com", "plex.tv", "spotify.com",
        "stan.com.au", "binge.com.au", "iview.abc.net.au", "9now.com.au", "10play.com.au",
    ]

    /// An AppleScript boolean testing `variable` against `mediaHosts`.
    private static func mediaHostTest(_ variable: String) -> String {
        mediaHosts.map { "\(variable) contains \"\($0)\"" }.joined(separator: " or ")
    }

    /// The read script for one browser: `readJavaScript` in the front tab; if that isn't playing
    /// and `sweep` is set, in every media tab of every window, returning the first PLAYING result
    /// (so a video playing in a background tab is still found); else the front tab's result (a
    /// paused video, or ""). Front tab and sweep share one osascript, which halves the launches of
    /// the old front-tab-then-sweep pair. `readJavaScript` returns "" for tabs without a seekable
    /// video, and paused tabs are skipped in the sweep so an idle media tab can never hijack a
    /// playing one elsewhere.
    ///
    /// Only the JavaScript is wrapped in `try`: the first Apple Event (`count of windows`) still
    /// fails the script when Automation is denied, so ScriptRunner logs the -1743 hint. A caught
    /// JS failure (JS from Apple Events turned off) is `log`-ged to stderr instead.
    private static func readScript(app: MediaBrowser, sweep: Bool) -> String {
        let js = escaped(readJavaScript)
        let front: String
        let inTab: String
        switch app {
        case .chrome:
            front = "execute (active tab of front window) javascript \"\(js)\""
            inTab = "execute t javascript \"\(js)\""
        case .safari:
            front = "do JavaScript \"\(js)\" in current tab of front window"
            inTab = "do JavaScript \"\(js)\" in t"
        }
        let sweepBlock = !sweep ? "" : """
              repeat with w in windows
                repeat with t in tabs of w
                  set u to ""
                  try
                    set u to (URL of t) as text
                  end try
                  if \(mediaHostTest("u")) then
                    try
                      set r to (\(inTab))
                    on error
                      set r to ""
                    end try
                    if r is not missing value and r is not "" and r starts with "playing" then return r
                  end if
                end repeat
              end repeat

            """
        return """
        tell application "\(app.appName)"
          if (count of windows) is 0 then return ""
          set frontResult to ""
          try
            set frontResult to (\(front))
          on error errMsg number errNum
            log ("\(app.appName) front tab read failed " & errNum & ": " & errMsg)
          end try
          if frontResult is missing value then set frontResult to ""
          if frontResult starts with "playing" then return frontResult
        \(sweepBlock)  return frontResult
        end tell
        """
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// A read gives up after this long, so a hung tab can't hold the one media-script thread (and
    /// every command queued behind it) for the default 15 s.
    private static let readTimeout: TimeInterval = 6

    /// Runs an AppleScript via a separate `osascript` process (see `ScriptRunner.runAppleScript`),
    /// reporting only success/failure. In-process `NSAppleScript` shares thread-unsafe global state
    /// and segfaults when two scripts run concurrently; a subprocess isolates it.
    /// A non-nil result means osascript exited cleanly (the early-return scripts print nothing, so
    /// an empty string still counts as success). Gives up after `mediaCommandTimeout`, so with
    /// `.auto` a hung Chrome and then Safari hold the media thread 8 s at most.
    @discardableResult
    private static func run(appleScript source: String, label: String) -> Bool {
        ScriptRunner.runAppleScript(source, timeout: ScriptRunner.mediaCommandTimeout, label: label) != nil
    }

    /// Like `run`, but returns the script's string result (the injected JS's return value).
    /// nil on any error — a closed browser, denied Automation, or JS-from-Apple-Events off — or
    /// when `ticket` was cancelled.
    private nonisolated static func runReturning(appleScript source: String, label: String,
                                                 ticket: MediaReadTicket) -> String? {
        ScriptRunner.runAppleScript(source, timeout: readTimeout, label: label, ticket: ticket)
    }
}
