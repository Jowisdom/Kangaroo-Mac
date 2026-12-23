import Foundation

extension DocumentModel {
  /// Applies the original table plugin's text-selection normalization. A short
  /// selection containing only adjacent cell boundaries collapses; a range
  /// ending at another cell's first text position selects the starting paragraph.
  /// Cell identity uses positions, so identical empty cells remain distinct.
  public static func normalizeTableTextSelection(_ document: JSONValue, anchor: Int, head: Int)
    throws -> (anchor: Int, head: Int)
  {
    let from = try resolve(document, min(anchor, head))
    let to = try resolve(document, max(anchor, head))
    guard from.position != to.position,
      isTextBlock(from.node(from.depth)), isTextBlock(to.node(to.depth))
    else { return (anchor, head) }
    func end(_ point: Resolved, _ depth: Int) -> Int {
      point.start(depth) + contentSize(point.node(depth))
    }
    func after(_ point: Resolved, _ depth: Int) -> Int {
      depth == point.depth + 1 ? point.position : end(point, depth) + 1
    }
    func before(_ point: Resolved, _ depth: Int) -> Int {
      depth == point.depth + 1 ? point.position : point.start(depth) - 1
    }
    if to.position - from.position <= 6 {
      var afterFrom = from.position
      var beforeTo = to.position
      var depth = from.depth
      while depth >= 0 {
        if after(from, depth + 1) < end(from, depth) { break }
        afterFrom += 1
        depth -= 1
      }
      var toDepth = to.depth
      while toDepth >= 0 {
        if before(to, toDepth + 1) > to.start(toDepth) { break }
        beforeTo -= 1
        toDepth -= 1
      }
      if afterFrom == beforeTo, depth >= 0,
        ["tableRow", "table"].contains(from.node(depth).type)
      {
        return (from.position, from.position)
      }
    }
    func cell(_ point: Resolved) -> Int? {
      point.frames.indices.reversed().first {
        ["tableCell", "tableHeader"].contains(point.node($0).type)
      }.map { point.start($0) }
    }
    if cell(from) != cell(to), to.parentOffset == 0 {
      return (from.start(from.depth), end(from, from.depth))
    }
    return (anchor, head)
  }
}
