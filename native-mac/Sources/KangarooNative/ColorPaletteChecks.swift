import AppKit
import KangarooCore

extension NativeApp {
  func colorPaletteChecks() throws {
    guard let session = current else { throw BundleFailure("Missing palette document") }
    let original = session.document, saved = selection()
    defer {
      formatPopover?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
      restoreSelection(saved)
    }
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Checks/Fixtures/ColorPalette.json")
    let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: fixture))
    for item in cases {
      let name = item["name"].string, before = item["before"], input = item["selection"]
      let highlight = name.hasPrefix("text-highlight")
      func check(_ value: Bool, _ detail: String) throws {
        if !value { throw BundleFailure("Palette \(name): \(detail)") }
      }
      session.document = before
      session.undo.removeAllActions()
      render()
      if input.type == "node" {
        let path = try TableStructureEditing.selectedNodePath(before, at: input["anchor"].int)
        if before.node(at: path).type == "kangarooInlineMath" {
          let parent = Array(path.dropLast())
          let start = try DocumentModel.position(in: before, path: parent, offset: 0)
          restoreSelection(.init(path: parent, range: .init(location: input["anchor"].int - start, length: 1), inlineMathNode: true))
        } else { selectMedia(path) }
      } else { restoreSelection(try editorSelection(input, in: before)) }
      guard let trigger = formatButtons[highlight ? "textHighlight" : "textColor"] else { throw BundleFailure("Missing palette trigger") }
      func open() throws -> FormatChoiceMenu {
        if highlight { showHighlights(trigger) } else { showTextColors(trigger) }
        guard let menu = formatPopover as? FormatChoiceMenu, menu.isShown else { throw BundleFailure("Missing " + name) }
        return menu
      }
      func pressed(_ menu: FormatChoiceMenu) -> JSONValue {
        guard let id = menu.rows.first(where: { $0.state == .on })?.identifier else { return .null }
        return .string(id.rawValue)
      }
      let menu = try open()
      try check(pressed(menu) == item["pressed"], "initial color \(pressed(menu))")
      try check(menu.contentSize == NSSize(width: 170, height: 126), "size")
      for (index, row) in menu.rows.enumerated() {
        let rect = menu.contentViewController!.view.convert(row.bounds, from: row)
        let reset = index == menu.rows.count - 1
        try check(abs(rect.minX - (reset ? 7 : 10 + CGFloat(index % 4) * 118 / 3)) < 0.1
          && rect.minY == (reset ? 87 : 10 + CGFloat(index / 4 * 38)) && abs(rect.width - (reset ? 156 : 32)) < 0.01
          && rect.height == 32, "geometry at \(index), \(rect)")
      }
      guard let row = menu.rows.first(where: { $0.identifier?.rawValue == item["action"].string }) else { throw BundleFailure(name) }
      row.performClick(nil)
      try check(!menu.isShown && session.document == item["after"], "document after choice")
      var actual = modelSelection()
      if inlineMathSelected, let range = activeDocumentRange() {
        actual = .object(["type": .string("node"), "anchor": .number(Decimal(range.from))])
      }
      try check(actual == item["result"], "selection after choice")
      let reopened = try open()
      try check(pressed(reopened) == item["reopened"], "reopened state \(pressed(reopened))")
      reopened.close()
      if item["typed"] != .null {
        focused?.insertText("Z", replacementRange: .init(location: NSNotFound, length: 0))
        try check(session.document == item["typed"], "typing after palette")
      }
    }
    print("PASS native color palettes: 32 v3 text/highlight document, selection, typing and grid comparisons.")
  }
}
