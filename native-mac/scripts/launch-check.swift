// QA runs the shipping binary without exposing a test driver in the app.
// Only inspect/terminate the direct child created for this isolated fixture.
import AppKit
import CoreGraphics
import Foundation

struct CheckError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

func waitUntil(_ seconds: Double, _ done: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(seconds)
  while !done() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.075)) }
  return done()
}

func launch(_ binary: URL, architecture: String) throws {
  let fm = FileManager.default
  let bundle = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  guard ["x86_64", "arm64"].contains(architecture), bundle.pathExtension == "app",
    let appBundle = Bundle(url: bundle), appBundle.bundleIdentifier == "com.wisdom.kangaroo.native-preview",
    appBundle.executableURL?.resolvingSymlinksInPath().path == binary.path,
    appBundle.object(forInfoDictionaryKey: "KangarooSupportsSafeMode") as? Bool == true
  else { throw CheckError("Expected a Kangaroo app with Safe Mode and a supported architecture") }
  let root = fm.temporaryDirectory.appendingPathComponent("kangaroo-launch-" + UUID().uuidString)
  for folder in ["Library/Application Support", "Library/Preferences", "Library/Caches"] {
    try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
  }
  defer { try? fm.removeItem(at: root) }
  let note = root.appendingPathComponent("Launch Test 中文.md")
  let original = Data("# Launch Test 中文\n\nPreserve my text 🦘\n".utf8)
  try original.write(to: note)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/arch")
  process.arguments = ["-" + architecture, binary.path, "--safe-mode", note.path]
  var environment = ProcessInfo.processInfo.environment
  environment["HOME"] = root.path
  environment["CFFIXED_USER_HOME"] = root.path
  process.environment = environment
  try process.run()
  defer { if process.isRunning { process.terminate() } }
  let pid = process.processIdentifier
  var launched: NSRunningApplication?
  var titleVerified = false
  let ready = waitUntil(35) {
    if !process.isRunning { return true }
    guard let candidate = NSRunningApplication(processIdentifier: pid), candidate.isFinishedLaunching,
      candidate.executableURL?.standardizedFileURL.resolvingSymlinksInPath().path == binary.path,
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return false }
    guard windows.contains(where: {
      guard ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
        ($0[kCGWindowLayer as String] as? Int) == 0,
        let bounds = $0[kCGWindowBounds as String] as? [String: NSNumber] else { return false }
      guard (bounds["Width"]?.intValue ?? 0) >= 800 && (bounds["Height"]?.intValue ?? 0) >= 450 else { return false }
      // macOS can redact titles when the caller lacks screen recording access.
      if let title = $0[kCGWindowName as String] as? String, !title.isEmpty {
        guard title.contains(note.deletingPathExtension().lastPathComponent) else { return false }
        titleVerified = true
      }
      return true
    }) else { return false }
    launched = candidate
    return true
  }
  guard ready, process.isRunning, let app = launched else { throw CheckError("Startup failed for " + architecture) }
  guard app.terminate(), waitUntil(12, { !process.isRunning }), process.terminationReason == .exit,
    process.terminationStatus == 0 else { throw CheckError("Unclean shutdown for " + architecture) }
  guard try Data(contentsOf: note) == original else { throw CheckError("Opening a document changed its bytes") }
  let evidence = titleVerified ? "fixture window title verified" : "visible window (title unavailable)"
  print("PASS " + architecture + " distribution launch in Safe Mode, " + evidence + ", normal exit and unchanged Markdown")
}

do {
  guard CommandLine.arguments.count == 3 else { throw CheckError("Expected executable and architecture") }
  let binary = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
  try launch(binary, architecture: CommandLine.arguments[2])
} catch {
  fputs("FAIL \(error.localizedDescription)\n", stderr)
  exit(1)
}
