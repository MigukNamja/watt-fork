import XCTest
@testable import Watt

final class GPUUsageTests: XCTestCase {
    private func gpu(_ dict: [String: Any]) -> Double? {
        PowerMetricsDaemon.gpuUsage(from: dict)
    }

    // M5 Ultra (Mac17,15), macOS 26.2 build 26B131, captured 2026-12-06.
    // The four settled samples of the idle capture sit at 16-31% GPU, the
    // pre-fix formula read 96-97% for all of them.
    func testIdleCaptureFromRealHardwareReadsLow() throws {
        for record in 1...4 {
            XCTAssertLessThan(try usage("powermetrics-mac17-15-idle", record: record), 35.0)
        }
    }

    // Same capture, same samples: the pre-fix formula read 96-97%.
    func testPreFixFormulaReadsNearFullOnTheSameIdleCapture() throws {
        let gpuDict = try loadCapture("powermetrics-mac17-15-idle")[2]
        let lowest = try XCTUnwrap((gpuDict["dvfm_states"] as? [[String: Any]])?.first)
        let preFix = (1.0 - try XCTUnwrap(lowest["used_ratio"] as? Double)) * 100.0
        XCTAssertGreaterThan(preFix, 95.0)
    }

    func testLoadedCaptureFromRealHardwareReadsHigh() throws {
        for record in 0...1 {
            XCTAssertGreaterThan(try usage("powermetrics-mac17-15-loaded", record: record), 85.0)
        }
    }

    func testSecondLoadedCaptureFromRealHardwareReadsHigh() throws {
        XCTAssertGreaterThan(try usage("powermetrics-mac17-15-loaded-evening", record: 0), 90.0)
    }

    func testLoadedCaptureTracksAFallingLoad() throws {
        XCTAssertGreaterThan(try usage("powermetrics-mac17-15-loaded", record: 0),
                             try usage("powermetrics-mac17-15-loaded", record: 3))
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