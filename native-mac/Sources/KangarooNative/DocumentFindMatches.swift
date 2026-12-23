import Foundation
import KangarooCore

/// Literal, non-overlapping matches in editor order. Offsets refer to the
/// original TextKit strings, including one UTF-16 unit per embedded object.
struct DocumentFindMatches {
  struct Hit: Equatable {
    let path: [Int]
    let range: NSRange
  }
  enum Failure: Error { case invalidText, invalidLink, tooLarge }
  let document: JSONValue
  let query: String
  let caseSensitive: Bool
  let hits: [Hit]

  static func isSingleLine(_ value: String) -> Bool {
    value.rangeOfCharacter(from: .newlines) == nil && !value.contains("\u{fffc}") && !value.contains("\0")
  }

  init(document: JSONValue, query: String, caseSensitive: Bool, cancelled: () -> Bool = { false }) {
    self.document = document
    self.query = query
    self.caseSensitive = caseSensitive
    guard !query.isEmpty, Self.isSingleLine(query) else { hits = []; return }
    var found: [Hit] = []
    let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
    func search(_ text: NSString, path: [Int], in span: NSRange) {
      var offset = span.location
      while offset < NSMaxRange(span) {
        let hit = text.range(of: query, options: options,
          range: NSRange(location: offset, length: NSMaxRange(span) - offset))
        guard hit.location != NSNotFound, hit.length > 0 else { return }
        let composed = text.rangeOfComposedCharacterSequences(for: hit)
        if hit == composed { found.append(Hit(path: path, range: hit)) }
        offset = NSMaxRange(composed)
        if found.count.isMultiple(of: 256), cancelled() { return }
      }
    }
    func walk(_ node: JSONValue, _ path: [Int]) {
      guard !cancelled() else { return }
      if !DocumentModel.isTextBlock(node) {
        for (i, child) in node.children.enumerated() {
          if cancelled() { return }
          walk(child, path + [i])
        }
        return
      }
      let text = node.children.map {
        $0.type == "text" ? $0["text"].string : "\u{fffc}"
      }.joined() as NSString
      var offset = 0
      // A link can be stored as a literal marked [label](destination).
      // Search the editable label only, never destinations or delimiters.
      if node.type != "codeBlock", text.contains("](") {
        for link in EditableLinks.markedMatches(in: node.children) {
          search(text, path: path, in: .init(location: offset, length: link.range.location - offset))
          search(text, path: path, in: .init(location: link.range.location + 1,
            length: link.parsed.label.utf16.count))
          offset = NSMaxRange(link.range)
        }
      }
      search(text, path: path, in: .init(location: offset, length: text.length - offset))
    }
    walk(document, [])
    hits = found
  }

  func position(path: [Int], offset: Int, backwards: Bool = false) -> Int? {
    guard !hits.isEmpty else { return nil }
    // Hits are ordered by block and then UTF-16 offset, even in table cells.
    var low = 0, high = hits.count
    while low < high {
      let middle = (low + high) / 2
      let hit = hits[middle]
      let before = hit.path == path
        ? (backwards ? NSMaxRange(hit.range) <= offset : hit.range.location < offset)
        : hit.path.lexicographicallyPrecedes(path)
      if before { low = middle + 1 } else { high = middle }
    }
    if backwards { return low == 0 ? hits.count - 1 : low - 1 }
    return low == hits.count ? 0 : low
  }

  /// Copy each affected container once, regardless of the number of hits.
  /// Transform the text value of each run in place, preserving its exact marks,
  /// attributes and unknown fields, as well as every non-text node.
  func replacing(_ index: Int?, with replacement: String) throws -> (document: JSONValue, count: Int) {
    guard Self.isSingleLine(replacement), index.map(hits.indices.contains) ?? true else { throw Failure.invalidText }
    let targets = index.map { hits[$0...$0] } ?? hits[...]
    guard !targets.isEmpty else { return (document, 0) }
    // Prevent an accidental large paste multiplied by thousands of matches
    // from exhausting memory before the undoable transaction can be created.
    guard replacement.utf8.count <= (64 * 1024 * 1024) / targets.count else { throw Failure.tooLarge }
    var cursor = targets.startIndex
    var changes = 0
    let replacementLength = replacement.utf16.count
    func formatBoundary(_ offset: Int, length: Int) -> Int {
      if offset <= 0 { return 0 }
      if offset >= length { return replacementLength }
      let boundary = Int((Double(offset) / Double(length) * Double(replacementLength)).rounded())
      guard boundary < replacementLength else { return replacementLength }
      return (replacement as NSString).rangeOfComposedCharacterSequence(at: boundary).location
    }
    func editBlock(_ block: JSONValue, _ path: [Int]) throws -> JSONValue {
      var updated: [JSONValue] = []
      var start = 0
      var containsLink = false
      var identical = false
      var originalText: NSString?
      for node in block.children {
        defer { start += DocumentModel.nodeSize(node) }
        guard node.type == "text" else { updated.append(node); continue }
        if node["marks"].array.contains(where: { $0.type == "link" }) { containsLink = true }
        let old = node["text"].string as NSString
        let end = start + old.length
        var value = ""
        var copied = 0
        while cursor < targets.endIndex, targets[cursor].path == path,
          targets[cursor].range.location < end {
          let hit = targets[cursor].range
          let lower = max(start, hit.location), upper = min(end, NSMaxRange(hit))
          value += old.substring(with: .init(location: copied, length: lower - start - copied))
          if lower == hit.location {
            if upper == NSMaxRange(hit) {
              identical = old.substring(with: .init(location: lower - start, length: hit.length)) == replacement
            } else {
              if originalText == nil {
                originalText = block.children.map {
                  $0.type == "text" ? $0["text"].string : "\u{fffc}"
                }.joined() as NSString
              }
              identical = originalText?.substring(with: hit) == replacement
            }
            if !identical { changes += 1 }
          }
          if identical {
            value += old.substring(with: .init(location: lower - start, length: upper - lower))
          } else if lower == hit.location && upper == NSMaxRange(hit) {
            value += replacement
          } else {
            // Preserve a mixed-format match proportionally. Never split an
            // emoji or a combining sequence across two formatting runs.
            let from = formatBoundary(lower - hit.location, length: hit.length)
            let to = formatBoundary(upper - hit.location, length: hit.length)
            value += (replacement as NSString).substring(with: .init(location: from, length: to - from))
          }
          copied = upper - start
          if upper < NSMaxRange(hit) { break }
          cursor += 1
        }
        if copied == 0 { updated.append(node); continue }
        value += old.substring(from: copied)
        if !value.isEmpty {
          var text = node
          text["text"] = .string(value)
          updated.append(text)
        }
      }
      if containsLink && block.type != "codeBlock" {
        let before = EditableLinks.markedMatches(in: block.children)
        let after = EditableLinks.markedMatches(in: updated)
        guard before.count == after.count, zip(before, after).allSatisfy({
          $0.parsed.href == $1.parsed.href && $0.parsed.title == $1.parsed.title
        }) else { throw Failure.invalidLink }
      }
      var result = block
      result["content"] = .array(updated)
      return result
    }
    func edit(_ node: JSONValue, _ path: [Int]) throws -> JSONValue {
      if DocumentModel.isTextBlock(node) { return try editBlock(node, path) }
      var children = node.children
      while cursor < targets.endIndex, targets[cursor].path.starts(with: path) {
        let i = targets[cursor].path[path.count]
        children[i] = try edit(children[i], path + [i])
      }
      var result = node
      result["content"] = .array(children)
      return result
    }
    return (try edit(document, []), changes)
  }
}
