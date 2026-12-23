import AppKit

final class ScheduleDayField: NSView, NSTextFieldDelegate {
  let field = ToolbarLinkField()
  let choose = BorderlessButton()
  private(set) var popover: NSPopover?
  private let segments = [NSRange(location: 0, length: 4), NSRange(location: 5, length: 2), NSRange(location: 8, length: 2)]
  private static let emptyMask = "yyyy-mm-dd"
  private var digits = ""
  var dateValue: String { field.stringValue == Self.emptyMask ? "" : field.stringValue }
  private func segmented(_ value: String) -> Bool {
    value.range(of: #"^(?:[0-9]{4}|yyyy)-(?:[0-9]{2}|mm)-(?:[0-9]{2}|dd)$"#, options: .regularExpression) != nil
  }
  func controlTextDidEndEditing(_ notification: Notification) {
    if field.stringValue == Self.emptyMask { field.stringValue = "" }
    digits = ""
  }
  private var fieldEditor: NSTextView? { field.currentEditor() as? NSTextView }
  func selectSegment(backwards: Bool) {
    digits = ""
    guard let editor = fieldEditor else { return }
    if editor.string.isEmpty { editor.string = Self.emptyMask }
    guard segmented(editor.string) else { return }
    editor.setSelectedRange(backwards ? segments[2] : segments[0])
  }
  func moveSegment(backwards: Bool) -> Bool {
    guard let editor = fieldEditor, segmented(editor.string) else { return false }
    let index = segments.firstIndex { NSLocationInRange(editor.selectedRange().location, $0) } ?? (backwards ? 0 : 2)
    let next = index + (backwards ? -1 : 1)
    guard segments.indices.contains(next) else { return false }
    digits = ""
    editor.setSelectedRange(segments[next])
    return true
  }
  func editSegment(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection([.command,.option,.control]).isEmpty,
      let editor = fieldEditor else { return false }
    if editor.string.isEmpty && event.characters.flatMap(Int.init) != nil { selectSegment(backwards: false) }
    guard segmented(editor.string), let index = segments.firstIndex(of: editor.selectedRange()) else { return false }
    let range = segments[index]
    if event.keyCode == 51 || event.keyCode == 117 {
      digits = ""
      editor.string = (editor.string as NSString).replacingCharacters(in: range, with: (Self.emptyMask as NSString).substring(with: range))
      editor.setSelectedRange(range)
      return true
    }
    let defaults = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    let current = Int((editor.string as NSString).substring(with: range)) ?? [defaults.year!,defaults.month!,defaults.day!][index]
    let minimum = index == 0 ? 0 : 1, maximum = [9999,12,31][index]
    let value: Int
    if event.keyCode == 126 || event.keyCode == 125 {
      digits = ""
      let next = current + (event.keyCode == 126 ? 1 : -1)
      value = next > maximum ? minimum : next < minimum ? maximum : next
    } else {
      guard let key = event.characters, key.utf8.count == 1, let digit = Int(key) else { digits = ""; return false }
      digits += String(digit)
      if digits.count > range.length || Int(digits)! > maximum { digits = String(digit) }
      value = max(minimum, Int(digits)!)
    }
    var text = (editor.string as NSString).replacingCharacters(in: range, with: String(format: "%0*d",range.length,value))
    let parts = text.split(separator: "-").compactMap { Int($0) }
    if parts.count == 3 {
      var day = parts[2]
      while day > 28 && !TodoSchedule.validDate(text) {
        day -= 1
        text = String(format: "%04d-%02d-%02d",parts[0],parts[1],day)
      }
    }
    field.stringValue = text
    editor.string = text
    if digits.count == range.length {
      digits = ""
      editor.setSelectedRange(segments[index == 0 ? 0 : min(index + 1, 2)])
    } else { editor.setSelectedRange(range) }
    return true
  }
  init(_ label: String) {
    super.init(frame: .zero)
    field.delegate = self
    field.setAccessibilityLabel(label)
    addSubview(field)
    choose.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: label)
    choose.isBordered = false
    choose.setAccessibilityLabel(NativeLanguage.current == "en" ? "Choose " + NativeLanguage.text(label) : "选择" + label)
    choose.target = self
    choose.action = #selector(pick)
    addSubview(choose)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    field.frame = bounds
    choose.frame = NSRect(x: bounds.maxX - 32, y: 2, width: 30, height: bounds.height - 4)
  }
  private static func formatter() -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }
  @objc private func pick() {
    let picker = NSDatePicker()
    picker.datePickerStyle = .clockAndCalendar
    picker.datePickerElements = [.yearMonthDay]
    picker.dateValue = Self.formatter().date(from: field.stringValue) ?? Date()
    picker.target = self
    picker.action = #selector(picked(_:))
    picker.sizeToFit()
    let controller = NSViewController()
    controller.view = picker
    let panel = NSPopover()
    panel.behavior = .transient
    panel.contentViewController = controller
    panel.contentSize = picker.frame.size
    popover = panel
    panel.show(relativeTo: choose.bounds, of: choose, preferredEdge: .minY)
  }
  @objc private func picked(_ sender: NSDatePicker) {
    field.stringValue = Self.formatter().string(from: sender.dateValue)
    popover?.close()
  }
}

final class ScheduleReminderMenu: NSPopUpButton {
  override func draw(_ dirtyRect: NSRect) {
    let bg = NativeTheme.color("editor-bg-start")
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
    (bg.blended(withFraction: 0.08, of: NativeTheme.color("accent")) ?? bg).setFill()
    path.fill()
    NativeTheme.color("button-border").setStroke()
    path.stroke()
    let ink = NativeTheme.color("text")
    let caption = NSAttributedString(string: titleOfSelectedItem ?? "", attributes: [
      .font: NSFont.systemFont(ofSize: 14), .foregroundColor: ink])
    caption.draw(at: .init(x: 11, y: floor((bounds.height - caption.size().height) / 2)))
    let chevron = NSBezierPath()
    let x = bounds.width - 14, y = bounds.midY
    chevron.move(to: .init(x: x - 4, y: y + 2))
    chevron.line(to: .init(x: x, y: y - 2))
    chevron.line(to: .init(x: x + 4, y: y + 2))
    ink.setStroke()
    chevron.stroke()
  }
}

final class ScheduleSwatch: ThemedButton {
  let hex: String
  init(_ hex: String) {
    self.hex = hex
    super.init(frame: .zero)
    isBordered = false
    setAccessibilityLabel(hex)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    defer { drawKeyboardFocus(radius: 7) }
    let box = bounds.insetBy(dx: 6, dy: 6)
    let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
    RichText.color(hex)?.setFill()
    path.fill()
    if state == .on {
      RichText.color(hex)?.setStroke()
      let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
      outline.lineWidth = 2
      outline.stroke()
    }
  }
}

final class ScheduleColorWell: NSColorWell {
  var usesCustomColor = true { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
    if usesCustomColor {
      color.withAlphaComponent(0.18).setFill()
      outline.fill()
      color.setStroke()
      outline.lineWidth = 2
    } else {
      NativeTheme.color("button-border").setStroke()
      outline.setLineDash([3, 2], count: 2, phase: 0)
    }
    outline.stroke()
    let plus = NSBezierPath()
    plus.move(to: .init(x: bounds.midX - 5, y: bounds.midY))
    plus.line(to: .init(x: bounds.midX + 5, y: bounds.midY))
    plus.move(to: .init(x: bounds.midX, y: bounds.midY - 5))
    plus.line(to: .init(x: bounds.midX, y: bounds.midY + 5))
    (usesCustomColor ? color : NativeTheme.color("text-soft")).setStroke()
    plus.lineWidth = 1.5
    plus.stroke()
  }
}
