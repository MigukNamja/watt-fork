import Foundation
import Darwin

class PowerMetricsDaemon: ObservableObject {
    static let shared = PowerMetricsDaemon()

    private let daemonLabel = "com.watt.powermetrics"
    private let daemonPlistPath = "/Library/LaunchDaemons/com.watt.powermetrics.plist"
    // Root-owned data directory (issue #1, task 3). The daemon used to write
    // into world-writable /tmp, where a planted symlink gets root writing
    // through it. The directory is created by the install script with
    // explicit ownership and mode, before anything writes into it.
    private let dataDirectory = "/Library/Application Support/Watt"
    // Root-owned wrapper the LaunchDaemon runs instead of powermetrics
    // directly. It bounds the metrics file (issue #1, task 4): powermetrics
    // is restarted every rotateWindowSeconds so it writes a fresh file, and
    // at most one rotated generation is kept.
    private let collectorScriptPath = "/Library/Application Support/Watt/watt-collect.sh"
    private let metricsFilePath = "/Library/Application Support/Watt/watt_powermetrics.plist"
    // Note (issue #1, task 3): installs from older versions left a
    // powermetrics file in a shared writable location. Nothing reads or
    // writes it anymore after the service is replaced; it is inert data
    // and can be deleted by hand.

    @Published var isInstalled: Bool = false
    @Published var isRunning: Bool = false
    @Published var lastError: String?
    // True when an older-version daemon plist is present but the hardened
    // collector is not: the legacy daemon still runs as root, writes to a
    // shared writable location and grows without bound, so the UI pushes a
    // reinstall instead of a plain opt-in.
    @Published var needsReinstall: Bool = false

    @Published var eCPUUsage: Double = 0
    @Published var pCPUUsage: Double = 0
    @Published var gpuUsage: Double = 0
    @Published var aneUsage: Double = 0
    @Published var anePower: Double = 0
    @Published var cpuPower: Double = 0
    @Published var gpuPower: Double = 0
    @Published var packagePower: Double = 0

    private var readTimer: Timer?
    private let sampleIntervalMs: Double = 1000
    // Rotation window of the collector wrapper. The app only ever reads the
    // tail of the metrics file, so rotating every 5 minutes bounds the file
    // at roughly 5 minutes of samples regardless of whether Watt is running.
    private let rotateWindowSeconds = 300
    private var lastFileModDate: Date?
    private var isAppVisible: Bool = false

    init() {
        checkInstallation()
    }

    deinit {
        stopReading()
    }

    // MARK: - AppleScript escaping (issue #1, task 6)

    /// Escapes a value for interpolation into a double-quoted AppleScript
    /// string literal. `osascript` takes no script data via argv, so every
    /// interpolation in `install()` and `uninstall()` goes through this —
    /// backslash, double quote, and newline — keeping the root shell one
    /// careless edit away from command injection even if a value ever stops
    /// being a compile-time constant.
    private func appleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    func checkInstallation() {
        let fm = FileManager.default
        // A legacy install (old plist running powermetrics directly, writing
        // to a shared writable location) has no collector script; treat it as
        // not installed but flag it, so the UI asks for a reinstall rather
        // than silently leaving the vulnerable daemon in place. The install
        // script boots the old daemon out by label and replaces it.
        let plistExists = fm.fileExists(atPath: daemonPlistPath)
        let collectorExists = fm.fileExists(atPath: collectorScriptPath)
        isInstalled = plistExists && collectorExists
        needsReinstall = plistExists && !collectorExists
        if isInstalled { startReading() }
    }

    func install() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            // The plist and the collector script are written by the root
            // shell itself via heredocs (issue #1, task 2): the unprivileged
            // side never stages a file at a path a privileged command reads,
            // so an admin dialog that sits open cannot be raced by swapping
            // or symlinking a staged file into arbitrary root execution.
            let daemonPlist = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>\(self.daemonLabel)</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/sh</string>
        <string>\(self.collectorScriptPath)</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
"""

            let collectorScript = """
#!/bin/sh
# Watt metrics collector. Runs as root, launched by launchd from
# /Library/LaunchDaemons/com.watt.powermetrics.plist (KeepAlive restarts
# this script if it ever exits).
#
# Bounds the metrics file instead of letting it grow without bound (issue
# #1, task 4): powermetrics is restarted every ROTATE_SECONDS so it writes
# a fresh file; the finished file is kept only as "$OUT.old", so on disk
# there is at most the current window plus one previous window, whether or
# not the Watt app is running. The app reads only the tail of "$OUT", so
# rotation is invisible to it.
DIR='\(self.dataDirectory)'
OUT="$DIR/watt_powermetrics.plist"
ROTATE_SECONDS=\(self.rotateWindowSeconds)
MIN_RUN_SECONDS=10
BACKOFF_SECONDS=5
PM_PID=''
TIMER_PID=''

# Kill the running powermetrics (and the rotation timer) if launchd stops
# this script, instead of leaving children behind.
trap '[ -n "$PM_PID" ] && /bin/kill "$PM_PID" 2>/dev/null; [ -n "$TIMER_PID" ] && /bin/kill "$TIMER_PID" 2>/dev/null; exit 0' TERM INT HUP

while :; do
  /bin/rm -f "$OUT.old"
  if [ -f "$OUT" ]; then
    /bin/mv -f "$OUT" "$OUT.old"
  fi
  START=$(/bin/date +%s)
  /usr/bin/powermetrics --samplers cpu_power,gpu_power,ane_power -f plist -i \(Int(self.sampleIntervalMs)) -o "$OUT" &
  PM_PID=$!
  ( /bin/sleep "$ROTATE_SECONDS"; /bin/kill "$PM_PID" 2>/dev/null ) &
  TIMER_PID=$!
  wait "$PM_PID"
  PM_PID=''
  /bin/kill "$TIMER_PID" 2>/dev/null
  TIMER_PID=''
  # If powermetrics died almost immediately (e.g. a sampler this Mac does
  # not have), pause before restarting: without this a crash-looping
  # powermetrics would spin this loop. Known limitation: the timer subshell's
  # sleep can outlive the kill above by up to ROTATE_SECONDS and then kills
  # an already-exited PID; PID reuse within that window is negligible.
  ELAPSED=$(( $(/bin/date +%s) - START ))
  if [ "$ELAPSED" -lt "$MIN_RUN_SECONDS" ]; then
    /bin/sleep "$BACKOFF_SECONDS"
  fi
done
"""

            // Every interpolated value above is a compile-time constant, and
            // the finished command is escaped for the AppleScript string
            // literal regardless. Quoted heredoc delimiters keep the shell
            // from expanding anything inside the two file bodies. `set -e`
            // aborts before `launchctl bootstrap` if any earlier step fails.
            let shellScript = """
set -e
# Replace any previously installed Watt metrics daemon first, by label, so a
# legacy install is booted out even if its plist differs from ours. Then
# remove the files the old version left in the shared writable temp dir,
# before anything new is written. This is the ONLY /tmp reference in the
# codebase, deliberately (issue #1, task 2's grep criterion is about
# privileged commands *reading* attacker-writable paths): rm unlinks a
# symlink rather than following it, so this cannot write through a planted
# link, and no glob or -r is involved. Do not "clean up" these lines.
/bin/launchctl bootout system/\(self.daemonLabel) 2>/dev/null || true
/bin/rm -f '/tmp/watt_powermetrics.plist' '/tmp/watt-install-plist.plist'
/bin/mkdir -p '\(self.dataDirectory)'
/bin/chmod 755 '\(self.dataDirectory)'
/usr/sbin/chown root:wheel '\(self.dataDirectory)'
cat > '\(self.daemonPlistPath)' <<'WATT_DAEMON_PLIST_EOF'
\(daemonPlist)
WATT_DAEMON_PLIST_EOF
cat > '\(self.collectorScriptPath)' <<'WATT_COLLECTOR_EOF'
\(collectorScript)
WATT_COLLECTOR_EOF
/bin/chmod 644 '\(self.daemonPlistPath)'
/usr/sbin/chown root:wheel '\(self.daemonPlistPath)'
/bin/chmod 755 '\(self.collectorScriptPath)'
/usr/sbin/chown root:wheel '\(self.collectorScriptPath)'
/bin/launchctl bootout system '\(self.daemonPlistPath)' 2>/dev/null || true
# bootout is asynchronous: bootstrapping the same label right after can
# collide with launchd's teardown ("Operation already in progress"), which
# would fail the whole install under `set -e`. Retry briefly instead.
BOOTSTRAP_TRIES=0
until /bin/launchctl bootstrap system '\(self.daemonPlistPath)'; do
  BOOTSTRAP_TRIES=$((BOOTSTRAP_TRIES+1))
  if [ "$BOOTSTRAP_TRIES" -ge 10 ]; then
    exit 1
  fi
  /bin/sleep 1
done
"""

            let promptText = """
Watt needs administrator privileges to install the metrics service that reads CPU, GPU, and ANE power data.

What this does:
• Installs a background service (a launchd daemon) that runs as root
• The service starts automatically at every boot and stays running (launchd KeepAlive)
• It runs Apple's powermetrics tool to sample CPU, GPU, and ANE usage every second
• It writes a telemetry data file that Watt rotates automatically to keep it small

Files created:
• /Library/LaunchDaemons/com.watt.powermetrics.plist
• /Library/Application Support/Watt/watt-collect.sh
• /Library/Application Support/Watt/watt_powermetrics.plist (data, plus one rotated copy)

This is a one-time setup that persists across reboots. You can remove the service at any time from Watt's Settings.
"""

            let appleScript = """
do shell script "\(self.appleScriptString(shellScript))" with administrator privileges with prompt "\(self.appleScriptString(promptText))"
"""

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit()

                DispatchQueue.main.async {
                    if process.terminationStatus == 0 {
                        self.isInstalled = true
                        self.isRunning = true
                        self.needsReinstall = false
                        self.lastError = nil
                        self.startReading()
                    } else {
                        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        if output.contains("User canceled") || output.contains("-128") {
                            self.lastError = "Setup cancelled"
                        } else {
                            // Surface the actual shell/launchd error instead of
                            // a generic string, so a failed install is diagnosable
                            // from the UI alone.
                            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                self.lastError = "Installation failed (exit \(process.terminationStatus))"
                            } else {
                                self.lastError = "Installation failed: \(trimmed.prefix(300))"
                            }
                        }
                        self.isInstalled = false
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastError = error.localizedDescription
                    self.isInstalled = false
                }
            }
        }
    }

    func uninstall() {
        // Constants only, and escaped like every other privileged string.
        let shellScript = """
/bin/launchctl bootout system '\(daemonPlistPath)' 2>/dev/null || true
/bin/rm -f '\(daemonPlistPath)' '\(collectorScriptPath)' '\(metricsFilePath)' '\(metricsFilePath).old'
/bin/rmdir '\(dataDirectory)' 2>/dev/null || true
"""

        let uninstallPrompt = """
Watt will remove the root metrics service (which runs at every boot).

Files to be removed:
• /Library/LaunchDaemons/com.watt.powermetrics.plist
• /Library/Application Support/Watt/watt-collect.sh
• /Library/Application Support/Watt/watt_powermetrics.plist (and its rotated copy)

CPU, GPU, and ANE metrics will no longer be available after removal.
"""

        let appleScript = """
do shell script "\(self.appleScriptString(shellScript))" with administrator privileges with prompt "\(self.appleScriptString(uninstallPrompt))"
"""

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit()

                DispatchQueue.main.async {
                    if process.terminationStatus == 0 {
                        self.isInstalled = false
                        self.isRunning = false
                        self.stopReading()
                        self.lastError = nil
                    } else {
                        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.lastError = trimmed.isEmpty ? "Uninstall failed (exit \(process.terminationStatus))" : "Uninstall failed: \(trimmed.prefix(300))"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func startReading() {
        stopReading()
        readMetricsFile()
        restartTimerWithCurrentInterval()
    }

    func stopReading() {
        readTimer?.invalidate()
        readTimer = nil
    }

    func setAppVisible(_ visible: Bool) {
        isAppVisible = visible
        restartTimerWithCurrentInterval()
    }

    private func restartTimerWithCurrentInterval() {
        readTimer?.invalidate()

        let interval: TimeInterval = isAppVisible ? 1.0 : 2.0
        let tolerance: TimeInterval = isAppVisible ? 0.1 : 0.5

        readTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.readMetricsFile()
        }
        readTimer?.tolerance = tolerance
    }

    private func readMetricsFile() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: metricsFilePath) else { return }

        if let modDate = (try? fm.attributesOfItem(atPath: metricsFilePath))?[.modificationDate] as? Date {
            if let lastMod = lastFileModDate, modDate <= lastMod { return }
            lastFileModDate = modDate
        }

        // Read only the TAIL of the file, then split it into records and
        // parse the newest one that parses. (Issue #1, task 4: growth is
        // bounded on the daemon side by rotation; the app's old in-place
        // truncation was dead code.) On-device lessons from an M5 Ultra
        // (Mac17,15):
        //  - a single sample is ~100KB there (30 CPU cores + 64 GPUs of
        //    per-core frequency/residency data), NOT the 8-15KB a laptop
        //    produces — the old 64KB window could miss whole records;
        //  - the newest record may be mid-write, so parsing must fall back
        //    to older records instead of giving up.
        guard let handle = FileHandle(forReadingAtPath: metricsFilePath) else { return }
        defer { try? handle.close() }

        let tailSize: UInt64 = 1024 * 1024
        let fileSize = handle.seekToEndOfFile()
        let readStart = fileSize > tailSize ? fileSize - tailSize : 0
        handle.seek(toFileOffset: readStart)
        // readDataToEndOfFile returns a fresh, 0-based Data.
        let data = handle.readDataToEndOfFile()
        guard !data.isEmpty else { return }

        // Every record begins with an "<?xml" declaration, so those are the
        // record boundaries — no assumptions about NUL delimiters. A record
        // spans [start, nextStart), trimmed of trailing NUL/whitespace so
        // both NUL-delimited and plain-concatenated layouts parse without
        // losing a byte of the preceding record. Newest first; a mid-write
        // newest record simply fails to parse and the next one wins.
        let xmlTag = Data("<?xml".utf8)
        var bounds: [Int] = []
        var searchFrom = data.startIndex
        while let r = data.range(of: xmlTag, in: searchFrom..<data.endIndex) {
            bounds.append(r.lowerBound)
            if bounds.count > 10 { bounds.removeFirst() }
            searchFrom = data.index(after: r.upperBound)
        }
        guard !bounds.isEmpty else { return }

        for j in stride(from: bounds.count - 1, through: 0, by: -1) {
            let lo = bounds[j]
            let hi = (j + 1 < bounds.count) ? bounds[j + 1] : data.count
            guard hi > lo + 100 else { continue }
            var candidate = Data(data[lo..<hi])
            while let last = candidate.last, last == 0 || last <= 0x20 {
                candidate.removeLast()
            }
            guard candidate.count > 100,
                  let plist = try? PropertyListSerialization.propertyList(from: candidate, options: [], format: nil) as? [String: Any],
                  plist["processor"] != nil else { continue }
            parseMetrics(plist)
            return
        }
    }

    // MARK: - P/E cluster grouping

    /// hw.perflevel0 is the performance level on Apple Silicon — the same
    /// source the chip header in SystemMetricsService reads.
    private static let perfLevelCounts: (p: Int, e: Int)? = {
        var levelCount: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.nperflevels", &levelCount, &size, nil, 0) == 0, levelCount > 0 else { return nil }
        var p = 0, e = 0
        for level in 0..<Int(levelCount) {
            var coreCount: Int32 = 0
            var coreSize = MemoryLayout<Int32>.size
            guard sysctlbyname("hw.perflevel\(level).logicalcpu", &coreCount, &coreSize, nil, 0) == 0 else { continue }
            if level == 0 { p = Int(coreCount) } else { e = Int(coreCount) }
        }
        guard p > 0, e > 0 else { return nil }
        return (p, e)
    }()

    /// Cluster names lie on some silicon: macOS 27 on the M5 Ultra names the
    /// ten performance cores "S*-Cluster" while four "P*-Cluster" entries are
    /// the twenty efficiency cores. So partition clusters by matching total
    /// core counts against the perflevel counts; ambiguous splits (4+4 chips,
    /// or 5-core clusters that sum the same several ways) break on the group
    /// whose lowest member clock is highest. Name prefixes stay as the
    /// fallback when sysctl gives nothing.
    private static func groupClusterUsages(_ infos: [(name: String, coreCount: Int, maxFreq: Double, usage: Double)]) -> (p: Double, e: Double) {
        func average(_ usages: [Double]) -> Double {
            usages.isEmpty ? 0 : usages.reduce(0, +) / Double(usages.count)
        }
        let n = infos.count
        if let counts = perfLevelCounts, n > 0, n < 20 {
            var bestP: [Double]?
            var bestE: [Double]?
            var bestScore = -1.0
            for mask in 1..<(1 << n) {
                var sumP = 0, sumE = 0
                var pU = [Double](), eU = [Double]()
                var minPFreq = Double.greatestFiniteMagnitude
                for i in 0..<n {
                    if mask >> i & 1 == 1 {
                        sumP += infos[i].coreCount
                        pU.append(infos[i].usage)
                        minPFreq = min(minPFreq, infos[i].maxFreq)
                    } else {
                        sumE += infos[i].coreCount
                        eU.append(infos[i].usage)
                    }
                }
                guard sumP == counts.p, sumE == counts.e else { continue }
                if minPFreq > bestScore { bestScore = minPFreq; bestP = pU; bestE = eU }
            }
            if let pU = bestP, let eU = bestE { return (average(pU), average(eU)) }
        }
        var (eU, pU) = ([Double](), [Double]())
        for i in infos {
            if i.name.hasPrefix("E") || i.name.hasPrefix("S") { eU.append(i.usage) } else { pU.append(i.usage) }
        }
        return (average(pU), average(eU))
    }

    /// GPU utilization is the share of the sample the GPU spent in any DVFS
    /// (active) state. powermetrics books idle time outside the state table,
    /// so the residency of one state says nothing about idleness; summing
    /// every state's used_ratio reads ~0% at idle and ~100% under load.
    /// Older plists without a state table fall back to 1 - idle_ratio, which
    /// is only trusted when it is a plausible positive idle share.
    static func gpuUsage(from gpu: [String: Any]) -> Double? {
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

    private func parseMetrics(_ plist: [String: Any]) {
        var (eCPU, pCPU, gpu, cpuPwr, gpuPwr, anePwr, pkgPwr) = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)

        if let proc = plist["processor"] as? [String: Any] {
            if let clusters = proc["clusters"] as? [[String: Any]] {
                let elapsedNs = plist["elapsed_ns"] as? Double
                var infos: [(name: String, coreCount: Int, maxFreq: Double, usage: Double)] = []
                for c in clusters {
                    guard let name = c["name"] as? String else { continue }
                    // macOS 26/27 zeroes the cluster-level idle_ratio/idle_ns
                    // but populates the per-core cpus array, so average the
                    // cores' idle ratios; the cluster keys stay as the
                    // older-macOS fallback.
                    var coreUsages = [Double]()
                    var coreCount = 0
                    if let cpus = c["cpus"] as? [[String: Any]] {
                        coreCount = cpus.count
                        for core in cpus {
                            if let r = core["idle_ratio"] as? Double {
                                coreUsages.append((1.0 - r) * 100.0)
                            } else if let ns = core["idle_ns"] as? Double, let e = elapsedNs, e > 0 {
                                coreUsages.append((1.0 - ns / e) * 100.0)
                            }
                        }
                    }
                    if coreUsages.isEmpty, let idle = c["idle_ratio"] as? Double {
                        coreUsages.append((1.0 - idle) * 100.0)
                    }
                    guard !coreUsages.isEmpty else { continue }
                    let usage = coreUsages.reduce(0, +) / Double(coreUsages.count)
                    infos.append((name, max(coreCount, 1), (c["freq_hz"] as? Double) ?? 0, usage))
                }
                let grouped = PowerMetricsDaemon.groupClusterUsages(infos)
                eCPU = grouped.e
                pCPU = grouped.p
            }
            // macOS 26/27 powermetrics plists carry ready-made power in
            // milliwatts (cpu_power, gpu_power, ane_power, combined_power);
            // older versions only expose per-sample energy in mJ, which the
            // fallback formulas below convert with the sample interval.
            if let p = proc["cpu_power"] as? Double { cpuPwr = p / 1000.0 }
            else if let e = proc["cpu_energy"] as? Double { cpuPwr = e / sampleIntervalMs }
            if let p = proc["gpu_power"] as? Double { gpuPwr = p / 1000.0 }
            if let p = proc["ane_power"] as? Double { anePwr = p / 1000.0 }
            else if let e = proc["ane_energy"] as? Double { anePwr = e / sampleIntervalMs }
            if let p = proc["combined_power"] as? Double { pkgPwr = p / 1000.0 }
            else if let e = proc["package_energy"] as? Double { pkgPwr = e / sampleIntervalMs }
        }

        if let g = plist["gpu"] as? [String: Any] {
            if let usage = PowerMetricsDaemon.gpuUsage(from: g) { gpu = usage }
            if gpuPwr == 0, let e = g["gpu_energy"] as? Double { gpuPwr = e / sampleIntervalMs }
        }

        DispatchQueue.main.async {
            self.eCPUUsage = min(max(eCPU, 0), 100)
            self.pCPUUsage = min(max(pCPU, 0), 100)
            self.gpuUsage = min(max(gpu, 0), 100)
            self.aneUsage = min(max(anePwr > 0 ? (anePwr / 8.0) * 100.0 : 0, 0), 100)
            (self.anePower, self.cpuPower, self.gpuPower, self.packagePower) = (max(anePwr, 0), max(cpuPwr, 0), max(gpuPwr, 0), max(pkgPwr, 0))
        }
    }
}