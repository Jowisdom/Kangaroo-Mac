import AppKit
import KangarooCore

extension NativeApp {
  // Each stage uses a separate process. Only the blank control note is open.
  func attachmentBackfillChecks(_ session: Session) throws {
    guard session.store.manifest["documentId"].string == "backfill-control",
      let stage = ProcessInfo.processInfo.environment["KANGAROO_BACKFILL_STAGE"] else {
      throw BundleFailure("Missing test workspace")
    }
    let root = session.store.url.deletingLastPathComponent()
    let work = workspaceTodos.attachmentBackfill
    func check(_ ok: Bool, _ reason: String) throws {
      if !ok { throw BundleFailure("Workspace attachment scan \(stage): \(reason)") }
    }
    func wait(_ condition: () -> Bool) throws {
      let end = Date().addingTimeInterval(30)
      while !condition() && Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      try check(condition(), "timeout")
    }
    // Keep normal workspace indexing enabled without connecting notifications.
    reminderTimer = Timer(timeInterval: 60, repeats: false) { _ in }
    defer { workspaceTodos.stop(); stopCalendarReminders() }
    let start = ProcessInfo.processInfo.systemUptime
    setWorkspaceRoot(root)
    try wait { !workspaceTodos.refreshing && work.running }
    try check(work.created == 0, "work started before idle delay")
    if stage == "cancel" {
      try wait { work.created > 0 }
      try check(work.running && work.created <= 8, "first batch bound")
      setWorkspaceRoot(nil)
      try check(!work.running, "closing workspace cancels old request")
      RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    } else {
      if stage == "resume" {
        let until = Date().addingTimeInterval(4.3)
        while Date() < until {
          let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124)!
          window.sendEvent(event)
          RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        try check(work.created == 0, "keyboard activity must defer the first batch")
      }
      try wait { !work.running }
      try check(stage == "repeat" ? work.created == 0 : work.created > 0, "unexpected index writes")
    }
    try check(sessions.count == 1 && current === session && !session.dirty, "editor state changed")
    print("PASS workspace attachment backfill", stage, work.created, "elapsed", ProcessInfo.processInfo.systemUptime - start)
  }
}
