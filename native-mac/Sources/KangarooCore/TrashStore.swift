import Darwin
import Foundation

/// The legacy application's recycle bin, distinct from macOS ~/.Trash.
public struct TrashItem: Codable {
  public let metadata: JSONValue
  public let metadataPath: String
  public var id: String { metadata["id"].string }
  public var name: String { metadata["displayName"].string }
  public var originalPath: String { metadata["originalPath"].string }
  public var deletedAt: String { metadata["deletedAt"].string }

  private static let seconds = ISO8601DateFormatter()
  private static let milliseconds: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  /// Only trust timestamps written by the native app or Electron. The formatter
  /// can accept a prefix of a corrupt string, so verify the complete value.
  public var deletionDate: Date? {
    let stamp = deletedAt
    let formatter = stamp.contains(".") ? Self.milliseconds : Self.seconds
    guard let date = formatter.date(from: stamp), date.timeIntervalSince1970 > 0,
      formatter.string(from: date) == stamp else { return nil }
    return date
  }
}

public final class TrashStore {
  public let root: URL
  private let fm = FileManager.default
  private struct Transaction: Codable {
    let item: TrashItem
    let source: String
    let destination: String
    let contents: [String: String]
    let restoring: Bool
    let metadataBytes: Data
    var restoreFolder: String? = nil
  }
  public init(root: URL) { self.root = root.standardizedFileURL.resolvingSymlinksInPath() }
  public static func root(for bundle: URL, workspace: URL?) -> URL {
    let bundle = bundle.standardizedFileURL.resolvingSymlinksInPath()
    if let workspace = workspace?.standardizedFileURL.resolvingSymlinksInPath(),
      bundle.path.hasPrefix(workspace.path + "/")
    {
      return workspace
    }
    return bundle.deletingLastPathComponent()
  }
  private func url(_ relative: String) throws -> URL {
    guard
      !relative.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
        $0.isEmpty || $0 == "." || $0 == ".."
      })
    else { throw BundleFailure("回收站路径不合法。") }
    return try BundleStore.safeURL(relative, in: root)
  }
  private func relative(_ absolute: String) throws -> String {
    // Foundation and Node can spell the same macOS temporary root as /var
    // or /private/var. Normalize only the root, never a child symlink.
    var roots = [root.path]
    if let canonical = realpath(root.path, nil) {
      roots.append(String(cString: canonical))
      free(canonical)
    }
    guard let prefix = roots.map({ $0 + "/" }).first(where: { absolute.hasPrefix($0) }) else {
      throw BundleFailure("回收站项目不属于当前工作空间。")
    }
    let value = String(absolute.dropFirst(prefix.count))
    _ = try url(value)
    return value
  }

  private func synced(_ directory: URL) {
    let fd = open(directory.path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      close(fd)
    }
  }
  private func locked<T>(_ body: () throws -> T) throws -> T {
    let folder = try url("回收站/.native-recovery")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try url("回收站/.meta")
    try fm.createDirectory(
      at: root.appendingPathComponent("回收站/.meta"), withIntermediateDirectories: true)
    let lockURL = try url("回收站/.native-recovery/lock")
    let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw BundleFailure("无法锁定回收站。") }
    defer {
      _ = flock(fd, LOCK_UN)
      close(fd)
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw BundleFailure("回收站正在处理其他操作，请稍后重试。") }
    return try body()
  }
  private func paths(_ item: TrashItem) throws -> (original: String, payload: String, meta: String)
  {
    let original = try relative(item.originalPath)
    let payload = try relative(item.metadata["payloadPath"].string)
    let meta = try relative(item.metadataPath)
    guard !original.hasPrefix("回收站/"), original != "回收站",
      payload.hasPrefix("回收站/"), !payload.hasPrefix("回收站/.meta/"),
      !payload.hasPrefix("回收站/.native-recovery/"), payload != "回收站/.meta",
      payload != "回收站/.native-recovery",
      !payload.hasPrefix("回收站/items/") || payload.contains("/payload/"),
      payload != "回收站/items", meta != payload,
      (meta.hasPrefix("回收站/.meta/") && meta.split(separator: "/").count == 3
        && meta.hasSuffix(".json"))
        || (meta.hasPrefix("回收站/items/") && meta.split(separator: "/").count == 4
          && meta.hasSuffix("/meta.json"))
    else { throw BundleFailure("回收站记录中的路径不合法。") }
    return (original, payload, meta)
  }
  private func readItem(_ path: String) throws -> TrashItem {
    let data = try Data(contentsOf: url(path))
    var value = try JSONDecoder().decode(JSONValue.self, from: data)
    if value["payloadPath"].string.isEmpty, path.hasPrefix("回收站/items/") {
      value["payloadPath"] = .string(
        try url(
          (path as NSString).deletingLastPathComponent + "/payload/" + value["displayName"].string
        ).path)
    }
    let item = TrashItem(metadata: value, metadataPath: try url(path).path)
    _ = try paths(item)
    return item
  }
  public func items() throws -> [TrashItem] {
    try locked {
      try recoverLocked()
      return try itemsLocked()
    }
  }
  private func itemsLocked() throws -> [TrashItem] {
    var candidates = try fm.contentsOfDirectory(atPath: url("回收站/.meta").path)
      .filter { $0.hasSuffix(".json") }.map { "回收站/.meta/" + $0 }
    if let legacy = try? fm.contentsOfDirectory(atPath: url("回收站/items").path) {
      candidates += legacy.map { "回收站/items/" + $0 + "/meta.json" }
    }
    return try candidates.compactMap { path -> TrashItem? in
      guard fm.fileExists(atPath: try url(path).path) else { return nil }
      return try readItem(path)
    }.sorted { $0.deletedAt > $1.deletedAt }
  }
  public static let retentionChoices = [0, 7, 30, 90, 180]
  public static func retentionDays(_ value: Int?) -> Int {
    value.flatMap { retentionChoices.contains($0) ? $0 : nil } ?? 30
  }
  public func permanentlyDelete(_ items: [TrashItem], afterStep: ((Int) throws -> Void)? = nil)
    throws
  {
    try locked {
      try recoverLocked()
      try removeLocked(items, afterStep: afterStep)
    }
  }
  private func removeLocked(_ items: [TrashItem], afterStep: ((Int) throws -> Void)?) throws {
    var pathsToRemove: [String] = []
    for item in items {
      let p = try paths(item)
      guard try readItem(p.meta).metadata == item.metadata else {
        throw BundleFailure("回收站记录已改变，请刷新后重试。")
      }
      pathsToRemove += [p.payload, p.meta]
    }
    // A directory selected with one of its children is deleted only once.
    let paths = Set(pathsToRemove)
    let roots = paths.filter { value in !paths.contains { value != $0 && value.hasPrefix($0 + "/") }
    }.sorted()
    try TrashRemoval.commit(roots, in: root, afterStep: afterStep)
  }
  public func empty(afterStep: ((Int) throws -> Void)? = nil) throws {
    try locked {
      try recoverLocked()
      let children = try fm.contentsOfDirectory(atPath: url("回收站").path)
        .filter { $0 != ".native-recovery" && $0 != ".meta" }.map { "回收站/" + $0 }
      let metadata = try fm.contentsOfDirectory(atPath: url("回收站/.meta").path).map {
        "回收站/.meta/" + $0
      }
      try TrashRemoval.commit((children + metadata).sorted(), in: root, afterStep: afterStep)
    }
  }
  @discardableResult public func cleanup(retentionDays: Int, now: Date = Date()) throws -> Int {
    guard Self.retentionChoices.contains(retentionDays), retentionDays > 0,
      fm.fileExists(atPath: try url("回收站/.meta").path) else { return 0 }
    return try locked {
      try recoverLocked()
      let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86400)
      // The old retention job skips unreadable records and only scans .meta.
      let records = try fm.contentsOfDirectory(atPath: url("回收站/.meta").path)
        .filter { $0.hasSuffix(".json") }.compactMap { try? readItem("回收站/.meta/" + $0) }
      // A note can be years old when first moved to the bin. Its modification
      // date cannot establish how long it has been there.
      let expired = records.filter { $0.deletionDate.map { $0 <= cutoff } == true }
      try removeLocked(expired, afterStep: nil)
      return expired.count
    }
  }
  private func unique(_ path: String, suffix: String) throws -> String {
    if !fm.fileExists(atPath: try url(path).path) { return path }
    let p = path as NSString
    let ext = p.pathExtension
    let stem = p.deletingPathExtension
    for index in 1..<10000 {
      let candidate = stem + " " + suffix + " " + String(index) + (ext.isEmpty ? "" : "." + ext)
      if !fm.fileExists(atPath: try url(candidate).path) { return candidate }
    }
    throw BundleFailure("无法生成不冲突的回收站名称。")
  }
  private func uniqueTrashPayload(_ name: String, stamp: String) throws -> String {
    let path = "回收站/" + name
    if !fm.fileExists(atPath: try url(path).path) { return path }
    let p = path as NSString
    for index in 1..<10000 {
      let candidate =
        p.deletingPathExtension + " deleted " + stamp + (index > 1 ? " " + String(index) : "")
        + (p.pathExtension.isEmpty ? "" : "." + p.pathExtension)
      if !fm.fileExists(atPath: try url(candidate).path) { return candidate }
    }
    throw BundleFailure("无法生成不冲突的回收站名称。")
  }
  /// Attachments only; the document and its references remain byte-for-byte intact.
  public func trashAttachment(
    _ path: String, bundle: BundleStore,
    afterStep: ((Int) throws -> Void)? = nil
  ) throws -> TrashItem {
    try locked {
      try recoverLocked()
      guard bundle.warning == nil, path.hasPrefix("attachments/"),
        try DocumentAssets.relativePath(DocumentAssets.encodedPath(path)) == path,
        ![bundle.documentFile, bundle.markdownFile, "manifest.json"].contains(where: {
          $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/")
        })
      else { throw BundleFailure("此项目不能作为附件删除。") }
      let sourceURL = try BundleStore.safeURL(path, in: bundle.url)
      let directory = try sourceURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
      let type = ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg", "tif",
        "tiff", "ico", "heic", "heif"].contains(sourceURL.pathExtension.lowercased())
        && !directory
        ? "image" : "attachment"
      return try trashLocked(sourceURL, type: type, bundlePath: bundle.url.path, afterStep: afterStep)
    }
  }

  public func trashWorkspaceEntry(_ source: URL, isBundle: Bool) throws -> TrashItem {
    try locked {
      try recoverLocked()
      let relative = try relative(source.standardizedFileURL.path)
      let target = try url(relative)
      guard try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        throw BundleFailure("请选择工作空间内的文档或文件夹。")
      }
      return try trashLocked(target, type: isBundle ? "bundle" : "folder", bundlePath: nil, afterStep: nil)
    }
  }

  public func permanentlyDeleteUntracked(_ payload: URL) throws {
    try locked {
      try recoverLocked()
      let path = try relative(payload.standardizedFileURL.path)
      guard path.hasPrefix("回收站/"), !path.split(separator: "/").dropFirst().contains(where: { $0.hasPrefix(".") }),
        path != "回收站/items", !path.hasPrefix("回收站/items/") else {
        throw BundleFailure("此项目不属于可清理的回收站文件。")
      }
      // Tracked items must remove their metadata and payload in the same transaction.
      let tracked = try itemsLocked().map { try paths($0).payload }
      guard !tracked.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) else {
        throw BundleFailure("有回收站记录的项目须通过记录删除。")
      }
      try TrashRemoval.commit([path], in: root, afterStep: nil)
    }
  }

  private func trashLocked(_ sourceURL: URL, type: String, bundlePath: String?,
    afterStep: ((Int) throws -> Void)?
  ) throws -> TrashItem {
    let source = try relative(sourceURL.resolvingSymlinksInPath().path)
    guard source != "回收站", !source.hasPrefix("回收站/") else {
      throw BundleFailure("不能删除回收站本身。")
    }
    guard let snapshot = try AttachmentRename.snapshot(sourceURL) else {
      throw BundleFailure("项目不存在。")
    }
    let stamp = ISO8601DateFormatter().string(from: Date())
    let compactStamp = stamp.replacingOccurrences(of: "-", with: "").replacingOccurrences(
      of: ":", with: ""
    ).replacingOccurrences(of: "T", with: "-")
    let id =
      compactStamp + "-"
      + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
    let payloadName =
      sourceURL.lastPathComponent == "items" ? "items deleted" : sourceURL.lastPathComponent
    let destination = try uniqueTrashPayload(payloadName, stamp: compactStamp)
    let meta = "回收站/.meta/" + id + ".json"
    let directory = (try sourceURL.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
    var size: Int64 = 0
    if directory,
      let entries = fm.enumerator(
        at: sourceURL, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    {
      for case let file as URL in entries {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        if values.isRegularFile == true { size += Int64(values.fileSize ?? 0) }
      }
    } else {
      size = Int64((try sourceURL.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
    }
    let metadata: JSONValue = .object([
      "id": .string(id),
      "type": .string(type),
      "originalPath": .string(try url(source).path),
      "relativePath": .string(source), "rootPath": .string(root.path),
      "bundlePath": bundlePath.map(JSONValue.string) ?? .null,
      "displayName": .string(sourceURL.lastPathComponent), "deletedAt": .string(stamp),
      "size": .number(Decimal(size)), "isDirectory": .bool(directory),
      "payloadPath": .string(try url(destination).path), "metaPath": .string(try url(meta).path),
    ])
    let item = TrashItem(metadata: metadata, metadataPath: try url(meta).path)
    try commit(
      Transaction(
        item: item, source: source, destination: destination,
        contents: snapshot, restoring: false, metadataBytes: metadata.encoded()),
      afterStep: afterStep)
    return item
  }
  @discardableResult public func restore(
    _ item: TrashItem, toFolder: URL? = nil, afterStep: ((Int) throws -> Void)? = nil
  ) throws -> URL {
    try locked {
      try recoverLocked()
      let p = try paths(item)
      let actual = try readItem(p.meta)
      guard actual.metadata == item.metadata else { throw BundleFailure("回收站记录已改变，请刷新。") }
      let bytes = try Data(contentsOf: url(p.meta))
      guard let snapshot = try AttachmentRename.snapshot(url(p.payload)) else {
        throw BundleFailure("回收站中的文件已不存在。")
      }
      var restoreFolder: String?
      let destination: String
      if let toFolder {
        let folder = toFolder.standardizedFileURL.path == root.path ? "" : try relative(toFolder.standardizedFileURL.path)
        guard folder != "回收站", !folder.hasPrefix("回收站/"),
          !folder.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
          throw BundleFailure("还原位置无效。")
        }
        restoreFolder = folder
        destination = folder.isEmpty ? (p.payload as NSString).lastPathComponent
          : folder + "/" + (p.payload as NSString).lastPathComponent
      } else {
        destination = try unique(p.original, suffix: "restored")
      }
      try commit(
        Transaction(
          item: item, source: p.payload, destination: destination,
          contents: snapshot, restoring: true, metadataBytes: bytes, restoreFolder: restoreFolder), afterStep: afterStep)
      return try url(destination)
    }
  }
  private func commit(_ transaction: Transaction, afterStep: ((Int) throws -> Void)?) throws {
    let journal = try url("回收站/.native-recovery/transaction.json")
    _ = try paths(transaction.item)
    try BundleStore.atomicWrite(JSONEncoder().encode(transaction), to: journal)
    do {
      try afterStep?(-1)
      try finish(transaction, afterStep: afterStep)
    } catch {
      // Before any move, a failed request can be canceled safely. After a move,
      // retain the journal so reopening finishes the already durable operation.
      let p = try paths(transaction.item)
      if (try? AttachmentRename.snapshot(url(transaction.source))) == transaction.contents,
        (try? AttachmentRename.snapshot(url(transaction.destination))) == nil,
        (try? RecoveryTransaction.currentBytes(url(p.meta)))
          == (transaction.restoring ? transaction.metadataBytes : nil)
      {
        try? fm.removeItem(at: journal)
        synced(journal.deletingLastPathComponent())
      }
      throw error
    }
    try fm.removeItem(at: journal)
    synced(journal.deletingLastPathComponent())
  }
  public func recover() throws {
    let move = try url("回收站/.native-recovery/transaction.json")
    let removal = try url(TrashRemoval.journalPath)
    guard fm.fileExists(atPath: move.path) || fm.fileExists(atPath: removal.path) else {
      return
    }
    try locked { try recoverLocked() }
  }
  private func recoverLocked() throws {
    try TrashRemoval.recover(in: root)
    let journal = try url("回收站/.native-recovery/transaction.json")
    guard fm.fileExists(atPath: journal.path) else { return }
    let transaction = try JSONDecoder().decode(Transaction.self, from: Data(contentsOf: journal))
    try finish(transaction, afterStep: nil)
    try fm.removeItem(at: journal)
    synced(journal.deletingLastPathComponent())
  }
  private func finish(_ t: Transaction, afterStep: ((Int) throws -> Void)?) throws {
    let p = try paths(t.item)
    let validDestination: Bool
    if let folder = t.restoreFolder {
      let payloadName = (p.payload as NSString).lastPathComponent
      validDestination = folder != "回收站" && !folder.hasPrefix("回收站/")
        && !folder.split(separator: "/").contains(where: { $0.hasPrefix(".") })
        && t.destination == (folder.isEmpty ? payloadName : folder + "/" + payloadName)
    } else {
      validDestination = t.destination == p.original || validRestore(t.destination, original: p.original)
    }
    guard t.contents[""] != nil, t.contents["\0identity"] != nil,
      t.restoring
        ? (t.source == p.payload && validDestination)
        : (t.source == p.original && t.destination == p.payload)
    else { throw BundleFailure("回收站恢复记录不合法。") }
    let decoded = try JSONDecoder().decode(JSONValue.self, from: t.metadataBytes)
    // Legacy records may omit payloadPath; readItem supplies that compatibility default.
    var normalized = decoded
    if normalized["payloadPath"].string.isEmpty {
      normalized["payloadPath"] = t.item.metadata["payloadPath"]
    }
    guard normalized == t.item.metadata else { throw BundleFailure("回收站恢复记录与元数据不一致。") }
    let source = try url(t.source)
    let destination = try url(t.destination)
    let meta = try url(p.meta)
    let existing = try RecoveryTransaction.currentBytes(meta)
    guard existing == t.metadataBytes || existing == nil else {
      throw BundleFailure("回收站记录发生外部变化，已保留恢复记录。")
    }
    let a = try AttachmentRename.snapshot(source)
    let b = try AttachmentRename.snapshot(destination)
    if a == t.contents && b == nil {
      guard t.restoring ? existing != nil : existing == nil else {
        throw BundleFailure("回收站操作状态冲突。")
      }
      try fm.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
        throw BundleFailure("无法移动回收站文件：\(String(cString: strerror(errno)))")
      }
      synced(source.deletingLastPathComponent())
      synced(destination.deletingLastPathComponent())
    } else if !(a == nil && b == t.contents) {
      throw BundleFailure("回收站文件发生外部变化，已保留文件与恢复记录。")
    }
    try afterStep?(0)
    guard try AttachmentRename.snapshot(destination) == t.contents,
      try AttachmentRename.snapshot(source) == nil
    else { throw BundleFailure("回收站文件校验失败。") }
    guard try RecoveryTransaction.currentBytes(meta) == existing else {
      throw BundleFailure("回收站元数据发生外部变化，已保留恢复记录。")
    }
    if t.restoring {
      if existing != nil {
        try fm.removeItem(at: meta)
        synced(meta.deletingLastPathComponent())
      }
    } else if existing == nil {
      // Publish a fully flushed metadata file without overwriting a concurrent writer.
      let temporary = meta.deletingLastPathComponent().appendingPathComponent(
        "." + UUID().uuidString + ".tmp")
      defer { try? fm.removeItem(at: temporary) }
      try BundleStore.atomicWrite(t.metadataBytes, to: temporary)
      guard renamex_np(temporary.path, meta.path, UInt32(RENAME_EXCL)) == 0 else {
        throw BundleFailure("回收站记录无法写入。")
      }
      synced(meta.deletingLastPathComponent())
    }
    try afterStep?(1)
  }
  private func validRestore(_ path: String, original: String) -> Bool {
    let a = path as NSString
    let b = original as NSString
    guard a.deletingLastPathComponent == b.deletingLastPathComponent,
      a.pathExtension == b.pathExtension
    else { return false }
    let prefix = b.deletingPathExtension + " restored "
    return a.deletingPathExtension.hasPrefix(prefix)
      && Int(a.deletingPathExtension.dropFirst(prefix.count)).map { $0 > 0 && $0 < 10000 } == true
  }
}
