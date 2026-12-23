import AppKit
import KangarooCore

final class Session {
  var store: BundleStore
  private(set) var searchRevision: UInt64 = 0
  var document: JSONValue {
    didSet {
      searchRevision &+= 1
      cachedTodos = nil
      cachedTextBlocks = nil
    }
  }
  // Navigation, cross-block selections and the format controls share the
  // same ordered positions. Ordinary typing does not need to build this index.
  private var cachedTextBlocks: [DocumentModel.TextBlock]?
  var textBlocks: [DocumentModel.TextBlock] {
    if let cachedTextBlocks { return cachedTextBlocks }
    let entries = DocumentModel.textBlocks(in: document)
    cachedTextBlocks = entries
    return entries
  }
  func discardTextIndex() { cachedTextBlocks = nil }
  private var cachedTodos: (indexed: Bool, zone: TimeZone, items: [DocumentTodo])?

  func todoEntries(indexed: Bool = false) -> [DocumentTodo] {
    let zone = TimeZone.current
    if let cache = cachedTodos, cache.indexed == indexed, cache.zone == zone { return cache.items }
    let items = DocumentTodo.entries(in: document, indexed: indexed)
    cachedTodos = (indexed, zone, items)
    return items
  }

  func setEditedDocument(_ next: JSONValue, typedBlock: [Int]?) {
    // Editing a top-level text block cannot change a task. Only the UTF-16
    // positions of tasks after that block move. All other edits invalidate.
    guard let path = typedBlock, path.count == 1, let cache = cachedTodos,
      DocumentModel.isTextBlock(document.node(at: path)) else {
      document = next
      return
    }
    let delta = DocumentModel.contentSize(next.node(at: path)) - DocumentModel.contentSize(document.node(at: path))
    document = next
    cachedTodos = cache
    if delta != 0 {
      for i in cache.items.indices where path.lexicographicallyPrecedes(cache.items[i].path) {
        if let anchor = cache.items[i].anchorPosition { cachedTodos?.items[i].anchorPosition = anchor + delta }
      }
    }
  }
  var stagedAssets: [String: Data] = [:]
  var recycledImages: [String: TrashItem] = [:]
  var stagedDirectories = Set<String>()
  // Retain undo snapshots, but read committed attachments from the live bundle.
  // Opening a saved folder in Finder must not expose an obsolete preview copy.
  private var committedAssets: [String: Data] = [:]
  private var committedDirectories = Set<String>()
  var stagedTree: AssetTree {
    AssetTree(
      files: stagedAssets.filter { committedAssets[$0.key] != $0.value },
      directories: stagedDirectories.subtracting(committedDirectories))
  }
  func markAssetsCommitted(_ tree: AssetTree, document: JSONValue, rendered: [NativeMediaCard] = []) {
    guard let references = try? DocumentAssets.references(in: document.children, allowExternal: store.isMarkdownFile),
      let selected = try? tree.selecting(references)
    else { return }
    committedAssets.merge(selected.files) { _, new in new }
    committedDirectories.formUnion(selected.directories)
    if !selected.files.isEmpty || !selected.directories.isEmpty {
      for card in rendered { card.adoptCommittedFile(self, saved: selected) }
    }
    if !isUntitled {
      attachmentLocations.committed(references.filter { $0.hasPrefix("attachments/") }, store: store, staged: tree)
      if document == self.document { attachmentLocations.pendingSave = false }
    }
  }
  func remapStagedAssets(from source: String, to destination: String) {
    func within(_ value: String, _ root: String) -> Bool { value == root || value.hasPrefix(root + "/") }
    func path(_ value: String) -> String { destination + value.dropFirst(source.count) }
    func files(_ values: [String: Data]) -> [String: Data] {
      var result = values.filter { !within($0.key, source) && !within($0.key, destination) }
      for (key, bytes) in values where within(key, source) { result[path(key)] = bytes }
      return result
    }
    func directories(_ values: Set<String>) -> Set<String> {
      Set(values.filter { !within($0, source) && !within($0, destination) }).union(values.filter { within($0, source) }.map(path))
    }
    // A formerly committed destination may have been removed outside the app.
    // Its old undo snapshot must not collide with the newly renamed live item.
    stagedAssets = files(stagedAssets)
    stagedDirectories = directories(stagedDirectories)
    committedAssets = files(committedAssets)
    committedDirectories = directories(committedDirectories)
  }
  var attachmentSelectedKey: String?
  var hasDraftAttachments = false
  let attachmentLocations = AttachmentLocations()
  var searchQuery = ""
  let tabID = UUID().uuidString
  var pinned = false
  var editorSelection: EditorSelection?
  var scrollPosition = NSPoint.zero
  var untitledDirectory: URL?
  var draftRecovery: DraftRecovery?
  var draftCreationTimer: Timer?
  var draftCreationError: String?
  var draftNumber = 1
  var isUntitled: Bool { untitledDirectory != nil }
  var saveConflict = false
  var preservedConflictURL: URL?
  var autoWriteConflict = false
  var automaticSaveError: String? {
    didSet { if automaticSaveError == nil { saveConflict = false; preservedConflictURL = nil; autoWriteConflict = false } }
  }
  var backgroundVideos = [[Int]: BackgroundVideo]()
  var remotePreviews = [String: URL]()
  var remoteImageLoads = [String: RemoteMedia]()
  var remoteImageErrors = [String: String]()
  let previewDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
    "kangaroo-asset-preview-" + UUID().uuidString)
  func releaseEditorResources() {
    discardSavedCheckpoint()
    undo.removeAllActions()
    stagedAssets.removeAll()
    stagedDirectories.removeAll()
    cleanTemporaryFiles()
  }
  deinit { cleanTemporaryFiles() }
  private func cleanTemporaryFiles() {
    remoteImageLoads.values.forEach { $0.cancel() }
    remoteImageLoads.removeAll()
    stopBackgroundVideos()
    try? FileManager.default.removeItem(at: previewDirectory)
    removeUntitledBackingStore()
  }
  // Media migration and task IDs belong to the editing model. Keep the
  // original disk snapshot for conflict checks and do not dirty a new session.
  private var cleanSnapshot: (disk: JSONValue, editable: JSONValue)?
  var dirty: Bool { isDirty(document) }
  func isDirty(_ document: JSONValue) -> Bool {
    // A sidebar rename can commit the draft's private scratch bundle. That
    // isn't a first save and must never suppress the close prompt.
    if isUntitled { return draftRecovery?.origin != nil || hasDraftAttachments || document != .emptyDocument }
    if let snapshot = cleanSnapshot {
      if store.originalDocument == snapshot.disk { return document != snapshot.editable }
      cleanSnapshot = nil
    }
    // A trailing typing paragraph is optional in the saved file. A freshly
    // committed attachment at the end has no such paragraph until reopening.
    return document != store.originalDocument && document != Self.editableDocument(from: store)
  }
  let undo = SessionUndoManager()
  init(_ store: BundleStore) {
    self.store = store
    let migrated = MediaEditing.liftingInlineMedia(in: store.originalDocument)
    let loaded = migrated ?? store.originalDocument
    document = store.warning == nil ? withTrailingEditorParagraph(loaded) : loaded
    let repaired = store.warning == nil ? DocumentTodo.assigningMissingIdentities(in: document) : nil
    if let repaired { document = repaired }
    if migrated != nil || repaired != nil {
      cleanSnapshot = (store.originalDocument, document)
    }
    editorSelection = EditorSelection.initial(in: document)
    undo.groupsByEvent = false
  }
  private static func editableDocument(from store: BundleStore) -> JSONValue {
    store.warning == nil ? withTrailingEditorParagraph(store.originalDocument) : store.originalDocument
  }
  var title: String {
    guard isUntitled else { return store.url.deletingPathExtension().lastPathComponent }
    if let origin = draftRecovery?.origin {
      return (NativeLanguage.current == "en" ? "Recovered · " : "已恢复 · ") + origin.name
    }
    return NativeLanguage.text("未命名") + (draftNumber > 1 ? " \(draftNumber)" : "")
  }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class NativeApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
  var window: DocumentWindow!
  var sessions: [Session] = []
  var recentlyClosedTabs: [URL] = []
  let recentDocuments = RecentDocumentAccess()
  var quickOpenPanel: QuickOpenPanel?
  let documentFind = DocumentFindBar()
  var writingFocus: WritingFocus?
  var editorLeading: NSLayoutConstraint!
  var editorTrailing: NSLayoutConstraint!
  var unavailablePins: [(index: Int, path: String)] = []
  var pendingOpenURLs: [URL] = []
  var activeIndex = 0
  var current: Session? { sessions.indices.contains(activeIndex) ? sessions[activeIndex] : nil }
  var workspace: URL?
  var expandedWorkspaceFolders = Set<String>()
  var selectedWorkspaceEntry: URL?
  var workspaceOrder = WorkspaceFolderOrder()
  var workspaceWatch: WorkspaceWatch?
  var workspaceInlineRename: AttachmentNameEditor?
  var workspaceHeaderButtons: [FormatToolButton] = []
  weak var workspaceSearchButton: FormatToolButton?
  var legacyDatabaseCacheDirectory: URL?
  var linkSystemActionHandler: ((LinkSystemAction) -> Bool)?
  var attachmentRenameErrorHandler: ((Error) -> Void)?
  var attachmentDeleteConfirmation: ((String) -> Bool)?
  var attachmentTrashErrorHandler: ((Error) -> Void)?
  var trashPanel: NativeTrashPanel?
  var helpPanel: NativeHelpPanel?
  var trashPreferences = NativeRuntime.preferences
  var attachmentNameEditor: AttachmentNameEditor?
  var assetImportController: AssetImportController?
  var assetImportCheckpoint: ((String) throws -> Void)?
  var exportDestinationProvider: ((Session, NativeExportFormat) throws -> URL?)?
  var saveDestinationProvider: ((Session, Bool) throws -> NativeSaveDestination?)?
  var draftRecoveryRoot = DraftRecovery.defaultRoot
  var automaticSavingEnabled = !NativeRuntime.checking
  var automaticSaveDelay: TimeInterval = 0.8
  var automaticSaveTimers: [String: Timer] = [:]
  var suspendedSaveTabs = Set<String>()
  var automaticSaveJobs: [String: AutomaticSaveJob] = [:]
  let automaticSaveQueue = DispatchQueue(label: "com.wisdom.kangaroo.automatic-save", qos: .utility)
  var automaticSaveBeforeWrite: ((Int) throws -> Void)?
  var saveActionInProgress = false
  var pendingSaveAction: (() -> Void)?
  var queuedSaveActions: [() -> Void] = []
  var terminationRequestPending = false
  var windowCloseRequestPending = false
  var automaticSaveSuspension = 0
  weak var deferredAutomaticSaveSession: Session?
  let tabs = NSStackView(), tree = NSStackView()
  var attachments = NSStackView()
  var blocks = EditorPage.makeBlocks()
  var recentEditors = [TabEditor]()
  let editorScroll = AssetDropScrollView()
  weak var editorWelcome: EditorWelcome?
  var themeArtwork = [ThemeArtwork]()
  var themeDefaults = NativeRuntime.preferences
  let editorPage = EditorPage()
  weak var editorTopBar: NSView?
  weak var calendarButton: NSButton?
  var lastCalendarViewport: (period: CalendarPeriod, top: CGFloat, visible: TodoDay?)?
  var calendarWorkspace: CalendarWorkspace?
  var calendarAppearance = CalendarEventAppearance() {
    didSet {
      if oldValue[NativeTheme.current] != calendarAppearance[NativeTheme.current] {
        calendarWorkspace?.grid.refreshEventColors()
      }
    }
  }
  var calendarUndo: (todo: WorkspaceTodo, previous: JSONValue?)? {
    didSet { calendarWorkspace?.updateUndo() }
  }
  let outline = OutlineOverlay()
  var outlineAnchors: [([Int], BlockTextView)] = []
  var outlineUpdate: DispatchWorkItem?
  var outlineScrollUpdate: DispatchWorkItem?
  var outlineViewportY: CGFloat = 0
  var outlineIgnoreScrollUntil: TimeInterval = 0
  var outlinePreferences = NativeRuntime.preferences
  let status = NSTextField(labelWithString: "")
  var statusHeight: NSLayoutConstraint!
  let revealConflictButton = NSButton(title: "", target: nil, action: nil)
  let reviewConflictButton = NSButton(title: "", target: nil, action: nil)
  let conflictSaveAs = NSButton(title: "", target: nil, action: nil)
  let documentSplit = DocumentSplitView()
  lazy var workspacePane = stack(.vertical)
  lazy var attachmentPane = stack(.vertical)
  lazy var todoPane = stack(.vertical)
  let todoRows = NSStackView()
  weak var todoJumpHighlight: TodoJumpHighlight?
  weak var todoHeading: NSTextField?
  weak var todoSortButton: FormatToolButton?
  weak var todoHideButton: FormatToolButton?
  weak var todoPaneButton: FormatToolButton?
  weak var navigationRail: SidebarRail?
  weak var navigationChrome: NavigationRailView?
  var typography = EditorTypography()
  var mediaPosition = MediaPosition()
  var pomodoroEnabled = true
  weak var attachmentTitle: NSTextField?
  weak var settingsButton: FormatToolButton?
  weak var navigationCollapseButton: FormatToolButton?
  weak var workspaceCreateButton: FormatToolButton?
  weak var workspaceOpenButton: FormatToolButton?
  weak var armedNavigationButton: FormatToolButton?
  var navigationWidth: NSLayoutConstraint!
  var navigationVisibilityChanged = false
  var formatVisibilityChanged = false
  var calendarNavigationExpanded = true
  var detailRailBottom: NSLayoutConstraint?
  weak var rightRail: SidebarRail?
  weak var detailToggleButton: FormatToolButton?
  var lastDetailPanel: DetailPanel = .todo
  weak var pomodoroPaneButton: FormatToolButton?
  lazy var pomodoro = PomodoroTimer(todoPreferences, workspace: { [weak self] in self?.workspace }) { [weak self] in self?.dateTodoClock() ?? Date() }
  lazy var pomodoroPane = PomodoroPane(self)
  var pomodoroTicker: Timer?
  var pomodoroBreakWindow: PomodoroBreakWindow?
  var pomodoroOverlayOverride: ((PomodoroPhase) -> Void)?
  var pomodoroChimeOverride: (() -> Void)?
  var displayedTodos: [DocumentTodo]?
  var displayedTodoHint: String?
  var todoPreferences = NativeRuntime.preferences
  static var processHost: NativeApp?
  let workspaceTodos = WorkspaceTodoIndex()
  lazy var reminders = CalendarReminders(todoPreferences)
  let calendarDelivery = CalendarNotificationDelivery()
  var deliverCalendarReminder: ((CalendarReminder)->Void)?
  var reminderTimer: Timer?, reminderScanTimer: Timer?
  var reminderWaitingForIndex = false
  var calendarStatusItem: NSStatusItem?, calendarStatusMenu: NSMenu?
  var rendererClosed = false
  let dateTodoFilters = NSStackView()
  var todoModeControl: TodoModeControls!
  var dateTodoButtons: [TodoDateFilterButton] = []
  var visibleDateTodos: [WorkspaceTodo]?
  var visibleDateContext = ""
  weak var dateCaption: NSTextField?
  var visibleDateKey = ""
  var dateBatchGeneration = 0
  weak var addTodayField: NSTextField?
  weak var todayAddButton: NSButton?
  var isSubmittingToday = false
  var lastTodayColor: String?
  var dateTodoClock: () -> Date = Date.init
  var workspacePaneWidth: CGFloat = 206
  var tabViewportWidth: NSLayoutConstraint!
  weak var workspacePaneButton: FormatToolButton?
  weak var newTabButton: FormatToolButton?
  weak var attachmentPaneButton: FormatToolButton?
  weak var formatPaneButton: FormatToolButton?
  weak var formatScroll: NSScrollView?
  var formatWidth: NSLayoutConstraint!
  lazy var workspaceHeading = sidebarHeading("工作空间")
  weak var workspaceHeaderView: WorkspaceHeaderView?
  var workspaceContentHeight: NSLayoutConstraint?
  let attachmentCount = NSTextField(labelWithString: "")
  weak var attachmentCleanupButton: FormatToolButton?
  weak var attachmentAddButton: NSButton?
  weak var attachmentNewFileButton: NSButton?
  let attachmentScroll = AttachmentDropScrollView()
  var attachmentWatcher: WorkspaceWatch?
  var attachmentWatchRoot: URL?
  var attachmentSidebarRefreshPending = false
  weak var focused: BlockTextView?
  var documentSelection: DocumentSelection?
  var updatingDocumentSelection = false
  var verticalPreferredX: CGFloat?
  var verticalCodeColumn: (path: [Int], x: CGFloat)?
  var isMovingVertically = false
  var tableScrollTimer: Timer?
  var pointerGesture: DocumentPointerGesture? {
    didSet {
      if pointerGesture == nil {
        tableScrollTimer?.invalidate()
        tableScrollTimer = nil
        scheduleViewportRefresh()
      }
    }
  }
  var pendingComposition: InputComposition?
  var selectedTableCells: TableCellSelection?
  weak var selectedTableView: NativeTableGridView?
  var textViews: [BlockTextView] = []
  var paragraphPages = [ParagraphPage]()
  var viewportWork: DispatchWorkItem?
  var viewportRevision = 0
  var lastAssetDrop: (revision: Int, interaction: TimeInterval)?
  var updatingPages = false
  var tableViews: [[Int]: NativeTableGridView] = [:]
  var mediaViews: [NativeMediaCard] = []
  var selectedMediaPath: [Int]?
  var inlineMathSelected = false
  var formulaGap: FormulaGap?
  let formulaContainerGapMarker = FormulaGapMarker()
  var formulaGapContainers: [[Int]: NSView] = [:]
  var mediaPreview: MediaPreviewController?
  var mathEditor: MathEditorController?
  var formatTools: NSStackView?
  var formatButtons: [String: FormatToolButton] = [:]
  var formatPopover: FormatPanelPresentation?
  var tablePanel: NativeTablePanel?
  let searchSidebar = SearchSidebar()
  var workspaceScroll: NSScrollView?
  let tabScroll = TabStripScrollView()
  var tabPreferences = NativeRuntime.preferences
  var terminationApproved = false
  var themedSurfaces: [(NSView, String, String)] = []
  var rebuilding = false
  var pendingTypingSelection: EditorSelection?
  var pendingReplacementRange: NSRange?
  var lastTypingStep: TypingHistoryStep?
  var lastTaskClick: (session: ObjectIdentifier, from: Int, to: Int, time: TimeInterval)?
  var lastMarkdownInput: MarkdownInputUndo?
  func applicationDidFinishLaunching(_ n: Notification) {
    launchWindow()
    let pending = pendingOpenURLs
    pendingOpenURLs.removeAll()
    let path = CommandLine.arguments.dropFirst().first {
      ["kangaroo", "textbundle", "md", "markdown", "mdown", "mkd"].contains(
        URL(fileURLWithPath: $0).pathExtension.lowercased())
    }
    #if !KANGAROO_DISTRIBUTION
    // AppKit can also enqueue the command-line URL as an open-file event.
    // Measure the first open, before any queued event has populated the window.
    if let path, NativeRuntime.checking,
      CommandLine.arguments.contains("--attachment-performance-only") {
      do {
        try measureAttachmentPerformance(URL(fileURLWithPath: path))
        exit(0)
      } catch {
        print("FAIL attachment performance:", error)
        exit(1)
      }
    }
    if CommandLine.arguments.contains("--attachment-sync-only") { automaticSavingEnabled = true }
    #endif
    pending.forEach(open)
    if let path {
      let url = URL(fileURLWithPath: path)
      if !pending.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) { open(url) }
    }
    #if !KANGAROO_DISTRIBUTION
    if NativeRuntime.checking {
      Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in self.uiSmoke() }
    }
    #endif
  }
  func launchWindow() {
    if !NativeRuntime.checking && !NativeRuntime.safeMode {
      if let stored = themeDefaults.string(forKey: NativeTheme.preference), stored != NativeTheme.current.id {
        themeDefaults.set(NativeTheme.current.id, forKey: NativeTheme.preference)
      }
      legacyDatabaseCacheDirectory = NativeRuntime.preferences.string(forKey: LegacyPreferences.cache).map { URL(fileURLWithPath: $0) }
    }
    NSApp.appearance = NSAppearance(named: NativeTheme.current.isDark ? .darkAqua : .aqua)
    buildMenu(); buildWindow()
    window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    if !NativeRuntime.checking {
      if NativeRuntime.safeMode {
        render()
      } else {
        restoreWorkspaceRoot()
        restorePinnedTabs()
        restoreInterruptedDrafts()
      }
      if todoPreferences.bool(forKey: Self.backgroundKey) { setCalendarBackground(true) }
      startCalendarReminders()
      startPomodoroTicker()
    }
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    let host = window == nil ? self : revealAppWindow()
    urls.filter { $0.isFileURL }.forEach(host.open)
  }
  func application(_ sender: NSApplication, openFile filename: String) -> Bool {
    let host = window == nil ? self : revealAppWindow()
    host.open(URL(fileURLWithPath: filename))
    return true
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationWillTerminate(_ notification: Notification) {
    // AppKit terminates the process directly; Session.deinit is not a shutdown
    // cleanup guarantee. All writes have drained before termination is approved.
    defer { NativeRuntime.finish() }
    stopPomodoroTicker()
    stopCalendarReminders(); workspaceTodos.stop()
    cancelAutomaticSaveTimer()
    assetImportController?.cancel()
    mediaViews.forEach { $0.stop() }
    WorkspaceSearchSettings.shared.finishPendingRemoval()
    sessions.forEach { $0.releaseEditorResources() }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if focusOpenConflictReview() { return .terminateCancel }
    if rendererClosed || terminationApproved { return .terminateNow }
    if terminationRequestPending { return .terminateLater }
    if saveActionInProgress || !automaticSaveJobs.isEmpty {
      terminationRequestPending = true
      performAfterAutomaticSaves {
        self.terminationApproved = self.confirmClose()
        self.terminationRequestPending = false
        sender.reply(toApplicationShouldTerminate: self.terminationApproved)
      }
      return .terminateLater
    }
    terminationApproved = confirmClose()
    return terminationApproved ? .terminateNow : .terminateCancel
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if focusOpenConflictReview() { return false }
    if terminationApproved { return true }
    if windowCloseRequestPending { return false }
    if saveActionInProgress || !automaticSaveJobs.isEmpty {
      windowCloseRequestPending = true
      performAfterAutomaticSaves {
        self.windowCloseRequestPending = false
        if self.approveWindowClose(sender) { sender.close() }
      }
      return false
    }
    return approveWindowClose(sender)
  }
  private func approveWindowClose(_ sender: NSWindow) -> Bool {
    // With reminders enabled the window is only hidden. Asking to discard
    // edits here would leave those same edits in memory and in recovery.
    if calendarStatusItem != nil {
      focused?.unmarkText()
      if let session = current { flushDraftCheckpoint(session) }
      searchSidebar.suspendSearch()
      sender.orderOut(nil)
      return false
    }
    guard confirmClose() else { return false }
    terminationApproved = true
    mediaPreview?.close(); mathEditor?.close(); formatPopover?.close(); trashPanel?.close()
    return true
  }
  func windowWillClose(_ n: Notification) {
    guard n.object as? NSWindow === window else { return }
    rendererClosed = true
    recentDocuments.cancel()
    writingFocus?.finish()
    writingFocus = nil
    quickOpenPanel?.cancelOperation(nil)
    documentFind.dismiss()
    helpPanel?.close(); helpPanel = nil
    calendarWorkspace?.close()
    stopPomodoroTicker()
    stopCalendarReminders(); workspaceTodos.stop(); workspaceWatch?.stop()
    cancelAutomaticSaveTimer(); assetImportController?.cancel()
    mediaViews.forEach { $0.stop() }
    WorkspaceSearchSettings.shared.finishPendingRemoval()
    sessions.forEach { $0.releaseEditorResources() }
    recentEditors.forEach { $0.blocks.removeFromSuperview() }
    recentEditors.removeAll()
    sessions.removeAll(); terminationApproved = false
  }
  func confirmClose() -> Bool {
    let original = current
    do {
      let approved = try prepareToClose(sessions) { session in
        self.activateSession(session)
        return self.askToClose(session,action: "关闭窗口")
      }
      if !approved, let original { activateSession(original) }
      return approved
    } catch {
      if let original { activateSession(original) }
      restoreTabState()
      show(error)
      return false
    }
  }
  func buildMenu() {
    let main = NSMenu()
    let app = NSMenuItem()
    main.addItem(app)
    let appMenu = NSMenu()
    app.submenu = appMenu
    appMenu.addItem(withTitle: NativeLanguage.text("关于 Kangaroo"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let services = NSMenu(title: NativeLanguage.text("服务"))
    appMenu.addItem(withTitle: NativeLanguage.text("服务"), action: nil, keyEquivalent: "").submenu = services
    NSApp.servicesMenu = services
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: NativeLanguage.text("隐藏 Kangaroo"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(withTitle: NativeLanguage.text("隐藏其他"), action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(withTitle: NativeLanguage.text("全部显示"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: NativeLanguage.text("退出 Kangaroo Native"), action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    func menu(_ title: String, _ items: [(String, Selector, String)]) {
      let item = NSMenuItem()
      item.title = title
      main.addItem(item)
      let m = NSMenu(title: title)
      item.submenu = m
      for (title, action, key) in items {
        if [#selector(openWorkspace), #selector(importMarkdownFolder), #selector(saveDocument),
          #selector(exportMarkdown), #selector(closeCurrentTab), #selector(importLegacySettings),
          #selector(showSearch)].contains(action) {
          m.addItem(.separator())
        }
        let i = m.addItem(withTitle: title, action: action, keyEquivalent: key)
        i.target = self
        if action == #selector(importMarkdownFolder) || action == #selector(exportHTML) || action == #selector(showDocumentReplace) {
          i.keyEquivalentModifierMask = [.command, .option]
        }
      }
    }
    let english = NativeLanguage.current == "en"
    menu(
      "文件",
      [
        ("新建文档", #selector(newDocument), "n"), ("打开文档…", #selector(openDocument), "o"),
        (english ? "Quick Open…" : "快速打开…", #selector(showQuickOpen), "p"),
        (NativeLanguage.current == "en" ? "Reopen Closed Tab" : "重新打开关闭的标签页", #selector(reopenClosedTab), "T"),
        ("打开工作空间…", #selector(openWorkspace), "O"), ("关闭工作空间", #selector(closeWorkspace), "W"),
        ("导入 Markdown 文件夹…", #selector(importMarkdownFolder), "i"),
        ("导入 TextBundle…", #selector(importTextBundles), ""),
        ("保存", #selector(saveDocument), "s"),
        ("另存为…", #selector(saveDocumentAs), "S"),
        (english ? "Compare with Disk…" : "比较磁盘版本…", #selector(reviewSaveConflict), ""),
        (english ? "Export Markdown…" : "导出为 Markdown…", #selector(exportMarkdown), ""),
        ("导出为 HTML 单文件", #selector(exportHTML), "e"),
        ("导出为 PDF", #selector(exportPDF), ""),
        ("关闭标签页", #selector(closeCurrentTab), "w"),
        ("插入附件…", #selector(importAttachments), ""),
        ("回收站", #selector(showTrash), ""),
        ("导入 v3.0 设置…", #selector(importLegacySettings), ""),
        ("设置…", #selector(showSettings), ","),
      ])
    if let file = main.items.last?.submenu {
      installRecentMenu(in: file)
    }
    menu(
      "编辑",
      [
        ("撤销", #selector(undoEdit), "z"), ("重做", #selector(redoEdit), "Z"),
        ("搜索…", #selector(showSearch), "f"),
        (english ? "Find and Replace…" : "查找和替换…", #selector(showDocumentReplace), "f"),
        (english ? "Find Next" : "查找下一个", #selector(findNextInDocument), "g"),
        (english ? "Find Previous" : "查找上一个", #selector(findPreviousInDocument), "G"),
      ])
    let edit = main.items.last!.submenu!
    edit.addItem(.separator())
    for (t, s, k) in [
      ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"),
      ("粘贴", #selector(NSText.paste(_:)), "v"),
    ] { edit.addItem(withTitle: t, action: s, keyEquivalent: k) }
    edit.addItem(attachmentCopyItem())
    let editLink = edit.addItem(withTitle: NativeLanguage.text("编辑链接…"),
      action: #selector(editSelectedAttachmentLink(_:)), keyEquivalent: "")
    editLink.target = self
    edit.addItem(withTitle: NativeLanguage.text("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    menu(
      "格式",
      [
        ("加粗", #selector(bold), "b"), ("斜体", #selector(italic), "i"),
        ("下划线", #selector(underline), "u"),
        ("删除线", #selector(strike), ""), ("插入链接…", #selector(showToolbarLink(_:)), ""),
      ])
    menu(
      "公式",
      [("插入行内公式…", #selector(insertInlineMath), ""), ("插入块级公式…", #selector(insertBlockMath), "")])
    main.addItem(blockFormatMenu())
    main.addItem(tableMenuItem())
    main.addItem(themeMenu())
    menu("显示", [
      (english ? "Writing Focus" : "专注写作", #selector(toggleWritingFocus), "D"),
      ("工作空间", #selector(toggleWorkspacePane), ""),
      ("格式工具栏", #selector(toggleFormatPane), ""),
      ("附件", #selector(toggleAttachmentPane), ""),
    ])
    main.addItem(nativeWindowMenu(language: NativeLanguage.current))
    menu(english ? "Help" : "帮助", [
      (english ? "Kangaroo Help" : "Kangaroo 使用帮助", #selector(showNativeHelp), "?"),
      (english ? "Saving and Recovery" : "保存与恢复", #selector(showRecoveryHelp), ""),
      (english ? "Privacy and Support" : "隐私与支持", #selector(showSupportHelp), "")
    ])
    NativeLanguage.translateMenu(main)
    NSApp.mainMenu = main
    NSApp.helpMenu = main.items.last?.submenu
    helpPanel?.updateLanguage()
  }
  func button(_ title: String, _ action: Selector, _ symbol: String? = nil) -> NSButton {
    let b = symbol == nil ? NSButton(title: NativeLanguage.text(title), target: self, action: action)
      : BorderlessButton(title: NativeLanguage.text(title), target: self, action: action)
    b.bezelStyle = .recessed
    if let symbol {
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: b.title)
      b.imagePosition = .imageOnly
      b.isBordered = false
      b.toolTip = b.title
      b.setAccessibilityLabel(b.title)
    }
    return b
  }
  func stack(_ orientation: NSUserInterfaceLayoutOrientation) -> NSStackView {
    let s = NSStackView()
    s.orientation = orientation
    s.spacing = 0
    s.alignment = orientation == .vertical ? .leading : .top
    return s
  }
  func buildWindow() {
    window = DocumentWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Kangaroo Native"
    window.collectionBehavior.insert(.fullScreenPrimary)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.titlebarSeparatorStyle = .none
    window.minSize = NSSize(width: 850, height: 500)
    window.center()
    window.delegate = self
    let root = window.contentView!
    themeSurface(root, "top-bg")
    let split = documentSplit
    split.isVertical = true
    split.dividerStyle = .thin
    split.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    let splitHost = WindowLayoutHost(split)
    root.addSubview(splitHost)
    splitHost.translatesAutoresizingMaskIntoConstraints = false
    let left = workspacePane
    let center = NSView()
    let right = attachmentPane
    split.delegate = split
    left.setFrameSize(NSSize(width: workspacePaneWidth, height: 0))
    split.showWorkspace(left)
    split.addArrangedSubview(center)
    left.identifier = NSUserInterfaceItemIdentifier("theme-left")
    themeSurface(left, "left-sidebar-bg-start", "left-sidebar-bg-end")
    right.identifier = NSUserInterfaceItemIdentifier("theme-right")
    themeSurface(right, "right-sidebar-bg-start", "right-sidebar-bg-end")
    let header = WorkspaceHeaderView()
    header.owner = self
    workspaceHeaderView = header
    workspaceHeading.font = .systemFont(ofSize: 12, weight: .semibold)
    header.addSubview(workspaceHeading)
    for (title, symbol, artwork, action) in [
      ("新建文档", "doc.badge.plus", "document", #selector(newWorkspaceDocument)),
      ("新建文件夹", "folder.badge.plus", "folder", #selector(newWorkspaceFolder)),
      ("刷新目录树", "arrow.clockwise", "refresh", #selector(refreshWorkspace)),
      ("折叠目录树", "arrow.down.right.and.arrow.up.left", "foldTree", #selector(collapseWorkspace))
    ] {
      let button = chromeButton(title, symbol: symbol, action: action, side: 24)
      button.image = NavigationArtwork.images[artwork]
      workspaceHeaderButtons.append(button)
      header.addSubview(button)
    }
    workspaceCreateButton = workspaceHeaderButtons.first
    let openWorkspaceButton = chromeButton("打开工作空间", symbol: "folder", action: #selector(openWorkspace), side: 24)
    workspaceOpenButton = openWorkspaceButton
    header.addSubview(openWorkspaceButton)
    left.addArrangedSubview(header)
    header.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
    header.preferredHeight.isActive = true
    configureList(tree)
    tree.spacing = 2
    tree.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 10, right: 7)
    let treeScroll = WorkspaceTreeScrollView()
    treeScroll.owner = self
    treeScroll.registerForDraggedTypes([WorkspaceDragEntry.type, .fileURL])
    _ = scroll(tree, in: treeScroll)
    treeScroll.drawsBackground = false
    treeScroll.scrollerStyle = .overlay
    treeScroll.autohidesScrollers = true
    workspaceScroll = treeScroll
    let sidebarContent = NSView()
    left.addArrangedSubview(sidebarContent)
    sidebarContent.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
    workspaceContentHeight = sidebarContent.heightAnchor.constraint(equalTo: left.heightAnchor, constant: -30)
    workspaceContentHeight?.isActive = true
    searchSidebar.owner = self
    for content in [treeScroll, searchSidebar.view] {
      content.translatesAutoresizingMaskIntoConstraints = false
      sidebarContent.addSubview(content)
      NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: sidebarContent.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: sidebarContent.trailingAnchor),
        content.topAnchor.constraint(equalTo: sidebarContent.topAnchor),
        content.bottomAnchor.constraint(equalTo: sidebarContent.bottomAnchor),
      ])
    }
    searchSidebar.view.isHidden = true
    tabs.orientation = .horizontal
    tabs.spacing = 2
    tabs.distribution = .fillEqually
    tabs.alignment = .centerY
    tabs.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
    tabs.translatesAutoresizingMaskIntoConstraints = true
    tabScroll.automaticallyAdjustsContentInsets = false
    tabScroll.documentView = tabs
    tabScroll.drawsBackground = false
    tabScroll.hasHorizontalScroller = false
    tabScroll.hasVerticalScroller = false
    tabScroll.autohidesScrollers = true
    tabScroll.scrollerStyle = .overlay
    let navigation = buildNavigationRail(in: root)
    let topBar = WindowLayoutHost(buildDocumentBar())
    topBar.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(topBar)
    editorTopBar = topBar
    window.titleStrip = topBar
    let canvas = EditorCanvasView()
    canvas.onClipboardMenu = { [weak self] in self?.editorBlankMenu() }
    canvas.onBlankClick = { [weak self, weak canvas] point in
      guard let self, let canvas else { return }
      if let session = self.current, session.store.warning == nil,
        let index = session.document.children.indices.last,
        let lastCard = self.mediaViews.first(where: { $0.path == [index] }),
        point.y >= lastCard.convert(lastCard.bounds, to: canvas).maxY {
        self.paragraphAfterMedia(at: lastCard.path)
        return
      }
      let nearest = self.textViews.min {
        abs($0.convert(.zero, to: canvas).y - point.y)
          < abs($1.convert(.zero, to: canvas).y - point.y)
      }
      guard let nearest else { return }
      let local = nearest.convert(point, from: canvas)
      let end = (nearest.string as NSString).length
      let offset = local.y >= nearest.bounds.maxY ? end : nearest.characterIndexForInsertion(at: local)
      self.restoreSelection(EditorSelection(path: nearest.nodePath,
        range: NSRange(location: min(offset, end), length: 0)))
    }
    canvas.translatesAutoresizingMaskIntoConstraints = false
    editorScroll.documentView = canvas
    editorPage.install(blocks: blocks, on: canvas, in: editorScroll)
    editorScroll.registerForDraggedTypes(DroppedFile.editorTypes)
    editorScroll.acceptsAssets = { [weak self] in
      self?.current != nil && self?.current?.store.warning == nil
    }
    editorScroll.onAssetHover = { [weak self] in self?.assetDropLocation(at: $1, pasteboard: $0)?.indicator }
    editorScroll.onAssetDrop = { [weak self] in self?.dropAssets($0, at: $1) ?? false }
    editorScroll.hasVerticalScroller = true
    editorScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    editorScroll.autohidesScrollers = true
    editorScroll.scrollerStyle = .legacy
    editorScroll.verticalScroller?.controlSize = .small
    editorScroll.drawsBackground = false
    editorScroll.contentView.drawsBackground = false
    themeSurface(center, "editor-bg-start", "editor-bg-end")
    center.addSubview(editorScroll)
    documentFind.install(in: center, owner: self)
    editorScroll.translatesAutoresizingMaskIntoConstraints = false
    canvas.widthAnchor.constraint(equalTo: editorScroll.contentView.widthAnchor).isActive = true
    let tools = stack(.vertical)
    formatTools = tools
    buildFormatTools(tools)
    let toolScroll = scroll(tools, in: FormatToolScrollView())
    toolScroll.automaticallyAdjustsContentInsets = false
    toolScroll.drawsBackground = false
    themeSurface(toolScroll, "native-toolbar-bg")
    toolScroll.hasVerticalScroller = false
    toolScroll.verticalScrollElasticity = .none
    toolScroll.scrollerStyle = .overlay
    toolScroll.addChromeSeparator(.leading)
    center.addSubview(toolScroll)
    toolScroll.translatesAutoresizingMaskIntoConstraints = false
    formatScroll = toolScroll
    toolScroll.isHidden = sidebarLayoutDefaults?.string(forKey: "codex.toolbar.visibility.v1") == "hidden"
    formatWidth = toolScroll.widthAnchor.constraint(equalToConstant: toolScroll.isHidden ? 0 : 36)
    NSLayoutConstraint.activate([
      formatWidth,
      editorScroll.leadingAnchor.constraint(equalTo: center.leadingAnchor),
      editorScroll.trailingAnchor.constraint(equalTo: toolScroll.leadingAnchor),
      editorScroll.topAnchor.constraint(equalTo: documentFind.bottomAnchor),
      editorScroll.bottomAnchor.constraint(equalTo: center.bottomAnchor),
      toolScroll.trailingAnchor.constraint(equalTo: center.trailingAnchor, constant: -1),
      toolScroll.topAnchor.constraint(equalTo: center.topAnchor, constant: 2),
      toolScroll.bottomAnchor.constraint(equalTo: center.bottomAnchor),
    ])
    installOutline(in: center)
    let rightHeader = stack(.horizontal)
    rightHeader.alignment = .centerY
    rightHeader.spacing = 6
    rightHeader.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 8)
    let heading = sidebarHeading("附件")
    attachmentTitle = heading
    rightHeader.addArrangedSubview(heading)
    attachmentCount.identifier = .init("theme-muted")
    attachmentCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    rightHeader.addArrangedSubview(attachmentCount)
    rightHeader.addArrangedSubview(NSView())
    let newFile = chromeButton("新建附件", symbol: "doc.badge.plus", action: #selector(newAttachmentFile))
    attachmentNewFileButton = newFile
    rightHeader.addArrangedSubview(newFile)
    let addAttachment = chromeButton("添加未引用附件", symbol: "plus", action: #selector(pickUnreferencedAttachments))
    attachmentAddButton = addAttachment
    rightHeader.addArrangedSubview(addAttachment)
    right.addArrangedSubview(rightHeader)
    rightHeader.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
    rightHeader.heightAnchor.constraint(equalToConstant: 36).isActive = true
    rightHeader.addChromeSeparator(.bottom)
    configureList(attachments)
    attachments.spacing = 2
    attachments.edgeInsets = NSEdgeInsets(top: 4, left: 7, bottom: 10, right: 7)
    _ = scroll(attachments, in: attachmentScroll)
    attachmentScroll.wantsLayer = true
    attachmentScroll.registerForDraggedTypes(DroppedFile.fileTypes + [SidebarAttachmentDrag.type])
    attachmentScroll.canImport = { [weak self] in self?.current?.store.isMarkdownFile == false && self?.current?.store.warning == nil }
    attachmentScroll.onImport = { [weak self] in self?.acceptAttachmentSidebarDrop($0) ?? false }
    attachmentScroll.drawsBackground = false
    attachmentScroll.scrollerStyle = .overlay
    attachmentScroll.autohidesScrollers = true
    right.addArrangedSubview(attachmentScroll)
    attachmentScroll.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
    attachmentScroll.heightAnchor.constraint(equalTo: right.heightAnchor, constant: -36).isActive =
      true
    let footer = stack(.horizontal)
    footer.alignment = .centerY
    footer.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
    root.addSubview(footer)
    footer.translatesAutoresizingMaskIntoConstraints = false
    restoreDetailLayout()
    documentSplit.onDetailResize = { [weak self] in self?.saveDetailLayout(visibilityChanged:false) }
    let detailRail = buildDetailRail(in: root, beside: splitHost)
    footer.addArrangedSubview(status)
    footer.addArrangedSubview(NSView())
    status.lineBreakMode = .byTruncatingTail
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    revealConflictButton.bezelStyle = .rounded
    revealConflictButton.controlSize = .small
    revealConflictButton.target = self
    revealConflictButton.action = #selector(revealPreservedCopy)
    revealConflictButton.isHidden = true
    footer.addArrangedSubview(revealConflictButton)
    reviewConflictButton.bezelStyle = .rounded
    reviewConflictButton.controlSize = .small
    reviewConflictButton.target = self
    reviewConflictButton.action = #selector(reviewSaveConflict)
    reviewConflictButton.isHidden = true
    footer.addArrangedSubview(reviewConflictButton)
    conflictSaveAs.bezelStyle = .rounded
    conflictSaveAs.controlSize = .small
    conflictSaveAs.target = self
    conflictSaveAs.action = #selector(saveDocumentAs)
    conflictSaveAs.isHidden = true
    footer.addArrangedSubview(conflictSaveAs)
    statusHeight = footer.heightAnchor.constraint(equalToConstant: 22)
    editorLeading = splitHost.leadingAnchor.constraint(equalTo: navigation.trailingAnchor)
    editorTrailing = splitHost.trailingAnchor.constraint(equalTo: detailRail.leadingAnchor)
    NSLayoutConstraint.activate([
      topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      topBar.topAnchor.constraint(equalTo: root.topAnchor),
      topBar.heightAnchor.constraint(equalToConstant: 38),
      editorLeading, editorTrailing,
      splitHost.topAnchor.constraint(equalTo: topBar.bottomAnchor),
      splitHost.bottomAnchor.constraint(equalTo: footer.topAnchor),
      footer.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
      footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      statusHeight,
    ])
    themeSurface(footer, "top-tabs-bg")
    footer.addChromeSeparator(.top)
    status.font = .systemFont(ofSize: 11)
    status.lineBreakMode = .byTruncatingTail
    status.textColor = .secondaryLabelColor
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    loadDisplayPreferences()
    reloadWorkspaceTree()
    render()
    refreshLanguage()
  }
  func configureList(_ s: NSStackView) {
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = 6
  }
  func scroll(_ s: NSStackView, in v: NSScrollView = NSScrollView()) -> NSScrollView {
    v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    let canvas = FlippedView()
    v.documentView = canvas
    v.hasVerticalScroller = true
    v.contentView.drawsBackground = false
    canvas.translatesAutoresizingMaskIntoConstraints = false
    canvas.widthAnchor.constraint(equalTo: v.contentView.widthAnchor).isActive = true
    installList(s, on: canvas)
    return v
  }
  func installList(_ s: NSStackView, on canvas: NSView) {
    canvas.addSubview(s)
    s.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      s.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
      s.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
      s.topAnchor.constraint(equalTo: canvas.topAnchor),
      s.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
    ])
  }
  func clear(_ s: NSStackView) {
    for v in s.arrangedSubviews {
      s.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
  }
  func show(_ error: Error) {
    if NativeRuntime.checking {
      fputs("FAIL unexpected UI error: \(error.localizedDescription)\n", stderr)
      exit(1)
    }
    let a = NSAlert(error: error)
    a.runModal()
  }
  @objc func openDocument() {
    if rendererClosed { revealAppWindow().openDocument(); return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = true
    p.message = NativeLanguage.text("打开 Kangaroo 或 Markdown 文档，或导入 TextBundle。")
    p.treatsFilePackagesAsDirectories = false
    p.allowsMultipleSelection = true
    if p.runModal() == .OK { p.urls.forEach(open) }
  }
  func open(_ url: URL) {
    // AppKit may deliver open-file Apple events during finishLaunching, before
    // applicationDidFinishLaunching has created the editor window.
    guard window != nil else {
      pendingOpenURLs.append(url)
      return
    }
    do {
      let url = try standaloneMarkdownURL(url) ?? url
      try requireOutsideDrafts(url)
      let ext = url.pathExtension.lowercased()
      let isTextBundle = ext == "textbundle" || (ext != "kangaroo" && WorkspaceFiles.isBundle(url))
      guard let url = try isTextBundle ? openTextBundle(url) : url else { return }
      if isTextBundle { try requireOutsideDrafts(url) }
      try TrashStore(root: TrashStore.root(for: url, workspace: workspace)).recover()
      let existing = sessions.firstIndex { $0.store.url.path == url.standardizedFileURL.path }
      let destination: Session
      if let existing {
        destination = sessions[existing]
      } else {
        let store = try LegacyImport.markdownExtensions.contains(ext) && !isTextBundle
          ? BundleStore.openMarkdown(url)
          : BundleStore.openCompatible(
          url,
          workspaceRoot: workspace.flatMap {
            url.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/") ? $0 : nil
          }, legacyCacheDirectory: legacyDatabaseCacheDirectory)
        destination = Session(store)
      }
      // Keep the calendar and previous focus intact until the destination is ready.
      calendarWorkspace?.close()
      let previous = current
      captureTabState()
      if existing == nil { sessions.append(destination) }
      activeIndex = existing ?? (sessions.count - 1)
      if let pending = unavailablePins.firstIndex(where: { $0.path == destination.store.url.path }) {
        unavailablePins.remove(at: pending)
        destination.pinned = true
        normalizeTabOrder()
        persistPinnedTabs()
      }
      render(switchingFrom: previous)
      restoreTabState()
      syncWorkspaceEntry(to: current)
      noteRecentDocument(destination)
      cleanupKnownTrashRoots()
    } catch { show(error) }
  }
  @objc func newDocument() {
    if rendererClosed { revealAppWindow().newDocument(); return }
    do { try newUntitledDocument() } catch { show(error) }
  }
  @objc func openWorkspace() {
    if rendererClosed { revealAppWindow().openWorkspace(); return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    if p.runModal() == .OK, let url = p.url {
      setWorkspaceRoot(url)
      showWorkspacePane()
    }
  }
  @objc func selectTab(_ sender: NSButton) {
    guard let tab = sender as? ThemeTabButton, let session = tab.session else { return }
    activateSession(session)
  }
  func refreshTitle() {
    writingFocus?.update(current)
    refreshTabIndicators()
    let canAddAttachments = current?.store.isMarkdownFile == false && current?.store.warning == nil
    attachmentAddButton?.isEnabled = canAddAttachments
    attachmentNewFileButton?.isEnabled = canAddAttachments
    refreshWorkspaceSelection()
    window.title = (current?.title ?? "Kangaroo") + " — Native"
    window.isDocumentEdited = current?.dirty ?? false
    conflictSaveAs.title = NativeLanguage.current == "en" ? "Save As…" : "另存为…"
    conflictSaveAs.isHidden = current?.saveConflict != true
    updateConflictButton(reviewConflictButton)
    revealConflictButton.title = NativeLanguage.current == "en" ? "Show Copy in Finder" : "在访达中显示副本"
    revealConflictButton.toolTip = current?.preservedConflictURL?.path
    revealConflictButton.isHidden = current?.preservedConflictURL == nil
    let safeNotice: String? = NativeRuntime.safeMode
      ? (NativeLanguage.current == "en"
        ? "Safe Mode · Settings are temporary. Documents still save normally."
        : "安全启动 · 本次设置仅临时生效，文档仍正常保存。") : nil
    updateDocumentStatus(current?.store.warning ?? [
      current?.store.recoveryNotice, current?.draftNotice, safeNotice, current == nil ? nil : documentSaveStatus
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
      visible: NativeRuntime.safeMode || current?.store.warning != nil || current?.store.recoveryNotice != nil
        || current?.automaticSaveError != nil || current?.draftNotice != nil)
  }
  func render(switchingFrom previous: Session? = nil, retainingBottom: CGFloat = 0) {
    viewportRevision &+= 1
    editorPage.retainVisibleBottom(retainingBottom)
    todoJumpHighlight?.removeFromSuperview()
    editorPage.apply(widthPercent: navigationLayoutPreferences().editor)
    (formatPopover as? InlineTodoDatePicker)?.close()
    editorScroll.showInsertionIndicator(nil)
    lastMarkdownInput = nil
    attachmentNameEditor?.dismiss(); attachmentNameEditor = nil
    rebuilding = true
    pointerGesture = nil
    var reusedEditor = false
    defer {
      rebuilding = false
      paintTheme(skipEditor: reusedEditor)
      updateOutline()
      scheduleViewportRefresh()
      searchSidebar.documentChanged()
    }
    clearDocumentSelection()
    clearTableSelection()
    clearMediaSelection()
    focused = nil
    viewportWork?.cancel()
    viewportWork = nil
    renderTabs(reusingButtons: previous != nil)
    var attachmentPaths = current.map { AttachmentLocations.paths($0.document) } ?? []
    if let session = current, session.attachmentLocations.reconcile(session, paths: attachmentPaths) {
      attachmentPaths = AttachmentLocations.paths(session.document)
    }
    let restored = prepareEditor(switchingFrom: previous)
    reusedEditor = restored != nil
    editorWelcome?.removeFromSuperview()
    editorWelcome = nil
    editorPage.isHidden = current == nil
    formatTools?.isHidden = current == nil
    formatScroll?.alphaValue = current == nil ? 0 : 1
    formatWidth.constant = current == nil || formatScroll?.isHidden == true ? 0 : 36
    if let s = current {
      if !reusedEditor {
        if s.store.warning == nil {
          // Merely redisplaying a tab must not invalidate its cached search hits.
          let editable = withTrailingEditorParagraph(s.document)
          if editable.children.count != s.document.children.count { s.document = editable }
        }
        renderDocumentBlocks(s.document.children)
      }
      s.reconnectVideos(in: mediaViews)
      s.attachmentLocations.observe(s, paths: attachmentPaths, rendered: mediaViews)
      if s.attachmentLocations.pendingSave { scheduleAttachmentSave(s) }
    } else {
      showEditorWelcome()
    }
    rebuildAttachmentSidebar(reusing: restored?.sidebar)
    displayedTodos = nil
    refreshDocumentTodos()
    updateAttachmentWatcher()
    updatePaneButtons()
    refreshTitle()
  }
  func render(_ node: JSONValue, path: [Int], into parent: NSStackView,
    orderedMarker: (label: String, width: CGFloat, typed: Bool)? = nil, textIndex: Int? = nil) {
    switch node.type {
    case "paragraph", "heading", "codeBlock":
      var displayNode = node
      let enclosingItem = current?.document.node(at: Array(path.dropLast())) ?? .null
      if enclosingItem.type == "taskItem", path.last == 0,
        enclosingItem["attrs"]["headingLevel"].int > 0
      {
        displayNode["type"] = .string("heading")
        displayNode["attrs"]["level"] = enclosingItem["attrs"]["headingLevel"]
      }
      let text = BlockTextView()
      text.nodePath = path
      describeTextBlock(text, node: displayNode, parent: enclosingItem)
      text.baseFont = RichText.font(for: displayNode)
      if displayNode.type == "paragraph" && (typography.editorFont != "editor-system" || typography.editorFontSize != 16) {
        text.baseFont = typography.font(editor: true, size: CGFloat(typography.editorFontSize))
      }
      let enclosingCell = (0..<path.count).reversed().map {
        current?.document.node(at: Array(path.prefix($0))) ?? .null
      }.first { ["tableCell", "tableHeader"].contains($0.type) }
      if let cell = enclosingCell, displayNode.type != "codeBlock" {
        text.cellBackground = RichText.color(cell["attrs"]["backgroundColor"].string)
      }
      if enclosingCell?.type == "tableHeader", displayNode.type == "paragraph" {
        text.baseFont = .boldSystemFont(ofSize: text.baseFont.pointSize)
      }
      if ["tableCell", "tableHeader"].contains(enclosingItem.type), displayNode.type == "paragraph" {
        text.tableLineHeight = text.baseFont.pointSize * typography.editorLineHeight
      }
      if parent === blocks || parent is ParagraphPage, ["paragraph", "heading"].contains(displayNode.type) {
        text.headingStyle = EditorHeadingStyle(displayNode, baseSize: CGFloat(typography.editorFontSize))
        text.layoutManager?.typesetter = EditorTextTypesetter()
        let size = text.headingStyle?.size ?? CGFloat(typography.editorFontSize)
        text.baseFont = typography.font(editor: true, size: size, bold: text.headingStyle != nil)
        text.layoutManager?.delegate = text
        text.textStorage?.delegate = text
        text.editorLineHeight = floor(size * (text.headingStyle == nil ? typography.editorLineHeight : 1.25) * 64) / 64
      }
      text.isRichText = true
      text.displaysLinkToolTips = true
      text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
      text.isEditable = current?.store.warning == nil
      text.allowsUndo = false
      text.isAutomaticQuoteSubstitutionEnabled = false
      text.isAutomaticDashSubstitutionEnabled = false
      text.drawsBackground = false
      text.textContainerInset = NSSize(width: 0, height: text.tableLineHeight == nil && text.editorLineHeight == nil ? 4 : 0)
      text.textContainer?.lineFragmentPadding = 0
      text.isVerticallyResizable = true
      text.isHorizontallyResizable = false
      text.textContainer?.widthTracksTextView = true
      text.textStorage?.setAttributedString(text.renderedText(displayNode))
      text.typingAttributes = text.attributes(for: .text(""))
      text.delegate = self
      text.onFocus = { [weak self] in
        self?.clearTableSelection()
        self?.clearMediaSelection()
        if self?.updatingDocumentSelection != true { self?.clearDocumentSelection() }
        self?.focused = $0
        if self?.updatingDocumentSelection != true { self?.refreshFormatTools() }
        self?.syncOutlineToCaret()
      }
      text.onLinkMenu = { [weak self] in self?.linkContextMenu($0, event: $1) }
      text.onDoubleClick = { [weak self] in
        self?.handleMathDoubleClick($0, event: $1) == true || self?.handleLinkDoubleClick($0, event: $1) == true
      }
      text.onMenu = { [weak self] in
        self?.tableContext($0) == nil ? nil : self?.tableMenuItem().submenu
      }
      text.onPrepareTyping = { [weak self] in self?.prepareLinkTyping($0) }
      text.onBeginComposition = { [weak self] in self?.beginComposition($0) }
      text.onEndComposition = { [weak self] in self?.finishComposition($0) }
      text.onCancelComposition = { [weak self] in self?.cancelComposition() ?? false }
      text.onPointer = { [weak self] in
        self?.handleDocumentPointer($0, event: $1, dragging: $2) ?? false
      }
      text.onPointerEnd = { [weak self] in self?.pointerGesture = nil }
      text.onSelectAll = { [weak self] in self?.selectEntireDocument() }
      text.onCopy = { [weak self] cut in self?.copyDocumentSelection(cut: cut) ?? false }
      text.onPaste = { [weak self] in self?.pasteDocument() ?? false }
      text.registerForDraggedTypes(DroppedFile.editorTypes)
      text.assetDropTarget = editorScroll
      text.onReplaceSelection = { [weak self] in self?.replaceDocumentSelection(with: $0) ?? false }
      text.onSoftBreak = { [weak self] in
        self?.replaceDocumentSelection(with: "\n", softBreak: true) ?? false
      }
      text.hasDocumentSelection = { [weak self] in self?.documentSelection != nil }
      text.onDocumentNavigation = { [weak self, weak text] action in
        guard let self, let text, self.textViews.contains(where: { $0 === text }) else { return false }
        return self.navigateDocument(action)
      }
      text.onMoveUnit = { [weak self] view, forward, extending, paragraph in
        self?.moveTextUnit(view, forward: forward, extending: extending, paragraph: paragraph) == true
      }
      text.onMoveBoundary = { [weak self] in
        self?.moveAcrossDocument($0, forward: $1, extending: $2) ?? false
      }
      text.onMathArrow = { [weak self] in self?.moveAtInlineFormula($0, forward: $1) == true }
      text.onMoveVertical = { [weak self] in
        self?.moveVertically($0, forward: $1, extending: $2) ?? false
      }
      text.onNewline = { [weak self] in
        self?.replaceDocumentSelection(with: "\n") == true
          || self?.exitMarkdownCode($0) == true || self?.splitBlock($0) == true
      }
      text.onMarkdownShortcut = { [weak self] in self?.applyMarkdownShortcut($1, in: $0) == true }
      text.onUndoMarkdownInput = { [weak self] in self?.undoMarkdownInput($0) == true }
      text.onBoundaryDelete = { [weak self] in self?.joinBlock($0, backward: $1) ?? false }
      text.onIndent = { [weak self] in self?.handleTab($0, backward: $1) ?? false }
      let textContainerView: NSView
      if node.type == "codeBlock" {
        textContainerView = NativeCodeScrollView(text: text)
      } else {
        textContainerView = text
      }
      if let textIndex { parent.insertArrangedSubview(textContainerView, at: textIndex) }
      else { parent.addArrangedSubview(textContainerView) }
      textContainerView.translatesAutoresizingMaskIntoConstraints = false
      textContainerView.widthAnchor.constraint(
        equalTo: parent.widthAnchor, constant: -(parent.edgeInsets.left + parent.edgeInsets.right)
      ).isActive = true
      textViews.append(text)
    case "bulletList", "orderedList", "taskList", "blockquote":
      let nested = node.type == "blockquote" ? NativeQuoteStack() : stack(.vertical)
      nested.orientation = .vertical
      nested.alignment = .leading
      nested.spacing = 6
      nested.edgeInsets = NSEdgeInsets(
        top: node.type == "blockquote" ? 6 : 0, left: node.type == "blockquote" ? 16 : 0,
        bottom: node.type == "blockquote" ? 6 : 0, right: node.type == "blockquote" ? 10 : 0)
      if let textIndex { parent.insertArrangedSubview(nested, at: textIndex) }
      else { parent.addArrangedSubview(nested) }
      formulaGapContainers[path] = nested
      nested.widthAnchor.constraint(
        equalTo: parent.widthAnchor, constant: -(parent.edgeInsets.left + parent.edgeInsets.right)
      ).isActive = true
      if node.type == "orderedList" {
        let labels = node.children.indices.map {
          OrderedListMarker.label(start: OrderedListMarker.start(in: node["attrs"]), index: $0, style: node["attrs"]["type"].string, forDisplay: true)
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        let typed = ["a", "A", "i", "I"].contains(node["attrs"]["type"].string)
        let widest = typed ? 0 : labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        for (i, c) in node.children.enumerated() {
          render(c, path: path + [i], into: nested, orderedMarker: (labels[i], typed ? 27.5 : max(22, ceil(widest) + 4), typed))
        }
      } else {
        for (i, c) in node.children.enumerated() { render(c, path: path + [i], into: nested) }
      }
    case "listItem", "taskItem":
      let row = stack(.horizontal)
      row.spacing = orderedMarker?.typed == true ? 12.5 : 5
      parent.addArrangedSubview(row)
      formulaGapContainers[path] = row
      row.widthAnchor.constraint(
        equalTo: parent.widthAnchor, constant: -(parent.edgeInsets.left + parent.edgeInsets.right)
      ).isActive = true
      let marker: NSView
      var laneWidth: CGFloat = 22
      if node.type == "taskItem" {
        let b = NativeTaskCheckbox()
        b.target = self
        b.action = #selector(toggleTask(_:))
        b.state = node["attrs"]["checked"].bool ? .on : .off
        b.identifier = NSUserInterfaceItemIdentifier(path.map(String.init).joined(separator: "."))
        b.setAccessibilityLabel(NativeLanguage.text("完成待办"))
        marker = b
      } else if let orderedMarker {
        let label = NSTextField(labelWithString: orderedMarker.label)
        label.font = orderedMarker.typed ? RichText.font(for: .paragraph()) : .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        if !orderedMarker.typed {
          label.identifier = .init("theme-muted")
          label.textColor = NativeTheme.color("text-soft")
        }
        label.alignment = .right
        laneWidth = orderedMarker.width
        marker = label
      } else {
        marker = ListBulletMark()
      }
      let lane = ListMarkerLane(marker, allowsOverhang: orderedMarker?.typed == true)
      row.addArrangedSubview(lane)
      let content = stack(.vertical)
      content.spacing = 6
      row.addArrangedSubview(content)
      NSLayoutConstraint.activate([
        lane.widthAnchor.constraint(equalToConstant: laneWidth),
        lane.heightAnchor.constraint(equalTo: content.heightAnchor),
        content.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -(laneWidth + row.spacing)),
      ])
      let firstTextIndex = textViews.count
      for (i, c) in node.children.enumerated() { render(c, path: path + [i], into: content) }
      let first = textViews.indices.contains(firstTextIndex) ? textViews[firstTextIndex] : nil
      if node.type == "taskItem", let first { configureInlineDate(first, task: node, path: path) }
      lane.align(to: first)
    case "table":
      renderTable(node, path: path, into: parent, index: textIndex)
    case "horizontalRule", "kangarooBlockMath", "image", "kangarooAttachment", "kangarooPdf", "kangarooVideo":
      renderMedia(node, path: path, into: parent, index: textIndex)
    default:
      let label = node["attrs"]["label"].string
      let display =
        node.type.contains("Math")
        ? node["attrs"]["latex"].string : (label.isEmpty ? node.type : label)
      let card = button(display, #selector(openAttachment(_:)))
      card.bezelStyle = .rounded
      card.toolTip = NativeLanguage.text("原节点及全部属性保留；此块的原生编辑尚未完成。")
      if let session = current,
        (try? assetURL(node["attrs"]["href"].string, session: session)) != nil
      {
        card.identifier = NSUserInterfaceItemIdentifier(node["attrs"]["href"].string)
      } else {
        card.isEnabled = false
      }
      parent.insertArrangedSubview(card, at: textIndex ?? parent.arrangedSubviews.count)
    }
  }
  @objc func openAttachment(_ sender: NSButton) {
    if let reference = sender.identifier?.rawValue, let session = current {
      previewAsset(reference, title: sender.title, session: session)
    }
  }
  func change(
    _ document: JSONValue, session: Session, rerender: Bool, afterSelection: EditorSelection? = nil,
    afterPosition: Int? = nil, undoSelection: EditorSelection? = nil, assets: [String: Data]? = nil,
    directories: Set<String>? = nil, preserveHistoryStep: Bool = false, historyTextPath: [Int]? = nil,
    normalizedTyping: Bool = false, preserveViewport: Bool = false
  ) {
    lastTaskClick = nil
    lastTypingStep = nil
    let previous = session.document
    let document = withTrailingEditorParagraph(
      normalizedTyping || session.undo.isUndoing || session.undo.isRedoing
      ? document : normalizeChangedLinks(document, previous: previous))
    let previousAssets = session.stagedAssets
    let nextAssets = assets ?? previousAssets
    let previousDirectories = session.stagedDirectories
    let nextDirectories = directories ?? previousDirectories
    guard
      preserveHistoryStep || previous != document || previousAssets != nextAssets || previousDirectories != nextDirectories
    else {
      if let afterPosition, session === current { restoreSelection(point(for: afterPosition)) }
      return
    }
    scheduleReminderScan()
    let before = undoSelection ?? selection()
    let ownGroup = session.undo.groupingLevel == 0
    if ownGroup { session.undo.beginUndoGrouping() }
    session.undo.registerUndo(withTarget: self) { target in
      target.change(
        previous, session: session, rerender: true, afterSelection: before, assets: previousAssets,
        directories: previousDirectories, preserveHistoryStep: preserveHistoryStep, historyTextPath: historyTextPath)
    }
    if ownGroup { session.undo.endUndoGrouping() }
    lastMarkdownInput = nil
    if session.undo.isUndoing || session.undo.isRedoing {
      session.restoreManagedImages(in: document)
    }
    session.setEditedDocument(document, typedBlock: normalizedTyping ? historyTextPath : nil)
    session.stagedAssets = nextAssets
    session.stagedDirectories = nextDirectories
    // Resolve paste/link destinations against the normalized document. Restoring
    // the obsolete range first can scroll to an unrelated block.
    let afterSelection = afterPosition.flatMap { point(for: $0) } ?? afterSelection
    let destination = afterSelection ?? before
    let historyAnchor = rerender ? historyEditAnchor(previous: previous, session: session,
      destination: destination, typedPath: historyTextPath) : nil
    // Reserve the visible bottom before TextKit shortens the edited line.
    let bottom: CGFloat
    if historyAnchor != nil {
      bottom = editorScroll.contentView.bounds.maxY
    } else {
      bottom = rerender ? bottomAfterDeletingLine(previous, document, destination: afterSelection) : 0
    }
    if bottom > 0 { editorPage.retainVisibleBottom(bottom) }
    // Capture before an incremental update replaces the original TextKit rows.
    lazy var editAnchor = historyAnchor ?? paragraphEditAnchor(before: before, after: destination,
      previous: previous, document: document)
    let structuralAnchor = rerender && previous.children.count != document.children.count ? editAnchor : nil
    func restoreAfterUpdate() {
      if let anchor = historyAnchor ?? structuralAnchor, let destination {
        restoreParagraphAnchor(anchor, selection: destination, pagesRebuilt: false)
      } else {
        restoreSelection(destination)
      }
    }
    if rerender && preserveViewport {
      renderKeepingViewport(selection: destination, preferTop: true, previous: previous)
    } else if rerender, let historyTextPath, previousAssets == nextAssets, previousDirectories == nextDirectories,
      restoreHistoryText(at: historyTextPath, previous: previous, session: session) {
      restoreAfterUpdate()
    } else if rerender, previousAssets == nextAssets, previousDirectories == nextDirectories,
      updateParagraphRange(from: previous, in: session, destination: afterSelection)
        || updateParagraphTail(from: previous, in: session) {
      refreshTitle()
      updateOutline()
      searchSidebar.documentChanged()
      restoreAfterUpdate()
      // An empty TextKit range can have no glyph rectangle. Reveal just
      // the new line when it would otherwise sit below the clip view.
      if let line = focused, line.string.isEmpty, line.superview === blocks {
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = editorScroll.contentView
        let edge = line.convert(line.bounds, to: clip).maxY
        if edge > clip.bounds.maxY { scrollDocument(to: edge - clip.bounds.height + 4) }
      }
    } else if rerender, updateMediaRange(from: previous, in: session) {
      restoreAfterUpdate()
    } else if rerender {
      let clip = editorScroll.contentView
      let offset = clip.bounds.origin
      let anchor = editAnchor
      let retainedBottom = anchor != nil && offset.y > 0 ? clip.bounds.maxY : bottom
      if let index = anchor?.path.first,
        previousAssets == nextAssets, previousDirectories == nextDirectories,
        updateFormattedBlock(from: previous, in: session, at: index) {
        editorPage.retainVisibleBottom(retainedBottom)
        refreshTitle()
        updateOutline()
        searchSidebar.documentChanged()
        scheduleViewportRefresh()
      } else {
        render(retainingBottom: retainedBottom)
      }
      if let anchor, let destination {
        restoreParagraphAnchor(anchor, selection: destination)
      } else {
        if offset != .zero || clip.bounds.origin != .zero {
          window.contentView?.layoutSubtreeIfNeeded()
          clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: offset, size: clip.bounds.size)).origin)
          editorScroll.reflectScrolledClipView(clip)
        }
        restoreSelection(destination)
      }
    } else {
      if !normalizedTyping || session !== current || window.isDocumentEdited != session.dirty {
        refreshTitle()
      }
      if session === current {
        let plainBodyEdit = normalizedTyping && historyTextPath?.count == 1
          && historyTextPath.map { document.node(at: $0).type != "heading" } == true
        if !plainBodyEdit { scheduleOutlineUpdate() }
      }
    }
    refreshFormatTools()
    searchSidebar.schedule()
    if current === session { refreshDocumentTodos() }
    scheduleDraftCheckpoint(session)
    scheduleAutomaticSave(session)
  }
  func textDidChange(_ notification: Notification) {
    guard !rebuilding, let text = notification.object as? BlockTextView,
      textViews.contains(where: { $0 === text }), let s = current
    else {
      return
    }
    if text.hasMarkedText() {
      text.invalidateIntrinsicContentSize()
      return
    }
    var node = s.document.node(at: text.nodePath)
    node["content"] = .array(RichText.encode(text.attributedString(), blockType: node.type))
    let typedNode = node
    if let normalized = try? EditableLinks.normalize(node, preserveLegacyLabels: true) {
      node = normalized
    }
    if node != typedNode {
      let ranges = text.selectedRanges
      text.textStorage?.setAttributedString(text.renderedText(node))
      text.selectedRanges = ranges
    }
    var doc = s.document
    doc.replace(at: text.nodePath, with: node)
    if text.insertingDateTrigger, let path = text.inlineTaskPath {
      var task = doc.node(at: path)
      if task.type == "taskItem" && task["attrs"]["id"].string.isEmpty {
        task["attrs"]["id"] = .string("task-" + UUID().uuidString.lowercased())
        doc.replace(at: path, with: task)
      }
    }
    if let composition = pendingComposition, composition.session === s {
      pendingComposition = nil
      s.document = composition.original
      change(doc, session: s, rerender: false, undoSelection: composition.selection)
    } else {
      changeTypedText(doc, in: s, text: text)
    }
    pendingTypingSelection = nil
    pendingReplacementRange = nil
    refreshFormatTools()
    text.invalidateIntrinsicContentSize()
    (text.enclosingScrollView as? NativeCodeScrollView)?.updateTextSize()
    if let tableScroll = text.enclosingScrollView as? NativeTableScrollView {
      tableScroll.needsLayout = true
    }
  }
  func textView(
    _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
    replacementString: String?
  ) -> Bool {
    if let text = textView as? BlockTextView, textViews.contains(where: { $0 === text }) {
      let range = text.selectedRange()
      pendingReplacementRange = affectedCharRange
      pendingTypingSelection = EditorSelection(path: text.nodePath, range: range,
        headAtStart: range.length > 0 && text.selectionAnchorOffset == NSMaxRange(range))
    }
    return true
  }
  func textViewDidChangeSelection(_ notification: Notification) {
    guard !rebuilding, let text = notification.object as? BlockTextView,
      window.firstResponder === text, textViews.contains(where: { $0 === text })
    else { return }
    if text.typingAttributes[.attachment] != nil {
      text.typingAttributes = text.attributes(for: .text(""))
    }
    // applyDocumentSelection assigns the final focus and refreshes tools once.
    // Resetting hundreds of cell views must not repeatedly scan the document.
    guard !updatingDocumentSelection else { return }
    if let input = lastMarkdownInput,
      input.path != text.nodePath || text.selectedRange() != NSRange(location: input.offset, length: 0) {
      lastMarkdownInput = nil
    }
    clearDocumentSelection()
    clearMediaSelection()
    focused = text
    refreshFormatTools()
    syncOutlineToCaret()
  }
  func splitBlock(_ text: BlockTextView) -> Bool {
    guard let s = current, text.isEditable, !text.hasMarkedText() else { return false }
    var node = s.document.node(at: text.nodePath)
    guard ["paragraph", "heading"].contains(node.type), let index = text.nodePath.last else {
      return false
    }
    let range = text.selectedRange()
    let value = text.attributedString()
    node["content"] = .array(
      RichText.encode(value.attributedSubstring(from: NSRange(location: 0, length: range.location)))
    )
    var next = JSONValue.paragraph()
    next["content"] = .array(
      RichText.encode(
        value.attributedSubstring(
          from: NSRange(location: NSMaxRange(range), length: value.length - NSMaxRange(range)))))
    if let edit = ListEditing.split(
      s.document, blockPath: text.nodePath, left: node, right: next,
      atEnd: range.length == 0 && range.location == value.length)
    {
      change(
        edit.document, session: s, rerender: true,
        afterSelection: EditorSelection(
          path: edit.focusPath, range: NSRange(location: 0, length: 0)))
      return true
    }
    let parentPath = Array(text.nodePath.dropLast())
    var parent = s.document.node(at: parentPath)
    var children = parent.children
    children[index] = node
    children.insert(next, at: index + 1)
    parent["content"] = .array(children)
    var doc = s.document
    doc.replace(at: parentPath, with: parent)
    change(
      doc, session: s, rerender: true,
      afterSelection: EditorSelection(
        path: parentPath + [index + 1], range: NSRange(location: 0, length: 0)))
    return true
  }
  @objc func addParagraph() {
    guard let s = current, s.store.warning == nil else { return }
    var doc = s.document
    var nodes = doc.children
    nodes.append(.paragraph())
    doc["content"] = .array(nodes)
    change(doc, session: s, rerender: true)
    ensureParagraph(at: [nodes.count - 1])
    if let last = textViews.last {
      window.makeFirstResponder(last)
      last.scrollToVisible(last.bounds)
    }
  }
  @objc func toggleTask(_ sender: NSButton) {
    applyTaskCheckbox(sender, selectItem: true)
  }
  func setTaskFromSidebar(_ button: NSButton, checked: Bool) {
    button.state = checked ? .on : .off
    applyTaskCheckbox(button, selectItem: false)
  }
  private func applyTaskCheckbox(_ sender: NSButton, selectItem: Bool) {
    guard let session = current, let id = sender.identifier?.rawValue else { return }
    let components = id.split(separator: ".", omittingEmptySubsequences: false)
    let path = components.compactMap { Int($0) }
    var document = session.document
    var item = document.node(at: path)
    guard path.count == components.count, item.type == "taskItem",
      let start = try? DocumentModel.position(in: document, path: path, offset: 0) else { return }
    let from = start - 1
    defer { if selectItem { selectNearDocumentPosition(from, forward: false) } }
    let checked = sender.state == .on
    if session.store.warning != nil {
      sender.state = item["attrs"]["checked"].bool ? .on : .off
      return
    }
    guard checked != item["attrs"]["checked"].bool else { return }
    item["attrs"]["checked"] = .bool(checked)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    item["attrs"]["completedAt"] = checked ? .string(formatter.string(from: Date())) : .null
    document.replace(at: path, with: item)
    let time = ProcessInfo.processInfo.systemUptime
    let end = from + DocumentModel.nodeSize(item)
    let coalesce = lastTaskClick.map { previous in
      // setNodeMarkup changes only the opening and closing tokens of the task item.
      let adjacent = [previous.from, previous.to - 1].contains { edge in
        abs(from - edge) <= 1 || abs(end - 1 - edge) <= 1
      }
      return previous.session == ObjectIdentifier(session) && session.undo.canUndo && time - previous.time <= 0.5 && adjacent
    } ?? false
    if coalesce { session.undo.disableUndoRegistration() }
    change(document, session: session, rerender: false, preserveHistoryStep: true)
    if coalesce { session.undo.enableUndoRegistration() }
    lastTaskClick = (ObjectIdentifier(session), from, end, time)
  }
  // The field editor has its own history. Never fall through to a document
  // or calendar just because that field has no more operations to undo.
  var activeFieldEditor: NSTextView? {
    guard let editor = (NSApp.keyWindow ?? window)?.firstResponder as? NSTextView,
      editor.isFieldEditor || (editor.isEditable && !(editor is BlockTextView)) else { return nil }
    return editor
  }

  @objc func undoEdit() {
    if let editor = activeFieldEditor {
      if editor.allowsUndo, let history = editor.undoManager, history.canUndo { history.undo() }
      return
    }
    if let calendarWorkspace { calendarWorkspace.undoSchedule(); return }
    guard let session = current else { return }
    performAfterAutomaticSaves {
      session.undo.undo()
      self.deferredAutomaticSaveSession = session
    }
  }

  @objc func redoEdit() {
    if let editor = activeFieldEditor {
      if editor.allowsUndo, let history = editor.undoManager, history.canRedo { history.redo() }
      return
    }
    guard calendarWorkspace == nil, let session = current else { return }
    performAfterAutomaticSaves {
      session.undo.redo()
      self.deferredAutomaticSaveSession = session
    }
  }
  @objc func saveDocument() {
    guard let s = current else { return }
    performAfterAutomaticSaves {
      do { _ = try self.saveFromEditor(s) } catch { self.show(error) }
    }
  }
}

if Array(CommandLine.arguments.dropFirst()) == ["--version"] {
  print("Kangaroo Native " + NativeRuntime.version)
  exit(0)
}
#if KANGAROO_DISTRIBUTION
// Do not treat arguments to unsupported commands as user-selected files.
if CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") && $0 != "--safe-mode" }) {
  fputs("Unsupported option. Open a document or use --version.\n", stderr)
  exit(64)
}
#else
NativeChecks.runCommands()
#endif
if !NativeRuntime.checking && !NativeRuntime.safeMode { try? LegacyPreferences.applyPending(.standard) }
let app = NSApplication.shared
NativeApp.processHost = NativeApp()
app.delegate = NativeApp.processHost
app.setActivationPolicy(.regular)
app.run()
