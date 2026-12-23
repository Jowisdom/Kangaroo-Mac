// Slice fitting adapted from prosemirror-transform (MIT), Marijn Haverbeke and others.
// See ThirdParty/ProseMirror-LICENSE. The runtime implementation is entirely Swift.
import Foundation

public struct FittedDocumentEdit {
  public let document: JSONValue
  public let caret: Int
  let performedStep: Bool
  init(document: JSONValue, caret: Int, performedStep: Bool = true) {
    self.document = document
    self.caret = caret
    self.performedStep = performedStep
  }
}

extension DocumentModel {
  public static func replaceFitted(
    _ document: JSONValue, from: Int, to: Int, with slice: DocumentSlice
  ) throws -> FittedDocumentEdit {
    guard from <= to, slice.openStart >= 0, slice.openEnd >= 0, slice.size >= 0 else {
      throw BundleFailure("粘贴片段无效。")
    }
    let a = try resolve(document, from)
    let b = try resolve(document, to)
    if from == to && slice.size == 0 {
      return FittedDocumentEdit(document: document, caret: from, performedStep: false)
    }
    if slice.openStart == 0 && slice.openEnd == 0 && a.start(a.depth) == b.start(b.depth),
      let exact = try? replace(document, from: from, to: to, with: slice)
    {
      return FittedDocumentEdit(document: exact, caret: from + slice.size)
    }
    return try SliceFitter(document, a, b, slice).fit()
  }
}

private final class SliceFitter {
  typealias Position = DocumentModel.Resolved
  struct Frontier {
    let type: String
    var match: ContentMatch
  }
  struct Fit {
    let sliceDepth: Int
    let frontierDepth: Int
    let parent: JSONValue?
    var inject: [JSONValue] = []
    var wrap: [String] = []
  }
  struct Close {
    let depth: Int
    let fill: [JSONValue]
    let position: Position
  }
  let document: JSONValue
  let from: Position
  let to: Position
  var unplaced: DocumentSlice
  var placed: [JSONValue] = []
  var frontier: [Frontier] = []
  var depth: Int { frontier.count - 1 }
  init(_ document: JSONValue, _ from: Position, _ to: Position, _ slice: DocumentSlice) {
    self.document = document
    self.from = from
    self.to = to
    unplaced = slice
    for d in 0...from.depth {
      let node = from.node(d)
      frontier.append(
        Frontier(type: node.type, match: ContentMatch(type: node.type, count: indexAfter(from, d))))
    }
    if from.depth > 0 {
      for d in (1...from.depth).reversed() {
        placed = [DocumentModel.copy(from.node(d), content: placed)]
      }
    }
  }
  func indexAfter(_ p: Position, _ d: Int) -> Int {
    p.index(d) + (d == p.depth && p.textOffset == 0 ? 0 : 1)
  }
  func end(_ p: Position, _ d: Int) -> Int { p.start(d) + DocumentModel.contentSize(p.node(d)) }
  func after(_ p: Position, _ d: Int) -> Int { end(p, d) + 1 }
  func contentAt(_ content: [JSONValue], _ depth: Int) throws -> [JSONValue] {
    var result = content
    if depth > 0 {
      for _ in 0..<depth {
        guard let first = result.first else { throw BundleFailure("粘贴片段开放深度无效。") }
        result = first.children
      }
    }
    return result
  }
  func add(_ fragment: [JSONValue], depth: Int, content: [JSONValue]) throws -> [JSONValue] {
    var result = fragment
    if depth == 0 {
      for node in content { DocumentModel.append(node, to: &result) }
      return result
    }
    guard let last = result.last else { throw BundleFailure("粘贴结构缺少容器。") }
    result[result.count - 1] = DocumentModel.copy(
      last, content: try add(last.children, depth: depth - 1, content: content))
    return result
  }
  func drop(_ fragment: [JSONValue], depth: Int, count: Int) throws -> [JSONValue] {
    if depth == 0 { return Array(fragment.dropFirst(count)) }
    guard let first = fragment.first else { throw BundleFailure("粘贴结构缺少首节点。") }
    var result = fragment
    result[0] = DocumentModel.copy(
      first, content: try drop(first.children, depth: depth - 1, count: count))
    return result
  }
  func findFit() throws -> Fit? {
    var startDepth = unplaced.openStart
    var content = unplaced.content
    var openEnd = unplaced.openEnd
    if startDepth > 0 {
      for d in 0..<startDepth {
        guard let node = content.first else { throw BundleFailure("粘贴片段深度无效。") }
        if content.count > 1 { openEnd = 0 }
        if ["table", "tableCell", "tableHeader"].contains(node.type) && openEnd <= d {
          startDepth = d
          break
        }
        content = node.children
      }
    }
    for pass in 1...2 {
      for sd in (0...(pass == 1 ? startDepth : unplaced.openStart)).reversed() {
        let parent = sd > 0 ? try contentAt(unplaced.content, sd - 1).first : nil
        let fragment = parent?.children ?? unplaced.content
        for fd in (0...depth).reversed() {
          let top = frontier[fd]
          if pass == 1 {
            if let first = fragment.first {
              if top.match.accepts(first.type) {
                return Fit(sliceDepth: sd, frontierDepth: fd, parent: parent)
              }
              if let inject = top.match.fill(before: [first]) {
                return Fit(sliceDepth: sd, frontierDepth: fd, parent: parent, inject: inject)
              }
            } else if let parent, ContentMatch.compatible(top.type, parent.type) {
              return Fit(sliceDepth: sd, frontierDepth: fd, parent: parent)
            }
          } else if let first = fragment.first, let wrap = top.match.wrapping(first.type) {
            return Fit(sliceDepth: sd, frontierDepth: fd, parent: parent, wrap: wrap)
          }
          if let parent, top.match.accepts(parent.type) { break }
        }
      }
    }
    return nil
  }
  func openMore() throws -> Bool {
    let inner = try contentAt(unplaced.content, unplaced.openStart)
    guard let first = inner.first, !DocumentModel.isLeaf(first) else { return false }
    let end =
      DocumentModel.size(inner) + unplaced.openStart >= DocumentModel.size(unplaced.content)
        - unplaced.openEnd ? unplaced.openStart + 1 : 0
    unplaced.openStart += 1
    unplaced.openEnd = max(unplaced.openEnd, end)
    return true
  }
  func dropNode() throws {
    let inner = try contentAt(unplaced.content, unplaced.openStart)
    if inner.count <= 1 && unplaced.openStart > 0 {
      let atEnd =
        DocumentModel.size(unplaced.content) - unplaced.openStart <= unplaced.openStart
        + DocumentModel.size(inner)
      unplaced = DocumentSlice(
        content: try drop(unplaced.content, depth: unplaced.openStart - 1, count: 1),
        openStart: unplaced.openStart - 1,
        openEnd: atEnd ? unplaced.openStart - 1 : unplaced.openEnd)
    } else {
      unplaced.content = try drop(unplaced.content, depth: unplaced.openStart, count: 1)
    }
  }
  func closeNodeStart(_ node: JSONValue, openStart: Int, openEnd: Int) throws -> JSONValue {
    if openStart <= 0 { return node }
    var content = node.children
    if openStart > 1 {
      guard let first = content.first else { throw BundleFailure("开放片段缺少内容。") }
      content[0] = try closeNodeStart(
        first, openStart: openStart - 1, openEnd: content.count == 1 ? openEnd - 1 : 0)
    }
    let match = ContentMatch(type: node.type)
    guard let before = match.fill(before: content) else { throw BundleFailure("片段内容不能补全。") }
    content = before + content
    if openEnd <= 0 {
      guard let after = match.match(content)?.fill(before: [], toEnd: true) else {
        throw BundleFailure("片段尾部不能补全。")
      }
      content += after
    }
    return DocumentModel.copy(node, content: content)
  }
  func openFrontier(_ type: String, template: JSONValue? = nil, content: [JSONValue] = []) throws {
    guard let match = frontier[depth].match.match(type) else { throw BundleFailure("容器不能接收粘贴内容。") }
    frontier[depth].match = match
    placed = try add(
      placed, depth: depth,
      content: [DocumentModel.copy(template ?? ContentMatch.empty(type), content: content)])
    frontier.append(Frontier(type: type, match: ContentMatch(type: type)))
  }
  func closeFrontier() throws {
    let open = frontier.removeLast()
    guard let fill = open.match.fill(before: [], toEnd: true) else {
      throw BundleFailure("容器末尾不完整。")
    }
    if !fill.isEmpty { placed = try add(placed, depth: frontier.count, content: fill) }
  }
  func place(_ fit: Fit) throws {
    while depth > fit.frontierDepth { try closeFrontier() }
    for type in fit.wrap { try openFrontier(type) }
    let slice = unplaced
    let fragment = fit.parent?.children ?? slice.content
    let openStart = slice.openStart - fit.sliceDepth
    var taken = 0
    var nodes = fit.inject
    var match = frontier[fit.frontierDepth].match
    let type = frontier[fit.frontierDepth].type
    if !fit.inject.isEmpty {
      guard let next = match.match(fit.inject) else { throw BundleFailure("容器补全失败。") }
      match = next
    }
    var openEnd =
      DocumentModel.size(fragment) + fit.sliceDepth
      - (DocumentModel.size(slice.content) - slice.openEnd)
    while taken < fragment.count {
      var next = fragment[taken]
      guard let matches = match.match(next.type) else { break }
      taken += 1
      if taken > 1 || openStart == 0 || DocumentModel.contentSize(next) > 0 {
        match = matches
        if type == "codeBlock" {
          var object = next.object
          object.removeValue(forKey: "marks")
          next = .object(object)
        }
        nodes.append(
          try closeNodeStart(
            next, openStart: taken == 1 ? openStart : 0,
            openEnd: taken == fragment.count ? openEnd : -1))
      }
    }
    let atEnd = taken == fragment.count
    if !atEnd { openEnd = -1 }
    placed = try add(placed, depth: fit.frontierDepth, content: nodes)
    frontier[fit.frontierDepth].match = match
    if atEnd && openEnd < 0 && fit.parent?.type == frontier[depth].type && depth > 0 {
      try closeFrontier()
    }
    if openEnd > 0 {
      var current = fragment
      for _ in 0..<openEnd {
        guard let node = current.last else { throw BundleFailure("开放片段尾部无效。") }
        frontier.append(
          Frontier(
            type: node.type, match: ContentMatch(type: node.type, count: node.children.count)))
        current = node.children
      }
    }
    if !atEnd {
      unplaced.content = try drop(slice.content, depth: fit.sliceDepth, count: taken)
    } else if fit.sliceDepth == 0 {
      unplaced = DocumentSlice(content: [])
    } else {
      unplaced = DocumentSlice(
        content: try drop(slice.content, depth: fit.sliceDepth - 1, count: 1),
        openStart: fit.sliceDepth - 1, openEnd: openEnd < 0 ? slice.openEnd : fit.sliceDepth - 1)
    }
  }
  func contentAfter(_ p: Position, depth: Int, frontier: Frontier, open: Bool) -> [JSONValue]? {
    let node = p.node(depth)
    let index = open ? indexAfter(p, depth) : p.index(depth)
    if index == node.children.count && !ContentMatch.compatible(frontier.type, node.type) {
      return nil
    }
    let rest = Array(node.children.dropFirst(index))
    if frontier.type == "codeBlock" && rest.contains(where: { !$0["marks"].array.isEmpty }) {
      return nil
    }
    return frontier.match.fill(before: rest, toEnd: true)
  }
  func findClose(_ p: Position) throws -> Close? {
    for d in (0...min(depth, p.depth)).reversed() {
      let dropInner = d < p.depth && end(p, d + 1) == p.position + p.depth - d - 1
      guard let fill = contentAfter(p, depth: d, frontier: frontier[d], open: dropInner) else {
        continue
      }
      var valid = true
      if d > 0 {
        for outer in (0..<d).reversed() {
          if contentAfter(p, depth: outer, frontier: frontier[outer], open: true)?.isEmpty != true {
            valid = false
            break
          }
        }
      }
      if valid {
        return Close(
          depth: d, fill: fill,
          position: dropInner ? try DocumentModel.resolve(document, after(p, d + 1)) : p)
      }
    }
    return nil
  }
  func close(_ p: Position) throws -> Position {
    guard let target = try findClose(p) else { throw BundleFailure("粘贴片段与目标尾部不兼容。") }
    while depth > target.depth { try closeFrontier() }
    if !target.fill.isEmpty { placed = try add(placed, depth: target.depth, content: target.fill) }
    if target.depth < target.position.depth {
      for d in (target.depth + 1)...target.position.depth {
        let node = target.position.node(d)
        guard
          let fill = ContentMatch(type: node.type).fill(
            before: Array(node.children.dropFirst(target.position.index(d))), toEnd: true)
        else { throw BundleFailure("目标容器不能补全。") }
        try openFrontier(node.type, template: node, content: fill)
      }
    }
    return target.position
  }
  func moveInline() throws -> Int? {
    guard DocumentModel.isTextBlock(to.node(to.depth)),
      ["paragraph", "heading", "codeBlock"].contains(frontier[depth].type),
      contentAfter(to, depth: to.depth, frontier: frontier[depth], open: false) != nil
    else { return nil }
    if to.depth == depth, try findClose(to)?.depth == depth { return nil }
    var d = to.depth
    var after = after(to, to.depth)
    while d > 1 {
      d -= 1
      if after != end(to, d) { break }
      after += 1
    }
    return after
  }
  func insert(_ content: [JSONValue], at position: Int, nodes: [JSONValue]) throws -> [JSONValue] {
    var offset = 0
    for (index, child) in content.enumerated() {
      if position == offset
        || (child.type == "text" && position < offset + DocumentModel.nodeSize(child))
      {
        var result = try DocumentModel.cut(content, from: 0, to: position)
        for node in nodes
          + (try DocumentModel.cut(content, from: position, to: DocumentModel.size(content)))
        { DocumentModel.append(node, to: &result) }
        return result
      }
      if position < offset + DocumentModel.nodeSize(child) {
        var result = content
        result[index] = DocumentModel.copy(
          child, content: try insert(child.children, at: position - offset - 1, nodes: nodes))
        return result
      }
      offset += DocumentModel.nodeSize(child)
    }
    guard position == offset else { throw BundleFailure("粘贴间隙位置无效。") }
    return content + nodes
  }
  func fit() throws -> FittedDocumentEdit {
    var iterations = 0
    while unplaced.size > 0 {
      iterations += 1
      guard iterations < 100_000 else { throw BundleFailure("粘贴片段过于复杂。") }
      if let fit = try findFit() { try place(fit) } else if try !openMore() { try dropNode() }
    }
    let move = try moveInline()
    let placedSize = DocumentModel.size(placed) - depth - from.depth
    let target = try close(move.map { try DocumentModel.resolve(document, $0) } ?? to)
    var content = placed
    var openStart = from.depth
    var openEnd = target.depth
    while openStart > 0 && openEnd > 0 && content.count == 1 {
      content = content[0].children
      openStart -= 1
      openEnd -= 1
    }
    var slice = DocumentSlice(content: content, openStart: openStart, openEnd: openEnd)
    if move != nil {
      let gap = try DocumentModel.slice(document, from: to.position, to: end(to, to.depth))
      guard gap.openStart == 0 && gap.openEnd == 0 else { throw BundleFailure("粘贴尾部不是连续文本。") }
      slice.content = try insert(
        slice.content, at: placedSize + slice.openStart, nodes: gap.content)
    }
    let result = try DocumentModel.replace(
      document, from: from.position, to: target.position, with: slice)
    return FittedDocumentEdit(
      document: result, caret: from.position + (move == nil ? slice.size : placedSize),
      performedStep: move != nil || slice.size != 0 || from.position != to.position)
  }
}
