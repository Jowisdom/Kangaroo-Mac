// Table keymap behavior follows prosemirror-tables and prosemirror-schema-list (MIT).
// See ThirdParty/ProseMirror-Tables-LICENSE and ThirdParty/ProseMirror-LICENSE.
import Foundation

extension TableStructureEditing {
  /// Matches the original table keymap, including selecting all text in the next cell.
  public static func tab(_ document: JSONValue, selection: JSONValue, backward: Bool, editable: Bool = true) throws -> Edit {
    let selected = Selection(selection)
    guard let context = try context(document, selected) else {
      return Edit(document: document, selection: selection, accepted: false)
    }
    if let next = try tabDestination(document, selected, context: context, backward: backward) {
      return try tabResult(document, next, accepted: true)
    }
    if backward {
      if editable, let lifted = try listFallback(document, selected, context: context, backward: true) { return lifted }
      return Edit(document: document, selection: selection, accepted: false)
    }
    if !editable { return Edit(document: document, selection: selection, accepted: false) }
    let added = try apply(document, selection: selection, action: "rowAfter")
    guard added.accepted else {
      return try listFallback(added.document, Selection(added.selection), context: context, backward: false) ?? added
    }
    let mapped = Selection(added.selection)
    if let context = try self.context(added.document, mapped),
      let next = try tabDestination(added.document, mapped, context: context, backward: false) {
      return try tabResult(added.document, next, accepted: true)
    }
    if let context = try self.context(added.document, mapped),
      let indented = try listFallback(added.document, mapped, context: context, backward: false) { return indented }
    return Edit(document: added.document, selection: added.selection, accepted: false)
  }
  static func listFallback(_ document: JSONValue, _ selection: Selection, context: Context, backward: Bool) throws -> Edit? {
    let resolved = try DocumentModel.resolve(document, context.start)
    guard let item = resolved.frames.reversed().first(where: { ["taskItem", "listItem"].contains($0.node.type) }) else { return nil }
    let tag = "_nativeTableTab_" + UUID().uuidString
    var tagged = document, table = context.grid.table
    table[tag] = .bool(true)
    tagged.replace(at: context.path, with: table)
    let anchor = selection.type == "cell" ? selection.head + 1 : selection.anchor
    let head = selection.type == "cell" ? selection.head + DocumentModel.nodeSize(context.head.node) - 1 : selection.head
    let edited = backward
      ? try BlockEditing.liftListItems(tagged, anchor: anchor, head: head, itemType: item.node.type)
      : try BlockEditing.sinkListItems(tagged, anchor: anchor, head: head, itemType: item.node.type)
    guard let lifted = edited else { return nil }
    func find(_ node: JSONValue, _ path: [Int]) -> [Int]? {
      if node[tag].bool { return path }
      for (index, child) in node.children.enumerated() { if let found = find(child, path + [index]) { return found } }
      return nil
    }
    guard let path = find(lifted.document, []) else { throw BundleFailure("表格缩进后的选区已失效。") }
    var result = lifted.document, object = result.node(at: path).object
    object.removeValue(forKey: tag)
    result.replace(at: path, with: .object(object))
    let delta = try DocumentModel.position(in: result, path: path, offset: 0) - context.start
    let mapped = selection.type == "text" ? Selection("text", lifted.anchor, lifted.head)
      : Selection(selection.type, selection.anchor + delta, selection.head + delta)
    return try tabResult(result, mapped, accepted: true)
  }
  static func tabDestination(_ document: JSONValue, _ selection: Selection, context: Context, backward: Bool) throws -> Selection? {
    let start = selection.type == "cell"
      && cellPosition(context, context.anchor) > cellPosition(context, context.head)
      ? context.anchor : context.head
    guard let index = context.grid.cells.firstIndex(where: { $0.row == start.row && $0.childIndex == start.childIndex }) else { return nil }
    let destination = index + (backward ? -1 : 1)
    guard context.grid.cells.indices.contains(destination) else { return nil }
    let cell = context.grid.cells[destination], position = cellPosition(context, cell)
    return between(document, position, position + DocumentModel.nodeSize(cell.node))
  }
  static func tabResult(_ document: JSONValue, _ selection: Selection, accepted: Bool) throws -> Edit {
    var result = selection
    if result.type == "text" {
      let normalized = try DocumentModel.normalizeTableTextSelection(document, anchor: result.anchor, head: result.head)
      result = Selection("text", normalized.anchor, normalized.head)
    }
    return Edit(document: document, selection: result.json, accepted: accepted)
  }
}
