import Foundation
import Testing
@testable import CleanCore

@Suite struct VolumeSpaceTests {
    @Test func readsTemporaryVolume() throws {
        let space = try VolumeSpace.read(at: FileManager.default.temporaryDirectory)
        #expect(space.totalBytes > 0)
        #expect(space.availableBytes > 0)
        #expect(space.availableBytes <= space.totalBytes)
    }

    @Test func missingPathThrowsInsteadOfReportingZero() {
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(throws: (any Error).self) { try VolumeSpace.read(at: missing) }
    }

    @Test(arguments: [(100, 25, 0.75), (100, 100, 0), (0, 0, 0), (100, 120, 0)] as [(Int64, Int64, Double)])
    func usedFractionStaysInRange(total: Int64, available: Int64, expected: Double) {
        #expect(VolumeSpace(totalBytes: total, availableBytes: available).usedFraction == expected)
    }
}
