import Foundation
import Testing
@testable import Yappy

@Suite("Model bundle")
struct ModelBundleTests {
    @Test func releaseBundleIsLookedForInEveryFolder() {
        let urls = ModelBundle.candidateURLs().map(\.path)
        #expect(ModelBundle.names == ["yappy-0.1-beta-coreml"])
        #expect(urls.contains { $0.hasSuffix("Yappy/Models/yappy-0.1-beta-coreml") })
        #expect(urls.contains { $0.hasSuffix("exports/yappy-0.1-beta-coreml") })
    }
}
