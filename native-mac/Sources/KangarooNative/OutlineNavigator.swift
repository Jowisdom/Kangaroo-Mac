import AppKit
import KangarooCore

struct OutlineHeading: Hashable {
  let path: [Int]
  let level: Int
  let title: String

  static func collect(in document: JSONValue) -> [Self] {
    var headings: [Self] = []
    func visit(_ node: JSONValue, at path: [Int], taskLevel: Int = 0) {
      if node.type == "heading" || taskLevel > 0 {
        headings.append(Self(path: path, level: max(1, min(6, taskLevel > 0 ? taskLevel : node["attrs"]["level"].int)),
          title: DocumentModel.plainText(node.children).trimmingCharacters(in: .whitespacesAndNewlines)))
      }
      if ["heading", "paragraph", "codeBlock"].contains(node.type) { return }
      let headingLevel = node.type == "taskItem" ? node["attrs"]["headingLevel"].int : 0
      for (index, child) in node.children.enumerated() {
        visit(child, at: path + [index], taskLevel: index == 0 ? headingLevel : 0)
      }
    }
    visit(document, at: [])
    return headings
  }
}

struct OutlineAppearance: Equatable, Codable {
  var opacity = 82
  var height = 100
  var lineLength = 100
  static let preference = "native.outline.appearance.v1"

  static func load(from preferences: UserDefaults = NativeRuntime.preferences) -> Self {
    guard let data = preferences.data(forKey: preference),
      let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    return Self(opacity: min(100, max(0, value.opacity)), height: min(100, max(25, value.height)),
      lineLength: min(200, max(50, value.lineLength)))
  }
}

extension NativeApp {
  func installOutline(in center: NSView) {
    outline.onJump = { [weak self] heading in self?.jumpToOutlineHeading(heading) }
    outline.onDismiss = { [weak self] in
      guard let self else { return }
      self.window.makeFirstResponder(self.focused ?? self.textViews.first)
    }
    window.acceptsMouseMovedEvents = true
    outline.translatesAutoresizingMaskIntoConstraints = false
    center.addSubview(outline, positioned: .above, relativeTo: nil)
    let trailing = outline.trailingAnchor.constraint(equalTo: editorScroll.trailingAnchor,
      constant: -editorScroll.viewportTrailingInset)
    NSLayoutConstraint.activate([
      outline.leadingAnchor.constraint(equalTo: editorScroll.leadingAnchor),
      trailing,
      outline.topAnchor.constraint(equalTo: editorScroll.topAnchor),
      outline.bottomAnchor.constraint(equalTo: editorScroll.bottomAnchor),
    ])
    // Overlay scrollers can temporarily cover the content viewport.
    editorScroll.onViewportTiled = { [weak scroll = editorScroll, weak trailing] in
      guard let scroll, let trailing else { return }
      let constant = -scroll.viewportTrailingInset
      if trailing.constant != constant { trailing.constant = constant }
    }
    editorScroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(outlineViewportChanged),
      name: NSView.boundsDidChangeNotification, object: editorScroll.contentView)
  }

  func updateOutline() {
    outlineUpdate?.cancel()
    outlineUpdate = nil
    let headings = current.map { OutlineHeading.collect(in: $0.document) } ?? []
    outline.update(headings, documentID: current?.tabID)
    updateOutlineAnchors()
    outline.themeChanged()
    syncOutlineToCaret()
  }

  func updateOutlineAnchors() {
    let byPath = Dictionary(textViews.map { ($0.nodePath, $0) }, uniquingKeysWith: { first, _ in first })
    outlineAnchors = outline.headings.compactMap { heading in byPath[heading.path].map { (heading.path, $0) } }
  }

  func scheduleOutlineUpdate() {
    outlineUpdate?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.updateOutline() }
    outlineUpdate = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  func syncOutlineToCaret() {
    guard current != nil else { return }
    let path = focused?.nodePath ?? current?.editorSelection?.path ?? [0]
    let heading = outline.headings.last { !path.lexicographicallyPrecedes($0.path) }
    outline.highlight(heading?.path)
  }

  @objc private func outlineViewportChanged() {
    if !rebuilding && !updatingPages { editorPage.trimVisibleBottom(editorScroll.contentView.bounds.maxY) }
    scheduleViewportRefresh()
    guard !rebuilding, !outline.headings.isEmpty, ProcessInfo.processInfo.systemUptime >= outlineIgnoreScrollUntil,
      abs(outlineViewportY - editorScroll.contentView.bounds.minY) > 0.5 else { return }
    outlineViewportY = editorScroll.contentView.bounds.minY
    guard outlineScrollUpdate == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.outlineScrollUpdate = nil
      self.syncOutlineToViewport()
    }
    outlineScrollUpdate = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
  }

  private func syncOutlineToViewport() {
    guard ProcessInfo.processInfo.systemUptime >= outlineIgnoreScrollUntil, let canvas = editorScroll.documentView,
      let first = outline.headings.first else { return }
    let visible = editorScroll.contentView.bounds
    let threshold = visible.minY + min(80, visible.height / 3)
    let active = outlineAnchors.last { _, text in text.convert(text.bounds, to: canvas).minY <= threshold }
    if !paragraphPages.isEmpty, let top = textViews.last(where: { $0.convert($0.bounds, to: canvas).minY <= threshold }) {
      let heading = outline.headings.last { !top.nodePath.lexicographicallyPrecedes($0.path) }
      outline.highlight(heading?.path ?? first.path)
    } else { outline.highlight(active?.0 ?? first.path) }
  }

  func jumpToOutlineHeading(_ heading: OutlineHeading) {
    ensureParagraph(at: heading.path)
    guard let canvas = editorScroll.documentView,
      let target = outlineAnchors.first(where: { $0.0 == heading.path })?.1 else { return }
    outlineIgnoreScrollUntil = ProcessInfo.processInfo.systemUptime + 0.7
    restoreSelection(EditorSelection(path: heading.path, range: NSRange(location: 0, length: 0)))
    window.contentView?.layoutSubtreeIfNeeded()
    let clip = editorScroll.contentView
    let targetRect = target.convert(target.bounds, to: canvas)
    let topPadding = min(140, max(48, clip.bounds.height * 0.18))
    let y = max(0, min(canvas.bounds.height - clip.bounds.height, targetRect.minY - topPadding))
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
    editorScroll.reflectScrolledClipView(clip)
    outlineViewportY = clip.bounds.minY
    outline.highlight(heading.path)
  }

  @objc func showOutlineSettings() {
    let original = outline.settings
    let controls = OutlineSettingsControls(original)
    controls.onChange = { [weak self] in self?.outline.settings = $0 }
    let alert = NSAlert()
    alert.messageText = NativeLanguage.text("大纲设置")
    alert.accessoryView = controls
    alert.addButton(withTitle: NativeLanguage.text("保存"))
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { [weak self] result in
      guard let self else { return }
      if result == .alertFirstButtonReturn {
        let settings = controls.value
        self.outline.settings = settings
        if let data = try? JSONEncoder().encode(settings) {
          self.outlinePreferences.set(data, forKey: OutlineAppearance.preference)
        }
      } else {
        self.outline.settings = original
      }
    }
  }
}

private final class OutlineSettingsControls: NSView {
  var onChange: ((OutlineAppearance) -> Void)?
  private var sliders: [NSSlider] = []
  private var amounts: [NSTextField] = []
  var value: OutlineAppearance {
    OutlineAppearance(opacity: sliders[0].integerValue, height: sliders[1].integerValue,
      lineLength: sliders[2].integerValue)
  }

  init(_ settings: OutlineAppearance) {
    super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 156))
    let definitions: [(String, Int, Int, Int)] = [
      ("展开面板背景不透明度", 0, 100, settings.opacity),
      ("大纲显示高度", 25, 100, settings.height),
      ("大纲线条长度", 50, 200, settings.lineLength),
    ]
    for (index, definition) in definitions.enumerated() {
      let (title, min, max, initial) = definition
      let y = CGFloat(103 - 48 * index)
      let label = NSTextField(labelWithString: title)
      label.frame = NSRect(x: 0, y: y + 24, width: 270, height: 18)
      addSubview(label)
      let slider = NSSlider(value: Double(initial), minValue: Double(min), maxValue: Double(max),
        target: self, action: #selector(changed))
      slider.frame = NSRect(x: 0, y: y, width: 272, height: 24)
      slider.setAccessibilityLabel(title)
      slider.isContinuous = true
      sliders.append(slider)
      addSubview(slider)
      let amount = NSTextField(labelWithString: "")
      amount.frame = NSRect(x: 280, y: y + 4, width: 50, height: 16)
      amount.alignment = .right
      amount.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
      amounts.append(amount)
      addSubview(amount)
    }
    let reset = NSButton(title: NativeLanguage.text("恢复默认"), target: self, action: #selector(restoreDefaults))
    reset.bezelStyle = .inline
    reset.frame = NSRect(x: 256, y: 127, width: 74, height: 19)
    addSubview(reset)
    changed()
  }

  required init?(coder: NSCoder) { fatalError() }

  @objc private func changed() {
    for (slider, amount) in zip(sliders, amounts) { amount.stringValue = "\(slider.integerValue)%" }
    onChange?(value)
  }
  @objc private func restoreDefaults() {
    let settings = OutlineAppearance()
    for (slider, value) in zip(sliders, [settings.opacity, settings.height, settings.lineLength]) {
      slider.integerValue = value
    }
    changed()
  }
}
