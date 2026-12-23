import AppKit
import KangarooCore

enum EditorAttachmentKind: CaseIterable {
  case file, folder
  var title: String { NativeLanguage.text(self == .file ? "新建文档" : "新建文件夹") }
  var defaultName: String { NativeLanguage.text(self == .file ? "未命名.txt" : "新建文件夹") }
}

extension NativeApp {
  func editorBlankMenu() -> NSMenu {
    let menu = NSMenu()
    for kind in EditorAttachmentKind.allCases {
      let symbol = kind == .file ? "doc.badge.plus" : "folder.badge.plus"
      let item = menu.addItem(withTitle: kind.title, action: #selector(createEditorAttachment(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = kind
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    menu.addItem(.separator())
    installPasteItems(in: menu)
    return menu
  }

  @objc func createEditorAttachment(_ sender: NSMenuItem) {
    guard let kind = sender.representedObject as? EditorAttachmentKind, let session = current,
      calendarWorkspace == nil, session.store.warning == nil, !session.store.isMarkdownFile,
      attachmentNameEditor == nil, window.attachedSheet == nil else { return }
    focused?.unmarkText()
    let root = session.store.url, document = session.document
    let caret = selection()
    // Resolve before the sheet's field takes first responder. Right-clicking
    // another row must never replace the selected text or change this position.
    guard let position = previewAssetPickerInsertion() else { return }
    let alert = NSAlert()
    alert.messageText = sender.title
    let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    name.stringValue = kind.defaultName
    name.setAccessibilityLabel(sender.title)
    name.usesSingleLineMode = true
    alert.accessoryView = name
    alert.addButton(withTitle: NativeLanguage.text("创建"))
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = name
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self else { return }
      self.editorScroll.showInsertionIndicator(nil)
      guard self.current === session, session.store.url == root, session.document == document else { return }
      guard response == .alertFirstButtonReturn else {
        self.restoreSelection(caret, reveal: false)
        return
      }
      let value = name.stringValue
      self.performAfterAutomaticSaves {
        guard self.current === session, session.store.url == root, session.document == document else { return }
        do {
          try self.insertNewAttachment(kind, name: value, session: session, position: position, caret: caret)
        } catch {
          self.restoreSelection(caret, reveal: false)
          self.show(error)
        }
      }
    }
    name.selectText(nil)
    if kind == .file {
      let stem = (name.stringValue as NSString).deletingPathExtension
      (name.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: stem.utf16.count))
    }
  }
}
