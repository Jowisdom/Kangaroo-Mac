import AppKit
import KangarooCore

/// AppKit won't execute a real receiver outside the system drag session.
/// Use the native provider to verify negotiation, then drive the same reader
/// callbacks with controllable delays and file lifetimes.
private final class DropProvider: NSObject, NSFilePromiseProviderDelegate {
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { "note.txt" }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler handler: @escaping (Error?) -> Void) { handler(CocoaError(.userCancelled)) }
}

private final class TestReceiver: NSFilePromiseReceiver {
  var names = [String]()
  var delay = 0.0
  var destination: URL?
  var omitDelivery = false
  override var fileTypes: [String] { ["public.data"] }
  override var fileNames: [String] { names }
  override func receivePromisedFiles(atDestination destination: URL, options: [AnyHashable: Any],
    operationQueue queue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
    self.destination = destination
    if omitDelivery { return }
    let names = names
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      queue.addOperation {
        for name in names.reversed() {
          let url = destination.appendingPathComponent(name)
          do {
            try Data(name.utf8).write(to: url)
            reader(url, nil)
            try? FileManager.default.removeItem(at: url)
          } catch { reader(url, error) }
        }
      }
    }
  }
}

extension NativeApp {
  func promisedFileChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("KangarooDelivery-" + UUID().uuidString)
    let store = try BundleStore.create(at: root.appendingPathComponent("拖放.kangaroo"))
    let host = NativeApp(), board = NSPasteboard.withUniqueName()
    host.automaticSavingEnabled = false
    host.buildWindow()
    host.window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
    host.open(store.url)
    defer {
      host.assetImportController?.cancel()
      host.window.orderOut(nil)
      host.stopCalendarReminders()
      host.stopPomodoroTicker()
      board.releaseGlobally()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
      guard try condition() else { throw BundleFailure("File promises: " + reason) }
    }
    func wait(_ test: () -> Bool) throws {
      let until = Date().addingTimeInterval(8)
      while !test() && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      try check(test(), "timed out")
    }
    let delegate = DropProvider()
    let provider = NSFilePromiseProvider(fileType: "public.data", delegate: delegate)
    try check(board.writeObjects([provider]) && hasDroppableAssets(board), "native promise pasteboard")
    try check(try DroppedFile.read(board, allowPromises: true).count == 1, "recognize one representation")
    try check(try DroppedFile.read(board, allowPromises: false).isEmpty, "never call a promise on paste")
    let session = host.current!, original = session.document
    let first = TestReceiver(), second = TestReceiver()
    first.names = ["记录.txt", "附件.bin"]
    first.delay = 0.15
    second.names = ["最后.bin"]
    let local = root.appendingPathComponent("记录.txt")
    try Data("local".utf8).write(to: local)
    try check(host.beginDroppedFiles([.promise(first), .local(local), .promise(second)], isDrop: true), "start mixed batch")
    try FileManager.default.removeItem(at: local)
    try check(first.destination == second.destination && first.destination != nil, "shared destination")
    try wait { host.assetImportController == nil }
    let labels = session.document.children.filter { $0.type == "kangarooAttachment" }.map { $0["attrs"]["label"].string }
    try check(labels == ["记录.txt", "附件.bin", "记录-01.txt", "最后.bin"], "ordered unique cards \(labels)")
    try check(session.stagedTree.files["attachments/记录.txt"] == Data("记录.txt".utf8)
      && session.stagedTree.files["attachments/记录-01.txt"] == Data("local".utf8), "exact delivery bytes")
    try wait { !FileManager.default.fileExists(atPath: first.destination!.path) }
    session.undo.undo()
    try check(session.document == original && session.stagedTree.files.isEmpty, "one undo removes whole drop")
    try Data("local".utf8).write(to: local)
    let cancelled = TestReceiver()
    cancelled.names = ["取消.txt"]
    cancelled.omitDelivery = true
    try check(host.beginDroppedFiles([.local(local), .promise(cancelled)], isDrop: true), "start cancellable import")
    host.assetImportController?.cancel()
    try wait { host.assetImportController == nil }
    try check(session.document == original && session.stagedTree.files.isEmpty, "cancel leaves no partial batch")
    let sidebar = TestReceiver()
    sidebar.names = ["未引用.bin"]
    try check(host.beginDroppedFiles([.promise(sidebar)], unreferenced: true, isDrop: true), "sidebar promise")
    let saved = store.url.appendingPathComponent("attachments/未引用.bin")
    try wait { host.assetImportController == nil && FileManager.default.fileExists(atPath: saved.path) }
    try check(try Data(contentsOf: saved) == Data("未引用.bin".utf8) && session.document == original, "sidebar isolation")
    let late = TestReceiver()
    late.names = ["late.txt"]
    late.delay = 0.1
    var rejected = false
    try check(host.beginDroppedFiles([.promise(late)], onFailure: { error in
      rejected = (error as? BundleFailure)?.message.contains("文档已改变") == true
    }), "late delivery")
    let other = try BundleStore.create(at: root.appendingPathComponent("另一个.kangaroo"))
    host.open(other.url)
    try wait { host.assetImportController == nil }
    try check(rejected && host.current !== session && session.document == original
      && host.current?.stagedTree.files.isEmpty == true, "switch document while waiting")
    print("PASS native file promises: AppKit negotiation, ordered mixed drops, temporary files, undo, cancellation and sidebar.")
  }
}
