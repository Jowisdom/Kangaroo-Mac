import AppKit
import KangarooCore

extension NativeApp {
  func toolbarLayoutChecks() throws {
    guard let scroll = formatScroll, let canvas = scroll.documentView, let stack = formatTools else {
      throw BundleFailure("Missing editor toolbar")
    }
    func check(_ result: @autoclosure () -> Bool, _ detail: String) throws {
      guard result() else { throw BundleFailure("Toolbar layout: " + detail) }
    }
    let groups = [["undo", "redo"], ["heading", "bulletList", "orderedList", "blockquote", "taskList"],
      ["bold", "underline", "strike", "textColor", "textHighlight"], ["table", "link"],
      ["inline-math", "block-math", "codeBlock", "insert-date"]]
    let oldFrame = window.frame
    let oldMinimum = window.minSize
    defer {
      window.minSize = oldMinimum
      window.setFrame(oldFrame, display: true)
      scroll.contentView.scroll(to: .zero)
    }
    window.minSize = .init(width: 750, height: 350)
    for height: CGFloat in [800, 495] {
      var frame = oldFrame
      frame.size.height = height
      window.setFrame(frame, display: true)
      window.contentView?.layoutSubtreeIfNeeded()
      let buttons = stack.arrangedSubviews.compactMap { $0 as? FormatToolButton }
      try check(buttons.compactMap(\.editorTool) == groups.flatMap { $0 }, "button order and grouping")
      try check(abs(scroll.bounds.width - 36) < 0.5 && !scroll.hasVerticalScroller, "rail dimensions and hidden scroller")
      var top: CGFloat = 4
      for group in groups {
        for key in group {
          guard let button = formatButtons[key] else { throw BundleFailure("Missing button " + key) }
          let rect = canvas.convert(button.bounds, from: button)
          try check(abs(rect.minX - 4) < 0.5 && abs(rect.minY - top) < 0.5
            && rect.size == NSSize(width: 28, height: 28), "position of \(key) expected y \(top), got \(rect)")
          try check(button.image?.size.width == 16 && button.image?.size.height == 16, "glyph for " + key)
          top += 29
        }
        top += 7
      }
      try check(abs(stack.bounds.height - 557) < 0.5, "content height \(stack.bounds.height)")
      if height == 495 {
        guard let last = buttons.last,
          let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -680, wheel2: 0, wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:)) else { throw BundleFailure("Cannot test toolbar scrolling") }
        scroll.scrollWheel(with: wheel)
        try check(scroll.contentView.bounds.minY > 0 && canvas.visibleRect.maxY >= canvas.convert(last.bounds, from: last).maxY,
          "scroll wheel reaches the last button, bounds \(scroll.contentView.bounds)")
      } else {
        try mediaScreenshot(scroll, path: "/private/tmp/kangaroo-native-toolbar-rail.png")
        if let heading = formatButtons["heading"], let color = formatButtons["textColor"] {
          showHeadingPalette(heading)
          try check(heading.panelExpanded, "expanded heading")
          showTextColors(color)
          try check(!heading.panelExpanded && color.panelExpanded, "only the current panel shows its ring")
          showTextColors(color)
          try check(!color.panelExpanded && formatPopover?.isShown == false, "repeat click closes the palette")
        }
      }
    }
    print("PASS native macOS editor toolbar: original button order, 18 glyphs, exact geometry, short-window scrolling.")
  }
}

extension NativeApp {
  func toolbarKeyboardChecks() throws {
    guard let session = current, let stack = formatTools else { throw BundleFailure("Missing editor tools") }
    let before = session.document
    let previous = selection()
    defer {
      session.document = before
      session.undo.removeAllActions()
      render()
      restoreSelection(previous)
    }
    session.document = .object(["type": .string("doc"), "content": .array([.paragraph("原版键盘导航")])])
    session.undo.removeAllActions()
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 1, length: 2), headAtStart: true))
    let selected = activeDocumentRange()
    let buttons = stack.arrangedSubviews.compactMap { $0 as? FormatToolButton }.filter(\.isEnabled)
    guard let first = buttons.first, let last = buttons.last, buttons.count > 2,
      first === formatButtons["heading"], let bold = formatButtons["bold"], let text = focused,
      window.makeFirstResponder(first) else { throw BundleFailure("Toolbar keyboard starting focus") }
    func press(_ key: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], expecting responder: NSResponder) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key) else { throw BundleFailure("Missing key event") }
      window.sendEvent(event)
      guard window.firstResponder === responder else { throw BundleFailure("Toolbar keyboard focus for key \(key)") }
    }
    window.makeFirstResponder(text)
    try press(48, "\t", expecting: first)
    try press(48, "\t", expecting: buttons[1])
    try press(48, "\u{19}", [.shift], expecting: first)
    try press(48, "\u{19}", [.shift], expecting: text)
    let preceding: NSView?
    if !navigationExpanded { preceding = navigationCollapseButton }
    else if searchSidebar.view.isHidden { preceding = workspace == nil ? workspaceOpenButton : workspaceHeaderButtons.last }
    else { preceding = searchSidebar.scope.isEnabled ? searchSidebar.scope : searchSidebar.input }
    if let sidebar = preceding {
      try press(48, "\u{19}", [.shift], expecting: sidebar)
      window.makeFirstResponder(text)
    }
    try press(48, "\t", expecting: first)
    try press(126, "\u{F700}", expecting: last)
    try press(125, "\u{F701}", expecting: first)
    try press(125, "\u{F701}", expecting: buttons[1])
    try press(119, "\u{F72B}", expecting: last)
    if let todo = todoPaneButton, let side = attachmentPaneButton, let toggle = detailToggleButton {
      try press(48, "\t", expecting: todo)
      try press(48, "\u{19}", [.shift], expecting: last)
      try press(48, "\t", expecting: todo)
      let openInitially = attachmentPane.superview != nil
      defer { if (attachmentPane.superview != nil) != openInitially { toggleAttachmentPane() } }
      for open in [false, true] {
        if (attachmentPane.superview != nil) != open { toggleAttachmentPane() }
        window.makeFirstResponder(side)
        guard let tab = currentTabButton else { throw BundleFailure("Missing chrome control") }
        if let timer = pomodoroPaneButton { try press(48, "\t", expecting: timer) }
        try press(48, "\t", expecting: toggle)
        try press(48, "\t", expecting: tab)
        try press(48, "\u{19}", [.shift], expecting: toggle)
        if let timer = pomodoroPaneButton { try press(48, "\u{19}", [.shift], expecting: timer) }
        try press(48, "\u{19}", [.shift], expecting: side)
        try press(48, "\u{19}", [.shift], expecting: todo)
        if open {
          if let cleanup = attachmentCleanupButton { try press(48, "\u{19}", [.shift], expecting: cleanup) }
          if let row = attachmentRows.first(where: { $0.state == .on }) ?? attachmentRows.first {
            try press(48, "\u{19}", [.shift], expecting: row)
          }
          for action in [attachmentAddButton, attachmentNewFileButton].compactMap({ $0 }) where action.isEnabled {
            try press(48, "\u{19}", [.shift], expecting: action)
          }
        }
        try press(48, "\u{19}", [.shift], expecting: last)
      }
      window.makeFirstResponder(last)
    }
    try press(115, "\u{F729}", expecting: first)
    try press(53, "\u{1B}", expecting: text)
    guard selected == activeDocumentRange() else { throw BundleFailure("Toolbar Escape lost the reversed selection") }
    for exitKey: UInt16 in [53, 48] {
      text.setSelectedRange(NSRange(location: 5, length: 0))
      try press(123, "\u{F702}", [.shift], expecting: text)
      try press(123, "\u{F702}", [.shift], expecting: text)
      try press(48, "\t", expecting: first)
      try press(exitKey, exitKey == 53 ? "\u{1B}" : "\u{19}", exitKey == 53 ? [] : [.shift], expecting: text)
      try press(124, "\u{F703}", [.shift], expecting: text)
      guard text.selectedRange() == NSRange(location: 4, length: 1) else {
        throw BundleFailure("Toolbar return changed the moving end of the keyboard selection")
      }
    }
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 1, length: 2), headAtStart: true))
    window.makeFirstResponder(bold)
    guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36) else { throw BundleFailure("Missing Return event") }
    window.sendEvent(enter)
    guard session.document.node(at: [0]).children.contains(where: {
      $0["text"].string == "版键" && $0["marks"].array.contains(where: { $0.type == "bold" })
    }) else { throw BundleFailure("Toolbar Return did not format the selected text") }
    guard let underline = formatButtons["underline"] else { throw BundleFailure("Missing underline button") }
    window.makeFirstResponder(underline)
    func space(_ type: NSEvent.EventType) -> NSEvent {
      NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
    }
    NSApp.postEvent(space(.keyUp), atStart: true)
    window.sendEvent(space(.keyDown))
    RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    guard session.document.node(at: [0]).children.contains(where: {
      $0["text"].string == "版键" && $0["marks"].array.contains(where: { $0.type == "underline" })
    }) else { throw BundleFailure("Toolbar Space did not activate underline") }
    print("PASS native toolbar keyboard: wrap, disabled controls, Home/End, Tab/Backtab, keyboard selection direction, Return and Space activation.")
  }
}
