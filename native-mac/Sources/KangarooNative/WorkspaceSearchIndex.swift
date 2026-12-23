import Foundation
import KangarooCore

final class SearchRequest {
  private let lock = NSLock()
  private var stopped = false
  func cancel() { lock.withLock { stopped = true } }
  var cancelled: Bool { lock.withLock { stopped } }
  func checkCancellation() throws {
    if cancelled { throw CancellationError() }
  }
}

/// Each lane owns its index on a background queue. Retain at most one newer
/// request while an old volume is blocked in a filesystem call.
final class WorkspaceSearchWorker {
  private let queue = DispatchQueue(label: "Kangaroo.native-search", qos: .userInitiated)
  private let lock = NSLock()
  private let index: WorkspaceSearchIndex
  private var pending: ((WorkspaceSearchIndex) -> Void)?
  private var running = false

  init(megabytes: Int = 24) {
    index = WorkspaceSearchIndex(byteLimit: megabytes * 1024 * 1024)
  }

  func submit(_ search: @escaping (WorkspaceSearchIndex) -> Void) {
    let start = lock.withLock {
      pending = search
      if running { return false }
      running = true
      return true
    }
    if start {
      queue.async { [self] in
        while let next = takePending() { autoreleasepool { next(index) } }
      }
    }
  }

  func clearPending() { lock.withLock { pending = nil } }
  private func takePending() -> ((WorkspaceSearchIndex) -> Void)? {
    lock.withLock {
      defer { pending = nil }
      if pending == nil { running = false }
      return pending
    }
  }

  deinit {
    // Expensive releases of large strings and row arrays belong off the UI thread.
    let cache = index
    queue.async { cache.removeAll() }
  }
}

/// Only the serial search worker accesses this cache. Retain searchable fields
/// and a version identifier, never an entire document or manifest.
final class WorkspaceSearchIndex {
  struct RootIdentity: Equatable {
    let device: dev_t, inode: UInt64
    init?(_ root: URL) {
      var info = stat()
      guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
      device = info.st_dev
      inode = info.st_ino
    }
  }
  struct Stamp: Equatable, Codable {
    let device: dev_t, inode: UInt64, size: Int64, seconds: Int, nanos: Int, changed: Int, changedNanos: Int
    init?(_ url: URL) {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      seconds = info.st_mtimespec.tv_sec
      nanos = info.st_mtimespec.tv_nsec
      changed = info.st_ctimespec.tv_sec
      changedNanos = info.st_ctimespec.tv_nsec
    }
  }
  enum DiskVersion: Equatable, Codable {
    case rich(Stamp, String, Stamp)
    case markdown(Stamp)

    /// On coarse timestamp volumes, rewrites of the same length can leave
    /// indistinguishable file metadata. Always use content verification.
    var precise: Bool {
      switch self {
      case .markdown(let file): return file.changedNanos != 0
      case .rich(let manifest, _, let file):
        return manifest.changedNanos != 0 && file.changedNanos != 0
      }
    }

    func source(_ url: URL) -> URL? {
      switch self {
      case .markdown(let stamp):
        guard LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased()),
          Stamp(url) == stamp else { return nil }
        return url
      case .rich(let manifest, let path, let file):
        guard Stamp(url.appendingPathComponent("manifest.json", isDirectory: false)) == manifest,
          let target = Self.child(path, in: url), Stamp(target) == file else { return nil }
        return target
      }
    }

    static func child(_ path: String, in url: URL) -> URL? {
      // A direct child only needs lstat, which also rejects a symlink.
      guard !path.isEmpty, !path.utf8.contains(0), path != ".", path != ".." else { return nil }
      if !path.contains("/") { return url.appendingPathComponent(path, isDirectory: false) }
      return try? BundleStore.safeURL(path, in: url)
    }
  }
  private enum Version: Equatable {
    case disk(DiskVersion)
    case live(UInt64, String, String)
  }

  final class Record {
    let documentHash: String?
    let markdownHash: String?
    let index: DocumentSearch.Index
    private var last: (query: String, page: DocumentSearch.Results<DocumentSearch.Entry>)?
    init(_ index: DocumentSearch.Index, documentHash: String? = nil, markdownHash: String? = nil) {
      self.index = index
      self.documentHash = documentHash
      self.markdownHash = markdownHash
    }
    func collect<Value>(_ query: String, request: SearchRequest, into results: inout DocumentSearch.Results<Value>,
      transform: (DocumentSearch.Entry) -> Value) {
      if request.cancelled { return }
      if let last, last.query.utf8.elementsEqual(query.utf8) {
        results.merge(last.page, transform: transform)
        return
      }
      var page = DocumentSearch.Results<DocumentSearch.Entry>(query: query)
      page.collect(index, cancelled: { request.cancelled }) { $0 }
      if request.cancelled { return }
      if query.utf8.count <= 128 && page.values.allSatisfy({ $0.match.ranges.count <= 4 }) {
        last = (query, page)
      }
      results.merge(page, transform: transform)
    }
  }

  private struct Cached {
    let version: Version, record: Record, cost: Int
    var generation: UInt64
  }
  private var records: [String: Cached] = [:]
  private var generation: UInt64 = 0
  private var databaseGeneration: UUID?
  private let byteLimit: Int, countLimit: Int
  private(set) var estimatedBytes = 0
  var count: Int { records.count }

  init(byteLimit: Int = 32 * 1024 * 1024, countLimit: Int = 4096) {
    self.byteLimit = byteLimit
    self.countLimit = countLimit
  }
  func beginScan() { generation &+= 1 }
  func finishScan() {
    let stale = records.compactMap { $0.value.generation == generation ? nil : $0.key }
    for key in stale { discard(key) }
  }
  func removeAll() {
    records.removeAll()
    estimatedBytes = 0
  }
  func useDatabase(_ current: UUID) {
    guard databaseGeneration != current else { return }
    let stale = records.compactMap { key, entry -> String? in
      if case .disk = entry.version { return key }
      return nil
    }
    for key in stale { discard(key) }
    databaseGeneration = current
  }
  private func discard(_ key: String) {
    if let old = records.removeValue(forKey: key) { estimatedBytes -= old.cost }
  }
  private func store(_ record: Record, key: String, version: Version) {
    let versionBytes: Int
    switch version {
    case .live(_, let name, let title): versionBytes = name.utf8.count + title.utf8.count
    case .disk(.rich(_, let path, _)): versionBytes = path.utf8.count
    case .disk(.markdown): versionBytes = 0
    }
    let cost = record.index.estimatedBytes + key.utf8.count + versionBytes + 512
    // Sequential scans over large workspaces would evict every previous hit
    // under plain LRU. Keep a stable prefix and still search uncached documents.
    guard records.count < countLimit, cost <= byteLimit - estimatedBytes else { return }
    records[key] = Cached(version: version, record: record, cost: cost, generation: generation)
    estimatedBytes += cost
  }

  func live(_ document: JSONValue, manifest: JSONValue, name: String, draft: Bool, tab: String,
    revision: UInt64, request: SearchRequest) throws -> Record {
    let version = Version.live(revision, name, manifest["title"].string)
    if let hit = records[tab], hit.version == version {
      records[tab]?.generation = generation
      return hit.record
    }
    discard(tab)
    let title = draft ? name : DocumentSearch.title(document, manifest: manifest, fallback: name)
    let record = Record(try DocumentSearch.index(document, title: title, checkCancellation: request.checkCancellation))
    store(record, key: tab, version: version)
    return record
  }

  func read(_ url: URL, root: URL, legacy: URL?, request: SearchRequest,
    cache: WorkspaceSearchDiskCache? = nil) throws -> Record {
    try request.checkCancellation()
    let key = url.path
    let id = cache?.id(for: url)
    if let hit = records[key], case .disk(let version) = hit.version, version.precise, version.source(url) != nil {
      records[key]?.generation = generation
      if let id { cache?.keep(id) }
      return hit.record
    }
    discard(key)
    if let cache, let id, let (record, version) = cache.read(id, at: url, request: request) {
      store(record, key: key, version: .disk(version))
      return record
    }
    try request.checkCancellation()
    let result: (Record, DiskVersion?)
    if LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased()) {
      guard let before = Stamp(url) else { throw BundleFailure("无法读取 Markdown 文件。") }
      let markdown = try DocumentSearch.readMarkdown(url, checkCancellation: request.checkCancellation)
      let index = try makeIndex(markdown.document, manifest: .null, at: url, request: request)
      guard before == Stamp(url) else { throw BundleFailure("Markdown 文件在搜索过程中发生变化。") }
      result = (Record(index, documentHash: markdown.hash), .markdown(before))
    } else {
      result = try readBundle(url, root: root, legacy: legacy, request: request)
    }
    try request.checkCancellation()
    if let version = result.1 {
      store(result.0, key: key, version: .disk(version))
      if let id { cache?.save(id, at: url, version: version, record: result.0, request: request) }
    }
    return result.0
  }

  private func makeIndex(_ document: JSONValue, manifest: JSONValue, at url: URL,
    request: SearchRequest) throws -> DocumentSearch.Index {
    // Use the paths the editor will mount after lifting legacy inline media.
    let editable = MediaEditing.liftingInlineMedia(in: document) ?? document
    let title = DocumentSearch.title(editable, manifest: manifest, fallback: url.deletingPathExtension().lastPathComponent)
    return try DocumentSearch.index(editable, title: title, checkCancellation: request.checkCancellation)
  }

  private func readBundle(_ url: URL, root: URL, legacy: URL?, request: SearchRequest) throws -> (Record, DiskVersion?) {
    let manifestURL = url.appendingPathComponent("manifest.json", isDirectory: false)
    let initial = Stamp(manifestURL)
    var before: Stamp?
    let snapshot = try LegacyDatabase.readSnapshot(url, workspaceRoot: root, cacheDirectory: legacy,
      allowMarkdown: true, beforeSearchRead: { before = Stamp($0) })
    try request.checkCancellation()
    let index = try makeIndex(snapshot.document, manifest: snapshot.manifest, at: url, request: request)
    let record = Record(index, documentHash: snapshot.documentHash, markdownHash: snapshot.markdownHash)
    let file = snapshot.manifest["document"]["file"].string
    let path = file.isEmpty ? "document.json" : file
    guard initial == Stamp(manifestURL) else { throw BundleFailure("文档清单在搜索过程中发生变化。") }
    if let initial, let before, snapshot.markdownHash == nil {
      guard let child = DiskVersion.child(path, in: url), before == Stamp(child) else {
        throw BundleFailure("文档在搜索过程中发生变化。")
      }
      return (record, .rich(initial, path, before))
    }
    // Markdown-only bundles and old databases can have several alternative
    // authoritative files. Resolve them afresh rather than caching a projection.
    return (record, nil)
  }
}
