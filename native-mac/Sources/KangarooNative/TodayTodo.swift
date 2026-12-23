import AppKit
import KangarooCore

extension NSTextField {
  func limitEditedLength(to maximum: Int) {
    guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
    let string = editor.string as NSString
    let excess = string.length - maximum
    if excess > 0 {
      let end = max(excess, min(string.length, NSMaxRange(editor.selectedRange())))
      let removal = string.rangeOfComposedCharacterSequences(for: NSRange(location: end - excess, length: excess))
      editor.string = string.replacingCharacters(in: removal, with: "")
      editor.setSelectedRange(NSRange(location: removal.location, length: 0))
      stringValue = editor.string
    }
  }
}

final class TodayTodoInput: NSTextField, NSTextFieldDelegate {
  var onCancel: (() -> Void)?
  func controlTextDidChange(_ notification: Notification) { limitEditedLength(to: 500) }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) { onCancel?(); return true }
    return false
  }
}

final class TodayTodoForm: NSView {
  let field = TodayTodoInput()
  let submit = NSButton(title: NativeLanguage.text("添加"), target: nil, action: nil)
  let cancel = NSButton(title: NativeLanguage.text("取消"), target: nil, action: nil)
  let message = NSTextField(wrappingLabelWithString: "")
  override var isFlipped: Bool { true }

  init(owner: NativeApp) {
    super.init(frame: .zero)
    field.delegate = field
    updateLanguage()
    field.onCancel = { [weak owner] in owner?.closeAddToday() }
    field.target = owner
    field.action = #selector(NativeApp.submitTodayTodo)
    submit.target = owner
    submit.action = #selector(NativeApp.submitTodayTodo)
    cancel.target = owner
    cancel.action = #selector(NativeApp.closeAddToday)
    message.textColor = .systemRed
    message.font = .systemFont(ofSize: 11)
    for view in [field, submit, cancel, message] { addSubview(view) }
  }
  required init?(coder: NSCoder) { fatalError() }
  func updateLanguage() {
    field.placeholderString = NativeLanguage.text("输入今日待办")
    field.setAccessibilityLabel(NativeLanguage.text("今日待办标题"))
    submit.title = NativeLanguage.text("添加")
    cancel.title = NativeLanguage.text("取消")
    invalidateIntrinsicContentSize()
    needsLayout = true
  }
  private var buttonWidth: CGFloat { NativeLanguage.current == "en" ? 62 : 44 }
  private var wrapped: Bool { bounds.width < 108 + 2 * buttonWidth }
  private var messageHeight: CGFloat {
    message.stringValue.isEmpty ? 0 : ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1,bounds.width), height: 1000)).height ?? 16) + 4
  }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: (wrapped ? 57 : 31) + messageHeight) }
  override func setFrameSize(_ newSize: NSSize) {
    let changed = frame.width != newSize.width
    super.setFrameSize(newSize)
    if changed { invalidateIntrinsicContentSize(); needsLayout = true }
  }
  override func layout() {
    super.layout()
    let width = bounds.width
    field.frame = .init(x: 0, y: 5, width: wrapped ? width : width - 2 * buttonWidth - 8, height: 24)
    let x = wrapped ? 0 : width - 2 * buttonWidth - 4, y: CGFloat = wrapped ? 31 : 5
    submit.frame = .init(x: x, y: y, width: buttonWidth, height: 24)
    cancel.frame = .init(x: x + buttonWidth + 4, y: y, width: buttonWidth, height: 24)
    message.frame = .init(x: 0, y: y + 26, width: width, height: messageHeight)
  }
  func setMessage(_ text: String) {
    message.stringValue = text
    invalidateIntrinsicContentSize()
    needsLayout = true
  }
}

extension NativeApp {
  @objc func showAddToday() {
    if let field = addTodayField, field.window != nil { window.makeFirstResponder(field); return }
    let box = TodayTodoForm(owner: self)
    todoRows.insertArrangedSubview(box, at: min(1, todoRows.arrangedSubviews.count))
    box.widthAnchor.constraint(equalTo: todoRows.widthAnchor, constant: -20).isActive = true
    addTodayField = box.field
    window.makeFirstResponder(box.field)
  }

  @objc func closeAddToday() {
    guard let box = addTodayField?.superview else { return }
    todoRows.removeArrangedSubview(box)
    box.removeFromSuperview()
    addTodayField = nil
    if let header = todoRows.arrangedSubviews.first as? NSStackView { window.makeFirstResponder(header.arrangedSubviews.last) }
  }

  @objc func submitTodayTodo() {
    guard !isSubmittingToday, let field = addTodayField else { return }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    let root = workspace, date = dateTodoClock()
    (field.superview as? TodayTodoForm)?.setMessage("")
    isSubmittingToday = true
    updateTodayFormButtons()
    performAfterAutomaticSaves { [weak self, weak field] in
      guard let self else { return }
      defer {
        self.isSubmittingToday = false
        self.updateTodayFormButtons()
        self.deferredAutomaticSaveSession = self.current
      }
      do {
        guard let root else { throw BundleFailure("请先打开工作空间并选择有效日期。") }
        try self.createTodayTodo(title, at: date, in: root)
        if let field, self.addTodayField === field, field.window != nil {
          field.stringValue = ""
          self.window.makeFirstResponder(field)
        }
      } catch {
        if let field, self.addTodayField === field, let form = field.superview as? TodayTodoForm {
          form.setMessage((error as? BundleFailure)?.message ?? error.localizedDescription)
        } else { self.show(error) }
      }
    }
  }

  func updateTodayFormButtons() {
    todayAddButton?.isEnabled = !isSubmittingToday
    if let form = addTodayField?.superview as? TodayTodoForm {
      form.submit.isEnabled = !isSubmittingToday
      form.cancel.isEnabled = !isSubmittingToday
    }
  }

  func calendarDiaries(for day: String, in root: URL) throws -> [URL] {
    guard TodoSchedule.validDate(day) else { throw BundleFailure("日程日期无效。") }
    let name = day + "日记"
    let canonical = try calendarDiaryTarget(day, in: root)
    let folder = try BundleStore.safeURL(WorkspaceFiles.diary, in: root)
    let flat = folder.appendingPathComponent(name + ".kangaroo")
    let direct = [canonical,flat].filter { WorkspaceFiles.entry($0)?.kind == .bundle }
    // A date can have multiple diaries. v3 sorts their complete filenames, with
    // the canonical path first when two basenames are identical.
    let content = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
    let privateDrafts = draftRecoveryRoot?.standardizedFileURL.path
    var candidates = direct.map(\.standardizedFileURL)
    var seen = Set(candidates.map(\.path))
    while let url = content?.nextObject() as? URL {
      guard let value = try? url.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey]),
        value.isDirectory == true, value.isSymbolicLink != true else { continue }
      if url.standardizedFileURL.path == privateDrafts { content?.skipDescendants(); continue }
      guard ["kangaroo","textbundle"].contains(url.pathExtension.lowercased()) else { continue }
      content?.skipDescendants()
      let base = url.deletingPathExtension().lastPathComponent
      if (base == name || base.hasPrefix(name + " ")), WorkspaceFiles.entry(url)?.kind == .bundle,
        seen.insert(url.standardizedFileURL.path).inserted { candidates.append(url.standardizedFileURL) }
    }
    return candidates.sorted { DateTodoGroups.before($0.lastPathComponent,$1.lastPathComponent) }
  }

  func nextCalendarColor() -> String {
    let color = WorkspaceTodo.calendarColors.filter { $0 != lastTodayColor }.randomElement()!
    lastTodayColor = color
    return color
  }

  func createTodayTodo(_ title: String) throws {
    guard let workspace else { throw BundleFailure("请先打开工作空间并选择有效日期。") }
    try createTodayTodo(title, at: dateTodoClock(), in: workspace)
  }

  private func createTodayTodo(_ title: String, at date: Date, in workspace: URL) throws {
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.utf16.count <= 500 else { throw BundleFailure("请输入不超过 500 个字符的待办标题。") }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let day = DateTodoGroups.day(date, calendar: cal)
    let schedule = JSONValue.object(["startDate": .string(day), "endDate": .string(day), "dueDate": .null,
      "startTime": .null, "endTime": .null, "allDay": .bool(true), "color": .string(nextCalendarColor()),
      "reminderMinutes": .null, "diaryOwned": .bool(true)])
    try createCalendarTask(text, schedule: schedule, workspace: workspace)
  }

  func createCalendarTask(_ text: String, schedule: JSONValue, workspace: URL, fromCalendar: Bool = false) throws {
    guard let value = TodoSchedule(schedule), !text.isEmpty, text.utf16.count <= 500 else { throw BundleFailure("请输入待办标题和有效时间。") }
    let task = JSONValue.object(["type": .string("taskItem"), "attrs": .object(["checked": .bool(false), "headingLevel": .number(0),
      "id": .string("task-" + UUID().uuidString.lowercased()), "calendar": value.calendarAttributes(diaryOwned: true), "calendarDiaryOwned": .bool(true)]),
      "content": .array([.paragraph(text)])])
    _ = try appendDiaryTask(task, day: value.start, in: workspace, includeDiaryParagraph: fromCalendar)
  }

  private func calendarDiaryTarget(_ day: String, in workspace: URL) throws -> URL {
    guard TodoSchedule.validDate(day) else { throw BundleFailure("日程日期无效。") }
    let name = day + "日记"
    let folder = try BundleStore.safeURL(WorkspaceFiles.diary + "/" + day.prefix(4) + "/" + day.dropFirst(5).prefix(2), in: workspace)
    return folder.appendingPathComponent(name + ".kangaroo")
  }

  func calendarDiaryURL(for day: String, in workspace: URL) throws -> URL {
    if let existing = try calendarDiaries(for: day,in: workspace).first { return existing }
    let exact = try calendarDiaryTarget(day,in: workspace)
    return uniqueWorkspaceTarget(exact.deletingLastPathComponent(),stem: day + "日记",ext: "kangaroo")
  }

  @discardableResult func appendDiaryTask(_ task: JSONValue, day: String, in workspace: URL,
    snapshot: AssetTree = AssetTree(), excluding sourceURL: URL? = nil, includeDiaryParagraph: Bool = false) throws -> URL {
    guard TodoSchedule.validDate(day) else { throw BundleFailure("日程日期无效。") }
    let name = day + "日记"
    let directory = try BundleStore.safeURL(WorkspaceFiles.diary + "/" + day.prefix(4) + "/" + day.dropFirst(5).prefix(2), in: workspace)
    let fm = FileManager.default
    var isDirectory: ObjCBool = false
    if fm.fileExists(atPath: workspace.appendingPathComponent(WorkspaceFiles.diary).path, isDirectory: &isDirectory), !isDirectory.boolValue {
      throw BundleFailure("Dairy 已被同名文件占用。")
    }
    let target = try calendarDiaryURL(for: day, in: workspace)
    if !fm.fileExists(atPath: target.path) { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
    else if WorkspaceFiles.entry(target)?.kind != .bundle { throw BundleFailure("当天日记位置被其他文件占用。") }
    if target.standardizedFileURL.path == sourceURL?.standardizedFileURL.path { return target }
    func adding(_ source: JSONValue, _ node: JSONValue) throws -> JSONValue {
      let ids = DocumentTodo.entries(in: node).map(\.id).filter { !$0.isEmpty }
      let existing = Set(DocumentTodo.entries(in: source).map(\.id))
      guard Set(ids).count == ids.count, existing.isDisjoint(with: ids) else {
        throw BundleFailure("目标文档中已有同一待办，无法安全移动。")
      }
      var document = source, children = document.children
      if var list = children.last, list.type == "taskList" {
        list["content"] = .array(list.children + [node])
        children[children.count - 1] = list
      } else {
        children.append(.object(["type": .string("taskList"), "attrs": .object([:]), "content": .array([node])]))
      }
      document["content"] = .array(children)
      return document
    }
    if !fm.fileExists(atPath: target.path) {
      let staging = directory.appendingPathComponent(".todo-" + UUID().uuidString + ".kangaroo")
      let store = try BundleStore.create(at: staging)
      defer { try? fm.removeItem(at: staging) }
      let heading: JSONValue = .object(["type": .string("heading"), "attrs": .object(["level": .number(1)]), "content": .array([.text(name)])])
      let copied = try DocumentAssets.transplantTree([task], snapshot: snapshot, into: staging, staged: AssetTree(), sameBundle: false)
      let document = try adding(.object(["type": .string("doc"), "content": .array(includeDiaryParagraph ? [heading,.object(["type":.string("paragraph")])] : [heading])]), copied.nodes[0])
      try store.save(document, assets: copied.staged.files, directories: copied.staged.directories,
        markdownStyle: includeDiaryParagraph ? .v3TodoDocument : .literalSafe)
      try store.updateWorkspaceMetadata(title: name)
      do {
        try WorkspaceFiles.moveExclusive(staging, to: target)
        if self.workspace == workspace {
          workspaceTodos.updated(target, document: document)
          reloadWorkspaceTree()
          refreshDocumentTodos()
        }
        return target
      } catch { if !fm.fileExists(atPath: target.path) { throw error } }
    }
    let pending = sessions.first { $0.store.url.path == target.path }?.stagedTree ?? AssetTree()
    let copied = try DocumentAssets.transplantTree([task], snapshot: snapshot, into: target, staged: pending, sameBundle: false)
    try updateWorkspaceTodoFile(target, in: workspace, assets: copied.staged, registerUndo: sourceURL == nil,
      markdownStyle: includeDiaryParagraph ? .v3TodoDocument : .literalSafe) { try adding($0, copied.nodes[0]) }
    return target
  }
}
