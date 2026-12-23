import Foundation
import KangarooCore

// Two actual processes load the same baseline and race the same store's
// coordinated commit. Each test uses a new fixture with a unique container.
private func raceDocument(_ value: String) -> JSONValue {
  .object(["type": .string("doc"), "content": .array([.paragraph(value)])])
}

private func awaitSignal(_ test: () -> Bool) throws {
  let end = ProcessInfo.processInfo.systemUptime + 12
  while !test() {
    if ProcessInfo.processInfo.systemUptime >= end { throw BundleFailure("Parallel save timed out") }
    Thread.sleep(forTimeInterval: 0.004)
  }
}

func raceWriterClient(_ id: String, _ format: String) throws -> Int32 {
  guard UUID(uuidString: id) != nil, ["md", "kangaroo"].contains(format) else { return 65 }
  let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(id)
  let url = root.appendingPathComponent("Concurrent." + format)
  guard root.resolvingSymlinksInPath().path == fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(id).path,
    url.resolvingSymlinksInPath().lastPathComponent == url.lastPathComponent,
    url.resolvingSymlinksInPath().deletingLastPathComponent().path == root.resolvingSymlinksInPath().path else { return 65 }
  let store = try format == "md" ? BundleStore.openMarkdown(url) : BundleStore(url: url)
  try Data().write(to: root.appendingPathComponent("ready"), options: .withoutOverwriting)
  try awaitSignal { fm.fileExists(atPath: root.appendingPathComponent("start").path) }
  do { try store.save(raceDocument("乙方写入 🦘")); return 0 }
  catch is BundleFileConflict { return 42 }
}

extension BundleStoreTests {
  func testConcurrentWriters() throws {
    let fm = FileManager.default
    let count = ProcessInfo.processInfo.environment["KANGAROO_CONCURRENT_SAVE_STRESS"] == "1" ? 40 : 1
    for format in ["md", "kangaroo"] {
      for _ in 0..<count {
        let id = UUID().uuidString
        let directory = fm.temporaryDirectory.appendingPathComponent(id)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Concurrent." + format)
        if format == "md" { try Data("开头\n".utf8).write(to: url) }
        let store = try format == "md" ? BundleStore.openMarkdown(url) : BundleStore.create(at: url)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--concurrent-writer", id, format]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        try awaitSignal { fm.fileExists(atPath: directory.appendingPathComponent("ready").path) || !process.isRunning }
        guard process.isRunning else { throw BundleFailure("Second writer did not reach the save barrier (\(format), reason \(process.terminationReason.rawValue), status \(process.terminationStatus))") }
        try Data().write(to: directory.appendingPathComponent("start"))
        var won = true
        do { try store.save(raceDocument("甲方写入 🌍")) }
        catch is BundleFileConflict { won = false }
        try awaitSignal { !process.isRunning }
        guard process.terminationReason == .exit, process.terminationStatus == (won ? 42 : 0) else {
          throw BundleFailure("Expected one committed version and one explicit conflict")
        }
        let reopened = try format == "md" ? BundleStore.openMarkdown(url) : BundleStore(url: url)
        guard reopened.warning == nil, DocumentSearch.text(reopened.originalDocument).contains(won ? "甲方写入 🌍" : "乙方写入 🦘"),
          format == "md" || reopened.manifest["revision"].int == 1 else { throw BundleFailure("Mixed parallel writes") }
      }
    }
    print("PASS \(count * 2) independent process races across Markdown and Kangaroo bundles.")
  }
}
