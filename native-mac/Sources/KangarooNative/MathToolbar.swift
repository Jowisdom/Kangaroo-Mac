import AppKit
import KangarooCore

struct MathToolContext {
  let selection: DocumentSelection
  let inlineParent: DocumentModel.TextBlock?
  let inlineFormula: JSONValue?
  let blockRange: BlockEditing.SiblingRange?
  let blocks: ArraySlice<JSONValue>

  var inlineEnabled: Bool {
    guard let inlineParent else { return false }
    return selection.from != selection.to || inlineParent.node.type != "codeBlock"
  }
  var allFormulas: Bool { !blocks.isEmpty && blocks.allSatisfy { $0.type == "kangarooBlockMath" } }
  var emptyParagraph: Bool {
    selection.from == selection.to && blocks.count == 1 && blocks.first?.type == "paragraph"
      && blocks.first?.children.isEmpty == true
  }
  var blockEnabled: Bool {
    allFormulas || emptyParagraph || (blocks.allSatisfy { $0.type == "paragraph" } && blocks.contains { !$0.children.isEmpty })
  }
}

extension NativeApp {
  func mathToolContext() -> MathToolContext? {
    guard let session = current, formulaGap == nil else { return nil }
    let document = session.document
    guard let selection = selectedHeadCellContent() ?? activeDocumentRange() else { return nil }
    let entry = session.textBlocks.first {
      $0.start <= selection.from && selection.to <= $0.start + $0.length
    }
    var atom: JSONValue?
    if let entry, inlineMathSelected, selection.to == selection.from + 1 {
      var position = entry.start
      for child in entry.node.children {
        if position == selection.from && child.type == "kangarooInlineMath" { atom = child; break }
        position += DocumentModel.nodeSize(child)
      }
    }
    let range = try? BlockEditing.siblingRange(document, selection.from, selection.to)
    let blocks = range.map { document.node(at: $0.path).children[$0.from..<$0.to] } ?? []
    return MathToolContext(selection: selection, inlineParent: entry, inlineFormula: atom, blockRange: range, blocks: blocks)
  }

  @objc func toggleInlineMathTool() {
    defer { refreshFormatTools() }
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil, let context = mathToolContext(),
      context.inlineEnabled, let entry = context.inlineParent, entry.node.type != "codeBlock" else { return }
    let range = context.selection
    if range.from == range.to { insertInlineMath(); return }
    do {
      let content: [JSONValue]
      if let formula = context.inlineFormula {
        let source = formula["attrs"]["latex"].string
        content = source.isEmpty ? [] : [.text(source)]
      } else {
        let slice = try DocumentModel.slice(session.document, from: range.from, to: range.to)
        guard slice.content.allSatisfy({ $0.type == "text" }) else { return }
        let source = slice.content.map { $0["text"].string }.joined()
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !source.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else { return }
        content = [mathNode(source, block: false)]
      }
      let edit = try DocumentModel.replaceFitted(session.document, from: range.from, to: range.to, with: DocumentSlice(content: content))
      let result = EditorSelection(path: entry.path, range: NSRange(location: range.from - entry.start,
        length: content.reduce(0) { $0 + DocumentModel.nodeSize($1) }), inlineMathNode: context.inlineFormula == nil)
      change(edit.document, session: session, rerender: true, afterSelection: result)
    } catch { show(error) }
  }

  @objc func toggleBlockMathTool() {
    defer { refreshFormatTools() }
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil, let context = mathToolContext(),
      context.blockEnabled, let range = context.blockRange else { return }
    if context.emptyParagraph { insertBlockMath(); return }
    let path = range.path + [range.from]
    do {
      let start = try DocumentModel.position(in: session.document, path: path, offset: 0) - 1
      let removed = context.blocks.reduce(0) { $0 + DocumentModel.nodeSize($1) }
      let content: [JSONValue]
      if context.allFormulas {
        content = context.blocks.flatMap { $0["attrs"]["latex"].string.components(separatedBy: "\n").map(JSONValue.paragraph) }
      } else {
        guard context.blocks.allSatisfy({ $0.children.allSatisfy { $0.type == "text" } }) else { return }
        let source = context.blocks.map { $0.children.map { $0["text"].string }.joined() }.joined(separator: "\n")
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        content = [mathNode(source, block: true)]
      }
      let edit = try DocumentModel.replaceFitted(session.document, from: start, to: start + removed, with: DocumentSlice(content: content))
      let result: EditorSelection
      if context.allFormulas {
        let size = content.reduce(0) { $0 + DocumentModel.nodeSize($1) }
        result = EditorSelection(path: path, range: .init(location: 0, length: 0),
          documentRange: .init(anchor: start + 1, head: start + size - 1))
      } else if edit.document.node(at: path).type == "kangarooBlockMath" {
        result = EditorSelection(path: path, range: .init(location: 0, length: 0), mediaPath: path)
      } else {
        result = EditorSelection(path: path, range: .init(location: 0, length: 0),
          documentRange: .init(anchor: start, head: start + DocumentModel.nodeSize(edit.document.node(at: path))))
      }
      change(edit.document, session: session, rerender: true, afterSelection: result)
    } catch { show(error) }
  }

  private func mathNode(_ source: String, block: Bool) -> JSONValue {
    .object(["type": .string(block ? "kangarooBlockMath" : "kangarooInlineMath"),
      "attrs": .object(["latex": .string(source), "delimiter": .string("bracket")])])
  }
}


extension BlockTextView {
  func isInlineFormula(at offset: Int) -> Bool {
    guard let storage = textStorage, offset >= 0, offset < storage.length,
      storage.attribute(.attachment, at: offset, effectiveRange: nil) != nil,
      let data = storage.attribute(.sourceNode, at: offset, effectiveRange: nil) as? Data else { return false }
    return (try? JSONDecoder().decode(JSONValue.self, from: data))?.type == "kangarooInlineMath"
  }
}

extension NativeApp {
  func moveAtInlineFormula(_ text: BlockTextView, forward: Bool) -> Bool {
    guard !text.hasMarkedText(), documentSelection == nil else { return false }
    let range = text.selectedRange()
    if inlineMathSelected {
      restoreSelection(EditorSelection(path: text.nodePath, range: .init(location: forward ? NSMaxRange(range) : range.location, length: 0)))
      return true
    }
    let offset = range.location - (forward ? 0 : 1)
    guard range.length == 0, text.isInlineFormula(at: offset) else { return false }
    restoreSelection(EditorSelection(path: text.nodePath, range: .init(location: offset, length: 1), inlineMathNode: true))
    return true
  }
}
