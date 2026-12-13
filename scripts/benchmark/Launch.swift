// On a disposable GitHub-hosted Mac only. Track our child PID's window
// dimensions, not screen pixels; no accessibility or screen-recording access.
import CoreGraphics
import Foundation

// Quartz returns nil outside a GUI security session or with no WindowServer.
// Do not even launch AppKit in that case; report an outstanding manual gate.
guard CGSessionCopyCurrentDictionary() != nil,
      CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) != nil else {
    print("headless")
    exit(0)
}

let process = Process()
process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
process.arguments = ["-Zipic.UpdateCheck.attemptedAt", String(Int(Date().timeIntervalSince1970)),
                     "-ApplePersistenceIgnoreState", "YES"]
process.standardOutput = FileHandle.nullDevice
process.standardError = FileHandle.nullDevice
process.environment = ProcessInfo.processInfo.environment.filter {
    ["HOME", "TMPDIR", "PATH", "USER", "LANG"].contains($0.key)
}
let started = ProcessInfo.processInfo.systemUptime
try process.run()
var visible: Double?
while process.isRunning && ProcessInfo.processInfo.systemUptime - started < 5 {
    if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                               kCGNullWindowID) as? [[String: Any]],
       windows.contains(where: { window in
           guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process.processIdentifier,
                 let box = window[kCGWindowBounds as String] as? [String: NSNumber],
                 let width = box["Width"], let height = box["Height"] else { return false }
           return width.doubleValue >= 600 && height.doubleValue >= 450
       }) {
        visible = 1000 * (ProcessInfo.processInfo.systemUptime - started)
        break
    }
    Thread.sleep(forTimeInterval: 0.005)
}
guard process.isRunning else { throw CocoaError(.executableNotLoadable) }
process.terminate()
let deadline = ProcessInfo.processInfo.systemUptime + 2
while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
    Thread.sleep(forTimeInterval: 0.01)
}
guard !process.isRunning, let visible else { throw CocoaError(.executableNotLoadable) }
print(visible)
