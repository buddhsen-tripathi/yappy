import Foundation
import Testing
@testable import Yappy

@Suite("Model bundle")
struct ModelBundleTests {
    @Test func releaseNameIsTriedBeforeTheEarlierModelInEveryFolder() {
        let urls = ModelBundle.candidateURLs().map(\.path)
        #expect(ModelBundle.names == ["yappy-0.1-beta-coreml", "tier1_v1-coreml"])
        for (index, path) in urls.enumerated() where path.hasSuffix("/yappy-0.1-beta-coreml") {
            let folder = (path as NSString).deletingLastPathComponent
            #expect(urls.dropFirst(index + 1).first == folder + "/tier1_v1-coreml")
        }
        #expect(urls.contains { $0.hasSuffix("exports/tier1_v1-coreml") })
    }
}
