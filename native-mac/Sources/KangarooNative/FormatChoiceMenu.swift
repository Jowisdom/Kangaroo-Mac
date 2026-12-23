import AppKit
import KangarooCore

protocol FormatPanelPresentation: AnyObject {
  var contentViewController: NSViewController? { get }
  var contentSize: NSSize { get set }
  var isShown: Bool { get }
  func close()
}

extension NSPopover: FormatPanelPresentation {}

private final class HeadingChoiceButton: PopoverActionButton {
  override func draw(_ dirtyRect: NSRect) {
    let selected = state == .on
    let accent = NativeTheme.color("accent")
    if selected || hovered {
      (selected ? accent.withAlphaComponent(0.16) : NativeTheme.color("panel-hover")).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
    if window?.firstResponder === self {
      accent.setStroke()
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
      ring.lineWidth = 2
      ring.stroke()
    }
    let label = NSAttributedString(string: title, attributes: [.font: font ?? .systemFont(ofSize: 12),
      .foregroundColor: selected ? accent : NativeTheme.color("text")])
    label.draw(at: NSPoint(x: 11, y: (bounds.height - label.size().height) / 2))
    if selected {
      let mark = NSAttributedString(string: "✓", attributes: label.attributes(at: 0, effectiveRange: nil))
      mark.draw(at: NSPoint(x: bounds.width - mark.size().width - 11, y: (bounds.height - mark.size().height) / 2))
    }
  }
}

/// A menu inside the editor window keeps the insertion point active for pointer users.
final class FormatChoiceMenu: NSObject, FormatPanelPresentation {
  enum Kind { case heading, textColor, highlight }
  static let headingTitles = ["正文", "H1 一级标题", "H2 二级标题", "H3 三级标题", "H4 四级标题", "H5 五级标题", "H6 六级标题"]
  let kind: Kind
  private let choices: [(label: String, value: String)]
  weak var owner: NativeApp?
  weak var trigger: NSButton?
  private weak var session: Session?
  private let document: JSONValue
  private let savedSelection: EditorSelection?
  private let selectedIndex: Int?
  private let typingAttributes: [NSAttributedString.Key: Any]?
  private let keyboardOpened: Bool
  private let controller = NSViewController()
  private let scroll = NSScrollView()
  private let canvas = PaletteCanvas()
  private var monitor: Any?
  private(set) var rows: [PopoverActionButton] = []
  var contentViewController: NSViewController? { controller }
  var contentSize: NSSize {
    get { controller.view.frame.size }
    set { controller.view.setFrameSize(newValue) }
  }
  var isShown: Bool { controller.isViewLoaded && controller.view.superview != nil }

  init(owner: NativeApp, session: Session, trigger: NSButton, kind: Kind) {
    self.kind = kind
    switch kind {
    case .heading:
      choices = Self.headingTitles.map { ($0, "") }
    case .textColor:
      choices = [("红色", "#d94949"), ("橙色", "#d8791d"), ("黄色", "#b68a00"), ("绿色", "#32865b"),
        ("蓝色", "#2477c5"), ("紫色", "#7954b3"), ("粉色", "#c44e8a"), ("灰色", "#758293"), ("恢复默认颜色", "")]
    case .highlight:
      choices = [("黄色", "#e9bb32"), ("橙色", "#e87a48"), ("粉色", "#d85d8d"), ("紫色", "#9b70ce"),
        ("蓝色", "#50a4dc"), ("绿色", "#52ae79"), ("清除高亮", "")]
    }
    self.owner = owner
    self.session = session
    self.trigger = trigger
    document = session.document
    savedSelection = owner.selection()
    typingAttributes = owner.focused?.selectedRange().length == 0 ? owner.focused?.typingAttributes : nil
    if kind == .heading { selectedIndex = owner.selectedHeadingLevel() ?? 0 }
    else {
      let color = owner.selectedPaletteColor(highlight: kind == .highlight)
      selectedIndex = choices.firstIndex(where: { $0.value == color })
    }
    keyboardOpened = openedToolbarPanelWithKeyboard(trigger)
    super.init()
    let panel = toolbarPanelSurface()
    panel.setAccessibilityElement(true)
    panel.setAccessibilityRole(kind == .heading ? .menu : .group)
    panel.setAccessibilityLabel(kind == .heading ? "段落格式" : (kind == .highlight ? "文字高亮" : "文字颜色"))
    controller.view = panel
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.verticalScrollElasticity = .none
    scroll.documentView = canvas
    panel.addSubview(scroll)
    for (index, choice) in choices.enumerated() {
      let row: PopoverActionButton
      if kind == .heading {
        row = HeadingChoiceButton(NativeLanguage.text(choice.label)) { [weak self] in self?.choose(index) }
        row.font = .systemFont(ofSize: 12, weight: selectedIndex == index ? .bold : .regular)
        row.toolTip = NativeLanguage.current == "en"
          ? NativeLanguage.text(choice.label) + " (⌘\(index))"
          : "\(choice.label)（Cmd+\(index)）"
        row.setAccessibilityRole(.menuItem)
      } else {
        let colorButton = PaletteChoiceButton(choice.label) { [weak self] in self?.choose(index) }
        colorButton.color = RichText.color(choice.value)
        row = colorButton
        row.identifier = .init(choice.value)
        row.toolTip = NativeLanguage.text(choice.label)
        row.setAccessibilityLabel(NativeLanguage.text(choice.label))
      }
      row.state = selectedIndex == index ? .on : .off
      row.setAccessibilityValue(selectedIndex == index ? 1 : 0)
      rows.append(row)
      canvas.addSubview(row)
    }
    panel.setAccessibilityChildren(rows)
  }

  func show() {
    guard let owner, let host = owner.window.contentView else { return }
    host.addSubview(controller.view, positioned: .above, relativeTo: nil)
    position()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(position), name: NSWindow.didResizeNotification, object: owner.window)
    if let clip = trigger?.enclosingScrollView?.contentView {
      clip.postsBoundsChangedNotifications = true
      center.addObserver(self, selector: #selector(position), name: NSView.boundsDidChangeNotification, object: clip)
    }
    center.addObserver(self, selector: #selector(close), name: NSWindow.didResignKeyNotification, object: owner.window)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
      self?.handle(event) == true ? nil : event
    }
    if keyboardOpened { focus(kind == .heading ? selectedIndex ?? 0 : 0) }
  }

  @objc private func position() {
    guard let trigger, let host = controller.view.superview else { return }
    let anchor = host.convert(trigger.bounds, from: trigger)
    let desired = kind == .heading ? NSSize(width: 178, height: 262) : NSSize(width: 170, height: 126)
    let size = NSSize(width: min(desired.width, max(1, host.bounds.width - 16)), height: min(desired.height, max(1, host.bounds.height - 16)))
    let x = min(host.bounds.maxX - 8 - size.width, max(host.bounds.minX + 8, anchor.minX - 8 - size.width))
    let y = min(host.bounds.maxY - 8 - size.height, max(host.bounds.minY + 8, host.isFlipped ? anchor.minY : anchor.maxY - size.height))
    // Match the origin used by the clip view when the sidebar ends on a fractional pixel.
    let anchorFrame = NSRect(origin: NSPoint(x: x, y: y), size: size)
    let origin = host.backingAlignedRect(anchorFrame,
      options: [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest]).origin
    controller.view.frame = NSRect(origin: origin, size: size)
    scroll.frame = controller.view.bounds.insetBy(dx: 1, dy: 1)
    canvas.frame = NSRect(x: 0, y: 0, width: scroll.bounds.width, height: desired.height - 2)
    for (level, row) in rows.enumerated() {
      if kind == .heading {
        row.frame = NSRect(x: 6, y: CGFloat(6 + level * 36), width: max(1, canvas.bounds.width - 12), height: 32)
      } else if level == rows.count - 1 {
        row.frame = NSRect(x: 6, y: 86, width: max(1, canvas.bounds.width - 12), height: 32)
      } else {
        let stride = (canvas.bounds.width - 18 - 32) / 3
        row.frame = NSRect(x: 9 + CGFloat(level % 4) * stride, y: CGFloat(9 + level / 4 * 38), width: 32, height: 32)
      }
    }
  }
  func refreshValidity() {
    if isShown && (owner?.current !== session || session?.document != document) { close() }
  }
  @objc func close() {
    guard isShown else { return }
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    NotificationCenter.default.removeObserver(self)
    controller.view.removeFromSuperview()
    NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: self)
  }
  private func focus(_ level: Int) {
    let row = rows[level]
    owner?.window.makeFirstResponder(row)
    row.scrollToVisible(row.bounds)
  }
  private func choose(_ level: Int) {
    guard let owner, let session, owner.current === session, session.document == document else { close(); return }
    close()
    owner.restoreSelection(savedSelection, reveal: false)
    if let typingAttributes { owner.focused?.typingAttributes = typingAttributes }
    if kind == .heading {
      if level != selectedIndex { owner.setHeadingLevel(level) }
    } else {
      owner.setTextColor(choices[level].value, highlight: kind == .highlight)
    }
  }
  func handle(_ event: NSEvent) -> Bool {
    guard let owner, let trigger, event.window === owner.window else { close(); return false }
    if event.type != .keyDown {
      let point = controller.view.convert(event.locationInWindow, from: nil)
      if !controller.view.bounds.contains(point) && !trigger.bounds.contains(trigger.convert(event.locationInWindow, from: nil)) { close() }
      return false
    }
    if event.keyCode == 53 {
      close()
      if keyboardOpened { owner.window.makeFirstResponder(trigger) }
      else { owner.restoreSelection(savedSelection, reveal: false) }
      return true
    }
    guard let index = rows.firstIndex(where: { $0 === owner.window.firstResponder }) else {
      if event.keyCode == 48 {
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isShown, let view = self.owner?.window.firstResponder as? NSView,
            view !== self.trigger, !view.isDescendant(of: self.controller.view) else { return }
          self.close()
        }
      }
      return false
    }
    switch event.keyCode {
    case 48:
      let backwards = event.modifierFlags.contains(.shift)
      let next = index + (backwards ? -1 : 1)
      if rows.indices.contains(next) { focus(next) }
      else {
        close()
        if backwards { owner.window.makeFirstResponder(owner.todoPaneButton) }
        else { owner.window.makeFirstResponder(owner.currentTabButton) }
      }
    case 123...126:
      let step = event.keyCode >= 125 && kind != .heading ? 4 : 1
      let direction = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1
      focus((index + rows.count + step * direction) % rows.count)
    case 115: focus(0)
    case 119: focus(rows.count - 1)
    case 36, 76, 49: choose(index)
    default: return false
    }
    return true
  }
}
