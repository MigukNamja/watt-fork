"""Runs the SAME assertions as Watt/Sources/Tests/GPUUsageTests.swift against the
real Swift gpuUsage(from:) body, ported line-for-line by portcheck/extract.py.
A Python mirror, not a Swift run: it proves the arithmetic and the record
splitting, not that the Swift compiles."""
import plistlib, sys, os

def gpu_usage(gpuDict):
    states = gpuDict.get("dvfm_states")
    if isinstance(states, list):
        ratios = [s["used_ratio"] for s in states if isinstance(s.get("used_ratio"), (int, float))]
        if not ratios:
            return None
        return min(max(sum(ratios), 0), 1) * 100.0
    idle = gpuDict.get("idle_ratio")
    if isinstance(idle, (int, float)) and 0 < idle <= 1:
        return (1.0 - idle) * 100.0
    return None

def load_capture(name):
    data = open(os.path.join(sys.argv[1], name + ".plist"), "rb").read()
    opener = b"<?xml"
    bounds, i = [], 0
    while True:
        j = data.find(opener, i)
        if j < 0: break
        bounds.append(j); i = j + len(opener)
    out = []
    for k, lo in enumerate(bounds):
        hi = bounds[k + 1] if k + 1 < len(bounds) else len(data)
        chunk = bytearray(data[lo:hi])
        while chunk and (chunk[-1] == 0 or chunk[-1] <= 0x20): chunk.pop()
        out.append(plistlib.loads(bytes(chunk))["gpu"])
    return out

def fixture(name):
    return {"gpu": plistlib.load(open(os.path.join(sys.argv[1], name + ".plist"), "rb"))}

fails = []
def check(cond, msg, detail=""):
    print(("PASS " if cond else "FAIL ") + msg + ("  " + detail if detail else ""))
    if not cond: fails.append(msg)
def usage(name, record):
    v = gpu_usage(load_capture(name)[record])
    print(f"   {name}[{record}] -> {v:.1f}%")
    return v

for r in range(1, 5):
    check(usage("powermetrics-mac17-15-idle", r) < 35.0, "testIdleCaptureFromRealHardwareReadsLow")
idle_gpu = load_capture("powermetrics-mac17-15-idle")[2]
lowest = idle_gpu["dvfm_states"][0]
check((1.0 - lowest["used_ratio"]) * 100.0 > 95.0, "testPreFixFormulaReadsNearFullOnTheSameIdleCapture",
      f"pre-fix = {(1-lowest['used_ratio'])*100:.1f}%")
for r in (0, 1):
    check(usage("powermetrics-mac17-15-loaded", r) > 85.0, "testLoadedCaptureFromRealHardwareReadsHigh")
check(usage("powermetrics-mac17-15-loaded-evening", 0) > 90.0, "testSecondLoadedCaptureFromRealHardwareReadsHigh")
check(usage("powermetrics-mac17-15-loaded", 0) > usage("powermetrics-mac17-15-loaded", 3), "testLoadedCaptureTracksAFallingLoad")

check(abs(gpu_usage(fixture("gpu-idle")["gpu"]) - 0.6) < 0.001, "testIdleSampleReadsNearZero")
check(gpu_usage(fixture("gpu-loaded")["gpu"]) > 80.0, "testLoadedSampleReadsHigh")
check(abs(gpu_usage(fixture("gpu-unsorted-zeroed-idle")["gpu"]) - 92.0) < 0.001, "testZeroedIdleRatioAndUnsortedStatesUseTheWholeStateTable")
check(abs(gpu_usage({"idle_ratio": 0.3}) - 70.0) < 0.001, "testLegacyIdleRatioStillDrivesUsage")
check(gpu_usage({"idle_ratio": 0.0}) is None, "testZeroedIdleRatioWithoutStatesIsNotFullUsage")
check(abs(gpu_usage({"dvfm_states": [{"used_ratio": 0.8}, {"used_ratio": 0.5}]}) - 100.0) < 0.001, "testStateRatiosAboveOneAreClamped")
check(gpu_usage({"dvfm_states": [{"freq": 338}]}) is None, "statesWithoutRatiosAreUnknown")
check(gpu_usage({}) is None, "emptyGpuDictIsUnknown")
print("\n%d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
