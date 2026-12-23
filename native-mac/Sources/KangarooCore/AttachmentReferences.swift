import Foundation

/// Renaming preserves node identities and user metadata; copying uses DocumentAssets.map.
public enum AttachmentReferences {
  public static func fileURL(_ href: String, root: URL) -> URL? {
    guard !href.isEmpty, !href.hasPrefix("#") else { return nil }
    if let path = try? DocumentAssets.relativePath(href) { return root.appendingPathComponent(path).standardizedFileURL }
    if href.lowercased().hasPrefix("file:") {
      guard let url = URL(string: href), url.isFileURL, [nil, "", "localhost"].contains(url.host?.lowercased()),
        !url.path(percentEncoded: true).lowercased().contains("%2f") else { return nil }
      return url.standardizedFileURL
    }
    guard href.range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*:"#, options: .regularExpression) == nil else { return nil }
    let path = href.removingPercentEncoding ?? href
    if path.hasPrefix("~/") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }
    if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
    return root.appendingPathComponent(path).standardizedFileURL
  }
  public static func count(in document: JSONValue, root: URL, source: URL) -> Int {
    let source = source.standardizedFileURL.path
    func matches(_ href: String) -> Bool {
      guard let target = fileURL(href, root: root)?.standardizedFileURL.path else { return false }
      return target == source || target.hasPrefix(source + "/")
    }
    func visit(_ node: JSONValue) -> Int {
      let key =
        node.type == "image"
        ? "src"
        : ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) ? "href" : nil
      let media = key.map { matches(node["attrs"][$0].string) ? 1 : 0 } ?? 0
      let links = node["marks"].array.filter {
        $0.type == "link" && matches($0["attrs"]["href"].string)
      }.count
      return media + links + node.children.reduce(0) { $0 + visit($1) }
    }
    return visit(document)
  }

  public static func encodedRelativePath(_ target: URL, from root: URL) -> String {
    let from = root.standardizedFileURL.pathComponents, to = target.standardizedFileURL.pathComponents
    let shared = zip(from, to).prefix(while: { $0 == $1 }).count
    let relative = (Array(repeating: "..", count: from.count - shared) + to.dropFirst(shared)).joined(separator: "/")
    return DocumentAssets.encodedPath(relative)
  }

  public static func titleForFile(_ title: String, identity: String?, width: Int?) -> String {
    let clean = title.replacingOccurrences(of: #"(?i)\s*\[kangaroo-(?:attachment-id|pdf-width)=[^\]]+\]\s*"#,
      with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    return [clean, identity.map { "[kangaroo-attachment-id=\($0)]" } ?? "",
      width.map { "[kangaroo-pdf-width=\(max(120, $0))]" } ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
  }

  public static func rename(
    _ document: JSONValue, root: URL, from source: URL, to destination: URL,
    directory: Bool, identity: String? = nil
  ) throws -> JSONValue {
    let old = source.standardizedFileURL.path
    let new = destination.standardizedFileURL.path
    func mapped(_ href: String) -> (href: String, label: String)? {
      guard let resolved = fileURL(href, root: root) else { return nil }
      let path = resolved.path
      guard path == old || directory && path.hasPrefix(old + "/") else { return nil }
      let next = new + path.dropFirst(old.count)
      return (
        encodedRelativePath(URL(fileURLWithPath: next), from: root), URL(fileURLWithPath: next).lastPathComponent
      )
    }
    return rewriting(document, mapped: mapped, identityFor: { reference in
      fileURL(reference, root: root)?.path == old ? identity : nil
    })
  }

  // Resolve every original reference exactly once. A swap or a parent folder
  // rename must never redirect a child whose identity was not verified.
  public static func followingMoves(_ document: JSONValue, paths: [String: String]) -> JSONValue {
    rewriting(document, mapped: { reference in
      guard let path = try? DocumentAssets.relativePath(reference), let target = paths[path] else { return nil }
      return (DocumentAssets.encodedPath(target), (target as NSString).lastPathComponent)
    }, identityFor: { _ in nil })
  }

  private static func rewriting(_ document: JSONValue,
    mapped: (String) -> (href: String, label: String)?, identityFor: (String) -> String?
  ) -> JSONValue {
    func visit(_ node: JSONValue) -> JSONValue {
      var result = node
      let mediaKey =
        node.type == "image"
        ? "src"
        : ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) ? "href" : nil
      if let key = mediaKey, let next = mapped(node["attrs"][key].string) {
        result["attrs"][key] = .string(next.href)
        if node.type != "image" {
          result["attrs"]["label"] = .string(next.label)
          if let identity = identityFor(node["attrs"][key].string) {
            result["attrs"]["identity"] = .string(identity)
            let width = node.type == "kangarooPdf" ? (node["attrs"]["width"].int == 0 ? 560 : node["attrs"]["width"].int) : nil
            result["attrs"]["title"] = .string(titleForFile(node["attrs"]["title"].string, identity: identity, width: width))
          }
        }
      }
      if case .array = node["marks"] {
        result["marks"] = .array(
          node["marks"].array.map { mark in
            guard mark.type == "link", let next = mapped(mark["attrs"]["href"].string) else {
              return mark
            }
            var mark = mark
            if let identity = identityFor(mark["attrs"]["href"].string) {
              let oldTitle = mark["attrs"]["title"].string
              let digits = oldTitle.range(of: #"(?<=\[kangaroo-pdf-width=)\d+(?=\])"#, options: .regularExpression)
              let width = (next.label as NSString).pathExtension.lowercased() == "pdf" ? (digits.flatMap { Int(oldTitle[$0]) } ?? 560) : nil
              mark["attrs"]["title"] = .string(titleForFile(oldTitle, identity: identity, width: width))
            }
            mark["attrs"]["href"] = .string(next.href)
            return mark
          })
      }
      if case .array = node["content"] {
        let original = node.children
        let changed = original.map(visit)
        result["content"] = .array(
          EditableLinks.retargetSources(original: original, mapped: changed))
      }
      return result
    }
    return visit(document)
  }
}
