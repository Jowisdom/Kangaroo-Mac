import AppKit

/// Use only path components supplied by macOS. Even a file icon lookup can
/// contact a disconnected volume. Use the shortest distinguishing folder.
struct WelcomeRecentItem {
  let url: URL
  let title: String
  let folder: String

  static func items(for urls: [URL]) -> [Self] {
    let names = urls.map { $0.deletingPathExtension().lastPathComponent }
    let parents = urls.map { Array($0.pathComponents.dropLast().dropFirst()) }
    return urls.indices.map { index in
      let matches = urls.indices.filter { $0 != index && names[$0].lowercased() == names[index].lowercased() }
      let parent = parents[index]
      var depth = 1
      while depth < parent.count && matches.contains(where: {
        parents[$0] != parent && parents[$0].suffix(depth) == parent.suffix(depth)
      }) { depth += 1 }
      var parts = Array(parent.suffix(depth))
      if parts.count > 3 { parts = [parts[0], "…", parts.last!] }
      let title = matches.contains(where: { parents[$0] == parent }) ? urls[index].lastPathComponent : names[index]
      return Self(url: urls[index], title: title, folder: parts.isEmpty ? "/" : parts.joined(separator: " / "))
    }
  }

  var kind: String {
    switch url.pathExtension.lowercased() {
    case "kangaroo": return "Kangaroo"
    case "textbundle": return "TextBundle"
    default: return "Markdown"
    }
  }
}

/// A row opens a document. The small trailing heading button clears history.
final class WelcomeRecentButton: ThemedButton {
  enum Status { case ready, checking, unavailable }
  let item: WelcomeRecentItem?
  private let typography: EditorTypography
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  var status = Status.ready {
    didSet {
      guard status != oldValue, let item else { return }
      updateDescription(item)
      needsDisplay = true
    }
  }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { isEnabled }
  override var intrinsicContentSize: NSSize { .zero }
  private var english: Bool { NativeLanguage.current == "en" }

  init(_ app: NativeApp, item: WelcomeRecentItem? = nil) {
    self.item = item
    typography = app.typography
    super.init(frame: .zero)
    isBordered = false
    setButtonType(.momentaryChange)
    target = app
    if let item {
      identifier = .init("welcome-recent")
      title = item.title
      action = #selector(NativeApp.resumeRecent(_:))
      updateDescription(item)
    } else {
      identifier = .init("welcome-clear-history")
      title = english ? "Clear History…" : "清除记录…"
      action = #selector(NativeApp.requestClearDocumentHistory)
      toolTip = english ? "Clear recent documents and closed tabs without deleting any files."
        : "清除最近文档和已关闭标签页的记录，保留所有文件。"
      setAccessibilityLabel(title)
      setAccessibilityHelp(toolTip)
    }
  }

  required init?(coder: NSCoder) { fatalError() }

  private var subtitle: String {
    switch status {
    case .ready: return item?.folder ?? ""
    case .checking: return english ? "Checking availability…" : "正在检查文件…"
    case .unavailable: return english ? "Unavailable · Retry or use ⌘O" : "暂时无法访问 · 点此重试或按 ⌘O"
    }
  }

  private func updateDescription(_ item: WelcomeRecentItem) {
    let help = status == .unavailable
      ? (english ? "Reconnect the drive and try again, or use ⌘O to locate the file."
        : "请重新连接磁盘后重试，或按 ⌘O 重新选择文件。")
      : (english ? "Press Return to open" : "按回车打开")
    let label = [item.url.lastPathComponent, item.folder, status == .ready ? "" : subtitle]
      .filter { !$0.isEmpty }.joined(separator: " · ")
    toolTip = item.url.path + (status == .unavailable ? "\n" + help : "")
    setAccessibilityLabel(label)
    setAccessibilityHelp(help + "\n" + item.url.path)
    if status == .unavailable && !NativeRuntime.checking {
      NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
        userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func keyDown(with event: NSEvent) {
    if let welcome = superview as? EditorWelcome, welcome.navigate(event, from: self) { return }
    super.keyDown(with: event)
  }

  private var secondaryFont: NSFont { typography.ui(12) }
  var clearWidth: CGFloat { ceil((title as NSString).size(withAttributes: [.font: secondaryFont]).width) + 18 }

  override func draw(_ dirtyRect: NSRect) {
    let active = hovered || showsKeyboardFocus || isHighlighted
    let surface = NativeTheme.color("editor-bg-start")
    let ink = NativeTheme.color("text")
    let accent = NativeTheme.readableInk(NativeTheme.color("accent-strong"), on: surface)
    let secondary = NativeTheme.readableInk(NativeTheme.color("text-soft"), on: surface)
    if active {
      accent.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    drawKeyboardFocus(radius: 8)
    func label(_ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat, width: CGFloat) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingMiddle
      string.draw(in: NSRect(x: x, y: y, width: max(0, width), height: ceil(font.ascender - font.descender) + 5),
        withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
    guard let item else {
      label(title, secondaryFont, active ? accent : secondary, x: 9,
        y: floor(bounds.midY - (secondaryFont.ascender - secondaryFont.descender) / 2), width: bounds.width - 16)
      return
    }
    let narrow = bounds.width < 390
    let font = typography.ui(14, bold: true)
    let symbol = status == .unavailable ? "exclamationmark.triangle" : (item.kind == "Kangaroo" ? "doc.richtext" : "doc.text")
    let tint = status == .unavailable ? NativeTheme.readableInk(.systemOrange, on: surface) : accent
    let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))?
      .withSymbolConfiguration(.init(paletteColors: [tint]))
    if let icon {
      let size = icon.size
      icon.draw(in: NSRect(x: floor(21 - size.width / 2), y: floor(bounds.midY - size.height / 2),
        width: size.width, height: size.height), from: .zero, operation: .sourceOver,
        fraction: 1, respectFlipped: true, hints: nil)
    }
    let trailing = showsKeyboardFocus ? "↩" : (active ? "→" : item.kind)
    let trailingSize = (trailing as NSString).size(withAttributes: [.font: secondaryFont])
    let showTrailing = !narrow || active
    let available = bounds.width - 41 - (showTrailing ? trailingSize.width + 26 : 8)
    label(narrow ? item.url.lastPathComponent : item.title, font, ink,
      x: 41, y: floor(bounds.midY - font.pointSize - 4), width: available)
    label(subtitle, secondaryFont, status == .ready ? secondary : tint,
      x: 41, y: bounds.midY + 2, width: available)
    if showTrailing {
      label(trailing, secondaryFont, active ? accent : secondary,
        x: bounds.maxX - trailingSize.width - 12, y: floor(bounds.midY - trailingSize.height / 2),
        width: trailingSize.width + 2)
    }
  }
}

extension NativeApp {
  @objc func resumeRecent(_ button: WelcomeRecentButton) {
    guard let url = button.item?.url, button.superview === editorWelcome,
      recentDocuments.pendingURL?.path != url.path else { return }
    openRecentDocument(at: url)
  }
}
