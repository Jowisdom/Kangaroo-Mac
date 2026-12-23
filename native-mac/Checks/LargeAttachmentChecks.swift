import CryptoKit
import Darwin
import Foundation
import KangarooCore

/// Opt-in and separate from the regular suite. Use a fresh process so its RSS
/// high-water mark also detects temporary buffers retained by worker queues.
func checkLargeAttachment() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("Kangaroo-1GiB-" + UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let source = try BundleStore.create(at: root.appendingPathComponent("原件.kangaroo"))
  let target = try BundleStore.create(at: root.appendingPathComponent("已有文件.kangaroo"))
  let approved = try BundleDestination.inspect(target.url)
  let relative = "attachments/项目/录音备份.bin"
  let file = source.url.appendingPathComponent(relative)
  try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  guard fm.createFile(atPath: file.path, contents: nil) else { throw BundleFailure("Fixture creation") }
  let chunk = 1024 * 1024
  let writer = try FileHandle(forWritingTo: file)
  var digest = SHA256()
  for ordinal in 0..<1024 {
    try autoreleasepool {
      var data = Data(repeating: UInt8(ordinal % 251), count: chunk)
      data.replaceSubrange(0..<4, with: String(format: "%04d", ordinal).utf8)
      try writer.write(contentsOf: data)
      digest.update(data: data)
    }
  }
  try writer.synchronize()
  try writer.close()
  let expected = digest.finalize()
  func verify(_ folder: URL) throws {
    let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent(relative))
    defer { try? handle.close() }
    var actual = SHA256()
    for _ in 0..<1024 {
      try autoreleasepool {
        guard let bytes = try handle.read(upToCount: chunk), bytes.count == chunk else {
          throw BundleFailure("Short attachment")
        }
        actual.update(data: bytes)
      }
    }
    guard try handle.read(upToCount: 1)?.isEmpty != false, actual.finalize() == expected
    else { throw BundleFailure("Attachment content mismatch") }
  }
  do {
    _ = try source.saveAs(source.originalDocument, to: target.url, replacing: approved,
      checkpoint: { if $0 == "verify" { throw CocoaError(.userCancelled) } })
    throw BundleFailure("Missed cancel")
  } catch let error as CocoaError where error.code == .userCancelled {}
  guard try BundleDestination.inspect(target.url) == approved,
    try fm.contentsOfDirectory(atPath: root.path).count == 2 else { throw BundleFailure("Cancel touched target") }
  try verify(source.url)
  let start = ProcessInfo.processInfo.systemUptime
  let copy = try source.saveAs(source.originalDocument, to: target.url, replacing: approved)
  let elapsed = ProcessInfo.processInfo.systemUptime - start
  try verify(source.url)
  try verify(copy.url)
  guard try copy.readOnlyDiskVersion().sameDiskGeneration(as: copy),
    try fm.contentsOfDirectory(atPath: root.path).count == 2 else { throw BundleFailure("Copy mismatch") }
  let attachment: JSONValue = .object(["type": .string("kangarooAttachment"), "attrs": .object([
    "href": .string(DocumentAssets.encodedPath(relative)), "label": .string("录音备份")])])
  let note: JSONValue = .object(["type": .string("doc"), "content": .array([attachment])])
  let export = PortableMarkdown(source: source, document: note, title: "分享", staged: .init())
  let markdown = try export.write(in: root)
  try verify(markdown.deletingLastPathComponent())
  let imported = try AssetTree.read(file, as: relative)
  let replacement = try FileHandle(forWritingTo: file)
  try replacement.truncate(atOffset: 0)
  try replacement.close()
  guard let snapshot = imported.files[relative], snapshot.count == 1024 * chunk,
    snapshot.prefix(4) == Data("0000".utf8), snapshot.suffix(1).first == UInt8(1023 % 251)
  else { throw BundleFailure("Imported snapshot changed when the original was truncated") }
  var usage = rusage()
  guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0, usage.ru_maxrss < 256 * chunk
  else { throw BundleFailure("Large attachment peak RSS in bytes \(usage.ru_maxrss)") }
  print("PASS 1 GiB cancellation, Save As, reopen, Markdown resource digests and retained import. Save \(elapsed)s, peak RSS \(usage.ru_maxrss) bytes.")
}
