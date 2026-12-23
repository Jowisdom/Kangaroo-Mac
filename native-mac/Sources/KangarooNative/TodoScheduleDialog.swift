import AppKit
import CryptoKit
import KangarooCore

final class TodoScheduleDialog: NSObject, FormatPanelPresentation, NSTextFieldDelegate {
  weak var owner: NativeApp?
  let item: WorkspaceTodo?
  let sourceRoot: URL?
  let title = ToolbarLinkField(), start = ScheduleDayField("开始日期"), end = ScheduleDayField("结束日期")
  let startTime = ToolbarLinkField(), endTime = ToolbarLinkField(), due = ScheduleDayField("截止日期（可选）")
  let allDay = NSButton(checkboxWithTitle: NativeLanguage.text("全天"), target: nil, action: nil)
  let checked = NSButton(checkboxWithTitle: NativeLanguage.text("已完成"), target: nil, action: nil)
  let reminder = ScheduleReminderMenu(), minutes = ToolbarLinkField()
  let custom = ScheduleColorWell(), error = NSTextField(wrappingLabelWithString: "")
  private let controller = NSViewController(), card = FlippedView(), body = FlippedView(), scroll = NSScrollView()
  private let sheet = FlippedView()
  private weak var previousResponder: NSResponder?
  private let header = FlippedView(), footer = FlippedView(), minutesLabel = NSTextField(labelWithString: NativeLanguage.text("提前分钟数"))
  private var swatches: [ScheduleSwatch] = [], monitor: Any?, busy = false
  private var saveButton: NSButton!, cancelButton: NSButton!
  private var controls: [NSView] = []
  private let inferred: Bool
  private let scheduledDate: TodoSchedule?
  private let sourceSession: Session?
  private let initialSchedule: JSONValue
  private var validationKey: String?
  private static let reminders = ["","0","5","15","30","60","1440","custom"]
  var isShown: Bool { controller.isViewLoaded && controller.view.superview != nil }
  var contentSize: NSSize { get { card.frame.size } set { card.setFrameSize(newValue) } }
  var contentViewController: NSViewController? { controller }

  init(owner: NativeApp, item: WorkspaceTodo?, raw: JSONValue, session: Session?) {
    initialSchedule = raw
    self.owner = owner
    self.item = item
    sourceRoot = owner.workspace
    sourceSession = session
    inferred = item.map { owner.isWorkspaceDiary($0.url) && DocumentTodo.isDatedDiary($0.url) && TodoSchedule(raw) == nil } ?? false
    if let item, inferred {
      let day = String(item.url.lastPathComponent.prefix(10))
      scheduledDate = item.entry.schedule ?? TodoSchedule(.object(["startDate":.string(day),"endDate":.string(day),"allDay":.bool(true)]))
    } else { scheduledDate = item == nil ? nil : TodoSchedule(raw) }
    super.init()
    let bg = NativeTheme.color("editor-bg-start")
    let overlay = NSVisualEffectView()
    overlay.material = .hudWindow
    overlay.blendingMode = .withinWindow
    overlay.state = .active
    let shade = NSView()
    shade.wantsLayer = true
    shade.layer?.backgroundColor = NSColor(srgbRed: 7/255, green: 15/255, blue: 32/255, alpha: 0.48).cgColor
    shade.autoresizingMask = [.width, .height]
    overlay.addSubview(shade)
    controller.view = overlay
    overlay.addSubview(card)
    card.wantsLayer = true
    card.layer?.backgroundColor = bg.cgColor
    card.layer?.cornerRadius = 16
    card.layer?.masksToBounds = true
    card.layer?.borderWidth = 1
    card.layer?.borderColor = NativeTheme.color("button-border").cgColor
    card.setAccessibilityRole(.group)
    card.setAccessibilitySubrole(.dialog)
    card.setAccessibilityLabel(NativeLanguage.text("待办安排"))
    card.setAccessibilityModal(true)
    card.addSubview(scroll)
    for view in [header, body, footer] { sheet.addSubview(view) }
    scroll.documentView = sheet
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = .init(top: 0, left: 0, bottom: 0, right: 0)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    header.wantsLayer = true
    header.layer?.backgroundColor = bg.blended(withFraction: 0.14, of: NativeTheme.color("accent"))?.cgColor
    func localizedField(_ name: String) -> String {
      name == "标题" && NativeLanguage.current == "en" ? "Title" : NativeLanguage.text(name)
    }
    func label(_ name: String, in parent: NSView, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat = 13, weight: NSFont.Weight = .semibold) -> NSTextField {
      let field = NSTextField(labelWithString: localizedField(name))
      field.font = .systemFont(ofSize: size, weight: weight)
      field.textColor = NativeTheme.color("text")
      field.frame = .init(x: x, y: y, width: width, height: size + 8)
      parent.addSubview(field)
      return field
    }
    let icon = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = NativeTheme.color("accent-strong")
    icon.frame = .init(x: 22, y: 20, width: 42, height: 42)
    icon.symbolConfiguration = .init(pointSize: 19, weight: .bold)
    icon.wantsLayer = true
    icon.layer?.cornerRadius = 12
    icon.layer?.backgroundColor = NativeTheme.color("accent").withAlphaComponent(0.18).cgColor
    let calendarArt = NSImageView(image: NSImage(systemSymbolName: "calendar.badge.checkmark", accessibilityDescription: nil) ?? NSImage())
    calendarArt.symbolConfiguration = .init(pointSize: 43, weight: .regular)
    calendarArt.contentTintColor = NativeTheme.color("accent").withAlphaComponent(0.28)
    calendarArt.frame = .init(x: 419, y: 15, width: 55, height: 52)
    calendarArt.frameCenterRotation = -10
    header.addSubview(calendarArt)
    header.addSubview(icon)
    _ = label("待办安排", in: header, x: 76, y: 17, width: 340, size: 19, weight: .bold)
    _ = label("在日历中创建和管理你的待办事项", in: header, x: 76, y: 46, width: 340, size: 12, weight: .regular)
    let close = BorderlessButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: NativeLanguage.text("关闭")) ?? NSImage(), target: self, action: #selector(cancel))
    close.frame = .init(x: 496, y: 12, width: 32, height: 32)
    close.isBordered = false
    header.addSubview(close)
    func add(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 38) {
      view.frame = .init(x: x, y: y, width: w, height: h)
      body.addSubview(view)
    }
    func field(_ view: NSView, _ caption: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
      let symbol = ["标题":"doc.text", "开始日期":"calendar", "结束日期":"calendar", "截止日期（可选）":"flag",
        "开始时间":"clock", "结束时间":"clock", "提醒":"bell"][caption] ?? "circle"
      let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
      icon.contentTintColor = NativeTheme.color("text-soft")
      add(icon, x, y + 1, 16, 16)
      _ = label(caption, in: body, x: x + 23, y: y, width: width - 23)
      add(view,x,y + 22,width)
    }
    func style(_ f: ToolbarLinkField, _ name: String) {
      f.cell = ToolbarLinkFieldCell(textCell: "")
      f.isEditable = true
      f.isSelectable = true
      f.isBordered = false
      f.focusRingType = .none
      f.onFocus = { [weak self, weak f] in self?.highlightField(f) }
      f.font = .systemFont(ofSize: 14)
      f.textColor = NativeTheme.color("text")
      f.drawsBackground = false
      f.wantsLayer = true
      f.layer?.cornerRadius = 9
      f.layer?.borderWidth = 1
      f.layer?.borderColor = NativeTheme.color("button-border").cgColor
      f.layer?.backgroundColor = bg.blended(withFraction: 0.08, of: NativeTheme.color("accent"))?.cgColor
      f.setAccessibilityLabel(localizedField(name))
    }
    for (f, name) in [(title,"标题"),(start.field,"开始日期"),(end.field,"结束日期"),(due.field,"截止日期（可选）"),(startTime,"开始时间"),(endTime,"结束时间"),(minutes,"提前分钟数")] { style(f,name) }
    for day in [start, end, due] { day.field.placeholderString = "YYYY-MM-DD" }
    title.delegate = self
    for time in [startTime, endTime] {
      time.delegate = self
      time.placeholderString = "HH:mm"
      time.toolTip = NativeLanguage.text("请输入 00:00 至 23:59")
    }
    field(title,"标题",22,17,496)
    add(allDay,22,89,180,24)
    field(start,"开始日期",22,125,241)
    field(startTime,"开始时间",277,125,241)
    field(end,"结束日期",22,200,241)
    field(endTime,"结束时间",277,200,241)
    field(due,"截止日期（可选）",22,275,241)
    field(reminder,"提醒",277,275,241)
    reminder.setAccessibilityLabel(NativeLanguage.text("提醒"))
    reminder.addItems(withTitles: ["不提醒","开始时","提前 5 分钟","提前 15 分钟","提前 30 分钟","提前 1 小时","提前 1 天","自定义"].map(NativeLanguage.text))
    reminder.target = self
    reminder.action = #selector(sync)
    allDay.target = self
    allDay.action = #selector(sync)
    add(minutesLabel,22,349,220,19)
    add(minutes,22,371,496)
    let note = label("全天任务以开始日 09:00 作为提醒时间。", in: body, x: 22, y: 424, width: 490, size: 12, weight: .regular)
    note.identifier = .init("schedule-lower")
    let colors = label("颜色", in: body, x: 22, y: 455, width: 100)
    colors.identifier = .init("schedule-lower")
    for (i, hex) in ["#a873e9","#f29db9","#f5b9a5","#f9d77c","#ace3a8","#86dccc","#8bd3eb","#9cb5f2","#aab5ca"].enumerated() {
      let button = ScheduleSwatch(hex)
      button.target = self
      button.action = #selector(selectColor(_:))
      add(button,22 + CGFloat(i)*36,480,31,31)
      button.identifier = .init("schedule-lower")
      swatches.append(button)
    }
    add(custom,346,479,33,33)
    custom.setAccessibilityLabel(NativeLanguage.text("自定义颜色"))
    custom.identifier = .init("schedule-lower")
    custom.target = self
    custom.action = #selector(syncColor)
    add(checked,24,537,160,26)
    checked.identifier = .init("schedule-lower")
    error.font = .systemFont(ofSize: 12)
    error.textColor = .systemRed
    func button(_ text: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> NSButton {
      let b = BorderlessButton(title: NativeLanguage.text(text), target: self, action: action)
      let accent = NativeTheme.color("accent-strong"), danger = NativeTheme.color("danger")
      let secondary = y < 100, primary = text == "确定", destructive = text == "删除待办"
      let ink = primary ? NativeTheme.contrastingInk(for: accent) : destructive ? danger : NativeTheme.color("text")
      b.isBordered = false
      b.wantsLayer = true
      b.layer?.cornerRadius = 8
      b.layer?.borderWidth = 1
      b.layer?.borderColor = (primary || secondary ? .clear : destructive ? danger.withAlphaComponent(0.28) : NativeTheme.color("button-border")).cgColor
      b.layer?.backgroundColor = (primary ? accent : destructive ? danger.withAlphaComponent(0.09)
        : secondary ? (bg.blended(withFraction: 0.09, of: accent) ?? bg) : NativeTheme.color("button-bg")).cgColor
      b.attributedTitle = NSAttributedString(string: NativeLanguage.text(text), attributes: [
        .foregroundColor: ink, .font: NSFont.systemFont(ofSize: 13, weight: secondary || primary ? .semibold : .regular)])
      if let symbol = ["转为待办项目文档":"doc.text", "打开原文":"arrow.up.right.square", "跳转到日历":"calendar", "清除安排":"calendar.badge.minus", "删除待办":"trash"][text] {
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        b.imagePosition = .imageLeading
        b.contentTintColor = destructive ? danger : NativeTheme.color("text-muted")
      }
      b.frame = .init(x: x,y: y,width: width,height: y < 100 ? 39 : 38)
      b.setAccessibilityLabel(NativeLanguage.text(text))
      footer.addSubview(b)
      return b
    }
    let project = button("转为待办项目文档",#selector(convertProject),22,15,244)
    let open = button("打开原文",#selector(openSource),273,15,245)
    let locate = button("跳转到日历",#selector(locateInCalendar),22,61,244)
    locate.isEnabled = scheduledDate != nil
    locate.alphaValue = locate.isEnabled ? 1 : 0.45
    locate.toolTip = NativeLanguage.text(locate.isEnabled ? "跳转到待办开始的日期" : "待办尚未安排日期")
    let clear = button("清除安排",#selector(clearSchedule),273,61,245)
    clear.isHidden = inferred || item == nil
    let remove = button("删除待办",#selector(removeTask),22,127,104)
    for b in [project,open,locate,remove] { b.isHidden = item == nil }
    cancelButton = button("取消",#selector(cancel),358,127,76)
    saveButton = button("确定",#selector(save),442,127,76)
    if item == nil {
      cancelButton.frame.origin.y = 15
      saveButton.frame.origin.y = 15
    }
    error.frame = .init(x: 22, y: 1, width: 496, height: 22)
    body.addSubview(error)
    for (parent,y) in [(footer,CGFloat(0)), (footer,CGFloat(112)), (body,CGFloat(528))] {
      if item == nil && parent === footer && y > 0 { continue }
      let rule = NSBox()
      rule.boxType = .separator
      rule.frame = .init(x: 22, y: y, width: 496, height: 1)
      if parent === body { rule.identifier = .init("schedule-lower") }
      parent.addSubview(rule)
    }
    let value = scheduledDate ?? TodoSchedule(raw)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let now = owner.dateTodoClock(), next = now.addingTimeInterval(3600)
    let clock: (Date) -> String = { date in String(format: "%02d:%02d",cal.component(.hour, from: date),cal.component(.minute, from: date)) }
    title.stringValue = item?.entry.text ?? ""
    allDay.state = value?.allDay == true ? .on : .off
    checked.isEnabled = item != nil
    checked.state = item?.entry.checked == true ? .on : .off
    start.field.stringValue = value?.start ?? DateTodoGroups.day(now, calendar: cal)
    end.field.stringValue = value?.end ?? DateTodoGroups.day(next, calendar: cal)
    due.field.stringValue = value?.due ?? ""
    startTime.stringValue = value.map { $0.allDay ? "09:00" : $0.startTime } ?? clock(now)
    endTime.stringValue = value.map { $0.allDay ? "10:00" : $0.endTime } ?? clock(next)
    let minute = value?.reminderMinutes.map(String.init) ?? ""
    minutes.stringValue = minute
    reminder.selectItem(at: Self.reminders.firstIndex(of: minute) ?? 7)
    custom.color = RichText.color(value?.color ?? "") ?? item?.calendarColor(untitled: session?.isUntitled == true)
      ?? RichText.color(owner.nextCalendarColor())!
    controls = [close,title,allDay,start.field,start.choose,startTime,end.field,end.choose,endTime,due.field,due.choose,reminder,minutes] + swatches + [custom,checked,project,open,locate,clear,remove,cancelButton,saveButton]
    syncColor()
    sync()
  }

  private func highlightField(_ active: NSTextField?) {
    for field in [title, start.field, end.field, due.field, startTime, endTime, minutes] {
      field.layer?.borderWidth = field === active ? 2 : 1
      field.layer?.borderColor = NativeTheme.color(field === active ? "accent-strong" : "button-border").cgColor
    }
  }
  func controlTextDidChange(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }
    field.limitEditedLength(to: field === title ? 500 : 5)
  }
  private var hex: String {
    let c = custom.color.usingColorSpace(.sRGB) ?? .black
    return String(format:"#%02x%02x%02x",Int((c.redComponent*255).rounded()),Int((c.greenComponent*255).rounded()),Int((c.blueComponent*255).rounded()))
  }
  @objc private func selectColor(_ button: ScheduleSwatch) { custom.color = RichText.color(button.hex)!; syncColor() }
  @objc private func syncColor() {
    custom.usesCustomColor = !swatches.contains { $0.hex == hex }
    for b in swatches { b.state = b.hex == hex ? .on : .off; b.needsDisplay = true }
  }
  @objc func sync() {
    let hidden = reminder.indexOfSelectedItem != 7
    for f in [startTime,endTime] { f.isEnabled = allDay.state != .on; f.alphaValue = f.isEnabled ? 1 : 0.48 }
    if hidden != minutes.isHidden {
      for view in body.subviews where view.identifier?.rawValue == "schedule-lower" { view.frame.origin.y += hidden ? -74 : 74 }
    }
    minutes.isHidden = hidden
    minutesLabel.isHidden = hidden
    layout()
  }
  func show() {
    guard let host = owner?.window.contentView else { return }
    previousResponder = owner?.window.firstResponder
    host.addSubview(controller.view, positioned: .above, relativeTo: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(layout), name: NSWindow.didResizeNotification, object: owner?.window)
    layout()
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.leftMouseDown,.rightMouseDown]) { [weak self] e in
      guard let self, let window = self.owner?.window, e.window === window else { return e }
      if e.type != .keyDown {
        guard self.card.bounds.contains(self.card.convert(e.locationInWindow,from:nil)) else { return nil }
        self.highlightField(nil)
        return e
      }
      if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return e }
      if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        e.charactersIgnoringModifiers == "," {
        self.owner?.showSettings()
        return nil
      }
      if e.modifierFlags.contains(.command) && !["a","x","c","v","z"].contains(e.charactersIgnoringModifiers?.lowercased() ?? "") { return nil }
      if e.keyCode == 53 { self.cancel(); return nil }
      let days = [self.start, self.end, self.due]
      let activeDay = days.first { $0.field.currentEditor() != nil }
      if e.keyCode == 48 {
        let backwards = e.modifierFlags.contains(.shift)
        if activeDay?.moveSegment(backwards: backwards) == true { return nil }
        let enabled = self.controls.filter { !$0.isHiddenOrHasHiddenAncestor && ($0 as? NSControl)?.isEnabled != false }
        let index = enabled.firstIndex { $0 === window.firstResponder || ($0 as? NSTextField)?.currentEditor() != nil } ?? 0
        let next = enabled[(index + (e.modifierFlags.contains(.shift) ? enabled.count - 1 : 1)) % enabled.count]
        self.highlightField(nil)
        window.makeFirstResponder(next)
        days.first { $0.field === next }?.selectSegment(backwards: backwards)
        next.scrollToVisible(next.bounds)
        return nil
      }
      if activeDay?.editSegment(e) == true { return nil }
      if e.keyCode == 49, let button = window.firstResponder as? NSButton {
        button.performClick(nil)
        return nil
      }
      if [36,76].contains(e.keyCode) {
        if window.firstResponder is NSTextView || window.firstResponder === self.checked || window.firstResponder === self.allDay {
          self.save()
        } else if let button = window.firstResponder as? NSButton {
          button.performClick(nil)
        } else if window.firstResponder === self.custom { self.custom.activate(true) }
        else { return e }
        return nil
      }
      return e
    }
    owner?.window.makeFirstResponder(title)
    highlightField(title)
    (title.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: title.stringValue.utf16.count, length: 0))
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  @objc private func layout() {
    guard let host = controller.view.superview else { return }
    controller.view.frame = host.bounds
    let extra: CGFloat = error.stringValue.isEmpty ? 0 : 30
    let bodyHeight: CGFloat = minutes.isHidden ? 500 : 574
    body.setFrameSize(NSSize(width: 540, height: bodyHeight + extra))
    let footerHeight: CGFloat = item == nil ? 68 : 188
    let fullHeight = 82 + body.frame.height + footerHeight
    let h = min(fullHeight + 2, host.bounds.height - 30)
    card.frame = .init(x: (host.bounds.width-542)/2, y: (host.bounds.height-h)/2, width: 542, height: h)
    scroll.frame = card.bounds.insetBy(dx: 1, dy: 1)
    sheet.frame = .init(x: 0, y: 0, width: 540, height: fullHeight)
    header.frame = .init(x: 0, y: 0, width: 540, height: 82)
    body.frame.origin = NSPoint(x: 0, y: 82)
    error.frame = .init(x: 22, y: bodyHeight - 3, width: 496, height: 27)
    footer.frame = .init(x: 0, y: 82 + body.frame.height, width: 540, height: footerHeight)
  }
  func close() {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    NotificationCenter.default.removeObserver(self)
    custom.deactivate()
    let window = controller.view.window
    controller.view.removeFromSuperview()
    if let view = previousResponder as? NSView, view.window === window {
      window?.makeFirstResponder(view)
    }
    previousResponder = nil
  }
  @objc func cancel() { if !busy { close() } }

  // Keep the unsaved controls independent of the schedule model. Incomplete
  // dates and custom reminders must survive a trip through the settings sheet.
  var canSuspend: Bool { !busy }
  func resumeAfterSettings() {
    guard let owner, !owner.rendererClosed, owner.workspace == sourceRoot,
      owner.formatPopover?.isShown != true else { return }
    let dialog = TodoScheduleDialog(owner: owner, item: item, raw: initialSchedule, session: sourceSession)
    for (old, new) in [(title,dialog.title), (start.field,dialog.start.field), (end.field,dialog.end.field),
      (due.field,dialog.due.field), (startTime,dialog.startTime), (endTime,dialog.endTime), (minutes,dialog.minutes)] {
      new.stringValue = old.stringValue
    }
    dialog.allDay.state = allDay.state
    dialog.checked.state = checked.state
    dialog.reminder.selectItem(at: reminder.indexOfSelectedItem)
    dialog.custom.color = custom.color
    dialog.syncColor()
    dialog.sync()
    owner.formatPopover = dialog
    dialog.show()
    if let validationKey, !error.stringValue.isEmpty { dialog.report(validationKey) }
    dialog.scroll.contentView.scroll(to: scroll.contentView.bounds.origin)
    dialog.scroll.reflectScrolledClipView(dialog.scroll.contentView)
  }
  @objc private func convertProject() {
    guard let item else { return }
    perform { [self] in _ = try owner?.convertTodoToProject(item); owner?.calendarUndo = nil }
  }
  @objc private func locateInCalendar() {
    guard !busy, let item, let scheduledDate, let owner else { return }
    close()
    if owner.calendarWorkspace == nil { owner.toggleCalendarWorkspace() }
    owner.calendarWorkspace?.locate(item, schedule: scheduledDate)
  }
  @objc private func openSource() {
    guard !busy, let owner, let item else { return }
    close()
    owner.calendarWorkspace?.close()
    if let session = sourceSession, owner.sessions.contains(where: { $0 === session }) {
      owner.activateSession(session)
      if let entry = try? owner.resolveWorkspaceTodo(item, in: session.document), let path = entry.blockPath {
        owner.jumpToTodoSource(at: path)
      }
    } else { owner.openWorkspaceTodo(item) }
  }
  @objc private func removeTask() {
    guard !busy, let owner, let item else { return }
    let alert = NSAlert()
    alert.messageText = NativeLanguage.text("删除待办")
    alert.informativeText = NativeLanguage.deleteTodoMessage(item.entry.text)
    alert.addButton(withTitle: NativeLanguage.text("取消"))
    alert.addButton(withTitle: NativeLanguage.text("删除"))
    alert.beginSheetModal(for: owner.window) { [weak self] response in
      guard let self, response == .alertSecondButtonReturn else { return }
      self.perform {
        let (store, session) = try owner.scheduleSource(item)
        if let session, session.isUntitled { try owner.deleteDocumentTodo(item.entry, in: session) }
        else { try owner.persistTodoEdit(store: store, session: session) { try owner.removingDocumentTodo(item.entry, from: $0, indexed: session !== owner.current) } }
        owner.calendarUndo = nil
      }
    }
  }
  @objc func clearSchedule() {
    guard let item else { return }
    perform { [self] in _ = try owner?.editTodoSchedule(item, schedule: nil, title: nil, checked: nil, recordCalendarUndo: true) }
  }
  private func perform(_ action: @escaping () throws -> Void) {
    guard !busy, isShown, let owner else { return }
    busy = true
    owner.performAfterAutomaticSaves {
      defer { self.busy = false; owner.deferredAutomaticSaveSession = owner.current }
      do { try action(); self.close() }
      catch { self.report((error as? BundleFailure)?.message ?? error.localizedDescription) }
    }
  }
  private func report(_ message: String, focus field: NSView? = nil) {
    validationKey = message
    error.stringValue = NativeLanguage.text(message)
    layout()
    if let field {
      owner?.window.makeFirstResponder(field)
      field.scrollToVisible(field.bounds)
    } else { error.scrollToVisible(error.bounds) }
  }
  @objc func save() {
    let name = title.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let all = allDay.state == .on, selection = Self.reminders[reminder.indexOfSelectedItem]
    let raw = selection == "custom" ? minutes.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : selection
    let invalid = "请填写标题，并检查起止日期与时间。"
    let times = #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#
    if title.stringValue.isEmpty { report(invalid, focus: title); return }
    for (date, time) in [(start, startTime), (end, endTime)] {
      if !TodoSchedule.validDate(date.dateValue) { report(invalid, focus: date.field); return }
      if !all && time.stringValue.range(of: times, options: .regularExpression) == nil { report(invalid, focus: time); return }
    }
    if !due.dateValue.isEmpty && !TodoSchedule.validDate(due.dateValue) { report(invalid, focus: due.field); return }
    if selection == "custom" {
      if raw.isEmpty { report("请输入提前提醒的分钟数。"); return }
      guard let value = Double(raw), value.rounded() == value, (0...525600).contains(value) else {
        report("请输入 0 至 525600 之间的整数。", focus: minutes)
        return
      }
    }
    let schedule = JSONValue.object(["startDate":.string(start.field.stringValue),"endDate":.string(end.field.stringValue),
      "allDay":.bool(all),"startTime":all ? .null : .string(startTime.stringValue),"endTime":all ? .null : .string(endTime.stringValue),
      "dueDate":due.dateValue.isEmpty ? .null : .string(due.dateValue),
      "reminderMinutes":raw.isEmpty ? .null : Int(raw).map { .number(Decimal($0)) } ?? .string(raw),"color":.string(hex)])
    guard !name.isEmpty, TodoSchedule(schedule) != nil else { report(invalid); return }
    let done = checked.state == .on
    perform { [self] in
      if let item { _ = try owner?.editTodoSchedule(item,schedule: schedule,title: name,checked: done,recordCalendarUndo: true) }
      else if let owner, let sourceRoot, owner.workspace == sourceRoot {
        try owner.createCalendarTask(name, schedule: schedule, workspace: sourceRoot, fromCalendar: true)
      }
    }
  }
}

extension NativeApp {
  func showNewCalendarTask(_ raw: JSONValue) {
    guard calendarWorkspace != nil else { return }
    formatPopover?.close()
    let dialog = TodoScheduleDialog(owner: self, item: nil, raw: raw, session: nil)
    formatPopover = dialog
    dialog.show()
  }

  func showTodoSchedule(_ item: WorkspaceTodo) {
    do {
      let (store, session) = try scheduleSource(item)
      let document = session?.document ?? store.originalDocument
      let live = try resolveWorkspaceTodo(item, in: document, indexed: session == nil || session !== current)
      let raw = document.node(at: live.path)["attrs"]["calendar"]
      var updated = item
      updated.entry = live
      formatPopover?.close()
      let dialog = TodoScheduleDialog(owner: self, item: updated, raw: raw, session: session)
      formatPopover = dialog
      dialog.show()
    } catch { show(error) }
  }
}

extension WorkspaceTodo {
  static let calendarColors = ["#365db8","#8246a6","#18776c","#a44c35","#6b52a1","#246c95","#9c3c60","#756117"]
  func calendarColor(untitled: Bool = false) -> NSColor {
    if let color = RichText.color(entry.schedule?.color ?? "") { return color }
    let identity = entry.id.isEmpty ? (untitled ? "null" : url.path) + "::" + String(entry.ordinal) : entry.id
    let hash = SHA256.hash(data: Data(identity.utf8)).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    return RichText.color(Self.calendarColors[Int(hash) % Self.calendarColors.count])!
  }
}
