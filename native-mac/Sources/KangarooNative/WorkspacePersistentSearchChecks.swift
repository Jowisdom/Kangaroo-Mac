import Foundation
import KangarooCore

/// Isolated restart, invalidation and privacy checks. Never opens a real
/// workspace, preferences domain, search cache, or window.
func workspacePersistentSearchChecks() throws {
  let fm = FileManager.default
  let fixture = fm.temporaryDirectory.appendingPathComponent("native-index-" + UUID().uuidString)
  let root = fixture.appendingPathComponent("笔记"), cache = fixture.appendingPathComponent("Cache")
  let file = cache.appendingPathComponent("search.sqlite3")
  let drafts = root.appendingPathComponent("草稿恢复")
  defer { try? fm.removeItem(at: fixture) }
  func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !value() { throw BundleFailure("Persistent search: " + label) }
  }
  func put(_ name: String, _ text: String) throws {
    let url = root.appendingPathComponent(name)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
  }
  let standalone = root.appendingPathComponent("资料/关于.MD")
  try put("资料/关于.MD", "\u{FEFF}# 独立标题\n\n可检索旧内容")
  try put("其他.markdown", "可检索其他")
  try put("第三.mdown", "可检索第三")
  try put("第四.mkd", "可检索第四")
  let rich = root.appendingPathComponent("笔记.kangaroo")
  try put("笔记.kangaroo/manifest.json", #"{"title":"别名标题","document":{"file":"body/正文.json"}}"#)
  func doc(_ text: String) throws -> String {
    let value = JSONValue.object(["type": .string("doc"), "content": .array([.paragraph(text)])])
    return String(decoding: try value.encoded(), as: UTF8.self)
  }
  try put("笔记.kangaroo/body/正文.json", doc("可检索原始正文"))
  try put("导入.textbundle/text.md", "# 独立导入锚点")
  for path in ["笔记.kangaroo/text.md", "笔记.kangaroo/attachments/秘密.md",
    "包内/text.md", "包内/attachments/秘密.md", "其他.app/Contents/秘密.md", ".隐藏.md",
    "导入.textbundle/assets/内部.md", "手动隐藏/隐私.md", "草稿恢复/内部/私有.md",
    "回收站/垃圾.md", "资料/回收站/垃圾.md", "草稿恢复/未保存.md", ".隐藏目录/内容.md"] {
    try put(path, "可检索排除样本")
  }
  try put("包内/info.json", "{}")
  var hidden = root.appendingPathComponent("手动隐藏"), flags = URLResourceValues()
  flags.isHidden = true
  try hidden.setResourceValues(flags)
  let alias = fixture.appendingPathComponent("alias")
  try fm.createSymbolicLink(at: alias, withDestinationURL: fixture)
  try fm.createSymbolicLink(at: root.appendingPathComponent("链接.md"), withDestinationURL: standalone)
  try fm.createSymbolicLink(at: root.appendingPathComponent("链接目录"), withDestinationURL: drafts)
  let snapshot = try BundleDestination.inspect(rich)

  typealias Scan = WorkspaceSearchIndex.Scan
  typealias Pass = (scan: Scan, hits: [String], elapsed: Double)
  func run(_ storage: SearchIndexStore?, at folder: URL? = nil, query: String = "可检索",
    excluding: Set<String> = [], request: SearchRequest = SearchRequest(), cancelAfter: Int? = nil,
    index: WorkspaceSearchIndex = WorkspaceSearchIndex()) throws -> Pass {
    let start = ProcessInfo.processInfo.systemUptime
    var hits: [String] = []
    index.beginScan()
    let draft = JSONValue.object(["type": .string("doc"), "content": .array([.paragraph("private-draft-secret")])])
    if !request.cancelled {
      _ = try index.live(draft, manifest: .null, name: "private-title", draft: true, tab: "draft",
        revision: 1, request: request)
    }
    let scan = index.scan(folder ?? root, legacy: nil, excluding: excluding, privateRoot: drafts,
      request: request, store: storage) { url, record in
      var results = DocumentSearch.Results<DocumentSearch.Entry>(query: query)
      record.collect(query, request: request, into: &results) { $0 }
      hits += results.values.map { url.lastPathComponent + " " + $0.text }
      if let cancelAfter, hits.count >= cancelAfter { request.cancel() }
    }
    if !request.cancelled { index.finishScan() }
    return (scan, hits, ProcessInfo.processInfo.systemUptime - start)
  }
  func restart() -> SearchIndexStore { SearchIndexStore(directory: cache) }
  let off = try run(nil)
  try check(off.hits.count == 5 && !off.hits.contains(where: { $0.contains("排除样本") }),
    "standalone Markdown, private directories and package boundaries while disabled")
  try check(!fm.fileExists(atPath: cache.path), "disabled cache created files")
  try check(try run(nil, query: "独立导入锚点").hits.count == 1, "TextBundle imported twice or missed")
  try check(try run(nil, at: alias.appendingPathComponent("笔记")).hits.count == 5,
    "an aliased workspace exposed private draft text")
  try check(try run(nil, at: alias.appendingPathComponent("笔记/草稿恢复/内部")).scan.unavailable,
    "aliased private draft subdirectory accepted as a workspace")
  let cold = try run(restart()), warm = try run(restart())
  try check(cold.scan.written == 5 && warm.scan.reused == 5 && warm.scan.written == 0,
    "restart reuse (cold \(cold.scan), warm \(warm.scan))")
  try check(cold.hits == off.hits && warm.hits == off.hits, "different matches or order after restart")
  try check(try BundleDestination.inspect(rich) == snapshot, "search changed source bundle")
  try check(try run(restart(), at: rich.appendingPathComponent("attachments")).scan.unavailable,
    "package resource directory accepted as root")
  try check(try run(restart(), at: drafts).scan.unavailable, "draft directory accepted as root")
  try check(try run(restart(), at: fixture.appendingPathComponent("offline")).scan.unavailable,
    "offline root")
  _ = try run(restart(), query: "private-search-query")
  let db = try Data(contentsOf: file)
  for phrase in ["private-draft-secret", "private-title", "private-search-query", "排除样本", fixture.path] {
    try check(db.range(of: Data(phrase.utf8)) == nil, "cache leak: " + phrase)
  }
  for (url, mode) in [(cache, 0o700), (file, 0o600)] {
    let attributes = try fm.attributesOfItem(atPath: url.path)
    try check((attributes[.posixPermissions] as? NSNumber)?.intValue == mode, "unsafe cache permissions")
  }
  let cancelled = SearchRequest()
  let stopped = try run(restart(), request: cancelled, cancelAfter: 1)
  try check(cancelled.cancelled && stopped.hits.count == 1, "cancelled request continued collecting")
  try check(try run(restart()).scan.reused == 5, "cancelled scan pruned unseen entries")

  let stamp = try fm.attributesOfItem(atPath: standalone.path)[.modificationDate]!
  try put("资料/关于.MD", "\u{FEFF}# 独立标题\n\n可检索新内容")
  try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: standalone.path)
  try put("笔记.kangaroo/body/正文.json", doc("可检索替换正文"))
  try put("笔记.kangaroo/manifest.json", #"{"title":"修改标题","document":{"file":"body/正文.json"}}"#)
  let replaced = try run(restart())
  try check(replaced.scan.reused == 3 && replaced.hits.contains(where: { $0.contains("新内容") })
    && replaced.hits.contains(where: { $0.contains("替换正文") }), "external replacement with restored mtime")
  try check(try run(restart(), query: "修改标题").hits.count == 1, "stale title")
  let removed = root.appendingPathComponent("其他.markdown"), away = fixture.appendingPathComponent("away")
  try fm.moveItem(at: removed, to: away)
  let fewer = try run(restart(), excluding: [standalone.path])
  try check(fewer.hits.count == 3 && fewer.scan.reused == 3, "deleted or open file resurfaced")
  try fm.moveItem(at: away, to: removed)
  let restored = try run(restart())
  try check(restored.scan.written == 2 && restored.scan.reused == 3, "old entries were not pruned")

  let old = restart()
  let worker = WorkspaceSearchIndex()
  _ = try run(old, index: worker)
  try fm.removeItem(at: file)
  let rebuilt = try run(old, index: worker)
  try check(rebuilt.scan.written == 5 && rebuilt.hits == restored.hits && fm.fileExists(atPath: file.path),
    "warm memory rows prevented rebuilding a purged database")
  try old.erase()
  try check(!fm.fileExists(atPath: file.path), "clearing left cache on disk")
  let revoked = try run(old)
  try check(revoked.scan.cacheFailed && revoked.hits.count == 5 && !fm.fileExists(atPath: file.path),
    "in-flight worker recreated a disabled cache")
  do {
    let suite = "native-index-consent-" + UUID().uuidString
    guard let first = UserDefaults(suiteName: suite), let second = UserDefaults(suiteName: suite)
    else { throw BundleFailure("Search: isolated preference domain unavailable") }
    defer { first.removePersistentDomain(forName: suite) }
    let owner = WorkspaceSearchSettings(directory: cache, preferences: first)
    owner.enable()
    let peer = WorkspaceSearchSettings(directory: cache, preferences: second)
    guard let writer = peer.store else { throw BundleFailure("Search: second index did not observe opt-in") }
    try check(try run(writer).scan.written == 5, "second instance could not build the index")
    owner.disable()
    owner.finishPendingRemoval()
    try check((try? writer.prepare()) == nil && !fm.fileExists(atPath: file.path),
      "another instance recreated a cleared index at shutdown")
  }
  let limited = SearchIndexStore(directory: cache, byteLimit: 16 * 1024)
  try put("容量.md", String(repeating: "容量受限文本", count: 4_000))
  let full = try run(limited, query: "容量受限文本")
  try check(full.scan.limited && !full.hits.isEmpty, "capacity limit suppressed a search result")
  try check(try Data(contentsOf: file).count <= 16 * 1024, "cache grew beyond limit")
  try limited.erase()
  try fm.removeItem(at: root.appendingPathComponent("容量.md"))
  try Data("corrupt cache".utf8).write(to: file)
  try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let corrupt = try run(restart())
  try check(corrupt.scan.cacheFailed && corrupt.hits.count == 5, "corruption blocked fallback")
  try check(try run(restart()).scan.written == 5, "corrupt cache not rebuilt")
  try restart().erase()
  let target = fixture.appendingPathComponent("unchanged")
  try Data("external".utf8).write(to: target)
  try fm.createSymbolicLink(at: file, withDestinationURL: target)
  try check(try run(restart()).scan.cacheFailed && String(contentsOf: target, encoding: .utf8) == "external",
    "unsafe index symlink accepted")
  try fm.removeItem(at: file)

  if ProcessInfo.processInfo.environment["KANGAROO_NATIVE_SEARCH_STRESS"] == "1" {
    let stress = root.appendingPathComponent("大库")
    for i in 0..<600 {
      let body = (0..<10).map { "可检索检验样本 \(i) - \($0) 银行" }.joined(separator: "\n\n")
      if i % 2 == 0 { try put("大库/\(i).md", body) }
      else {
        let note = JSONValue.object(["type": .string("doc"),
          "content": .array(body.components(separatedBy: "\n\n").map { .paragraph($0) }),
          "unknown": .string(String(repeating: "x", count: 32_768))])
        try put("大库/\(i).kangaroo/document.json", String(decoding: note.encoded(), as: UTF8.self))
        try put("大库/\(i).kangaroo/manifest.json", "{}")
      }
    }
    let first = try run(restart(), at: stress)
    try check(first.scan.written == 600 && first.hits.count == 6000, "large cold library")
    var timings: [Double] = []
    for _ in 0..<8 {
      let next = try run(restart(), at: stress)
      try check(next.scan.reused == 600 && next.hits == first.hits, "large restart changed results")
      timings.append(next.elapsed)
    }
    print("PASS search index stress: 600 mixed notes, 6,000 hits, 8 restarts, first \(first.elapsed)s, restart median \(timings.sorted()[4])s.")
  }
  print("PASS local search index: opt-out, Markdown, package boundaries, restart, changes, pruning, cancellation, privacy, capacity and corruption.")
}
