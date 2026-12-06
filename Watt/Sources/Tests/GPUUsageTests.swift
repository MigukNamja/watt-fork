import XCTest
@testable import Watt

final class GPUUsageTests: XCTestCase {
    private func gpu(_ dict: [String: Any]) -> Double? {
        PowerMetricsDaemon.gpuUsage(from: dict)
    }

    func testIdleSampleReadsNearZero() throws {
        let plist = try loadFixture("gpu-idle")
        let usage = try XCTUnwrap(gpu(plist["gpu"] as? [String: Any] ?? [:]))
        XCTAssertEqual(usage, 0.6, accuracy: 0.001)
    }

    func testLoadedSampleReadsHigh() throws {
        let plist = try loadFixture("gpu-loaded")
        let usage = try XCTUnwrap(gpu(plist["gpu"] as? [String: Any] ?? [:]))
        XCTAssertGreaterThan(usage, 80.0)
    }

    func testZeroedIdleRatioAndUnsortedStatesUseTheWholeStateTable() throws {
        let plist = try loadFixture("gpu-unsorted-zeroed-idle")
        let usage = try XCTUnwrap(gpu(plist["gpu"] as? [String: Any] ?? [:]))
        XCTAssertEqual(usage, 92.0, accuracy: 0.001)
    }

    func testLegacyIdleRatioStillDrivesUsage() throws {
        XCTAssertEqual(try XCTUnwrap(gpu(["idle_ratio": 0.3])), 70.0, accuracy: 0.001)
    }

    func testZeroedIdleRatioWithoutStatesIsNotFullUsage() throws {
        XCTAssertNil(gpu(["idle_ratio": 0.0]))
    }

    func testStateRatiosAboveOneAreClamped() throws {
        let usage = try XCTUnwrap(gpu(["dvfm_states": [["used_ratio": 0.8], ["used_ratio": 0.5]]]))
        XCTAssertEqual(usage, 100.0, accuracy: 0.001)
    }

    private func loadFixture(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.url(forResource: name, withExtension: "plist"), "missing fixture \(name).plist")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
    }
}