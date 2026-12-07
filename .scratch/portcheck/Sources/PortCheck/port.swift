import Foundation

enum PowerMetricsDaemon {
static func gpuUsage(from gpuDict: [String: Any]) -> Double? {
    let gpu = gpuDict
    if let states = gpu["dvfm_states"] as? [[String: Any]] {
        var ratios: [Double] = []
        for state in states {
            guard let r = state["used_ratio"] as? Double else { continue }
            ratios.append(r)
        }
        guard !ratios.isEmpty else { return nil }
        return min(max(ratios.reduce(0, +), 0), 1) * 100.0
    }
    if let idle = gpu["idle_ratio"] as? Double, idle > 0, idle <= 1 {
        return (1.0 - idle) * 100.0
    }
    return nil
}

}
