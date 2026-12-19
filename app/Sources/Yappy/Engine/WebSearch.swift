import Foundation

/// "Yappy, search …": sends only the query to search.heyyappy.com and gets back up to five web results.
/// The server asks TinyFish with its own key and keeps nothing (`search/README.md`).
/// No cookies, no cache, no identifiers.
enum WebSearch {
    static let endpoint = URL(string: "https://search.heyyappy.com/search")!
    /// The server refuses longer queries; counted in Unicode scalars, as the server counts.
    static let maxQueryLength = 300
    static let timeout: TimeInterval = 10

    struct Result: Decodable, Equatable, Sendable {
        let title: String
        let url: URL
        let snippet: String
    }

    enum Failure: Error, Equatable, Sendable {
        /// Empty or over 300 characters; nothing was sent.
        case invalidQuery
        /// The service is off or busy (503, 429); trying later may work.
        case unavailable
        /// No answer, a timeout, an error status or a body that isn't results.
        case failed
    }

    /// The request URL for a query, or nil when it is empty or too long.
    static func url(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maxQueryLength,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        // Built by hand: URLComponents leaves "+" and "&" alone, and the server would read them as syntax.
        return URL(string: endpoint.absoluteString + "?q=" + encoded)
    }

    /// Searches the web for `query`. Throws `Failure`, or `CancellationError` if the task is cancelled.
    static func search(_ query: String) async throws -> [Result] {
        guard let url = url(for: query) else { throw Failure.invalidQuery }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure.failed
        }
        return try results(data, (response as? HTTPURLResponse)?.statusCode)
    }

    /// What a response means: results for 200, otherwise the matching failure.
    static func results(_ data: Data, _ status: Int?) throws -> [Result] {
        switch status {
        case 200:
            do { return try decode(data) } catch { throw Failure.failed }
        case 429, 503:
            throw Failure.unavailable
        default:
            throw Failure.failed
        }
    }

    /// The server's `{"results":[…]}`, keeping at most five results with a title and an http(s) URL.
    static func decode(_ data: Data) throws -> [Result] {
        let raw = try JSONDecoder().decode(Envelope.self, from: data).results
        let kept = raw.compactMap { item -> Result? in
            guard let title = item.title, let link = item.url, let url = URL(string: link),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = url.host(), !host.isEmpty else { return nil }
            return Result(title: title, url: url, snippet: item.snippet ?? "")
        }
        return Array(kept.prefix(5))
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private struct Envelope: Decodable { let results: [Item] }

    /// One result as sent, read field by field so one odd entry doesn't sink the rest.
    private struct Item: Decodable {
        let title: String?
        let url: String?
        let snippet: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try? c.decode(String.self, forKey: .title)
            url = try? c.decode(String.self, forKey: .url)
            snippet = try? c.decode(String.self, forKey: .snippet)
        }

        private enum CodingKeys: String, CodingKey { case title, url, snippet }
    }
}
