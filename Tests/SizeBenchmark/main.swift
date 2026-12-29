import Foundation

// Both implementations run in the same process on the same warm tree.
// Alternate order to reduce cache/scheduling bias. No user folder is read.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
let payload = Data([0, 1, 2, 3])
for group in 0..<10 {
    for index in 0..<10 {
        let directory = root.appendingPathComponent("\(group)/\(index)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in 0..<100 { try payload.write(to: directory.appendingPathComponent("\(file)")) }
    }
}

func summary(_ timings: [Double]) -> String {
    let sorted = timings.sorted()
    return String(format: "median %.2f ms, p90 %.2f ms", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10])
}

for (folder, count) in [(root.appendingPathComponent("0", isDirectory: true), 1000), (root, 10000)] {
    let old = BaselineReport.measure(folder)
    let new = FileSizeReport.measure(folder)
    precondition(old.logical == new.logical && new.logical == Int64(count * payload.count))
    precondition(old.files == count && new.files == count && old.inaccessible == 0 && new.inaccessible == 0)
    var baseline: [Double] = []
    var candidate: [Double] = []
    for trial in 0..<25 {
        for current in [trial % 2 == 0, trial % 2 != 0] {
            let start = ProcessInfo.processInfo.systemUptime
            let bytes = autoreleasepool {
                current ? FileSizeReport.measure(folder).logical : BaselineReport.measure(folder).logical
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            precondition(bytes == new.logical)
            if current { candidate.append(elapsed) } else { baseline.append(elapsed) }
        }
    }
    print("\(count) files, \(new.logical) bytes, 25 trials")
    print("v0.9.27:", summary(baseline))
    print("Current:", summary(candidate))
}
