import AppKit
import KangarooCore

final class WorkspaceTodoIndex {
  weak var owner: NativeApp?
  let attachmentBackfill = WorkspaceAttachmentBackfill()
  private let queue = DispatchQueue(label: "Kangaroo.native-date-todos", qos: .userInitiated)
  private var request: SearchRequest?
  private var watcher: WorkspaceWatch?
  private(set) var root: URL?
  private(set) var documents: [URL: [DocumentTodo]] = [:]
  private var titles: [URL: String] = [:]
  private var loaded = false
  var refreshing: Bool { request != nil }
  var loading: Bool { request != nil && !loaded }

  private static func bundleDirectory(_ url: URL) -> URL {
    // Newly created bundles and enumerated directories can share a path but
    // differ in URL.hasDirectoryPath. Both refer to the same open document.
    URL(fileURLWithPath: url.standardizedFileURL.path,isDirectory: true)
  }

  func stop() {
    attachmentBackfill.stop()
    request?.cancel()
    request = nil
    watcher?.stop()
    watcher = nil
    root = nil
    documents = [:]
    titles = [:]
    loaded = false
  }

  func use(_ location: URL?) {
    guard root != location else { return }
    stop()
    guard let location else { return }
    root = location
    watcher = WorkspaceWatch(root: location, isRelevant: { relative in
      let parts = relative.split(separator: "/")
      guard parts.first != Substring(WorkspaceFiles.trash), !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
      guard let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".kangaroo") || $0.lowercased().hasSuffix(".textbundle") }) else { return true }
      return parts.count <= index + 2 || parts.last?.lowercased().hasSuffix(".json") == true
    }) { [weak self] in self?.reload() }
    reload()
  }

  func reload() {
    guard let root, let owner else { return }
    request?.cancel()
    let token = SearchRequest(), cache = owner.legacyDatabaseCacheDirectory
    let privateDrafts = owner.draftRecoveryRoot?.standardizedFileURL.path
    let collectAttachments = !loaded
    request = token
    queue.async { [weak self] in
      var result: [URL: [DocumentTodo]] = [:]
      var candidates = [WorkspaceAttachmentBackfill.Candidate]()
      var titles: [URL: String] = [:]
      let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
      let trash = root.appendingPathComponent(WorkspaceFiles.trash, isDirectory: true).standardizedFileURL.path
      let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
      while let url = enumerator?.nextObject() as? URL {
        if token.cancelled { return }
        guard let values = try? url.resourceValues(forKeys: Set(keys)),
          values.isDirectory == true, values.isSymbolicLink != true else { continue }
        let path = url.standardizedFileURL.path
        if path == trash || path == privateDrafts { enumerator?.skipDescendants(); continue }
        guard ["kangaroo", "textbundle"].contains(url.pathExtension.lowercased()) else { continue }
        enumerator?.skipDescendants()
        let snapshot = try? LegacyDatabase.readBundle(url, workspaceRoot: root, cacheDirectory: cache)
        if let snapshot {
          let bundle = Self.bundleDirectory(url)
          if collectAttachments, url.pathExtension.lowercased() == "kangaroo" {
            candidates.append(.init(url: bundle, documentID: snapshot.manifest["documentId"].string))
          }
          result[bundle] = DocumentTodo.entries(in: snapshot.document, indexed: true)
          titles[bundle] = snapshot.manifest["title"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.request === token, !token.cancelled else { return }
        let changed = self.loaded && (self.documents != result || self.titles != titles)
        self.documents = result
        self.titles = titles
        self.request = nil
        self.loaded = true
        if collectAttachments, let owner = self.owner {
          self.attachmentBackfill.start(candidates, in: root, owner: owner)
        }
        if let app = self.owner, app.reminderTimer != nil {
          if app.reminderWaitingForIndex { app.scanCalendarReminders() }
          else if changed { app.scheduleReminderScan() }
        }
        self.owner?.refreshDocumentTodos()
      }
    }
  }

  func updated(_ url: URL, document: JSONValue) {
    owner?.scheduleReminderScan()
    documents[Self.bundleDirectory(url)] = DocumentTodo.entries(in: document, indexed: true)
    reload()
  }

  func all(in app: NativeApp) -> [WorkspaceTodo] {
    guard let root else { return [] }
    var docs = documents
    var names = titles
    for session in app.sessions {
      let url = Self.bundleDirectory(session.store.url)
      if !session.isUntitled && WorkspaceFiles.contains(url, in: root) && !app.isWorkspaceTrash(url) {
        docs[url] = session.todoEntries(indexed: session !== app.current)
        names[url] = session === app.current ? session.title : session.store.manifest["title"].string
      }
    }
    // Empty documents have no rows. Derive paths and display titles once per
    // document instead of resolving them for every comparison in the sort.
    let locale = Locale(identifier: "zh-Hans-CN")
    let rows = docs.compactMap { url, entries -> (url: URL, folder: String, title: String, path: String)? in
      guard !entries.isEmpty else { return nil }
      let folder = WorkspaceFiles.relative(url.deletingLastPathComponent(), to: root) ?? ""
      let title = names[url].flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
      return (url, folder, title, url.path)
    }
    let ordered = rows.sorted { left, right in
      for (first, second) in [(left.folder,right.folder), (left.title,right.title), (left.path,right.path)] where first != second {
        return first.compare(second, options: [.diacriticInsensitive, .caseInsensitive], range: nil, locale: locale) == .orderedAscending
      }
      return false
    }
    return ordered.flatMap { row -> [WorkspaceTodo] in
      let url = row.url
      let diary = app.isWorkspaceDiary(url) && DocumentTodo.isDatedDiary(url)
      return docs[url]!.map { entry in
        var projected = entry
        if diary && entry.schedule == nil {
          let date = String(url.lastPathComponent.prefix(10))
          projected.schedule = TodoSchedule(.object(["startDate": .string(date), "endDate": .string(date), "allDay": .bool(true)]))
        }
        return WorkspaceTodo(url: url, entry: projected, storedTitle: names[url] ?? "")
      }
    }
  }
}
