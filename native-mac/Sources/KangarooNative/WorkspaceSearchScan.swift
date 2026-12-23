import CryptoKit
import Foundation
import KangarooCore

/// One short-lived bookkeeper per scan. Only records produced from unopened
/// source files can be persisted. Query terms, live tabs and drafts never
/// reach this type.
final class WorkspaceSearchDiskCache {
  typealias Version = WorkspaceSearchIndex.DiskVersion
  typealias Record = WorkspaceSearchIndex.Record

  private struct Archive: Codable {
    let format: Int
    let version: Version
    let manifestDigest: Data?
    let documentHash: String
    let rows: DocumentSearch.Index
  }

  private let store: SearchIndexStore
  private let scope: Data
  let generation: UUID?
  private var kept = Set<Data>()
  private(set) var reused = 0, written = 0
  private(set) var unavailable = false, limited = false

  init(_ store: SearchIndexStore, root: URL) {
    self.store = store
    scope = Data(SHA256.hash(data: Data(root.path.utf8)))
    generation = try? store.prepare()
    unavailable = generation == nil
  }

  func id(for url: URL) -> Data { Data(SHA256.hash(data: Data(url.path.utf8))) }
  func keep(_ id: Data) {
    kept.insert(id)
    reused += 1
  }

  private func manifestDigest(_ url: URL, _ version: Version) throws -> Data? {
    guard case .rich = version else { return nil }
    let bytes = try Data(contentsOf: url.appendingPathComponent("manifest.json", isDirectory: false))
    return Data(SHA256.hash(data: bytes))
  }

  func read(_ id: Data, at url: URL, request: SearchRequest) -> (Record, Version)? {
    guard !unavailable, !request.cancelled else { return nil }
    let data: Data
    do {
      guard let body = try store.load(scope: scope, id: id) else { return nil }
      data = body
    } catch { unavailable = true; return nil }
    // Verify the entire source again on a cold hit. A copied volume may
    // preserve timestamps or expose a coarse clock. A cache must not bypass
    // access checks when the original is no longer readable.
    guard !request.cancelled, let archive = try? JSONDecoder().decode(Archive.self, from: data),
      archive.format == 1, (0...SearchIndexStore.maximumEntryBytes).contains(archive.rows.estimatedBytes),
      let source = archive.version.source(url) else { return nil }
    do {
      guard try manifestDigest(url, archive.version) == archive.manifestDigest, !request.cancelled,
        try BundleStore.hash(Data(contentsOf: source)) == archive.documentHash, !request.cancelled,
        archive.version.source(url) != nil else { return nil }
    } catch { return nil }
    keep(id)
    return (Record(archive.rows, documentHash: archive.documentHash), archive.version)
  }

  func save(_ id: Data, at url: URL, version: Version, record: Record, request: SearchRequest) {
    guard !request.cancelled, !unavailable, !limited, let hash = record.documentHash else { return }
    guard record.index.estimatedBytes <= SearchIndexStore.maximumEntryBytes else { return }
    do {
      let archive = Archive(format: 1, version: version, manifestDigest: try manifestDigest(url, version),
        documentHash: hash, rows: record.index)
      let bytes = try JSONEncoder().encode(archive)
      guard !request.cancelled, version.source(url) != nil else { return }
      try store.save(bytes, scope: scope, id: id)
      kept.insert(id)
      written += 1
    } catch SearchIndexStore.Failure.capacity { limited = true }
    catch { unavailable = true }
  }

  func finish(_ request: SearchRequest) {
    guard !unavailable, !request.cancelled else { return }
    do { try store.prune(scope: scope, keeping: kept, cancelled: { request.cancelled }) }
    catch { unavailable = true }
  }
}

extension WorkspaceSearchIndex {
  struct Scan {
    var visited = 0, skipped = 0, reused = 0, written = 0
    var unavailable = false, changed = false, limited = false, cacheFailed = false
  }

  /// Enumerate actual files on every pass, even for a fully populated cache.
  /// This keeps deletion, private folders and newly attached volumes correct.
  func scan(_ root: URL, legacy: URL?, excluding: Set<String>, privateRoot: URL?, request: SearchRequest,
    store: SearchIndexStore?, progress: ((Int) -> Void)? = nil, collect: (URL, Record) -> Void) -> Scan {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
    var result = Scan()
    // The workspace may have been selected through a symlinked parent or
    // different case spelling. Compare real roots once and only probe the
    // identity of folders with the private directory's name during traversal.
    let drafts = privateRoot?.resolvingSymlinksInPath().standardizedFileURL
    let draftIdentity = drafts.flatMap(RootIdentity.init)
    func privateDirectory(_ folder: URL) -> Bool {
      guard let drafts else { return false }
      if let privateRoot, WorkspaceFiles.contains(folder, in: privateRoot) { return true }
      if folder == root {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let prefix = drafts.path.lowercased()
        return path == prefix || path.hasPrefix(prefix + "/")
      }
      guard folder.lastPathComponent.caseInsensitiveCompare(drafts.lastPathComponent) == .orderedSame
      else { return false }
      if let draftIdentity, RootIdentity(folder) == draftIdentity { return true }
      return folder.resolvingSymlinksInPath().standardizedFileURL.path == drafts.path
    }
    guard !request.cancelled, let identity = RootIdentity(root), !DocumentSearch.insidePackage(root),
      !root.pathComponents.contains(WorkspaceFiles.trash),
      !privateDirectory(root),
      let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles], errorHandler: { url, _ in
          if url.path == root.path { result.unavailable = true }
          else { result.skipped += 1 }
          return !request.cancelled && !result.unavailable
        }) else {
      result.unavailable = true
      return result
    }
    let cache = store.map { WorkspaceSearchDiskCache($0, root: root) }
    if let current = cache?.generation { useDatabase(current) }
    var nextReport = ProcessInfo.processInfo.systemUptime + 0.4
    while !request.cancelled, let next = iterator.nextObject() as? URL {
      autoreleasepool {
        let values: URLResourceValues
        do { values = try next.resourceValues(forKeys: keys) }
        catch {
          if next.hasDirectoryPath { iterator.skipDescendants() }
          result.skipped += 1
          return
        }
        // Calling skipDescendants on a symlink or a plain file can skip the
        // following directory instead on macOS.
        guard values.isSymbolicLink != true else { return }
        let url = next.standardizedFileURL, ext = url.pathExtension.lowercased()
        if values.isDirectory == true {
          if url.lastPathComponent == WorkspaceFiles.trash || privateDirectory(url) {
            iterator.skipDescendants()
            return
          }
          let bundle = ext == "kangaroo" || ext == "textbundle"
          if bundle || values.isPackage == true || LegacyImport.isDocumentPackageDirectory(url) {
            iterator.skipDescendants()
          }
          guard bundle else { return }
        } else if values.isRegularFile != true || !LegacyImport.markdownExtensions.contains(ext) { return }
        guard !request.cancelled, !excluding.contains(url.path) else { return }
        do {
          let record = try read(url, root: root, legacy: legacy, request: request, cache: cache)
          guard !request.cancelled else { return }
          collect(url, record)
          result.visited += 1
        } catch { if !request.cancelled { result.skipped += 1 } }
        if let progress, ProcessInfo.processInfo.systemUptime >= nextReport {
          progress(result.visited)
          nextReport = ProcessInfo.processInfo.systemUptime + 0.4
        }
      }
    }
    guard !request.cancelled else { return result }
    result.changed = identity != RootIdentity(root)
    if result.changed { removeAll() }
    else if !result.unavailable { cache?.finish(request) }
    if let cache {
      result.reused = cache.reused
      result.written = cache.written
      result.cacheFailed = cache.unavailable
      result.limited = cache.limited
    }
    return result
  }
}
