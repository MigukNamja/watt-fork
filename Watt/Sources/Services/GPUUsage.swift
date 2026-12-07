import Foundation

/// Turns one `powermetrics` `gpu` dictionary into a 0...100 utilization figure.
///
/// Kept free of any dependency on the app (no ObservableObject, no service
/// state) so the unit tests can compile this file directly instead of hosting
/// inside the running menu-bar app.
enum GPUUsage {
    /// GPU utilization is the share of the sample the GPU spent in any DVFS
    /// (active) state. powermetrics books idle time outside the state table,
    /// so the residency of one state says nothing about idleness; summing
    /// every state's used_ratio reads ~0% at idle and ~100% under load.
    /// Older plists without a state table fall back to 1 - idle_ratio, which
    /// is only trusted when it is a plausible positive idle share.
    static func percent(from gpu: [String: Any]) -> Double? {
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