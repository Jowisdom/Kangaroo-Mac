import AppKit
import KangarooCore

extension NativeApp {
  @objc func insertCurrentDate() { insertDate(Date(), timeZone: .autoupdatingCurrent) }

  func insertDate(_ date: Date, timeZone: TimeZone) {
    guard let session = current, session.store.warning == nil else { return }
    focused?.unmarkText()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    guard let year = parts.year, let month = parts.month, let day = parts.day else { return }
    let value = String(format: "%d-%02d-%02d", year, month, day)
    if let text = focused, documentSelection == nil && selectedTableCells == nil {
      window.makeFirstResponder(text)
      text.insertText(value, replacementRange: text.selectedRange())
      return
    }
    if documentSelection != nil {
      _ = replaceDocumentSelection(with: value)
      return
    }
    guard let range = selectedHeadCellContent() ?? activeDocumentRange() else { return }
    do {
      let edit = try DocumentModel.replaceFitted(session.document, from: range.from, to: range.to,
        with: DocumentSlice(content: [.paragraph(value)]))
      let text = DocumentModel.textBlocks(in: edit.document).first {
        $0.start >= range.from && $0.node.children.first?["text"].string == value
      }
      let caret = text.map { EditorSelection(path: $0.path, range: .init(location: $0.length, length: 0)) }
      change(edit.document, session: session, rerender: true, afterSelection: caret)
    } catch { show(error) }
  }
}
