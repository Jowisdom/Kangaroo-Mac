// Range expansion adapted from prosemirror-transform (MIT), Marijn Haverbeke and others.
// See ThirdParty/ProseMirror-LICENSE. No JavaScript is used at runtime.
import Foundation

extension DocumentModel {
  private static let definingTypes: Set<String> = [
    "heading", "codeBlock", "blockquote", "listItem", "taskItem",
    "image", "kangarooInlineMath", "kangarooBlockMath", "kangarooAttachment", "kangarooPdf",
    "kangarooVideo",
  ]
  private static let isolatingTypes: Set<String> = [
    "table", "tableCell", "tableHeader", "image", "kangarooInlineMath", "kangarooBlockMath",
    "kangarooAttachment", "kangarooPdf", "kangarooVideo",
  ]

  /// User-facing replacement: fully selected containers may be replaced, while
  /// defining content and table boundaries retain the original editor's semantics.
  public static func replaceRange(
    _ document: JSONValue, from: Int, to: Int, with slice: DocumentSlice
  ) throws -> FittedDocumentEdit {
    guard from <= to, slice.openStart >= 0, slice.openEnd >= 0, slice.size >= 0 else {
      throw BundleFailure("文档替换范围无效。")
    }
    if slice.size == 0 { return try deleteRange(document, from: from, to: to) }
    let a = try resolve(document, from)
    let b = try resolve(document, to)
    if slice.openStart == 0 && slice.openEnd == 0 && a.start(a.depth) == b.start(b.depth),
      let exact = try? replace(document, from: from, to: to, with: slice)
    {
      return FittedDocumentEdit(document: exact, caret: from + slice.size)
    }
    var targets = coveredDepths(a, b)
    if targets.last == 0 { targets.removeLast() }
    var preferredTarget = -(a.depth + 1)
    targets.insert(preferredTarget, at: 0)
    if a.depth > 0 {
      var position = from - 1
      for depth in (1...a.depth).reversed() {
        let type = a.node(depth).type
        if definingTypes.contains(type) || isolatingTypes.contains(type) { break }
        if targets.contains(depth) {
          preferredTarget = depth
        } else if a.before(depth) == position {
          targets.insert(-depth, at: 1)
        }
        position -= 1
      }
    }
    let preferredTargetIndex = targets.firstIndex(of: preferredTarget)!
    var left: [JSONValue?] = []
    var content = slice.content
    for depth in 0...slice.openStart {
      let first = content.first
      left.append(first)
      if depth == slice.openStart { break }
      guard let first else { throw BundleFailure("粘贴片段开放深度无效。") }
      content = first.children
    }
    var preferredDepth = slice.openStart
    if preferredDepth > 0 {
      for depth in (0..<preferredDepth).reversed() {
        let node = left[depth]!
        let defining = definingTypes.contains(node.type)
        let context = a.node(abs(preferredTarget) - 1)
        if defining && !sameMarkup(node, context) {
          preferredDepth = depth
        } else if defining || !isTextBlock(node) {
          break
        }
      }
    }
    for j in (0...slice.openStart).reversed() {
      let open = (j + preferredDepth + 1) % (slice.openStart + 1)
      guard let insert = left[open] else { continue }
      for index in targets.indices {
        let target = targets[(index + preferredTargetIndex) % targets.count]
        let depth = abs(target)
        let parent = a.node(depth - 1)
        let at = a.index(depth - 1)
        if canReplace(parent, from: at, to: at, with: [insert]) {
          let closed = try closeRangeFragment(
            slice.content, depth: 0, oldOpen: slice.openStart, newOpen: open, parent: nil)
          return try replaceFitted(
            document, from: a.before(depth), to: target > 0 ? b.after(depth) : to,
            with: DocumentSlice(content: closed, openStart: open, openEnd: slice.openEnd))
        }
      }
    }
    var lower = from
    var upper = to
    for target in targets.reversed() {
      let result = try replaceFitted(document, from: lower, to: upper, with: slice)
      if result.performedStep { return result }
      if target > 0 {
        lower = a.before(target)
        upper = b.after(target)
      }
    }
    return FittedDocumentEdit(document: document, caret: from, performedStep: false)
  }

  public static func deleteRange(_ document: JSONValue, from: Int, to: Int) throws
    -> FittedDocumentEdit
  {
    guard from <= to else { throw BundleFailure("文档替换范围无效。") }
    var lower = from
    var upper = to
    var a = try resolve(document, lower)
    var b = try resolve(document, upper)
    if isTextBlock(a.node(a.depth)), isTextBlock(b.node(b.depth)),
      a.start(a.depth) != b.start(b.depth), a.parentOffset == 0, b.parentOffset == 0
    {
      var shared = a.depth
      while shared > 0 && !(a.start(shared) <= upper && upper <= a.end(shared)) { shared -= 1 }
      let isolated =
        a.frames.dropFirst(shared + 1).contains { isolatingTypes.contains($0.node.type) }
        || b.frames.dropFirst(shared + 1).contains { isolatingTypes.contains($0.node.type) }
      if !isolated {
        if a.depth > 0 {
          for depth in (1...a.depth).reversed() {
            guard lower == a.start(depth) else { break }
            lower = a.before(depth)
          }
        }
        if b.depth > 0 {
          for depth in (1...b.depth).reversed() {
            guard upper == b.start(depth) else { break }
            upper = b.before(depth)
          }
        }
        a = try resolve(document, lower)
        b = try resolve(document, upper)
      }
    }
    func remove(_ start: Int, _ end: Int) throws -> FittedDocumentEdit {
      try replaceFitted(document, from: start, to: end, with: DocumentSlice(content: []))
    }
    let covered = coveredDepths(a, b)
    for (index, depth) in covered.enumerated() {
      let last = index == covered.count - 1
      if (last && depth == 0) || ContentMatch(type: a.node(depth).type).validEnd {
        return try remove(a.start(depth), b.end(depth))
      }
      if depth > 0
        && (last
          || canReplace(
            a.node(depth - 1), from: a.index(depth - 1), to: b.indexAfter(depth - 1), with: []))
      {
        return try remove(a.before(depth), b.after(depth))
      }
    }
    if min(a.depth, b.depth) > 0 {
      for depth in 1...min(a.depth, b.depth) {
        if lower - a.start(depth) == a.depth - depth, upper > a.end(depth),
          b.end(depth) - upper != b.depth - depth, a.start(depth - 1) == b.start(depth - 1),
          canReplace(a.node(depth - 1), from: a.index(depth - 1), to: b.index(depth - 1), with: [])
        {
          return try remove(a.before(depth), upper)
        }
      }
    }
    return try remove(lower, upper)
  }

  private static func coveredDepths(_ a: Resolved, _ b: Resolved) -> [Int] {
    var result: [Int] = []
    for depth in (0...min(a.depth, b.depth)).reversed() {
      let start = a.start(depth)
      if start < a.position - (a.depth - depth) || b.end(depth) > b.position + (b.depth - depth)
        || isolatingTypes.contains(a.node(depth).type)
        || isolatingTypes.contains(b.node(depth).type)
      {
        break
      }
      if start == b.start(depth)
        || (depth == a.depth && depth == b.depth && isTextBlock(a.node(depth))
          && isTextBlock(b.node(depth)) && depth > 0 && b.start(depth - 1) == start - 1)
      {
        result.append(depth)
      }
    }
    return result
  }
  private static func sameMarkup(_ a: JSONValue, _ b: JSONValue) -> Bool {
    a.type == b.type && a["attrs"].object == b["attrs"].object
      && a["marks"].array == b["marks"].array
  }
  private static func canReplace(_ parent: JSONValue, from: Int, to: Int, with nodes: [JSONValue])
    -> Bool
  {
    guard from >= 0, to >= from, to <= parent.children.count else { return false }
    let content = Array(parent.children.prefix(from)) + nodes + Array(parent.children.dropFirst(to))
    if parent.type == "codeBlock" && nodes.contains(where: { !$0["marks"].array.isEmpty }) {
      return false
    }
    return ContentMatch(type: parent.type).match(content)?.validEnd == true
  }
  private static func closeRangeFragment(
    _ fragment: [JSONValue], depth: Int, oldOpen: Int, newOpen: Int, parent: JSONValue?
  ) throws -> [JSONValue] {
    var result = fragment
    if depth < oldOpen {
      guard let first = result.first else { throw BundleFailure("粘贴片段缺少容器。") }
      result[0] = copy(
        first,
        content: try closeRangeFragment(
          first.children, depth: depth + 1, oldOpen: oldOpen, newOpen: newOpen, parent: first))
    }
    if depth > newOpen {
      guard let parent, let before = ContentMatch(type: parent.type).fill(before: result) else {
        throw BundleFailure("粘贴片段首部不能补全。")
      }
      result = before + result
      guard let after = ContentMatch(type: parent.type).match(result)?.fill(before: [], toEnd: true)
      else {
        throw BundleFailure("粘贴片段尾部不能补全。")
      }
      result += after
    }
    return result
  }
}

extension DocumentModel.Resolved {
  func end(_ depth: Int) -> Int { start(depth) + DocumentModel.contentSize(node(depth)) }
  func before(_ depth: Int) -> Int { depth == self.depth + 1 ? position : start(depth) - 1 }
  func after(_ depth: Int) -> Int { depth == self.depth + 1 ? position : end(depth) + 1 }
  func indexAfter(_ depth: Int) -> Int {
    index(depth) + (depth == self.depth && textOffset == 0 ? 0 : 1)
  }
}
