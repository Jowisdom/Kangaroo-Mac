import AppKit
import KangarooCore

struct MarkdownInputUndo {
  let document: JSONValue
  let path: [Int]
  let offset: Int
  let rawSelection: EditorSelection
}

extension NativeApp {
  func pasteStructuredMarkdown(_ text: String, session: Session, selection: DocumentSelection) -> Bool {
    guard text.contains(where: { $0.isNewline }) || text.contains("!["), selectedMediaPath == nil,
      selectedTableContext() == nil, tableContext() == nil else { return false }
    let all = selection.from == 0 && selection.to == DocumentModel.contentSize(session.document)
    if !all {
      guard let start = session.textBlocks.first(where: {
        $0.start <= selection.from && selection.from <= $0.start + $0.length
      }), start.node.type != "codeBlock" else { return false }
    }
    guard let source = MarkdownPaste.source(text), let parsed = try? MarkdownImport.parse(source) else {
      return false
    }
    var blocks = parsed.children
    // File import adds a typing paragraph. Keep one only at the end of the note.
    if blocks.last?.type == "paragraph", blocks.last?.children.isEmpty == true { blocks.removeLast() }
    let structures = ["heading", "blockquote", "bulletList", "orderedList", "taskList", "table", "codeBlock"]
    guard blocks.contains(where: { block in
      structures.contains(block.type) || (block.type == "image" && text.contains("![")
        && RemoteMedia.address(block["attrs"]["src"].string) != nil)
    }) else { return false }
    let slice = DocumentSlice(content: blocks, openStart: blocks.first?.type == "paragraph" ? 1 : 0,
      openEnd: blocks.last?.type == "paragraph" ? 1 : 0)
    guard let edit = try? DocumentModel.replaceRange(session.document, from: selection.from,
      to: selection.to, with: slice) else { return false }
    var updated = edit.document
    var caret = edit.caret
    if caret == DocumentModel.contentSize(updated), updated.children.last?.type != "paragraph" {
      updated["content"] = .array(updated.children + [.paragraph()])
      caret += 1
    }
    change(updated, session: session, rerender: true, afterPosition: caret)
    return true
  }

  func completeImageInsertion(_ edit: FittedDocumentEdit, session: Session, before: EditorSelection? = nil) -> Bool {
    guard let result = MarkdownTyping.completedImage(in: edit.document, at: edit.caret) else { return false }
    change(result.document, session: session, rerender: true,
      afterSelection: EditorSelection(path: result.path, range: NSRange(location: result.offset, length: 0)),
      undoSelection: before)
    return true
  }

  func applyMarkdownShortcut(_ trigger: String, in text: BlockTextView) -> Bool {
    guard text.isEditable, !text.hasMarkedText(), documentSelection == nil,
      let session = current, session.store.warning == nil,
      textViews.contains(where: { $0 === text }), text.selectedRange().length == 0 else { return false }
    let caret = text.selectedRange()
    guard let edit = try? MarkdownTyping.apply(
      session.document, path: text.nodePath, offset: caret.location, inserting: trigger
    ) else { return false }
    let keepTypingStyle = edit.path == text.nodePath
      && edit.document.node(at: edit.path).type == session.document.node(at: text.nodePath).type
    let typingStyle = text.typingAttributes
    let literal: JSONValue?
    if trigger == "\n" {
      literal = session.document
    } else if let position = try? DocumentModel.position(in: session.document, path: text.nodePath, offset: caret.location) {
      let source = (typingStyle[.sourceNode] as? Data).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
      literal = try? DocumentModel.replaceText(session.document, from: position, to: position,
        text: trigger, marks: source?["marks"].array ?? [])
    } else {
      literal = nil
    }
    change(edit.document, session: session, rerender: true,
      afterSelection: EditorSelection(path: edit.path, range: NSRange(location: edit.offset, length: 0)),
      undoSelection: EditorSelection(path: text.nodePath, range: caret))
    if keepTypingStyle { focused?.typingAttributes = typingStyle }
    if let literal {
      let rawCaret = caret.location + (trigger == "\n" ? 0 : trigger.utf16.count)
      lastMarkdownInput = MarkdownInputUndo(document: literal, path: edit.path, offset: edit.offset,
        rawSelection: EditorSelection(path: text.nodePath, range: NSRange(location: rawCaret, length: 0)))
    }
    return true
  }

  func undoMarkdownInput(_ text: BlockTextView) -> Bool {
    guard let input = lastMarkdownInput, let session = current, text.isEditable,
      input.path == text.nodePath, text.selectedRange() == NSRange(location: input.offset, length: 0)
    else { return false }
    lastMarkdownInput = nil
    change(input.document, session: session, rerender: true, afterSelection: input.rawSelection)
    return true
  }

  func exitMarkdownCode(_ text: BlockTextView) -> Bool {
    guard let session = current, text.isEditable, let index = text.nodePath.last,
      session.document.node(at: text.nodePath).type == "codeBlock",
      text.selectedRange() == NSRange(location: text.string.utf16.count, length: 0),
      text.string.hasSuffix("\n\n") else { return false }
    let parentPath = Array(text.nodePath.dropLast())
    var parent = session.document.node(at: parentPath)
    var children = parent.children
    var code = children[index]
    let slice = text.attributedString().attributedSubstring(
      from: NSRange(location: 0, length: text.string.utf16.count - 2))
    code["content"] = .array(RichText.encode(slice, blockType: "codeBlock"))
    children[index] = code
    children.insert(.paragraph(), at: index + 1)
    parent["content"] = .array(children)
    var result = session.document
    if parentPath.isEmpty { result = parent } else { result.replace(at: parentPath, with: parent) }
    change(result, session: session, rerender: true,
      afterSelection: EditorSelection(path: parentPath + [index + 1], range: NSRange(location: 0, length: 0)))
    return true
  }
}
