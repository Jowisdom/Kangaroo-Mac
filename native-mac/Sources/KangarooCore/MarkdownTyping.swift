import Foundation

/// Converts a completed Markdown shortcut directly in the rich document.
/// Surrounding blocks and text runs retain their original JSON.
public enum MarkdownTyping {
  public struct Edit {
    public let document: JSONValue
    public let path: [Int]
    public let offset: Int
  }

  private static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})\s$"#)
  private static let numbered = try! NSRegularExpression(pattern: #"^([0-9]{1,9})\.\s$"#)
  private static let list = try! NSRegularExpression(pattern: #"^\s*[-+*]\s$"#)
  private static let quote = try! NSRegularExpression(pattern: #"^\s*>\s$"#)
  private static let task = try! NSRegularExpression(pattern: #"^\s*\[( |x|X)?\]\s$"#)
  private static let fence = try! NSRegularExpression(pattern: #"^(?:```|~~~)([a-zA-Z0-9_+.-]*)\s$"#)
  private static let marks: [(String, NSRegularExpression)] = [
    ("bold", try! NSRegularExpression(pattern: #"(?:^|\s)(\*\*([^*\r\n]+)\*\*)$"#)),
    ("bold", try! NSRegularExpression(pattern: #"(?:^|\s)(__([^_\r\n]+)__)$"#)),
    ("italic", try! NSRegularExpression(pattern: #"(?:^|\s)(\*([^*\r\n]+)\*)$"#)),
    ("italic", try! NSRegularExpression(pattern: #"(?:^|\s)(_([^_\r\n]+)_)$"#)),
    ("strike", try! NSRegularExpression(pattern: #"(?:^|\s)(~~([^~\r\n]+)~~)$"#)),
    ("code", try! NSRegularExpression(pattern: #"(?:^|[^`])(`([^`\r\n]+)`)$"#)),
  ]
  private static let triggers: Set<String> = [" ", "\t", "\n", "-", "*", "_", "~", "`"]

  /// Test the resulting paragraph, including any existing editable link
  /// runs. A link followed by a separate edit can complete an image.
  public static func completedImage(in document: JSONValue, at position: Int) -> Edit? {
    guard let point = try? DocumentModel.resolve(document, position),
      point.node(point.depth).type == "paragraph" else { return nil }
    return imageEdit(document, path: point.frames.dropLast().map(\.index))
  }

  private static func imageEdit(_ document: JSONValue, path: [Int], prepend: String = "", append: String = "") -> Edit? {
    guard let index = path.last else { return nil }
    let block = document.node(at: path)
    guard block.type == "paragraph", prepend == "!" || block.children.first?["text"].string.hasPrefix("!") == true
      || append.hasPrefix("!["),
      block.children.allSatisfy({ run in
        run.type == "text" && run["marks"].array.allSatisfy { $0.type == "link" }
      }) else { return nil }
    let source = prepend + block.children.map { $0["text"].string }.joined() + append
    guard source.hasPrefix("!["), source.hasSuffix(")"), !source.contains("\n"),
      let parsed = try? MarkdownImport.parse(source), parsed.children.count == 2,
      parsed.children.last?.type == "paragraph", parsed.children.last?.children.isEmpty == true,
      let image = parsed.children.first, image.type == "image",
      let url = DocumentAssets.remoteURL(image["attrs"]["src"].string) else { return nil }
    // A displayed URL must not silently redirect to a different underlying link.
    for run in block.children {
      for link in run["marks"].array where DocumentAssets.remoteURL(link["attrs"]["href"].string) != url {
        return nil
      }
    }
    let parentPath = Array(path.dropLast())
    var parent = document.node(at: parentPath)
    guard !["tableCell", "tableHeader"].contains(parent.type) else { return nil }
    var siblings = parent.children
    siblings.replaceSubrange(index...index, with: [image, DocumentModel.copy(block, content: [])])
    guard ContentMatch(type: parent.type).match(siblings)?.validEnd == true else { return nil }
    parent["content"] = .array(siblings)
    var result = document
    if parentPath.isEmpty { result = parent } else { result.replace(at: parentPath, with: parent) }
    return Edit(document: result, path: parentPath + [index + 1], offset: 0)
  }

  public static func apply(_ document: JSONValue, path: [Int], offset: Int, inserting trigger: String) throws -> Edit? {
    if trigger == "!", offset == 0 { return imageEdit(document, path: path, prepend: "!") }
    if trigger.hasSuffix(")"), offset == DocumentModel.contentSize(document.node(at: path)) {
      return imageEdit(document, path: path, append: trigger)
    }
    guard triggers.contains(trigger), let index = path.last else { return nil }
    let block = document.node(at: path)
    guard ["paragraph", "heading"].contains(block.type), offset > 0,
      offset <= DocumentModel.contentSize(block) else { return nil }
    if trigger == "\n", offset == DocumentModel.contentSize(block),
      let edit = imageEdit(document, path: path) { return edit }
    let parts = try DocumentModel.cut(block.children, from: 0, to: offset)
    let prefix = parts.map {
      $0.type == "text" ? $0["text"].string : $0.type == "hardBreak" ? "\n" : "\u{FFFC}"
    }.joined() + trigger
    let source = prefix as NSString
    let range = NSRange(location: 0, length: source.length)
    func match(_ regex: NSRegularExpression) -> NSTextCheckingResult? {
      regex.firstMatch(in: prefix, range: range)
    }
    let tail = try DocumentModel.cut(block.children, from: offset, to: DocumentModel.contentSize(block))
    if block.type == "paragraph",
      parts.allSatisfy({ $0.type == "text" && $0["marks"].array.isEmpty }) {
      var remaining = DocumentModel.copy(block, content: tail)
      var replacement = remaining
      var relative: [Int] = []
      var isRule = false
      if trigger != "\n", let found = match(heading) {
        replacement["type"] = .string("heading")
        replacement["attrs"]["level"] = .number(Decimal(found.range(at: 1).length))
      } else if let found = match(fence), tail.allSatisfy({ $0.type == "text" && $0["marks"].array.isEmpty }) {
        let language = source.substring(with: found.range(at: 1))
        replacement["type"] = .string("codeBlock")
        replacement["attrs"]["language"] = language.isEmpty ? .null : .string(language)
      } else if trigger != "\n", match(quote) != nil {
        replacement = DocumentModel.copy(ContentMatch.empty("blockquote"), content: [remaining])
        relative = [0]
      } else if trigger != "\n", let found = match(task) {
        var item = DocumentModel.copy(ContentMatch.empty("taskItem"), content: [remaining])
        item["attrs"]["checked"] = .bool(found.range(at: 1).location != NSNotFound
          && source.substring(with: found.range(at: 1)).lowercased() == "x")
        item["attrs"]["id"] = .string("task-" + UUID().uuidString.lowercased())
        replacement = DocumentModel.copy(ContentMatch.empty("taskList"), content: [item])
        relative = [0, 0]
      } else if trigger != "\n", let found = match(numbered), let start = Int(source.substring(with: found.range(at: 1))) {
        let item = DocumentModel.copy(ContentMatch.empty("listItem"), content: [remaining])
        replacement = DocumentModel.copy(ContentMatch.empty("orderedList"), content: [item])
        replacement["attrs"]["start"] = .number(Decimal(start))
        replacement["attrs"]["type"] = .null
        relative = [0, 0]
      } else if trigger != "\n", match(list) != nil {
        let item = DocumentModel.copy(ContentMatch.empty("listItem"), content: [remaining])
        replacement = DocumentModel.copy(ContentMatch.empty("bulletList"), content: [item])
        relative = [0, 0]
      } else if ["---", "—-", "*** ", "___ "].contains(prefix) {
        replacement = .object(["type": .string("horizontalRule")])
        isRule = true
      } else {
        remaining = .null
      }
      if remaining != .null {
        let parentPath = Array(path.dropLast())
        var parent = document.node(at: parentPath)
        var siblings = parent.children
        var focus = path + relative
        // Continue a compatible preceding Markdown list or quote.
        let canJoin = !relative.isEmpty && index > 0 && siblings[index - 1].type == replacement.type
          && (replacement.type != "orderedList"
            || siblings[index - 1]["attrs"]["start"].int + siblings[index - 1].children.count
              == replacement["attrs"]["start"].int)
        if canJoin {
          var previous = siblings[index - 1]
          focus = parentPath + [index - 1, previous.children.count] + relative.dropFirst()
          previous["content"] = .array(previous.children + replacement.children)
          siblings[index - 1] = previous
          siblings.remove(at: index)
        } else if isRule {
          siblings.replaceSubrange(index...index, with: [replacement, remaining])
          focus = parentPath + [index + 1]
        } else { siblings[index] = replacement }
        guard ContentMatch(type: parent.type).match(siblings)?.validEnd == true else { return nil }
        parent["content"] = .array(siblings)
        var result = document
        if parentPath.isEmpty { result = parent } else { result.replace(at: parentPath, with: parent) }
        return Edit(document: result, path: focus, offset: 0)
      }
    }
    guard ["*", "_", "~", "`"].contains(trigger) else { return nil }
    for (mark, regex) in marks {
      guard let found = match(regex), found.range(at: 1).upperBound == source.length else { continue }
      let syntax = found.range(at: 1)
      let body = found.range(at: 2)
      var opening = syntax.location
      while opening > 0, source.character(at: opening - 1) == 92 { opening -= 1 }
      guard (syntax.location - opening).isMultiple(of: 2) else { continue }
      let text = source.substring(with: body)
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      let selected = try DocumentModel.cut(block.children, from: body.location, to: body.upperBound)
      guard selected.allSatisfy({ $0.type == "text" && !$0["marks"].array.contains(where: {
        ["code", "link"].contains($0.type)
      }) }) else { return nil }
      var children = try DocumentModel.cut(block.children, from: 0, to: syntax.location)
      for var run in selected {
        let prior = mark == "code" ? [] : run["marks"].array.filter { $0.type != mark }
        run["marks"] = .array(prior + [.object(["type": .string(mark)])])
        DocumentModel.append(run, to: &children)
      }
      for child in tail { DocumentModel.append(child, to: &children) }
      var result = document
      result.replace(at: path, with: DocumentModel.copy(block, content: children))
      return Edit(document: result, path: path, offset: syntax.location + body.length)
    }
    return nil
  }
}
