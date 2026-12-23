import AppKit
import KangarooCore

extension NativeApp {
  func detailSidebarLayoutChecks() throws {
    let previous = todoPreferences
    let suite = "KangarooDetailLayout." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    todoPreferences = defaults
    defer {
      defaults.removePersistentDomain(forName: suite)
      todoPreferences = previous
    }
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw BundleFailure("Detail layout: " + message) }
    }
    func savedWidth() -> Double? {
      let raw = defaults.string(forKey: Self.detailLayoutKey) ?? ""
      return ((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])?["width"]
        as? Double
    }
    func checkWidth(_ fraction: CGFloat) throws {
      window.contentView?.layoutSubtreeIfNeeded()
      guard let root = window.contentView, let pane = documentSplit.attachmentPane, let rightRail else {
        throw BundleFailure("Missing right panel")
      }
      let expected = root.bounds.width * fraction - 38
      try check(
        abs(pane.frame.width - expected) <= 1,
        "shared panel width at \(fraction)")
      let body = pane.convert(pane.bounds, to: root)
      let rail = rightRail.convert(rightRail.bounds, to: root)
      try check(abs(body.minY - rail.minY) < 0.01 && abs(body.maxY - rail.maxY) < 0.01,
        "expanded detail panel and rail share both vertical edges")
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: window.frame.height / 2), modifierFlags: [],
          timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
          clickCount: 1, pressure: 1)
      else {
        throw BundleFailure("Missing divider mouse event")
      }
      return event
    }
    restoreDetailLayout()
    try check(visibleDetailPanel == nil && documentSplit.detailPercent == 24, "cold start")
    toggleTodoPane()
    try checkWidth(0.24)
    let width = window.contentView!.bounds.width
    let down = try mouse(
      .leftMouseDown, todoPane.convert(todoPane.bounds, to: nil).minX - 1)
    let target = width * (1 - 0.374)
    window.postEvent(try mouse(.leftMouseUp, target), atStart: true)
    window.postEvent(try mouse(.leftMouseDragged, target), atStart: true)
    window.sendEvent(down)
    try check(savedWidth() == 37.4, "divider release writes the new width")
    toggleAttachmentPane()
    try checkWidth(0.374)
    togglePomodoroPane()
    try checkWidth(0.374)
    toggleLastDetail()
    try check(
      visibleDetailPanel == nil
        && defaults.string(forKey: "codex.timeline.visibility.v1") == "closed", "hide panel")
    toggleLastDetail()
    try check(visibleDetailPanel == .pomodoro, "reopen previous tab")
    defaults.set(#"{"width":" 70.5 ","visible":true}"#, forKey: Self.detailLayoutKey)
    restoreDetailLayout()
    try check(documentSplit.detailPercent == 50, "clamped saved width")
    let originalSize = window.contentView!.bounds.size
    defer { window.setContentSize(originalSize) }
    let root = window.contentView!
    window.setContentSize(.init(width: 850, height: 500))
    documentSplit.resizeWorkspace(atWindowX: 510)
    documentSplit.resizeDetail(atWindowX: 0)
    func checkVisible() throws {
      root.layoutSubtreeIfNeeded()
      let left = workspacePane.convert(workspacePane.bounds, to: root)
      let right = pomodoroPane.convert(pomodoroPane.bounds, to: root)
      let rail = rightRail!.convert(rightRail!.bounds, to: root)
      try check(left.width >= 148 && right.width >= 236 && right.minX - left.maxX >= 280,
        "both sidebars and editor remain usable")
      try check(rail.maxX <= root.bounds.maxX && rail.minX >= right.maxX,
        "right actions stay in the window")
    }
    try checkVisible()
    try check(documentSplit.workspacePercent == 60 && documentSplit.detailPercent == 50,
      "constrained layout preserves saved ratios")
    try mediaScreenshot(root, path: "/private/tmp/kangaroo-native-columns-max.png")
    let handle = pomodoroPane.convert(pomodoroPane.bounds, to: root).minX - 1
    window.postEvent(try mouse(.leftMouseUp, 848), atStart: true)
    window.postEvent(try mouse(.leftMouseDragged, 848), atStart: true)
    window.sendEvent(try mouse(.leftMouseDown, handle))
    documentSplit.resizeWorkspace(atWindowX: 1)
    try checkVisible()
    try check(documentSplit.workspacePercent == 10 && documentSplit.detailPercent == 10 &&
      savedWidth() == 10, "minimum settings survive a real divider drag")
    try mediaScreenshot(root, path: "/private/tmp/kangaroo-native-columns-min.png")
    window.setContentSize(.init(width: 1400, height: 850))
    documentSplit.resizeWorkspace(atWindowX: 308)
    documentSplit.resizeDetail(atWindowX: 910)
    try checkWidth(0.35)
    try checkVisible()
    print(
      "PASS native right sidebar: divider events, shared percentages, visibility, narrow limits and saved settings."
    )
  }
}
