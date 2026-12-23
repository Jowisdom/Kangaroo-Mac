import Foundation

/// Finite content rules for the existing Kangaroo rich-document schema.
struct ContentMatch {
  let type: String
  var count: Int = 0
  var validEnd: Bool {
    ![
      "doc", "blockquote", "tableCell", "tableHeader", "listItem", "taskItem", "bulletList",
      "orderedList", "taskList", "table",
    ].contains(type) || count > 0
  }
  func accepts(_ child: String) -> Bool {
    switch type {
    case "paragraph", "heading": return ["text", "hardBreak", "kangarooInlineMath"].contains(child)
    case "codeBlock": return child == "text"
    case "doc", "blockquote", "tableCell", "tableHeader":
      return DocumentModel.isBlock(.object(["type": .string(child)]))
    case "listItem", "taskItem":
      return count == 0
        ? child == "paragraph" : DocumentModel.isBlock(.object(["type": .string(child)]))
    case "bulletList", "orderedList": return child == "listItem"
    case "taskList": return child == "taskItem"
    case "table": return child == "tableRow"
    case "tableRow": return child == "tableCell" || child == "tableHeader"
    default: return false
    }
  }
  func match(_ child: String) -> ContentMatch? {
    accepts(child) ? ContentMatch(type: type, count: count + 1) : nil
  }
  func match(_ nodes: [JSONValue]) -> ContentMatch? {
    var result = self
    for child in nodes {
      guard let next = result.match(child.type) else { return nil }
      result = next
    }
    return result
  }
  var defaultType: String? {
    switch type {
    case "doc", "blockquote", "tableCell", "tableHeader", "listItem", "taskItem": return "paragraph"
    case "bulletList", "orderedList": return "listItem"
    case "taskList": return "taskItem"
    case "table": return "tableRow"
    case "tableRow": return "tableCell"
    default: return nil
    }
  }
  static func empty(_ type: String) -> JSONValue {
    var node: JSONValue = .object(["type": .string(type), "content": .array([])])
    if ["listItem", "taskItem", "blockquote", "tableCell", "tableHeader", "doc"].contains(type) {
      node["content"] = .array([.paragraph()])
    }
    if type == "taskItem" { node["attrs"] = .object(["checked": .bool(false)]) }
    if type == "orderedList" { node["attrs"] = .object(["start": .number(1)]) }
    if type == "heading" { node["attrs"] = .object(["level": .number(1)]) }
    if ["tableCell", "tableHeader"].contains(type) {
      node["attrs"] = .object(["colspan": .number(1), "rowspan": .number(1), "colwidth": .null])
    }
    return node
  }
  func fill(before nodes: [JSONValue], toEnd: Bool = false) -> [JSONValue]? {
    if let result = match(nodes), !toEnd || result.validEnd { return [] }
    guard let filler = defaultType, let advanced = match(filler),
      let result = advanced.match(nodes), !toEnd || result.validEnd
    else { return nil }
    return [Self.empty(filler)]
  }
  func wrapping(_ target: String) -> [String]? {
    var queue: [(ContentMatch, [String])] = [(self, [])]
    var seen = Set<String>()
    let types = [
      "paragraph", "blockquote", "bulletList", "orderedList", "listItem", "taskList", "taskItem",
      "table", "tableRow", "tableCell",
    ]
    while !queue.isEmpty {
      let (match, route) = queue.removeFirst()
      if match.accepts(target) { return route }
      for wrapper in types where match.accepts(wrapper) && !seen.contains(wrapper) {
        if !route.isEmpty, match.match(wrapper)?.validEnd != true { continue }
        seen.insert(wrapper)
        queue.append((ContentMatch(type: wrapper), route + [wrapper]))
      }
    }
    return nil
  }
  static func compatible(_ first: String, _ second: String) -> Bool {
    if first == second { return true }
    return ["text", "paragraph", "heading", "listItem", "taskItem", "tableRow", "tableCell"]
      .contains { ContentMatch(type: first).accepts($0) && ContentMatch(type: second).accepts($0) }
  }
}
