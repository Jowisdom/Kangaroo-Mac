import Foundation

public enum DocumentSearch {
  public struct Entry {
    public let path: [Int]
    public let kind: String
    public let text: String
    public let meta: String
    public let match: SearchEngine.Match
    public let editorRange: NSRange?
    public var label: String {
      ["title": "文档标题", "heading": "标题", "task": "待办", "attachment": "附件"][kind] ?? "正文"
    }
    /// Do not pass an entire code block or very long paragraph to AppKit.
    public func preview() -> Entry {
      guard text.utf8.count > 384, text.utf16.count > 384 else { return self }
      let source = text as NSString
      let start = max(0, (match.ranges.first?.location ?? 0) - 96)
      let span = source.rangeOfComposedCharacterSequences(for:
        NSRange(location: start, length: min(source.length - start, 384)))
      let prefix = span.location == 0 ? "" : "…"
      let snippet = prefix + source.substring(with: span) + (NSMaxRange(span) < source.length ? "…" : "")
      let ranges = match.ranges.compactMap { hit -> NSRange? in
        let overlap = NSIntersectionRange(hit, span)
        guard overlap.length > 0 else { return nil }
        return NSRange(location: overlap.location - span.location + prefix.utf16.count, length: overlap.length)
      }
      let clipped = SearchEngine.Match(score: match.score, type: match.type, ranges: ranges, matchedBy: match.matchedBy)
      return Entry(path: path, kind: kind, text: snippet, meta: meta, match: clipped, editorRange: editorRange)
    }
  }
  public static func text(_ node: JSONValue) -> String {
    if !node["text"].string.isEmpty { return node["text"].string }
    return node.children.map(text).joined()
  }
  private static let linkSyntax = [#"!\[([^\]]*)\]\(([^)]+)\)"#, #"\[([^\]]*)\]\(([^)]+)\)"#].map {
    try! NSRegularExpression(pattern: $0)
  }
  public static func normalizedText(_ value: String) -> String {
    var result = value
    if let first = value.first, "#>-+*".contains(first) || first.isNumber {
      for pattern in [
        #"^#{1,6}\s+"#, #"^>\s?"#, #"^(?:[-+*]|\d+\.)\s+\[[ xX]\]\s+"#, #"^(?:[-+*]|\d+\.)\s+"#,
      ] {
        result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
      }
    }
    // Rich JSON normally contains labels directly; retain the legacy Markdown
    // normalization for historical nodes containing literal resource syntax.
    for regex in linkSyntax where result.contains("](") {
      for match in regex.matches(
        in: result, range: NSRange(location: 0, length: result.utf16.count)
      ).reversed() {
        let source = result as NSString
        let label = source.substring(with: match.range(at: 1))
        let href = source.substring(with: match.range(at: 2))
        result = source.replacingCharacters(
          in: match.range, with: label.isEmpty ? (href as NSString).lastPathComponent : label)
      }
    }
    if result.contains("<") {
      result = result.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }
    return result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
  public struct Index: Codable {
    fileprivate struct Row: Codable {
      let path: [Int], kind: String, text: String, meta: String, normalized: String
      let directlySelectable: Bool
    }
    fileprivate let rows: [Row]
    public let estimatedBytes: Int
    public func matches(_ query: String, limit: Int = 80) -> [Entry] {
      var results = Results<Entry>(query: query, limit: limit)
      results.collect(self) { $0 }
      return results.values
    }
  }

  /// An explicitly selected workspace can itself be a package's resource
  /// folder. Exclude the full ancestor chain, including legacy packages.
  public static func insidePackage(_ root: URL) -> Bool {
    LegacyImport.insideDocumentPackage(root)
  }

  /// Same path, encoding and import rules as opening a Markdown tab, without
  /// rendering two save projections or retaining a tab's undo baseline.
  public static func readMarkdown(_ url: URL, checkCancellation: () throws -> Void) throws
    -> (document: JSONValue, hash: String) {
    try StandaloneMarkdown.checkPath(url)
    let bytes = try StandaloneMarkdown.read(url)
    try checkCancellation()
    let document = try MarkdownImport.parse(StandaloneMarkdown.decode(bytes))
    try checkCancellation()
    return (document, BundleStore.hash(bytes))
  }

  /// Rank the complete scope in one pass. Keep only the visible hits and their
  /// snapshots, even for a common term matching every document in a workspace.
  public struct Results<Value> {
    private let query: SearchEngine.Query
    private let limit: Int
    private var top: [(score: Double, value: Value)] = []
    public private(set) var totalCount = 0
    public var values: [Value] { top.map(\.value) }
    public init(query: String, limit: Int = 80) {
      self.query = SearchEngine.Query(query)
      self.limit = limit
    }
    public mutating func collect(_ index: Index, cancelled: () -> Bool = { false }, transform: (Entry) -> Value) {
      guard limit > 0, !query.normalized.isEmpty else { return }
      for row in index.rows {
        if cancelled() { return }
        guard let match = SearchEngine.match(row.text, query: query, kind: row.kind, sourceForm: row.normalized) else { continue }
        totalCount += 1
        if top.count == limit, let last = top.last, match.score <= last.score { continue }
        var editorRange: NSRange?
        if row.directlySelectable, let first = match.ranges.first, let last = match.ranges.last {
          editorRange = NSUnionRange(first, last)
        }
        insert(Entry(path: row.path, kind: row.kind, text: row.text, meta: row.meta, match: match,
          editorRange: editorRange), transform: transform)
      }
    }
    public mutating func merge(_ page: Results<Entry>, transform: (Entry) -> Value) {
      precondition(page.query.original == query.original && page.limit >= limit)
      totalCount += page.totalCount
      for hit in page.top { insert(hit.value, transform: transform) }
    }
    private mutating func insert(_ entry: Entry, transform: (Entry) -> Value) {
      guard limit > 0 else { return }
      let score = entry.match.score
      if top.count == limit, let last = top.last {
        guard score > last.score else { return }
        top.removeLast()
      }
      // Insert after equal scores to keep document and paragraph order.
      let position = top.firstIndex { $0.score < score } ?? top.endIndex
      top.insert((score, transform(entry)), at: position)
    }
  }
  public static func matches(_ document: JSONValue, title: String, query: String, limit: Int = 80)
    -> [Entry] {
    index(document, title: title).matches(query, limit: limit)
  }
  public static func index(_ document: JSONValue, title: String) -> Index {
    index(document, title: title, checkCancellation: {})
  }
  public static func index(_ document: JSONValue, title: String, checkCancellation: () throws -> Void) rethrows -> Index {
    var rows: [Index.Row] = []
    var bytes = 0
    func add(_ value: String, path: [Int], kind: String, meta: String = "", selectable: Bool = false) {
      let display = normalizedText(value)
      guard !display.isEmpty else { return }
      let normalized = SearchEngine.normalize(display)
      bytes += 256 + path.count * MemoryLayout<Int>.stride + meta.utf8.count
        + display.utf8.count + normalized.utf8.count
      rows.append(.init(path: path, kind: kind, text: display, meta: meta, normalized: normalized,
        directlySelectable: selectable && display.utf8.elementsEqual(value.utf8)))
    }
    func addAttachment(_ href: String, label: String, path: [Int]) {
      // Do not index an inline image's base64 payload as if it were a file name.
      let name = href.prefix(5).lowercased() == "data:" ? "" : (href.removingPercentEncoding ?? href)
      add((label.isEmpty ? (name as NSString).lastPathComponent : label) + " " + name,
        path: path, kind: "attachment", meta: name.isEmpty ? "" : href)
    }
    // A title derived from the first heading is a single visible occurrence.
    // Keep the higher title score and the heading's precise editor position.
    var titlePath: [Int] = []
    if let first = document.children.firstIndex(where: { $0.type == "heading" }),
      normalizedText(text(document.children[first])) == normalizedText(title) {
      titlePath = [first]
    }
    let heading = document.node(at: titlePath)
    add(title, path: titlePath, kind: "title", selectable: !titlePath.isEmpty
      && heading.children.allSatisfy { $0.type == "text" } && text(heading).utf8.elementsEqual(title.utf8))
    func addLinkedAttachments(_ node: JSONValue, path: [Int]) {
      // A link may be split across several text runs by formatting marks.
      // Preserve the first run's position so an address-only match can select its label.
      var active = "", label = "", start = 0
      func flush() {
        if !active.isEmpty { addAttachment(active, label: label, path: path + [start]) }
      }
      for (i, child) in node.children.enumerated() {
        let link = child["marks"].array.first { $0.type == "link" }?["attrs"]["href"].string ?? ""
        let href = link.lowercased().contains("attachments/") ? link : ""
        if active != href {
          flush()
          active = href
          start = i
          label = ""
        }
        if !active.isEmpty { label += text(child) }
      }
      flush()
    }
    func walk(_ node: JSONValue, _ path: [Int], kind: String? = nil) throws {
      try checkCancellation()
      switch node.type {
      case "heading", "paragraph", "codeBlock":
        if path != titlePath {
          add(text(node), path: path, kind: kind ?? (node.type == "heading" ? "heading" : "text"),
            selectable: node.children.allSatisfy { $0.type == "text" })
        }
        addLinkedAttachments(node, path: path)
        return
      case "taskItem":
        let index = node.children.firstIndex {
          DocumentModel.isTextBlock($0) && !text($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let taskKind = node["attrs"]["headingLevel"].int > 0 ? "heading" : "task"
        for (i, child) in node.children.enumerated() {
          try walk(child, path + [i], kind: i == index ? taskKind : nil)
        }
        return
      case "image", "kangarooAttachment", "kangarooVideo", "kangarooPdf":
        let attrs = node["attrs"]
        let href = attrs[node.type == "image" ? "src" : "href"].string
        let label = attrs["label"].string
        addAttachment(href, label: label.isEmpty ? attrs["alt"].string : label, path: path)
        return
      default: break
      }
      // Quote and table containers share their descendants' text. Indexing both
      // would double-count hits and concatenate unrelated paragraphs.
      for (i, child) in node.children.enumerated() { try walk(child, path + [i]) }
    }
    try walk(document, [])
    // Reserve room for the last query's bounded hit list and its range storage.
    return Index(rows: rows, estimatedBytes: bytes + 512 + min(80, rows.count) * 320)
  }
  public static func title(_ document: JSONValue, manifest: JSONValue, fallback: String) -> String {
    if !manifest["title"].string.isEmpty { return manifest["title"].string }
    if let heading = document.children.first(where: { $0.type == "heading" }),
      !text(heading).isEmpty
    {
      return text(heading)
    }
    return fallback
  }
}

extension BundleStore {
  /// The manifest checksum was already verified on open for writable bundles.
  /// Read only the loaded bytes when validation did not establish a checksum.
  public var searchDocumentHash: String? {
    if isMarkdownFile { return searchMarkdownHash }
    let verified = manifest["document"]["sha256"].string
    if warning == nil, !verified.isEmpty { return verified }
    return originals[documentFile].map(BundleStore.hash)
  }
}
