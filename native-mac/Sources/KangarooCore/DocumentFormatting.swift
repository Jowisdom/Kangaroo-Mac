import Foundation

extension DocumentModel {
  /// Updates one mark while retaining unrelated marks and unknown mark attributes.
  /// A nil attributes argument removes that mark; an empty object applies it.
  public static func settingMark(_ node: JSONValue, name: String, attributes: JSONValue?)
    -> JSONValue
  {
    var result = node
    var marks = node["marks"].array
    if let attributes {
      var mark = marks.first { $0.type == name } ?? .object(["type": .string(name)])
      if !attributes.object.isEmpty {
        var attrs = mark["attrs"].object
        attrs.merge(attributes.object) { _, new in new }
        mark["attrs"] = .object(attrs)
      }
      if let index = marks.firstIndex(where: { $0.type == name }) {
        marks[index] = mark
      } else {
        marks.append(mark)
      }
    } else {
      marks.removeAll { $0.type == name }
    }
    if marks.isEmpty {
      var object = result.object
      object.removeValue(forKey: "marks")
      result = .object(object)
    } else {
      result["marks"] = .array(marks)
    }
    return result
  }

  public static func setMark(
    _ document: JSONValue, from: Int, to: Int, name: String, attributes: JSONValue?
  ) throws -> JSONValue {
    try rewriteTextMarks(document, from: from, to: to, colorInlineAtoms: name == "textColor" || name == "textHighlight") {
      settingMark($0, name: name, attributes: attributes)
    }
  }

  public static func toggleMark(_ document: JSONValue, from: Int, to: Int, name: String) throws
    -> JSONValue
  {
    guard from < to else { return document }
    _ = try resolve(document, from)
    _ = try resolve(document, to)
    var allMarked = true
    var found = false
    func scan(_ node: JSONValue, start: Int, code: Bool) {
      if node.type == "text", !code, start < to && start + nodeSize(node) > from {
        found = true
        if !node["marks"].array.contains(where: { $0.type == name }) { allMarked = false }
      }
      var offset = node.type == "doc" ? start : start + 1
      for child in node.children {
        scan(child, start: offset, code: code || node.type == "codeBlock")
        offset += nodeSize(child)
      }
    }
    scan(document, start: 0, code: false)
    guard found else { return document }
    return try rewriteTextMarks(document, from: from, to: to) {
      settingMark($0, name: name, attributes: allMarked ? nil : .object([:]))
    }
  }

  private static func rewriteTextMarks(
    _ document: JSONValue, from: Int, to: Int, colorInlineAtoms: Bool = false, update: (JSONValue) -> JSONValue
  ) throws -> JSONValue {
    guard from < to else { return document }
    _ = try resolve(document, from)
    _ = try resolve(document, to)
    func rewrite(_ node: JSONValue, start: Int, code: Bool) throws -> [JSONValue] {
      if node.type == "text", !code, start < to && start + nodeSize(node) > from {
        let begin = max(0, from - start)
        let end = min(nodeSize(node), to - start)
        var result: [JSONValue] = []
        for (lower, upper, selected) in [
          (0, begin, false), (begin, end, true), (end, nodeSize(node), false),
        ] where lower < upper {
          var part = node
          part["text"] = .string(try substring(node["text"].string, from: lower, to: upper))
          if selected { part = update(part) }
          append(part, to: &result)
        }
        return result
      }
      if isLeaf(node) {
        if colorInlineAtoms, !code, isInline(node), from <= start, start + nodeSize(node) <= to { return [update(node)] }
        return [node]
      }
      var offset = node.type == "doc" ? start : start + 1
      var children: [JSONValue] = []
      for child in node.children {
        for rewritten in try rewrite(child, start: offset, code: code || node.type == "codeBlock") {
          append(rewritten, to: &children)
        }
        offset += nodeSize(child)
      }
      return [children == node.children ? node : copy(node, content: children)]
    }
    return try rewrite(document, start: 0, code: false)[0]
  }
}
