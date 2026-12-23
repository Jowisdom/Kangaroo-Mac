import AppKit
import KangarooCore

extension NativeApp {
  private func sourceNode(_ attributes: [NSAttributedString.Key: Any]) -> JSONValue {
    (attributes[.sourceNode] as? Data).flatMap {
      try? JSONDecoder().decode(JSONValue.self, from: $0)
    } ?? .text("")
  }

  private func setMark(_ node: inout JSONValue, name: String, enabled: Bool) {
    var marks = node["marks"].array
    if enabled {
      if !marks.contains(where: { $0.type == name }) {
        marks.append(.object(["type": .string(name)]))
      }
    } else {
      marks.removeAll { $0.type == name }
    }
    node["marks"] = .array(marks)
  }

  func mark(_ name: String) {
    focused?.unmarkText()
    defer { refreshFormatTools() }
    if selectedTableCells != nil {
      markSelectedCells(name)
      return
    }
    if let range = documentSelection, let session = current, session.store.warning == nil {
      do {
        let document = try DocumentModel.toggleMark(
          session.document, from: range.from, to: range.to, name: name)
        change(document, session: session, rerender: true)
      } catch { show(error) }
      return
    }
    guard let text = focused, text.isEditable, let session = current,
      session.document.node(at: text.nodePath).type != "codeBlock"
    else { return }
    let range = text.selectedRange()
    guard range.length > 0 else {
      var node = sourceNode(text.typingAttributes)
      setMark(&node, name: name, enabled: !node["marks"].array.contains(where: { $0.type == name }))
      text.typingAttributes = text.attributes(for: node)
      window.makeFirstResponder(text)
      return
    }
    guard let storage = text.textStorage else { return }
    let original = storage.attributedSubstring(from: range)
    let fullRange = NSRange(location: 0, length: original.length)
    var allMarked = true
    original.enumerateAttributes(in: fullRange) { attributes, _, _ in
      if attributes[.attachment] == nil
        && !sourceNode(attributes)["marks"].array.contains(where: { $0.type == name })
      {
        allMarked = false
      }
    }
    let edited = NSMutableAttributedString(attributedString: original)
    original.enumerateAttributes(in: fullRange) { attributes, run, _ in
      guard attributes[.attachment] == nil else { return }
      var node = sourceNode(attributes)
      setMark(&node, name: name, enabled: !allMarked)
      edited.setAttributes(text.attributes(for: node), range: run)
    }
    pendingTypingSelection = EditorSelection(path: text.nodePath, range: range)
    storage.replaceCharacters(in: range, with: edited)
    textDidChange(Notification(name: NSText.didChangeNotification, object: text))
    window.makeFirstResponder(text)
    text.setSelectedRange(range)
  }

  @objc func bold() { mark("bold") }
  @objc func italic() { mark("italic") }
  @objc func underline() { mark("underline") }
  @objc func strike() { mark("strike") }

  @objc func heading() {
    let node = current?.document.node(at: focused?.nodePath ?? []) ?? .null
    setHeadingLevel(node.type == "heading" ? 0 : 1)
  }
}
