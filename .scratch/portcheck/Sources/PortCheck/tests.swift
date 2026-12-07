import Foundation

func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
func gpu(_ d: [String: Any]) -> Double? { PowerMetricsDaemon.gpuUsage(from: d) }

// Mirrors the test target's loadCapture: split a concatenated plist capture on
// "<?xml", trim trailing NUL/whitespace, parse each record.
func loadCapture(_ name: String) throws -> [[String: Any]] {
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name).plist")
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
        let plist = try PropertyListSerialization.propertyList(from: chunk, options: [], format: nil) as! [String: Any]
        records.append(plist["gpu"] as! [String: Any])
    }
    return records
}
func fixture(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name).plist")
    return try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil) as! [String: Any]
}
func usage(_ name: String, record: Int) throws -> Double {
    let v = gpu(try loadCapture(name)[record])!
    print("   \(name)[\(record)] -> \(String(format: "%.1f", v))%")
    return v
}

for record in 1...4 { check(try usage("powermetrics-mac17-15-idle", record: record) < 35.0, "idle capture low") }
let idleGpu = try loadCapture("powermetrics-mac17-15-idle")[2]
let lowest = (idleGpu["dvfm_states"] as! [[String: Any]]).first!
check((1.0 - lowest["used_ratio"] as! Double) * 100.0 > 95.0, "pre-fix formula near full on idle")
for record in 0...1 { check(try usage("powermetrics-mac17-15-loaded", record: record) > 85.0, "loaded capture high") }
check(try usage("powermetrics-mac17-15-loaded-evening", record: 0) > 90.0, "second loaded capture high")
check(try usage("powermetrics-mac17-15-loaded", record: 0) > try usage("powermetrics-mac17-15-loaded", record: 3), "falling load tracks down")

check(abs(gpu(["idle_ratio": 0.99, "dvfm_states": [["used_ratio": 0.004], ["used_ratio": 0.002], ["used_ratio": 0.0]]])! - 0.6) < 0.001, "idle 0.6")
check(gpu(["idle_ratio": 0.05, "dvfm_states": [["used_ratio": 0.05], ["used_ratio": 0.12], ["used_ratio": 0.78]]])! > 80.0, "loaded >80")
check(abs(gpu(["idle_ratio": 0.0, "dvfm_states": [["used_ratio": 0.9], ["used_ratio": 0.02], ["used_ratio": 0.0]]])! - 92.0) < 0.001, "unsorted/zeroed 92")
check(abs(gpu(["idle_ratio": 0.3])! - 70.0) < 0.001, "legacy idle_ratio")
check(gpu(["idle_ratio": 0.0]) == nil, "zeroed idle_ratio without states is unknown")
check(abs(gpu(["dvfm_states": [["used_ratio": 0.8], ["used_ratio": 0.5]]])! - 100.0) < 0.001, "clamped")
check(gpu(["dvfm_states": [["freq": 338]]) == nil, "states without ratios are unknown")
check(gpu([:]) == nil, "empty gpu dict is unknown")
print("ALL PASS")
