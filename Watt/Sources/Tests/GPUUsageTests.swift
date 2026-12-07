import Foundation
import XCTest

final class GPUUsageTests: XCTestCase {
    private func gpu(_ dict: [String: Any]) -> Double? {
        GPUUsage.percent(from: dict)
    }

    // Captures are M5 Ultra (Mac17,15), macOS 26.2 build 26B131, 2026-12-06.
    // Records are oldest-first; Watt reads the newest, and these captures' last
    // record reads 18% idle and 79% under load. Record 0 of the idle capture is
    // excluded on purpose: powermetrics counts everything since its own start as
    // active there, so its first sample reads a full 100%.
    func testIdleCaptureFromRealHardwareReadsLow() throws {
        for record in 1...4 {
            XCTAssertLessThan(try usage("powermetrics-mac17-15-idle", record: record), 35.0)
        }
    }

    // The same idle samples through the pre-fix formula: 96-97%.
    func testPreFixFormulaReadsNearFullOnTheSameIdleCapture() throws {
        let gpuDict = try loadCapture("powermetrics-mac17-15-idle")[2]
        let lowest = try XCTUnwrap((gpuDict["dvfm_states"] as? [[String: Any]])?.first)
        let lowestRatio = try XCTUnwrap(lowest["used_ratio"] as? Double)
        let preFix = (1.0 - lowestRatio) * 100.0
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

    // These three fixtures hold a bare `gpu` dictionary, unlike the real
    // captures, which are whole powermetrics records with the gpu dict nested
    // under a "gpu" key.
    func testIdleSampleReadsNearZero() throws {
        let usage = try XCTUnwrap(gpu(try loadFixture("gpu-idle")))
        XCTAssertEqual(usage, 0.6, accuracy: 0.001)
    }

    func testLoadedSampleReadsHigh() throws {
        let usage = try XCTUnwrap(gpu(try loadFixture("gpu-loaded")))
        XCTAssertGreaterThan(usage, 80.0)
    }

    func testZeroedIdleRatioAndUnsortedStatesUseTheWholeStateTable() throws {
        let usage = try XCTUnwrap(gpu(try loadFixture("gpu-unsorted-zeroed-idle")))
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

    // A `-f plist -n N` capture is N plist records concatenated with nothing
    // between them. Watt's reader finds each record by its "<?xml" opener, so
    // these fixtures are stored that way and the tests cover the splitting the
    // live parser has to do.
    private func loadCapture(_ name: String) throws -> [[String: Any]] {
        let url = try XCTUnwrap(Bundle(for: GPUUsageTests.self).url(forResource: name, withExtension: "plist"), "missing capture \(name).plist")
        let data = try Data(contentsOf: url)
        let opener = Data("<?xml".utf8)
        var bounds: [Int] = []
        var from = data.startIndex
        while let r = data.range(of: opener, in: from..<data.endIndex) {
            bounds.append(r.lowerBound)
            from = data.index(after: r.upperBound)
        }
        var records = [[String: Any]]()
        for (i, lo) in bounds.enumerated() {
            let hi = i + 1 < bounds.count ? bounds[i + 1] : data.endIndex
            var chunk = Data(data[lo..<hi])
            while let last = chunk.last, last == 0 || last <= 0x20 { chunk.removeLast() }
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: chunk, options: [], format: nil) as? [String: Any])
            records.append(try XCTUnwrap(plist["gpu"] as? [String: Any]))
        }
        XCTAssertFalse(records.isEmpty, "no records in \(name).plist")
        return records
    }

    private func usage(_ name: String, record: Int) throws -> Double {
        try XCTUnwrap(gpu(try loadCapture(name)[record]))
    }

    private func loadFixture(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: GPUUsageTests.self).url(forResource: name, withExtension: "plist"), "missing fixture \(name).plist")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
    }
}