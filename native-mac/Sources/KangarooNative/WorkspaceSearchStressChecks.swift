import Foundation
import KangarooCore

/// Optional deterministic stress run. No AppKit or user workspace is involved.
func workspaceSearchStressChecks() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("kangaroo-search-stress-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  func check(_ condition: Bool, _ label: String) throws {
    if !condition { throw BundleFailure("Search stress: " + label) }
  }
  let block = String(repeating: "项目笔记，工作空间。", count: 2)
  let payload = String(repeating: "x", count: 32768)
  let count = 600
  var urls: [URL] = []
  for i in 0..<count {
    let url = root.appendingPathComponent("\(i).kangaroo")
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    let document = JSONValue.object(["type": .string("doc"),
      "content": .array((0..<12).map { .paragraph("\(i)-\($0) " + block) }),
      "unknown": .string(payload)])
    try document.encoded().write(to: url.appendingPathComponent("document.json"))
    try Data("{}".utf8).write(to: url.appendingPathComponent("manifest.json"))
    urls.append(url)
  }
  let limit = 24 * 1024 * 1024
  let cache = WorkspaceSearchIndex(byteLimit: limit)
  let request = SearchRequest()
  var times: [Double] = []
  var baseline = 0
  for run in 0..<30 {
    let start = ProcessInfo.processInfo.systemUptime
    let query = run % 10 == 3 ? "笔记" : "工作空间"
    var results = DocumentSearch.Results<DocumentSearch.Entry>(query: query)
    cache.beginScan()
    for url in urls {
      try autoreleasepool {
        let record = try cache.read(url, root: root, legacy: nil, request: request)
        record.collect(query, request: request, into: &results) { $0.preview() }
      }
    }
    cache.finishScan()
    times.append(ProcessInfo.processInfo.systemUptime - start)
    if run == 0 { baseline = cache.estimatedBytes }
    try check(results.totalCount == count * 12 && results.values.count == 80,
      "lost matches under repeated scanning")
    try check(results.values.first?.text == "0-0 " + block, "unstable ranking")
    try check(cache.estimatedBytes == baseline && baseline <= limit && cache.count == count,
      "index accumulation across scans")
  }
  let tiny = WorkspaceSearchIndex(byteLimit: 128 * 1024, countLimit: 8)
  tiny.beginScan()
  for url in urls.prefix(50) {
    _ = try tiny.read(url, root: root, legacy: nil, request: request)
  }
  tiny.finishScan()
  try check(tiny.count == 8 && tiny.estimatedBytes <= 128 * 1024, "capacity exceeded")
  tiny.beginScan()
  _ = try tiny.read(urls[0], root: root, legacy: nil, request: request)
  tiny.finishScan()
  try check(tiny.count == 1, "stale documents retained")
  let live = JSONValue.object(["type": .string("doc"), "content": .array([.paragraph(block)])])
  let first = try tiny.live(live, manifest: .null, name: "草稿", draft: true, tab: "tab", revision: 0, request: request)
  for _ in 0..<500 {
    let repeated = try tiny.live(live, manifest: .null, name: "草稿", draft: true, tab: "tab", revision: 0, request: request)
    try check(first === repeated, "unchanged tab reindexed")
  }
  let edited = try tiny.live(.emptyDocument, manifest: .null, name: "草稿", draft: true, tab: "tab", revision: 1, request: request)
  try check(first !== edited && edited.index.matches("笔记").isEmpty, "stale live revision")
  let warm = times.dropFirst().sorted()
  let median = warm[warm.count / 2]
  print("PASS search stress: 600 notes, 7,200 hits × 30 scans, 500 live queries, cache bytes \(baseline), first \(times[0])s, warm median \(median)s.")
}
