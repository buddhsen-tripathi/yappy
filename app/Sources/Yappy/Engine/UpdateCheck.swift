import Foundation

/// Once a day, asks heyyappy.com which version is current. Nothing about you is sent and nothing is
/// installed: a newer version shows as "Update available", and the download is yours to click.
enum UpdateCheck {
    static let feed = URL(string: "https://heyyappy.com/version.json")!
    static let download = URL(string: "https://heyyappy.com/download")!
    static let interval: Duration = .seconds(24 * 60 * 60)

    private struct Latest: Decodable { let version: String }

    /// This build's version; nil under `swift run`, which has no bundle to compare.
    static var current: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    /// Dotted versions compared number by number: "0.1.10" is newer than "0.1.9".
    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = installed.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) where (i < a.count ? a[i] : 0) != (i < b.count ? b[i] : 0) {
            return (i < a.count ? a[i] : 0) > (i < b.count ? b[i] : 0)
        }
        return false
    }

    /// The version on the site, if it answered.
    static func latest() async -> String? {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: feed),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let latest = try? JSONDecoder().decode(Latest.self, from: data) else { return nil }
        return latest.version
    }

    /// Checks now and records a newer version on `state`.
    @MainActor static func run(_ state: AppState) async {
        guard let current, let latest = await latest() else { return }
        state.update = isNewer(latest, than: current) ? latest : nil
        state.updateCheckedAt = Date()
    }
}
