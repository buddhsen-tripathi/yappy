import Foundation

/// Something "Yappy, …" can do on the Mac. Apple's on-device model proposes one (`LocalModel.plan`);
/// `MacAction.validated` checks it against what was said before anything runs.
/// Every action here is harmless and easy to take back: it opens, plays, arranges or drafts.
/// Nothing is sent, deleted or bought.
enum MacAction: Equatable, Sendable {
    case openApp(URL, name: String)
    case openWebsite(URL)
    case openLatestDownload
    case media(MediaKey)
    case window(WindowLayout)
    case timer(minutes: Int)
    case emailDraft(subject: String)

    enum MediaKey: Int32, Sendable, CaseIterable {
        // NX_KEYTYPE_* from IOKit's ev_keymap.h.
        case volumeUp = 0, volumeDown = 1, mute = 7, playPause = 16, next = 17, previous = 18
    }

    enum WindowLayout: Sendable, CaseIterable {
        case leftHalf, rightHalf, full, center
    }

    /// What the model proposed, before it's checked: a kind and the words it took from the request.
    struct Draft: Equatable, Sendable {
        enum Kind: String, Sendable, CaseIterable {
            case answer, openApp, openWebsite, openLatestDownload
            case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute
            case windowLeft, windowRight, windowFull, windowCenter
            case timer, email
        }
        var kind: Kind
        var target = ""
        var minutes = 0
    }

    static let timerRange = 1...600

    /// The action to run, or nil when the draft is an answer or doesn't hold up against the request:
    /// an app or website has to be one the user named, and an app has to be installed.
    static func validated(_ draft: Draft, request: String, apps: [AppEntry]) -> MacAction? {
        let said = words(request)
        switch draft.kind {
        case .answer: return nil
        // "Open X" is an app or a site, whichever X turns out to be.
        case .openApp: return app(draft.target, said: said, apps: apps) ?? site(draft.target, said: said)
        case .openWebsite: return site(draft.target, said: said) ?? app(draft.target, said: said, apps: apps)
        case .openLatestDownload: return .openLatestDownload
        case .playPause: return .media(.playPause)
        case .nextTrack: return .media(.next)
        case .previousTrack: return .media(.previous)
        case .volumeUp: return .media(.volumeUp)
        case .volumeDown: return .media(.volumeDown)
        case .mute: return .media(.mute)
        case .windowLeft: return .window(.leftHalf)
        case .windowRight: return .window(.rightHalf)
        case .windowFull: return .window(.full)
        case .windowCenter: return .window(.center)
        case .timer: return timerRange.contains(draft.minutes) ? .timer(minutes: draft.minutes) : nil
        case .email:
            let subject = draft.target.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return subject.isEmpty ? nil : .emailDraft(subject: subject.capitalizingFirst)
        }
    }

    /// An installed app whose name the user said: the user's own words, not only the model's, have
    /// to lead to it ("recast" leads to Raycast; a model that names an app nobody said doesn't).
    private static func app(_ target: String, said: [String], apps: [AppEntry]) -> MacAction? {
        guard let app = AppEntry.match(target, in: apps), saysName(of: app, in: said) else { return nil }
        return .openApp(app.url, name: app.name)
    }

    /// Whether some run of up to four of the words said matches `app` by itself.
    static func saysName(of app: AppEntry, in said: [String]) -> Bool {
        for length in 1...4 where length <= said.count {
            for start in 0...(said.count - length)
            where AppEntry.match(said[start..<(start + length)].joined(separator: " "), in: [app]) != nil {
                return true
            }
        }
        return false
    }

    /// A website whose name the user said.
    private static func site(_ target: String, said: [String]) -> MacAction? {
        guard let url = website(target), let host = url.host(),
              let label = host.split(separator: ".").dropLast().last.map(String.init),
              said.joined().contains(normalized(label)) else { return nil }
        return .openWebsite(url)
    }

    /// "github dot com", "github.com" or "https://github.com/x" as an https URL with a real host.
    static func website(_ target: String) -> URL? {
        var t = target.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: " dot ", with: ".").replacingOccurrences(of: " ", with: "")
        if !t.hasPrefix("http://") && !t.hasPrefix("https://") { t = "https://" + t }
        guard let url = URL(string: t), url.scheme == "https" || url.scheme == "http",
              let host = url.host(), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return url
    }

    /// The mailto: link for a draft: a subject and nothing else, so nothing is addressed for the user.
    static func mailto(subject: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.queryItems = [URLQueryItem(name: "subject", value: subject)]
        return parts.url
    }

    /// The window's new frame on a screen's visible area (bottom-left origin, as AppKit measures).
    static func frame(_ layout: WindowLayout, in visible: CGRect) -> CGRect {
        switch layout {
        case .leftHalf: CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
        case .rightHalf: CGRect(x: visible.midX, y: visible.minY, width: visible.width / 2, height: visible.height)
        case .full: visible
        case .center:
            CGRect(x: visible.minX + visible.width * 0.15, y: visible.minY + visible.height * 0.1,
                   width: visible.width * 0.7, height: visible.height * 0.8)
        }
    }

    /// What the notch says once it's done.
    var badge: ActionBadge {
        switch self {
        case .openApp(_, let name): ActionBadge(symbol: "app.badge.checkmark", label: "Opened \(name)")
        case .openWebsite(let url): ActionBadge(symbol: "safari", label: "Opened \(url.host() ?? "the site")")
        case .openLatestDownload: ActionBadge(symbol: "arrow.down.circle", label: "Opened your last download")
        case .media(let key):
            switch key {
            case .playPause: ActionBadge(symbol: "playpause.fill", label: "Play / Pause")
            case .next: ActionBadge(symbol: "forward.fill", label: "Next")
            case .previous: ActionBadge(symbol: "backward.fill", label: "Previous")
            case .volumeUp: ActionBadge(symbol: "speaker.wave.3.fill", label: "Volume up")
            case .volumeDown: ActionBadge(symbol: "speaker.wave.1.fill", label: "Volume down")
            case .mute: ActionBadge(symbol: "speaker.slash.fill", label: "Mute")
            }
        case .window(let layout):
            switch layout {
            case .leftHalf: ActionBadge(symbol: "rectangle.lefthalf.filled", label: "Left half")
            case .rightHalf: ActionBadge(symbol: "rectangle.righthalf.filled", label: "Right half")
            case .full: ActionBadge(symbol: "rectangle.fill", label: "Full screen")
            case .center: ActionBadge(symbol: "rectangle.center.inset.filled", label: "Centered")
            }
        case .timer(let minutes): ActionBadge(symbol: "timer", label: "Timer · \(Self.duration(minutes))")
        case .emailDraft: ActionBadge(symbol: "envelope", label: "Email draft")
        }
    }

    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let (h, m) = minutes.quotientAndRemainder(dividingBy: 60)
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func normalized(_ text: String) -> String { words(text).joined() }
}

/// An installed app, by its name in Finder.
struct AppEntry: Equatable, Sendable {
    let name: String
    let url: URL

    static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                          "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    static func installed() -> [AppEntry] {
        folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }
                .map { AppEntry(name: String($0.dropLast(4)), url: URL(filePath: folder).appending(path: $0)) }
        }
    }

    /// The app a spoken name means: the same name, a name made of the words said ("chrome" is Google
    /// Chrome), one spelled almost the same, or one that sounds the same ("recast" is Raycast, "cloud"
    /// is Claude). The shortest name wins a tie; among sound-alikes, the closest spelling.
    static func match(_ spoken: String, in apps: [AppEntry]) -> AppEntry? {
        let target = MacAction.normalized(spoken)
        let said = Set(MacAction.words(spoken))
        guard target.count >= 2 else { return nil }
        let byLength = apps.sorted { $0.name.count < $1.name.count }
        if let exact = byLength.first(where: { MacAction.normalized($0.name) == target }) { return exact }
        if let named = byLength.first(where: { said.isSubset(of: Set(MacAction.words($0.name))) }) { return named }
        if let spelled = byLength.first(where: { Phonetics.jaroWinkler(MacAction.normalized($0.name), target) >= 0.92 }) {
            return spelled
        }
        // By sound: the same consonant skeleton, or nearly, and not wildly different spelling.
        let sound = Phonetics.metaphone(target)
        guard target.count >= 4, sound.count >= 2 else { return nil }
        let close = byLength.filter { app in
            let name = MacAction.normalized(app.name), nameSound = Phonetics.metaphone(name)
            let spelling = Phonetics.jaroWinkler(name, target)
            return (nameSound == sound && spelling >= 0.8)
                || (sound.count >= 4 && Phonetics.jaroWinkler(nameSound, sound) >= 0.93 && spelling >= 0.85)
        }
        return close.max { Phonetics.jaroWinkler(MacAction.normalized($0.name), target)
                           < Phonetics.jaroWinkler(MacAction.normalized($1.name), target) }
    }
}
