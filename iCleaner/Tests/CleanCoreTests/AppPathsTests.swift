import Foundation
import Testing
@testable import CleanCore

@Suite struct AppPathsTests {
    @Test func logsLiveUnderAppDirectory() {
        let root = URL(filePath: "/tmp/fake-support", directoryHint: .isDirectory)
        let paths = AppPaths(applicationSupport: root)
        #expect(paths.dataDirectory.path(percentEncoded: false) == "/tmp/fake-support/iCleaner/")
        #expect(paths.logsDirectory.path(percentEncoded: false) == "/tmp/fake-support/iCleaner/logs/")
    }
}
