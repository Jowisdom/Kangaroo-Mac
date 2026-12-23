import AppKit
import KangarooCore

enum DroppedFile {
  case local(URL)
  case promise(NSFilePromiseReceiver)

  static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
  static let fileTypes = [.fileURL] + promiseTypes
  static let editorTypes = fileTypes + [.png, .tiff, NativeMediaCard.moveType]

  /// A single drag item can advertise a file, its promise, an icon and the
  /// filename as text. Import exactly one representation of each file.
  static func read(_ board: NSPasteboard, allowPromises: Bool) throws -> [DroppedFile] {
    // AppKit only permits calling in a promise during a drag operation.
    let receivers = !allowPromises || board.availableType(from: promiseTypes) == nil ? [] :
      (board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
    if receivers.isEmpty {
      let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      return files.map(DroppedFile.local)
    }
    var result: [DroppedFile] = []
    var next = receivers.makeIterator()
    for item in board.pasteboardItems ?? [] {
      let promise = item.availableType(from: promiseTypes) == nil ? nil : next.next()
      let url = item.string(forType: .fileURL).flatMap { URL(string: $0) }
      if let url, url.isFileURL, promise == nil || FileManager.default.isReadableFile(atPath: url.path) {
        result.append(.local(url))
      } else if let promise {
        result.append(.promise(promise))
      } else if item.availableType(from: promiseTypes) != nil {
        throw BundleFailure(NativeLanguage.text("无法接收拖入的文件。"))
      }
    }
    while let receiver = next.next() { result.append(.promise(receiver)) }
    return result
  }
}

/// AppKit requires every receiver of a drag to use one destination. Copy each
/// delivery while the provider's coordinated read is active. Publish nothing
/// until the entire batch is ready, in drag order rather than callback order.
final class PromisedFileDrop {
  private let lock = NSCondition()
  private let queue = OperationQueue()
  private let staging: URL
  private let incoming: URL
  private var delivered: [[URL]]
  private var expected: [Int]
  private var names: [[String]]
  private var error: Error?
  private let files: [DroppedFile]
  private var scoped: [URL] = []

  init(_ files: [DroppedFile]) throws {
    self.files = files
    let manager = FileManager.default
    staging = manager.temporaryDirectory.appendingPathComponent("KangarooDrop-" + UUID().uuidString)
    incoming = staging.appendingPathComponent("incoming", isDirectory: true)
    delivered = Array(repeating: [], count: files.count)
    expected = Array(repeating: 1, count: files.count)
    names = Array(repeating: [], count: files.count)
    queue.isSuspended = true
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    let hasPromises = files.contains { if case .promise = $0 { return true }; return false }
    let containers = manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers").path
    func transient(_ url: URL) -> Bool {
      let path = url.standardizedFileURL.path
      return path.lowercased().hasPrefix(containers.lowercased() + "/com.tencent.xinwechat/")
        || (hasPromises && path.hasPrefix(manager.temporaryDirectory.standardizedFileURL.path + "/"))
    }
    if hasPromises || files.contains(where: { if case .local(let url) = $0 { return transient(url) }; return false }) {
      try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try manager.createDirectory(at: incoming, withIntermediateDirectories: false)
    }
    for (index, item) in files.enumerated() {
      switch item {
      case .local(let url):
        if url.startAccessingSecurityScopedResource() { scoped.append(url) }
        delivered[index] = [url]
        // A sender may unlink a temporary URL as soon as the drop returns.
        // APFS clones preserve its bytes without blocking the UI on a large copy.
        if transient(url), (try? manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular {
          let dir = staging.appendingPathComponent(UUID().uuidString)
          try manager.createDirectory(at: dir, withIntermediateDirectories: false)
          let clone = dir.appendingPathComponent(url.lastPathComponent)
          if clonefile(url.path, clone.path, UInt32(CLONE_NOFOLLOW)) == 0 { delivered[index] = [clone] }
        }
      case .promise(let receiver):
        receiver.receivePromisedFiles(atDestination: incoming, options: [:], operationQueue: queue) {
          [weak self] url, failure in
          self?.receive(url, error: failure, index: index)
        }
        // Legacy senders can expose several files of one type in a single item.
        names[index] = receiver.fileNames
        expected[index] = max(1, names[index].isEmpty ? receiver.fileTypes.count : names[index].count)
      }
    }
    queue.isSuspended = false
  }
  deinit {
    for url in scoped { url.stopAccessingSecurityScopedResource() }
    try? FileManager.default.removeItem(at: staging)
  }
  private func receive(_ url: URL, error failure: Error?, index: Int) {
    let result = Result { () throws -> URL in
      if let failure { throw failure }
      guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL.path == incoming.standardizedFileURL.path,
        !url.lastPathComponent.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
      let safe = try BundleStore.safeURL(url.lastPathComponent, in: incoming)
      let directory = staging.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      let copy = directory.appendingPathComponent(url.lastPathComponent)
      try FileManager.default.copyItem(at: safe, to: copy)
      return copy
    }
    lock.lock()
    defer { lock.signal(); lock.unlock() }
    switch result {
    case .success(let url): delivered[index].append(url)
    case .failure(let failure): error = failure
    }
  }

  /// Called on the import worker. A missing provider must not strand its sheet.
  func wait(check: () throws -> Void) throws -> [URL] {
    let deadline = Date().addingTimeInterval(300)
    lock.lock()
    defer { lock.unlock() }
    while true {
      try check()
      if let error { throw error }
      if delivered.indices.allSatisfy({ delivered[$0].count >= expected[$0] }) {
        return delivered.indices.flatMap { index -> [URL] in
          let urls = delivered[index]
          guard urls.count > 1 else { return urls }
          let order = names[index]
          return urls.sorted {
            (order.firstIndex(of: $0.lastPathComponent) ?? Int.max)
              < (order.firstIndex(of: $1.lastPathComponent) ?? Int.max)
          }
        }
      }
      if Date() >= deadline { throw CocoaError(.fileReadUnknown) }
      _ = lock.wait(until: Date().addingTimeInterval(0.1))
    }
  }
}
