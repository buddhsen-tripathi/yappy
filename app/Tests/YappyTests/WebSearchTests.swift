import Foundation
import Testing
@testable import Yappy

/// "Yappy, search …" without the network: the request URL, the server's JSON, and what each status means.
@Suite("Web search")
struct WebSearchTests {
    @Test func urlCarriesOnlyTheQuery() throws {
        let url = try #require(WebSearch.url(for: "swift concurrency"))
        #expect(url.absoluteString == "https://search.heyyappy.com/search?q=swift%20concurrency")
    }

    @Test func urlEncodesEverythingTheServerCouldMisread() throws {
        let url = try #require(WebSearch.url(for: "c++ & rust = fun? #1 café/日本"))
        #expect(url.absoluteString == "https://search.heyyappy.com/search?q="
            + "c%2B%2B%20%26%20rust%20%3D%20fun%3F%20%231%20caf%C3%A9%2F%E6%97%A5%E6%9C%AC")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items == [URLQueryItem(name: "q", value: "c++ & rust = fun? #1 café/日本")])
    }

    @Test func urlTrimsAndRefusesEmptyOrLongQueries() {
        #expect(WebSearch.url(for: "  weather  \n")?.absoluteString == "https://search.heyyappy.com/search?q=weather")
        #expect(WebSearch.url(for: "") == nil)
        #expect(WebSearch.url(for: "   \n") == nil)
        #expect(WebSearch.url(for: String(repeating: "a", count: 300)) != nil)
        #expect(WebSearch.url(for: String(repeating: "a", count: 301)) == nil)
        // Counted as the server counts: "é" written as e + accent is two.
        #expect(WebSearch.url(for: String(repeating: "e\u{301}", count: 150)) != nil)
        #expect(WebSearch.url(for: String(repeating: "e\u{301}", count: 151)) == nil)
    }

    @Test func decodesResults() throws {
        let json = #"""
        {"results":[
          {"title":"Concurrency","url":"https://swift.org/c","snippet":"Async and await."},
          {"title":"No snippet","url":"http://example.com/2"}
        ]}
        """#
        let results = try WebSearch.decode(Data(json.utf8))
        #expect(results == [
            .init(title: "Concurrency", url: URL(string: "https://swift.org/c")!, snippet: "Async and await."),
            .init(title: "No snippet", url: URL(string: "http://example.com/2")!, snippet: ""),
        ])
    }

    @Test func dropsResultsThatArentWebPages() throws {
        let json = #"""
        {"results":[
          {"title":"Script","url":"javascript:alert(1)","snippet":"x"},
          {"title":"File","url":"file:///etc/hosts","snippet":"x"},
          {"title":"Mail","url":"mailto:someone@example.com","snippet":"x"},
          {"title":"App","url":"x-apple.systempreferences:com.apple.preference","snippet":"x"},
          {"title":"No host","url":"https:///path","snippet":"x"},
          {"title":"Not a URL","url":"","snippet":"x"},
          {"title":7,"url":"https://example.com/odd-title"},
          {"url":"https://example.com/no-title"},
          {"title":"Kept","url":"HTTPS://example.com/kept","snippet":"y"}
        ]}
        """#
        let results = try WebSearch.decode(Data(json.utf8))
        #expect(results.map(\.title) == ["Kept"])
    }

    @Test func keepsAtMostFive() throws {
        let items = (1...8).map { #"{"title":"\#($0)","url":"https://example.com/\#($0)","snippet":""}"# }
        let results = try WebSearch.decode(Data(#"{"results":[\#(items.joined(separator: ","))]}"#.utf8))
        #expect(results.map(\.title) == ["1", "2", "3", "4", "5"])
    }

    @Test func emptyResultsAreNotAnError() throws {
        #expect(try WebSearch.decode(Data(#"{"results":[]}"#.utf8)).isEmpty)
    }

    @Test func statusMeansWhatTheServerSays() throws {
        let ok = Data(#"{"results":[{"title":"A","url":"https://a.example","snippet":"s"}]}"#.utf8)
        #expect(try WebSearch.results(ok, 200).count == 1)
        #expect(throws: WebSearch.Failure.unavailable) { try WebSearch.results(Data(), 503) }
        #expect(throws: WebSearch.Failure.unavailable) { try WebSearch.results(Data(), 429) }
        #expect(throws: WebSearch.Failure.failed) { try WebSearch.results(Data(), 502) }
        #expect(throws: WebSearch.Failure.failed) { try WebSearch.results(Data(), 400) }
        #expect(throws: WebSearch.Failure.failed) { try WebSearch.results(Data(), nil) }
        #expect(throws: WebSearch.Failure.failed) { try WebSearch.results(Data("<html>".utf8), 200) }
        #expect(throws: WebSearch.Failure.failed) { try WebSearch.results(Data(#"{"error":"x"}"#.utf8), 200) }
    }

    @Test func refusesABadQueryWithoutSendingIt() async {
        await #expect(throws: WebSearch.Failure.invalidQuery) { try await WebSearch.search("   ") }
        await #expect(throws: WebSearch.Failure.invalidQuery) {
            try await WebSearch.search(String(repeating: "a", count: 301))
        }
    }
}
