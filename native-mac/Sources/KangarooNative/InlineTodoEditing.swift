import AppKit
import KangarooCore

extension NativeApp {
  func configureInlineDate(_ text: BlockTextView, task: JSONValue, path: [Int]) {
    // Nested tasks install their own control first.
    guard text.inlineTaskPath == nil else { return }
    text.inlineTaskPath = path
    text.onInlineDate = { [weak self, weak text] offset in
      guard let self, let text else { return }
      self.openInlineTodoDate(in: text, triggerOffset: offset)
    }
    let raw = task["attrs"]["calendar"]
    let start = raw["startDate"].string
    guard !start.isEmpty else { return }
    let end = raw["endDate"].string
    let suffix = raw["allDay"].bool ? (end == start ? "" : "–" + end)
      : " " + raw["startTime"].string + "–" + (end == start ? "" : end + " ") + raw["endTime"].string
    let button = InlineTaskDateBadge("📅 " + start + suffix) { [weak text] in text?.onInlineDate?(nil) }
    let size = text.baseFont.pointSize * 0.8
    button.font = NSFont(name: "Menlo-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    button.setAccessibilityLabel(NativeLanguage.text("修改待办日期"))
    button.isEnabled = text.isEditable
    text.inlineDateButton = button
    text.addSubview(button)
  }

  func openInlineTodoDate(in text: BlockTextView, triggerOffset: Int?) {
    guard let session = current, text.isEditable, text.window === window,
      let path = text.inlineTaskPath, textViews.contains(where: { $0 === text }) else { return }
    var task = session.document.node(at: path)
    guard task.type == "taskItem" else { return }
    if task["attrs"]["id"].string.isEmpty {
      task["attrs"]["id"] = .string("task-" + UUID().uuidString.lowercased())
      var doc = session.document
      doc.replace(at: path, with: task)
      change(doc, session: session, rerender: false)
    }
    formatPopover?.close()
    let id = task["attrs"]["id"].string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty, DocumentTodo.entries(in: session.document).filter({ $0.id == id }).count == 1 else { return }
    let trigger = triggerOffset.flatMap { try? DocumentModel.position(in: session.document, path: text.nodePath, offset: $0) }
    guard triggerOffset == nil || trigger != nil else { return }
    let anchor: NSRect
    if trigger != nil {
      let caret = text.firstRect(forCharacterRange: text.selectedRange(), actualRange: nil)
      anchor = window.convertFromScreen(caret)
    } else if let badge = text.inlineDateButton { anchor = badge.convert(badge.bounds, to: nil) }
    else { return }
    let panel = InlineTodoDatePicker(owner: self, session: session, task: task, trigger: trigger, anchor: anchor)
    formatPopover = panel
    panel.show()
  }

  func applyInlineTodoDate(_ date: TodoDay?, taskID: String, trigger: Int?, session: Session, source: URL) throws {
    guard current === session, session.store.url == source else { return }
    let matches = DocumentTodo.entries(in: session.document).filter { $0.id == taskID }
    guard matches.count == 1, let entry = matches.first else { return }
    let original = session.document.node(at: entry.path)
    var schedule: JSONValue?
    if let date {
      if let previous = TodoSchedule(original["attrs"]["calendar"]), let start = TodoDay(previous.start), let end = TodoDay(previous.end) {
        guard let nextEnd = date.adding(days: end.ordinal - start.ordinal) else { throw BundleFailure("日期超出可安排的范围。") }
        var moved = previous.calendarAttributes(diaryOwned: original["attrs"]["calendar"]["diaryOwned"].bool)
        moved["startDate"] = .string(date.key)
        moved["endDate"] = .string(nextEnd.key)
        schedule = moved
      } else {
        schedule = .object(["startDate": .string(date.key), "endDate": .string(date.key), "allDay": .bool(true), "reminderMinutes": .null])
      }
    }
    if let trigger {
      let blocks = DocumentModel.textBlocks(in: session.document)
      guard let block = blocks.first(where: { $0.path.starts(with: entry.path) && trigger >= $0.start && trigger < $0.start + $0.length }),
        let slice = try? DocumentModel.slice(session.document, from: trigger, to: trigger+1),
        slice.content.count == 1, slice.content[0].type == "text", slice.content[0]["text"].string == "@",
        let text = textViews.first(where: { $0.nodePath == block.path }) else { return }
      window.makeFirstResponder(text)
      let range = NSRange(location: trigger-block.start, length: 1)
      // v3 commits the typing snapshot after 600 ms. Until then a quick
      // choice and its trigger are one edit.
      let joinsTrigger = lastTypingStep?.canJoin(session, path: block.path, replacing: range,
        now: ProcessInfo.processInfo.systemUptime, interval: 0.6) == true
      lastTypingStep = nil
      if joinsTrigger { session.undo.disableUndoRegistration() }
      text.insertText("", replacementRange: range)
      if joinsTrigger { session.undo.enableUndoRegistration() }
    }
    // The trigger deletion already captured the draft before the choice. Undo
    // must restore both the trigger and the old schedule in a single step.
    let groupedDraft = trigger != nil && session.isUntitled
    if groupedDraft { session.undo.disableUndoRegistration() }
    defer { if groupedDraft { session.undo.enableUndoRegistration() } }
    _ = try editTodoSchedule(WorkspaceTodo(url: source, entry: entry), schedule: schedule, title: nil, checked: nil)
  }
}

class InlineDateButton: PopoverActionButton {
  var ink = "text-muted"
  override func draw(_ dirtyRect: NSRect) {
    let focus = window?.firstResponder === self
    let rect = bounds.insetBy(dx: 1, dy: 1)
    if state == .on {
      NativeTheme.color("accent-strong").setFill()
      NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
    }
    if focus || hovered {
      let dark = NativeTheme.current.isDark
      if state != .on {
        NSGradient(starting: NativeTheme.color("accent").withAlphaComponent(dark ? 0.30 : 0.18),
          ending: NativeTheme.color("accent-strong").withAlphaComponent(dark ? 0.55 : 0.28))?.draw(in: rect, angle: 45)
      }
      let path = NSBezierPath(rect: rect)
      NativeTheme.color("accent").setStroke()
      path.lineWidth = 2
      path.stroke()
    }
    let titleColor = state == .on ? NativeTheme.contrastingInk(for: NativeTheme.color("accent-strong"))
      : focus || hovered ? NativeTheme.calendarSelectionInk : NativeTheme.color(ink)
    let string = NSAttributedString(string: title, attributes: [
      .font: font ?? .systemFont(ofSize: 14), .foregroundColor: titleColor])
    string.draw(at: .init(x: round((bounds.width-string.size().width)/2), y: round((bounds.height-string.size().height)/2)))
  }
}

final class InlineTaskDateBadge: InlineDateButton {
  private var label: NSAttributedString {
    let font = font ?? .systemFont(ofSize: 12.8)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.minimumLineHeight = font.pointSize * 1.3
    paragraph.maximumLineHeight = paragraph.minimumLineHeight
    let text = NSMutableAttributedString(string: title, attributes: [.font: font, .paragraphStyle: paragraph,
      .foregroundColor: NativeTheme.color("text-muted")])
    // Chromium fits the calendar glyph into one em. AppKit's automatic emoji
    // fallback has a larger advance and can wrap an otherwise single-line date.
    if let icon = NSFont(name: "AppleColorEmoji", size: (font.pointSize * 0.8).rounded()), title.hasPrefix("📅") {
      text.addAttribute(.font, value: icon, range: NSRange(location: 0, length: "📅".utf16.count))
    }
    return text
  }
  func labelSize(maxWidth: CGFloat) -> NSSize {
    let text = label
    let width = min(maxWidth, text.size().width + 12)
    let measured = text.boundingRect(with: .init(width: max(1,width-12), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin,.usesFontLeading])
    return .init(width: width, height: measured.height + 6)
  }
  override func draw(_ dirtyRect: NSRect) {
    if window?.firstResponder === self {
      NativeTheme.color("accent").setStroke()
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1,dy: 1), xRadius: 4,yRadius: 4)
      ring.lineWidth = 2
      ring.stroke()
    }
    label.draw(with: bounds.insetBy(dx: 6, dy: 3), options: [.usesLineFragmentOrigin,.usesFontLeading])
  }
}
