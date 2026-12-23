import AppKit
import KangarooCore

extension NativeApp {
  /// Disjoint ranges keep rectangular table formatting out of unselected cells.
  func formattingRanges() -> [DocumentSelection] {
    guard let session = current else { return [] }
    if let cells = selectedTableCells {
      guard let grid = try? TableGrid(session.document.node(at: cells.path)) else { return [] }
      return grid.cells.filter {
        cells.rows.contains($0.row) && cells.columns.contains($0.column)
      }.compactMap { cell in
        let path = cells.path + [cell.row, cell.childIndex]
        guard let start = try? DocumentModel.position(in: session.document, path: path, offset: 0)
        else { return nil }
        return DocumentSelection(anchor: start, head: start + DocumentModel.contentSize(cell.node))
      }
    }
    return activeDocumentRange().map { [$0] } ?? []
  }

  func setFormatMark(_ name: String, attributes: JSONValue?) {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil, selectedMediaPath == nil else {
      return
    }
    let ranges = formattingRanges()
    if selectedTableCells == nil, documentSelection == nil, let text = focused,
      text.selectedRange().length == 0
    {
      guard session.document.node(at: text.nodePath).type != "codeBlock" else { return }
      let node =
        (text.typingAttributes[.sourceNode] as? Data).flatMap {
          try? JSONDecoder().decode(JSONValue.self, from: $0)
        } ?? .text("")
      text.typingAttributes = text.attributes(for: DocumentModel.settingMark(node, name: name, attributes: attributes))
      window.makeFirstResponder(text)
      refreshFormatTools()
      return
    }
    do {
      var document = session.document
      for range in ranges {
        document = try DocumentModel.setMark(
          document, from: range.from, to: range.to,
          name: name, attributes: attributes)
      }
      change(document, session: session, rerender: true)
      refreshFormatTools()
    } catch { show(error) }
  }

  func setTextColor(_ color: String, highlight: Bool = false) {
    guard color.isEmpty || RichText.color(color) != nil else { return }
    setFormatMark(
      highlight ? "textHighlight" : "textColor",
      attributes: color.isEmpty ? nil : .object(["color": .string(color.lowercased())]))
  }

  /// Text-block order is unchanged when a list item is lifted; ordinals map the
  /// selection across the structural edit without inventing IDs in user files.
  func setHeadingLevel(_ level: Int) {
    focused?.unmarkText()
    guard (0...6).contains(level), let session = current, session.store.warning == nil else {
      return
    }
    let original = session.document
    let entries = DocumentModel.textBlocks(in: original)
    let ranges = formattingRanges()
    if let task = headingTaskContext(in: original) {
      var updated = original
      var item = original.node(at: task)
      let before = selection()
      item["attrs"]["headingLevel"] = .number(Decimal(level))
      updated.replace(at: task, with: item)
      if updated != original && updated.children.last?.type != "paragraph" {
        updated["content"] = .array(updated.children + [.paragraph()])
      }
      change(updated, session: session, rerender: true, afterSelection: before, undoSelection: before)
      return
    }
    let indices = entries.indices.filter { index in
      let entry = entries[index]
      return ranges.contains { range in
        range.from == range.to
          ? entry.start <= range.from && range.to <= entry.start + entry.length
          : entry.start < range.to && entry.start + entry.length >= range.from
      }
    }
    guard !indices.isEmpty else { return }
    let before = selection()
    func mappedPosition(_ position: Int, in document: JSONValue) -> Int {
      let updated = DocumentModel.textBlocks(in: document)
      guard
        let index = entries.indices.min(by: {
          max(entries[$0].start - position, position - entries[$0].start - entries[$0].length, 0)
            < max(
              entries[$1].start - position, position - entries[$1].start - entries[$1].length, 0)
        }), updated.indices.contains(index)
      else { return position }
      return updated[index].start
        + min(updated[index].length, max(0, position - entries[index].start))
    }
    do {
      var document = original
      for index in indices.reversed() {
        var path = DocumentModel.textBlocks(in: document)[index].path
        var parentPath = Array(path.dropLast())
        var parent = document.node(at: parentPath)
        if parent.type == "taskItem", path.last == 0 {
          continue
        }
        while level > 0, parent.type == "listItem", path.last == 0 {
          guard let edit = ListEditing.lift(document, itemPath: parentPath) else {
            throw BundleFailure("此列表结构暂不能转换为标题；原文档保持不变。")
          }
          document = edit.document
          path = edit.focusPath
          parentPath = Array(path.dropLast())
          parent = document.node(at: parentPath)
        }
        var node = document.node(at: path)
        if level == 0 && ["paragraph", "codeBlock"].contains(node.type) { continue }
        if node.type == "codeBlock" {
          var content: [JSONValue] = []
          for child in node.children {
            let lines = child["text"].string.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
              if index > 0 { content.append(.object(["type": .string("hardBreak")])) }
              if !line.isEmpty { content.append(.text(line)) }
            }
          }
          node = .object(["type": .string("heading"), "content": .array(content)])
        }
        node["type"] = .string(level == 0 ? "paragraph" : "heading")
        var attrs = node["attrs"].object
        if level == 0 {
          attrs.removeValue(forKey: "level")
        } else {
          attrs["level"] = .number(Decimal(level))
        }
        if !attrs.isEmpty {
          node["attrs"] = .object(attrs)
        } else {
          var object = node.object
          object.removeValue(forKey: "attrs")
          node = .object(object)
        }
        document.replace(at: path, with: node)
      }
      if document != original, document.children.last?.type != "paragraph" {
        document["content"] = .array(document.children + [.paragraph()])
      }
      var after = before
      if let range = before?.documentRange {
        after?.documentRange = DocumentSelection(
          anchor: mappedPosition(range.anchor, in: document),
          head: mappedPosition(range.head, in: document))
      } else if before?.tableCells == nil, let path = before?.path,
        let index = entries.firstIndex(where: { $0.path == path })
      {
        after?.path = DocumentModel.textBlocks(in: document)[index].path
      }
      change(
        document, session: session, rerender: true, afterSelection: after, undoSelection: before)
      refreshFormatTools()
    } catch { show(error) }
  }

  private func headingTaskContext(in document: JSONValue) -> [Int]? {
    guard let position = activeDocumentRange()?.from,
      var path = try? TableStructureEditing.selectedNodePath(document, at: position) else { return nil }
    while !path.isEmpty {
      path.removeLast()
      if document.node(at: path).type == "taskItem" { return path }
    }
    return nil
  }

  func selectedHeadingLevel() -> Int? {
    guard let session = current else { return nil }
    let ranges = formattingRanges()
    guard !ranges.isEmpty else { return nil }
    if let task = headingTaskContext(in: session.document) {
      return session.document.node(at: task)["attrs"]["headingLevel"].int
    }
    let levels = session.textBlocks.compactMap { entry -> Int? in
      guard ranges.contains(where: { range in
          range.from == range.to
            ? entry.start <= range.from && range.to <= entry.start + entry.length
            : entry.start < range.to && entry.start + entry.length >= range.from
        })
      else { return nil }
      let parent = session.document.node(at: Array(entry.path.dropLast()))
      if parent.type == "taskItem", entry.path.last == 0 {
        return parent["attrs"]["headingLevel"].int
      }
      return entry.node.type == "heading" ? entry.node["attrs"]["level"].int : 0
    }
    guard let first = levels.first, levels.allSatisfy({ $0 == first }) else { return nil }
    return first
  }

  /// Text samples for mixed-state toolbar indications. Code and atomic nodes are
  /// excluded because character formatting does not rewrite them.
  func selectedFormatNodes(includeInlineAtoms: Bool = false) -> [JSONValue] {
    guard let session = current, selectedMediaPath == nil else { return [] }
    if selectedTableCells == nil, documentSelection == nil, formulaGap == nil, let text = focused
    {
      let block = session.document.node(at: text.nodePath)
      if block.type == "codeBlock" { return [] }
      let range = text.selectedRange()
      if range.length > 0 {
        var offset = 0
        return block.children.filter { node in
          let end = offset + DocumentModel.nodeSize(node)
          defer { offset = end }
          return (node.type == "text" || includeInlineAtoms)
            && offset < NSMaxRange(range) && end > range.location
        }
      }
      return [
        (text.typingAttributes[.sourceNode] as? Data).flatMap {
          try? JSONDecoder().decode(JSONValue.self, from: $0)
        } ?? .text("")
      ]
    }
    let ranges = formattingRanges()
    guard !ranges.isEmpty else { return [] }
    var result: [JSONValue] = []
    for entry in session.textBlocks where entry.node.type != "codeBlock"
    {
      var start = entry.start
      for node in entry.node.children {
        let end = start + DocumentModel.nodeSize(node)
        if node.type == "text" || includeInlineAtoms, ranges.contains(where: { start < $0.to && end > $0.from }) {
          result.append(node)
        }
        start = end
      }
    }
    return result
  }
  func selectedPaletteColor(highlight: Bool, samples: [JSONValue]? = nil) -> String {
    let mark = highlight ? "textHighlight" : "textColor"
    func color(_ node: JSONValue) -> String? {
      node["marks"].array.first(where: { $0.type == mark })?["attrs"]["color"].string
    }
    for sample in samples ?? selectedFormatNodes(includeInlineAtoms: true) {
      if let value = color(sample) { return value }
    }
    guard let text = focused, selectedMediaPath == nil, selectedTableCells == nil, documentSelection == nil,
      text.selectedRange().length == 0, let block = current?.document.node(at: text.nodePath), block.type != "codeBlock" else { return "" }
    let offset = max(1, text.selectedRange().location)
    var end = 0
    for node in block.children {
      end += DocumentModel.nodeSize(node)
      if offset <= end { return color(node) ?? "" }
    }
    return ""
  }
  func formatState(_ name: String) -> NSControl.StateValue {
    let nodes = selectedFormatNodes()
    let count = nodes.filter { $0["marks"].array.contains { $0.type == name } }.count
    return count == 0 ? .off : count == nodes.count ? .on : .mixed
  }
}
