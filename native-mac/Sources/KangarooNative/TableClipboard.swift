import AppKit
import KangarooCore

extension NativeApp {
  @discardableResult func copyTableSelection(
    to pasteboard: NSPasteboard = .editorClipboard, cut: Bool = false
  ) -> Bool {
    guard let session = current, let selection = selectedTableCells else { return false }
    do {
      let table = try TableClipboard.crop(
        session.document.node(at: selection.path),
        rows: selection.rows.lowerBound..<selection.rows.upperBound + 1,
        columns: selection.columns.lowerBound..<selection.columns.upperBound + 1)
      let payload = try RichClipboard.capture(DocumentSlice(content: [table]), session: session, cut: cut).payload
      let data = try JSONEncoder().encode(payload)
      let v3Data = try payload.v3Data()
      let html = try? clipboardHTML(payload.slice, session: session)
      let plain = try TableClipboard.plainText(table)
      pasteboard.clearContents()
      pasteboard.setData(data, forType: Self.richClipboardType)
      pasteboard.setData(v3Data, forType: Self.v3SliceType)
      if let html { pasteboard.setString(html, forType: .html) }
      pasteboard.setString(plain, forType: .string)
      if cut { clearSelectedCells() }
      return true
    } catch {
      show(error)
      return true
    }
  }
  func clearSelectedCells() {
    guard let session = current, session.store.warning == nil, let selection = selectedTableCells
    else { return }
    do {
      let table = try TableClipboard.transformCells(
        session.document.node(at: selection.path), rows: selection.rows, columns: selection.columns
      ) { source in
        var cell = source
        cell["content"] = .array([.paragraph()])
        return cell
      }
      var document = session.document
      document.replace(at: selection.path, with: table)
      change(document, session: session, rerender: true)
    } catch { show(error) }
  }
  func beginTableTyping() -> BlockTextView? {
    guard let session = current, session.store.warning == nil, let selection = selectedTableCells,
      let context = selectedTableContext(), pendingComposition == nil
    else { return nil }
    do {
      let snapshot = InputComposition(
        session: session, original: session.document, selection: self.selection())
      let table = try TableClipboard.transformCells(
        context.grid.table, rows: selection.rows, columns: selection.columns
      ) { source in
        var cell = source
        cell["content"] = .array([.paragraph()])
        return cell
      }
      pendingComposition = snapshot
      session.document.replace(at: selection.path, with: table)
      render()
      restoreSelection(
        EditorSelection(
          path: selection.path + [context.cell.row, context.cell.childIndex, 0],
          range: NSRange(location: 0, length: 0)))
      return focused
    } catch {
      show(error)
      return nil
    }
  }
  func enterSelectedCell() {
    guard let context = selectedTableContext(),
      let text = textViews.first(where: {
        $0.nodePath.starts(with: context.path + [context.cell.row, context.cell.childIndex])
      })
    else { return }
    clearTableSelection()
    restoreSelection(EditorSelection(path: text.nodePath, range: NSRange(location: 0, length: 0)))
  }
  func markSelectedCells(_ name: String) {
    guard let session = current, session.store.warning == nil, let selection = selectedTableCells
    else { return }
    do {
      let table = session.document.node(at: selection.path)
      let grid = try TableGrid(table)
      let cells = grid.cells.filter {
        selection.rows.contains($0.row) && selection.columns.contains($0.column)
      }
      let doc = JSONValue.object(["type": .string("doc"), "content": .array(cells.map(\.node))])
      let formatted = try DocumentModel.toggleMark(
        doc, from: 0, to: DocumentModel.contentSize(doc), name: name)
      var result = table
      for (index, cell) in cells.enumerated() {
        result.replace(at: [cell.row, cell.childIndex], with: formatted.children[index])
      }
      var document = session.document
      document.replace(at: selection.path, with: result)
      change(document, session: session, rerender: true)
    } catch { show(error) }
  }
  @discardableResult func pasteTableSelection(from pasteboard: NSPasteboard) -> Bool {
    guard documentSelection == nil, selectedMediaPath == nil,
      let session = current, session.store.warning == nil,
      let context = selectedTableContext() ?? tableContext()
    else { return false }
    do {
      let payload = try clipboardPayload(pasteboard)
      var source: JSONValue
      var assets = session.stagedAssets
      var directories = session.stagedDirectories
      if let payload, payload.version == 1 {
        if payload.slice.content.count == 1, payload.slice.content[0].type == "table" {
          source = payload.slice.content[0]
        } else if selectedTableCells != nil {
          let fitted = try DocumentModel.replaceFitted(
            .emptyDocument, from: 0, to: DocumentModel.contentSize(.emptyDocument),
            with: payload.slice)
          source = TableEditing.create(rows: 1, columns: 1)
          source.replace(
            at: [0, 0],
            with: .object([
              "type": .string("tableCell"), "content": .array(fitted.document.children),
            ]))
        } else {
          return false
        }
        let transfer = try DocumentAssets.transplantTree(
          [source],
          snapshot: AssetTree(files: payload.assets ?? [:], directories: payload.directories ?? []),
          into: session.store.resourceRoot, staged: session.stagedTree,
          sameBundle: payload.sourceBundle == session.store.url.path)
        source = transfer.nodes[0]
        assets = transfer.staged.files
        directories = transfer.staged.directories
      } else if let text = pasteboard.ordinaryPasteText, !text.contains("\t") {
        guard selectedTableCells != nil else { return false }
        let slice = try DocumentModel.plainPaste(text, in: .emptyDocument, at: 1)
        source = TableEditing.create(rows: 1, columns: 1)
        source.replace(at: [0, 0], with: .object(["type": .string("tableCell"), "content": .array(slice.content)]))
      } else if let imported = try richPaste(pasteboard, session: session) {
        if imported.slice.content.count == 1, imported.slice.content[0].type == "table" {
          source = imported.slice.content[0]
        } else if selectedTableCells != nil {
          let fitted = try DocumentModel.replaceFitted(
            .emptyDocument, from: 0, to: DocumentModel.contentSize(.emptyDocument),
            with: imported.slice)
          source = TableEditing.create(rows: 1, columns: 1)
          source.replace(
            at: [0, 0],
            with: .object([
              "type": .string("tableCell"), "content": .array(fitted.document.children),
            ]))
        } else {
          return false
        }
        assets = imported.assets
        directories = imported.directories
      } else if selectedTableCells != nil,
        pasteboard.string(forType: .string)?.contains("\t") != true,
        let data = pasteboard.data(forType: .rtf),
        let attributed = NSAttributedString(rtf: data, documentAttributes: nil)
      {
        let slice = try RichText.importRTF(attributed)
        let fitted = try DocumentModel.replaceFitted(
          .emptyDocument, from: 0, to: DocumentModel.contentSize(.emptyDocument), with: slice)
        source = TableEditing.create(rows: 1, columns: 1)
        source.replace(
          at: [0, 0],
          with: .object(["type": .string("tableCell"), "content": .array(fitted.document.children)])
        )
      } else if let plain = pasteboard.string(forType: .string),
        selectedTableCells != nil || plain.contains("\t")
      {
        source = try TableClipboard.fromTSV(plain)
      } else {
        return false
      }
      if let selection = selectedTableCells {
        source = try TableClipboard.tile(
          source, rows: selection.rows.count, columns: selection.columns.count)
      }
      // Tiling must assign a separate identity to each pasted task/media instance.
      func renew(_ node: JSONValue) -> JSONValue {
        var result = node
        if MediaEditing.types.contains(node.type) || node.type == "taskItem" {
          result["attrs"]["id"] = .string(UUID().uuidString.lowercased())
        }
        if case .array = node["content"] { result["content"] = .array(node.children.map(renew)) }
        return result
      }
      source = renew(source)
      let grid = try TableGrid(source)
      let table = try TableClipboard.insert(
        source, into: context.grid.table, row: context.cell.row, column: context.cell.column,
        atDocumentStart: context.path == [0])
      var document = session.document
      document.replace(at: context.path, with: table)
      try DocumentModel.validate(document)
      let selection = TableCellSelection(
        path: context.path, rows: context.cell.row...context.cell.row + grid.rows - 1,
        columns: context.cell.column...context.cell.column + grid.columns - 1)
      change(
        document, session: session, rerender: true,
        afterSelection: EditorSelection(
          path: context.path, range: NSRange(location: 0, length: 0), tableCells: selection),
        assets: assets, directories: directories)
      return true
    } catch {
      show(error)
      return true
    }
  }
}
