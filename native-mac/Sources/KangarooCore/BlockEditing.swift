// Structural list/wrap behavior follows prosemirror-schema-list and Tiptap (MIT).
// See ThirdParty/ProseMirror-LICENSE and ThirdParty/Tiptap-LICENSE.
import Foundation

public struct BlockEdit {
  public let document: JSONValue
  public let anchor: Int
  public let head: Int
}

public enum BlockEditing {
  public struct SiblingRange {
    public let path: [Int]
    public let from: Int
    public let to: Int
    var depth: Int { path.count }
  }

  public static func siblingRange(_ document: JSONValue, _ a: Int, _ b: Int,
    matching: ((JSONValue) -> Bool)? = nil) throws -> SiblingRange? {
    let x = try DocumentModel.resolve(document, min(a, b))
    let y = try DocumentModel.resolve(document, max(a, b))
    let maxDepth = x.depth - (DocumentModel.isTextBlock(x.node(x.depth)) || a == b ? 1 : 0)
    guard maxDepth >= 0 else { return nil }
    for depth in stride(from: maxDepth, through: 0, by: -1) {
      if y.position <= x.start(depth) + DocumentModel.contentSize(x.node(depth)),
        matching?(x.node(depth)) ?? true
      {
        let end = y.index(depth) + (y.depth == depth && y.textOffset == 0 ? 0 : 1)
        return SiblingRange(path: Array(x.frames.prefix(depth).map(\.index)), from: x.index(depth), to: end)
      }
    }
    return nil
  }

  public static func sinkListItems(_ document: JSONValue, anchor: Int, head: Int, itemType: String) throws -> BlockEdit? {
    guard ["listItem", "taskItem"].contains(itemType) else { return nil }
    let work = BlockTransform(document, anchor: anchor, head: head)
    guard let range = try work.blockRange(anchor, head, matching: { $0.children.first?.type == itemType }), range.from > 0 else { return nil }
    var list = work.document.node(at: range.path), items = list.children
    var previous = items[range.from - 1]
    guard previous.type == itemType else { return nil }
    var children = previous.children
    let moved = Array(items[range.from..<range.to])
    if var nested = children.last, nested.type == list.type {
      nested["content"] = .array(nested.children + moved)
      children[children.count - 1] = nested
    } else {
      var nested = ContentMatch.empty(list.type)
      if list.type == "orderedList" { nested["attrs"]["type"] = .null }
      children.append(DocumentModel.copy(nested, content: moved))
    }
    previous["content"] = .array(children)
    items[range.from - 1] = previous
    items.removeSubrange(range.from..<range.to)
    list["content"] = .array(items)
    work.document.replace(at: range.path, with: list)
    return try work.result()
  }
  public static func liftListItems(_ document: JSONValue, anchor: Int, head: Int, itemType: String) throws -> BlockEdit? {
    guard ["listItem", "taskItem"].contains(itemType) else { return nil }
    let work = BlockTransform(document, anchor: anchor, head: head)
    guard let range = try work.blockRange(anchor, head, matching: { $0.children.first?.type == itemType }) else { return nil }
    try work.liftItems(range, itemType: itemType)
    let result = try work.result()
    return result.document == document ? nil : result
  }
  public static func toggle(_ document: JSONValue, anchor: Int, head: Int, type: String) throws
    -> BlockEdit
  {
    _ = try DocumentModel.resolve(document, anchor)
    _ = try DocumentModel.resolve(document, head)
    if type == "codeBlock" { return try toggleCode(document, anchor: anchor, head: head) }
    let work = BlockTransform(document, anchor: anchor, head: head)
    if type == "blockquote" {
      try work.toggleQuote()
    } else if ["bulletList", "orderedList", "taskList"].contains(type) {
      try work.toggleList(type)
    } else {
      throw BundleFailure("不支持的块级格式。")
    }
    return try work.result()
  }
}

private final class BlockTransform {
  typealias Position = DocumentModel.Resolved
  typealias Range = BlockEditing.SiblingRange
  struct Point {
    let id: Int
    let offset: Int
  }
  let original: JSONValue
  let originalAnchor: Int
  let originalHead: Int
  let tag = "_nativeTransient_" + UUID().uuidString
  var document: JSONValue
  var anchorPoint: Point?
  var headPoint: Point?
  var anchor: Int
  var head: Int
  var allSelected: Bool
  init(_ document: JSONValue, anchor: Int, head: Int) {
    original = document
    self.document = document
    originalAnchor = anchor
    originalHead = head
    self.anchor = anchor
    self.head = head
    allSelected =
      min(anchor, head) == 0 && max(anchor, head) == DocumentModel.contentSize(document)
      && anchor != head
    var next = 0
    func annotate(_ node: JSONValue) -> JSONValue {
      var copy = node
      if !DocumentModel.isLeaf(node) {
        next += 1
        copy[tag] = .number(Decimal(next))
        if node.object["content"] != nil { copy["content"] = .array(node.children.map(annotate)) }
      }
      return copy
    }
    self.document = annotate(document)
    anchorPoint = point(anchor)
    headPoint = point(head)
  }
  var from: Int { min(anchor, head) }
  var to: Int { max(anchor, head) }
  func point(_ position: Int) -> Point? {
    let entries = DocumentModel.textBlocks(in: document)
    guard
      let entry = entries.min(by: {
        max($0.start - position, position - $0.start - $0.length, 0)
          < max($1.start - position, position - $1.start - $1.length, 0)
      })
    else { return nil }
    return Point(id: entry.node[tag].int, offset: min(entry.length, max(0, position - entry.start)))
  }
  func remap() {
    let blocks = DocumentModel.textBlocks(in: document)
    func mapped(_ point: Point?, fallback: Int) -> Int {
      guard let point, let entry = blocks.first(where: { $0.node[tag].int == point.id }) else {
        return min(DocumentModel.contentSize(document), fallback)
      }
      return entry.start + min(entry.length, point.offset)
    }
    anchor = mapped(anchorPoint, fallback: anchor)
    head = mapped(headPoint, fallback: head)
  }
  func result() throws -> BlockEdit {
    remap()
    var originalIDs: [String: Int] = [:]
    var seenIDs: [String: Int] = [:]
    func countIDs(_ node: JSONValue) {
      let id = node["attrs"]["id"].string
      if node.type == "taskItem", !id.isEmpty { originalIDs[id, default: 0] += 1 }
      node.children.forEach(countIDs)
    }
    countIDs(original)
    func clean(_ node: JSONValue) -> JSONValue {
      var object = node.object
      object.removeValue(forKey: tag)
      let id = node["attrs"]["id"].string
      if node.type == "taskItem", !id.isEmpty {
        seenIDs[id, default: 0] += 1
        if seenIDs[id]! > max(1, originalIDs[id, default: 0]) {
          var attrs = node["attrs"].object
          attrs["id"] = .string(UUID().uuidString)
          for key in ["calendar", "completedAt"] { attrs.removeValue(forKey: key) }
          attrs["calendarDiaryOwned"] = .bool(false)
          object["attrs"] = .object(attrs)
        }
      }
      if object["content"] != nil { object["content"] = .array(node.children.map(clean)) }
      return .object(object)
    }
    let result = clean(document)
    try DocumentModel.validate(result)
    if result == original {
      return BlockEdit(document: original, anchor: originalAnchor, head: originalHead)
    }
    if allSelected {
      anchor = originalAnchor <= originalHead ? 0 : DocumentModel.contentSize(result)
      head = originalAnchor <= originalHead ? DocumentModel.contentSize(result) : 0
    }
    return BlockEdit(document: result, anchor: anchor, head: head)
  }
  func path(_ p: Position, _ depth: Int) -> [Int] { Array(p.frames.prefix(depth).map(\.index)) }
  func blockRange(_ a: Int, _ b: Int, matching: ((JSONValue) -> Bool)? = nil) throws -> Range? {
    try BlockEditing.siblingRange(document, a, b, matching: matching)
  }
  func canReplace(_ node: JSONValue, _ from: Int, _ to: Int, _ content: [JSONValue]) -> Bool {
    guard from >= 0, from <= node.children.count, to >= 0, to <= node.children.count else {
      return false
    }
    return
      (try? DocumentModel.close(
        node, content: Array(node.children.prefix(from)) + content + node.children.dropFirst(to)))
      != nil
  }
  func liftTarget(_ range: Range) -> Int? {
    let parent = document.node(at: range.path)
    let content = Array(parent.children[range.from..<range.to])
    var first = range.from
    var last = range.to
    for depth in stride(from: range.depth, through: 0, by: -1) {
      let path = Array(range.path.prefix(depth))
      let node = document.node(at: path)
      if depth < range.depth, canReplace(node, first, last, content) { return depth }
      if depth == 0 || ["table", "tableCell", "tableHeader"].contains(node.type)
        || first > 0 && !canReplace(node, first, node.children.count, [])
        || last < node.children.count && !canReplace(node, 0, last, [])
      {
        break
      }
      let child = range.path[depth - 1]
      first = child + (first > 0 ? 1 : 0)
      last = child + 1 - (last < node.children.count ? 1 : 0)
    }
    return nil
  }
  func lift(_ range: Range, to target: Int) throws {
    let parent = document.node(at: range.path)
    let selected = Array(parent.children[range.from..<range.to])
    var before = Array(parent.children.prefix(range.from))
    var after = Array(parent.children.dropFirst(range.to))
    for depth in stride(from: range.depth, to: target, by: -1) {
      let currentPath = Array(range.path.prefix(depth))
      let node = document.node(at: currentPath)
      let beforeNode = before.isEmpty ? [] : [DocumentModel.copy(node, content: before)]
      let afterNode = after.isEmpty ? [] : [DocumentModel.copy(node, content: after)]
      let up = document.node(at: Array(currentPath.dropLast()))
      let index = currentPath.last!
      before = Array(up.children.prefix(index)) + beforeNode
      after = afterNode + up.children.dropFirst(index + 1)
    }
    let targetPath = Array(range.path.prefix(target))
    let replacement = try DocumentModel.close(
      document.node(at: targetPath), content: before + selected + after)
    document.replace(at: targetPath, with: replacement)
    remap()
  }
  func replace(_ range: Range, with content: [JSONValue]) throws {
    let parent = document.node(at: range.path)
    let updated = try DocumentModel.close(
      parent,
      content: Array(parent.children.prefix(range.from)) + content
        + parent.children.dropFirst(range.to))
    document.replace(at: range.path, with: updated)
    remap()
  }
  func ancestor(_ position: Int, types: Set<String>) throws -> [Int]? {
    let p = try DocumentModel.resolve(document, position)
    for depth in stride(from: p.depth, through: 1, by: -1) where types.contains(p.node(depth).type)
    {
      return path(p, depth)
    }
    return nil
  }
  func toggleQuote() throws {
    guard let range = try blockRange(from, to) else { return }
    var covered = 0
    var found = false
    func scan(_ node: JSONValue, start: Int) {
      if node.type == "blockquote", start < to && start + DocumentModel.nodeSize(node) > from {
        found = true
        covered += max(0, min(to, start + DocumentModel.nodeSize(node)) - max(from, start))
      }
      var offset = node.type == "doc" ? 0 : start + 1
      for child in node.children {
        scan(child, start: offset)
        offset += DocumentModel.nodeSize(child)
      }
    }
    scan(document, start: 0)
    if from == to ? found : covered >= to - from {
      if let target = liftTarget(range) { try lift(range, to: target) }
      return
    }
    let parent = document.node(at: range.path)
    let selected = Array(parent.children[range.from..<range.to])
    guard let first = selected.first,
      let outside = ContentMatch(type: parent.type, count: range.from).wrapping("blockquote"),
      let inside = ContentMatch(type: "blockquote").wrapping(first.type)
    else { return }
    var content = selected
    for type in (outside + ["blockquote"] + inside).reversed() {
      let node = DocumentModel.copy(ContentMatch.empty(type), content: content)
      guard (try? DocumentModel.close(node, content: content)) != nil else { return }
      content = [node]
    }
    if canReplace(parent, range.from, range.to, content) { try replace(range, with: content) }
  }
  let listTypes: Set<String> = ["bulletList", "orderedList", "taskList"]
  func toggleList(_ type: String) throws {
    if allSelected, document.children.count == 1, listTypes.contains(document.children[0].type) {
      allSelected = document.children[0].type != type
      remap()
    }
    guard let range = try blockRange(from, to) else { return }
    let itemType = type == "taskList" ? "taskItem" : "listItem"
    if let current = try ancestor(from, types: listTypes), range.depth >= 1,
      range.depth - current.count <= 1
    {
      let list = document.node(at: current)
      if list.type == type {
        if let selection = try blockRange(
          from, to, matching: { $0.children.first?.type == itemType })
        {
          try liftItems(selection, itemType: itemType)
        }
        return
      }
      if ContentMatch(type: type).match(list.children)?.validEnd == true {
        var changed = list
        changed["type"] = .string(type)
        if type == "orderedList", changed["attrs"]["start"] == .null {
          changed["attrs"]["start"] = .number(1)
        }
        document.replace(at: current, with: changed)
        try joinAdjacentLists(type)
        return
      }
    }
    if !canWrapList(range, type: type) { try clearSelectedNodes() }
    if let clearedRange = try blockRange(from, to), canWrapList(clearedRange, type: type) {
      try wrapList(clearedRange, type: type)
      try joinAdjacentLists(type)
    }
  }
  func canWrapList(_ range: Range, type: String) -> Bool {
    let parent = document.node(at: range.path)
    guard range.from < range.to, parent.children[range.from].type == "paragraph" else {
      return false
    }
    let itemType = type == "taskList" ? "taskItem" : "listItem"
    let content = Array(parent.children[range.from..<range.to])
    guard ContentMatch(type: itemType).match(content)?.validEnd == true else { return false }
    let list = makeList(type, items: [makeItem(itemType, blocks: content)])
    return canReplace(parent, range.from, range.to, [list])
  }
  func makeItem(_ type: String, blocks: [JSONValue]) -> JSONValue {
    var item: JSONValue = .object(["type": .string(type), "content": .array(blocks)])
    if type == "taskItem" {
      item["attrs"] = .object(["checked": .bool(false), "id": .string(UUID().uuidString)])
    }
    return item
  }
  func makeList(_ type: String, items: [JSONValue]) -> JSONValue {
    var list: JSONValue = .object(["type": .string(type), "content": .array(items)])
    if type == "orderedList" { list["attrs"] = .object(["start": .number(1)]) }
    return list
  }
  func wrapList(_ range: Range, type: String) throws {
    let content = Array(document.node(at: range.path).children[range.from..<range.to])
    let itemType = type == "taskList" ? "taskItem" : "listItem"
    var groups: [[JSONValue]] = []
    for block in content {
      if block.type == "paragraph" || groups.isEmpty {
        groups.append([block])
      } else {
        groups[groups.count - 1].append(block)
      }
    }
    try replace(range, with: [makeList(type, items: groups.map { makeItem(itemType, blocks: $0) })])
  }
  func liftItems(_ range: Range, itemType: String) throws {
    let list = document.node(at: range.path)
    let parentPath = Array(range.path.dropLast())
    let parent = document.node(at: parentPath)
    if parent.type == itemType {
      let before = document
      // Move later siblings beneath the last lifted item before lifting the range.
      var adjusted = list
      var items = list.children
      if range.to < items.count {
        var last = items[range.to - 1]
        last["content"] = .array(
          last.children + [DocumentModel.copy(list, content: Array(items.dropFirst(range.to)))])
        items[range.to - 1] = last
        items = Array(items.prefix(range.to))
        adjusted["content"] = .array(items)
        document.replace(at: range.path, with: adjusted)
      }
      guard let target = liftTarget(range) else {
        document = before
        return
      }
      try lift(range, to: target)
    } else {
      var replacements: [JSONValue] = []
      if range.from > 0 {
        replacements.append(
          DocumentModel.copy(list, content: Array(list.children.prefix(range.from))))
      }
      replacements += list.children[range.from..<range.to].flatMap(\.children)
      if range.to < list.children.count {
        replacements.append(
          DocumentModel.copy(list, content: Array(list.children.dropFirst(range.to))))
      }
      let index = range.path.last!
      if canReplace(parent, index, index + 1, replacements) {
        try replace(Range(path: parentPath, from: index, to: index + 1), with: replacements)
      }
    }
  }
  func findPath(id: Int) -> [Int]? {
    func walk(_ node: JSONValue, path: [Int]) -> [Int]? {
      if node[tag].int == id { return path }
      for (index, child) in node.children.enumerated() {
        if let found = walk(child, path: path + [index]) { return found }
      }
      return nil
    }
    return walk(document, path: [])
  }
  func clearSelectedNodes() throws {
    let selectionFrom = from
    let selectionTo = to
    var ids: [Int] = []
    func collect(_ node: JSONValue, start: Int) {
      if node.type != "doc",
        start < selectionTo && start + DocumentModel.nodeSize(node) > selectionFrom,
        node.type != "text"
      {
        ids.append(node[tag].int)
      }
      var offset = node.type == "doc" ? 0 : start + 1
      for child in node.children {
        collect(child, start: offset)
        offset += DocumentModel.nodeSize(child)
      }
    }
    // A collapsed caret still visits each ancestor that contains it.
    collect(document, start: 0)
    for id in ids where id > 0 {
      guard let path = findPath(id: id), !path.isEmpty else { continue }
      let node = document.node(at: path)
      let start = try DocumentModel.position(in: document, path: path, offset: 0) - 1
      guard let range = try blockRange(start, start + DocumentModel.nodeSize(node)) else {
        continue
      }
      let target = liftTarget(range)
      if DocumentModel.isTextBlock(node) {
        let parent = document.node(at: Array(path.dropLast()))
        let match = ContentMatch(type: parent.type, count: path.last!)
        if let type = match.defaultType, ["paragraph", "heading"].contains(type) {
          var converted = node
          converted["type"] = .string(type)
          document.replace(at: path, with: converted)
        }
      }
      if let target { try lift(range, to: target) }
    }
    remap()
  }
  func joinAdjacentLists(_ type: String) throws {
    remap()
    guard var path = try ancestor(from, types: [type]), let index = path.last else { return }
    let parentPath = Array(path.dropLast())
    var parent = document.node(at: parentPath)
    var children = parent.children
    var position = index
    func compatible(_ a: JSONValue, _ b: JSONValue) -> Bool {
      a.type == type && b.type == type
        && (a["attrs"]["type"] == b["attrs"]["type"] || a["attrs"]["type"] == .null
          || b["attrs"]["type"] == .null)
    }
    if position > 0, compatible(children[position - 1], children[position]) {
      children[position - 1]["content"] = .array(
        children[position - 1].children + children[position].children)
      children.remove(at: position)
      position -= 1
    }
    if position + 1 < children.count, compatible(children[position], children[position + 1]) {
      children[position]["content"] = .array(
        children[position].children + children[position + 1].children)
      children.remove(at: position + 1)
    }
    parent["content"] = .array(children)
    document.replace(at: parentPath, with: parent)
    path = parentPath + [position]
    remap()
  }
}

extension BlockEditing {
  /// Mirrors Kangaroo's unified code command: merge selected top-level blocks,
  /// and split a code block into one paragraph per line when toggled off.
  static func toggleCode(_ document: JSONValue, anchor: Int, head: Int) throws -> BlockEdit {
    let from = min(anchor, head)
    let to = max(anchor, head)
    var start = 0
    var selected: [(index: Int, start: Int, node: JSONValue)] = []
    for (index, node) in document.children.enumerated() {
      let end = start + DocumentModel.nodeSize(node)
      if from == to ? from > start && from < end : end > from && start < to {
        selected.append((index, start, node))
      }
      start = end
    }
    guard let first = selected.first, let last = selected.last else {
      return BlockEdit(document: document, anchor: anchor, head: head)
    }
    var replacements: [JSONValue] = []
    var selectionStart = first.start + 1
    var selectionEnd = selectionStart
    if selected.allSatisfy({ $0.node.type == "codeBlock" }) {
      for entry in selected {
        let value = entry.node.children.map { $0["text"].string }.joined()
        let lines = value.components(separatedBy: "\n")
        if from == to, from > entry.start, from < entry.start + DocumentModel.nodeSize(entry.node) {
          let offset = min((value as NSString).length, max(0, from - entry.start - 1))
          let before = (value as NSString).substring(to: offset).components(separatedBy: "\n")
          selectionStart =
            first.start + DocumentModel.size(replacements)
            + lines.prefix(before.count - 1).reduce(0) { $0 + ($1 as NSString).length + 2 }
            + 1 + (before.last! as NSString).length
        }
        replacements += lines.map { .paragraph($0) }
      }
      selectionEnd =
        from == to ? selectionStart : first.start + DocumentModel.size(replacements) - 1
    } else {
      func textBetween(_ node: JSONValue) -> String {
        var text = ""
        var firstBlock = true
        func walk(_ child: JSONValue) {
          let leafText =
            child.type == "text" ? child["text"].string : DocumentModel.isLeaf(child) ? "\n" : ""
          if DocumentModel.isBlock(child)
            && (DocumentModel.isTextBlock(child)
              || DocumentModel.isLeaf(child) && !leafText.isEmpty)
          {
            if firstBlock { firstBlock = false } else { text += "\n" }
          }
          text += leafText
          child.children.forEach(walk)
        }
        node.children.forEach(walk)
        return text
      }
      let texts = selected.map { textBetween($0.node) }
      let text = texts.joined(separator: "\n")
      replacements = [
        .object([
          "type": .string("codeBlock"), "attrs": .object(["language": .null]),
          "content": .array(text.isEmpty ? [] : [.text(text)]),
        ])
      ]
      if from == to {
        let index =
          selected.firstIndex {
            from > $0.start && from < $0.start + DocumentModel.nodeSize($0.node)
          } ?? 0
        let offset =
          texts.prefix(index).reduce(0) { $0 + ($1 as NSString).length + 1 }
          + min((texts[index] as NSString).length, max(0, from - selected[index].start - 1))
        selectionStart += offset
        selectionEnd = selectionStart
      } else {
        selectionEnd = selectionStart + (text as NSString).length
      }
    }
    var children = document.children
    children.replaceSubrange(first.index...last.index, with: replacements)
    let result = try DocumentModel.close(document, content: children)
    try DocumentModel.validate(result)
    return BlockEdit(document: result, anchor: selectionStart, head: selectionEnd)
  }
}

extension BlockEditing {
  /// Kangaroo's Todo button preserves heading level when converting headings.
  /// Extra task paragraphs and nested tasks are retained when lifting a heading.
  public static func toggleTodo(_ document: JSONValue, anchor: Int, head: Int) throws -> BlockEdit {
    // Heading/task conversions preserve the inline content. Translate both
    // endpoints when they belong to that line, including backwards selections.
    func converted(_ result: JSONValue, from source: [Int], to destination: [Int]) throws -> BlockEdit {
      let start = try DocumentModel.position(in: document, path: source, offset: 0)
      let target = try DocumentModel.position(in: result, path: destination, offset: 0)
      let end = start + DocumentModel.contentSize(document.node(at: source))
      guard min(anchor, head) >= start, max(anchor, head) <= end else {
        return BlockEdit(document: result, anchor: target, head: target)
      }
      return BlockEdit(document: result, anchor: target + (anchor - start), head: target + (head - start))
    }
    let position = try DocumentModel.resolve(document, min(anchor, head))
    var taskPath: [Int]?
    var headingPath: [Int]?
    for depth in stride(from: position.depth, through: 1, by: -1) {
      let path = Array(position.frames.prefix(depth).map(\.index))
      if position.node(depth).type == "taskItem", taskPath == nil { taskPath = path }
      if position.node(depth).type == "heading", headingPath == nil { headingPath = path }
    }
    if let taskPath {
      let task = document.node(at: taskPath)
      let level = task["attrs"]["headingLevel"].int
      guard level > 0, let first = task.children.first, first.type == "paragraph" else {
        return try toggle(document, anchor: anchor, head: head, type: "taskList")
      }
      let listPath = Array(taskPath.dropLast())
      let parentPath = Array(listPath.dropLast())
      let list = document.node(at: listPath)
      let itemIndex = taskPath.last!
      guard list.type == "taskList", let listIndex = listPath.last else {
        return try toggle(document, anchor: anchor, head: head, type: "taskList")
      }
      var heading = first
      heading["type"] = .string("heading")
      heading["attrs"]["level"] = .number(Decimal(min(6, level)))
      var replacements: [JSONValue] = []
      if itemIndex > 0 {
        replacements.append(
          DocumentModel.copy(list, content: Array(list.children.prefix(itemIndex))))
      }
      let headingIndex = listIndex + replacements.count
      replacements.append(heading)
      replacements += task.children.dropFirst()
      if itemIndex + 1 < list.children.count {
        replacements.append(
          DocumentModel.copy(list, content: Array(list.children.dropFirst(itemIndex + 1))))
      }
      let parent = document.node(at: parentPath)
      let updated = try DocumentModel.close(
        parent,
        content: Array(parent.children.prefix(listIndex)) + replacements
          + parent.children.dropFirst(listIndex + 1))
      var result = document
      result.replace(at: parentPath, with: updated)
      try DocumentModel.validate(result)
      return try converted(result, from: taskPath + [0], to: parentPath + [headingIndex])
    }
    if let path = headingPath {
      let heading = document.node(at: path)
      var paragraph = heading
      paragraph["type"] = .string("paragraph")
      var attrs = paragraph["attrs"].object
      attrs.removeValue(forKey: "level")
      paragraph["attrs"] = .object(attrs)
      let item: JSONValue = .object([
        "type": .string("taskItem"),
        "attrs": .object([
          "id": .string(UUID().uuidString), "checked": .bool(false),
          "headingLevel": .number(Decimal(max(1, min(6, heading["attrs"]["level"].int)))),
        ]), "content": .array([paragraph]),
      ])
      let list: JSONValue = .object(["type": .string("taskList"), "content": .array([item])])
      var result = document
      result.replace(at: path, with: list)
      try DocumentModel.validate(result)
      return try converted(result, from: path, to: path + [0, 0])
    }
    return try toggle(document, anchor: anchor, head: head, type: "taskList")
  }
}
