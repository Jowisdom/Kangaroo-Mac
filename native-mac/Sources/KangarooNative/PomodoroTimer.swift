import Foundation
import KangarooCore

enum PomodoroPhase: String, CaseIterable {
  case idle, work, paused = "work-paused", snooze = "work-snooze", workComplete = "work-complete"
  case rest = "break", breakComplete = "break-complete"

  var running: Bool { self == .work || self == .snooze || self == .rest }
}

enum PomodoroMode: Int, CaseIterable {
  case focus, shortBreak, longBreak, custom
  var title: String { ["专注","短休息","长休息","自定义"][rawValue] }
}

final class PomodoroTimer {
  static let stateKey = "codex.pomodoro.state.v1"
  static let historyKey = "kangaroo.pomodoro.history.v1"
  private(set) var state: JSONValue
  private let defaults: UserDefaults
  private let workspace: () -> URL?
  var clock: () -> Date
  var onChange: (() -> Void)?
  var onOverlay: ((PomodoroPhase) -> Void)?
  var onChime: (() -> Void)?
  private(set) var selectedMode = PomodoroMode.focus
  private(set) var customOpen = false
  var phase: PomodoroPhase { PomodoroPhase(rawValue: state["phase"].string) ?? .idle }
  var workMinutes: Int { state["workMinutes"].int }
  var breakMinutes: Int { state["breakMinutes"].int }
  private var now: Int { Int(floor(clock().timeIntervalSince1970 * 1000)) }

  init(_ defaults: UserDefaults, workspace: @escaping () -> URL? = { nil }, clock: @escaping () -> Date = Date.init) {
    self.defaults = defaults
    self.workspace = workspace
    self.clock = clock
    state = Self.read(defaults, Self.stateKey)
    normalize()
  }
  private static func read(_ defaults: UserDefaults, _ key: String) -> JSONValue {
    guard let text = defaults.string(forKey: key) else { return .null }
    return (try? JSONDecoder().decode(JSONValue.self,from: Data(text.utf8))) ?? .null
  }
  private func store(_ value: JSONValue, _ key: String) {
    if let data = try? JSONEncoder().encode(value) { defaults.set(String(decoding: data,as: UTF8.self),forKey: key) }
  }
  private func integer(_ key: String, _ fallback: Int, _ limits: ClosedRange<Int>) -> JSONValue {
    let value = state[key]
    let n: Double?
    switch value {
    case .number(let decimal): n = NSDecimalNumber(decimal: decimal).doubleValue
    case .string(let string): n = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
    default: n = nil
    }
    guard let n, n.isFinite else { return .number(Decimal(fallback)) }
    return .number(Decimal(Int(min(Double(limits.upperBound),max(Double(limits.lowerBound),floor(n+0.5))))))
  }
  private func normalize() {
    state["workMinutes"] = integer("workMinutes",25,1...60)
    state["breakMinutes"] = integer("breakMinutes",5,5...20)
    state["phase"] = .string(phase.rawValue)
    for key in ["startedAt","endsAt","phaseDurationMinutes","pausedRemainingMs","snoozeMinutes","updatedAt"] {
      if case .number = state[key] { continue }
      state[key] = .null
    }
    for key in ["cycleCount","todayCycleCount","pausedRemainingMs","snoozeMinutes","phaseDurationMinutes"] {
      if case .number(let n) = state[key] {
        var raw = n, rounded = Decimal()
        NSDecimalRound(&rounded,&raw,0,.plain)
        state[key] = .number(key == "phaseDurationMinutes" ? min(60,max(1,rounded)) : max(0,rounded))
      } else { state[key] = ["cycleCount","todayCycleCount"].contains(key) ? .number(0) : .null }
    }
    if case .string = state["todayCycleDate"] {} else { state["todayCycleDate"] = .null }
    for key in ["selectedTodo","activeTodo"] { state[key] = normalizedTodo(state[key]) }
    if !phase.running && phase != .paused { state["phaseDurationMinutes"] = .null }
    if phase != .paused { state["pausedRemainingMs"] = .null }
    for key in ["todayCycleDate","sessionId","activeTodo","selectedTodo"] where state.object[key] == nil { state[key] = .null }
  }
  private func normalizedTodo(_ value: JSONValue) -> JSONValue {
    guard !value["bundlePath"].string.isEmpty else { return .null }
    let url = URL(fileURLWithPath: value["bundlePath"].string).standardizedFileURL
    let suffix = ["kangaroo","textbundle"].contains(url.pathExtension.lowercased())
    let title = suffix ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    var relative = value["relativeFolder"].string
    if relative.isEmpty, let root = workspace() {
      let base = root.standardizedFileURL.pathComponents, folder = url.deletingLastPathComponent().pathComponents
      let shared = zip(base,folder).prefix { $0 == $1 }.count
      relative = (Array(repeating: "..",count: base.count-shared)+folder.dropFirst(shared)).joined(separator: "/")
    }
    func index(_ key: String,_ fallback: Int) -> JSONValue {
      if case .number(let n) = value[key], Decimal(value[key].int) == n { return .number(n) }
      return .number(Decimal(fallback))
    }
    return .object(["bundlePath":.string(url.path),"kindIndex":index("kindIndex",0),"lineNumber":index("lineNumber",1),
      "text":.string(value["text"].string.trimmingCharacters(in: .whitespacesAndNewlines)),
      "documentTitle":.string(value["documentTitle"].string.isEmpty ? title : value["documentTitle"].string),"relativeFolder":.string(relative)])
  }
  private func set(_ key: String,_ value: Int) { state[key] = .number(Decimal(value)) }
  func persist(render: Bool = true) {
    set("updatedAt",now)
    store(state,Self.stateKey)
    if render { onChange?() }
  }
  var activeMode: PomodoroMode {
    if customOpen { return .custom }
    switch phase {
    case .rest,.breakComplete: return state["phaseDurationMinutes"].int > breakMinutes ? .longBreak : .shortBreak
    case .idle: return selectedMode
    default: return .focus
    }
  }
  func preview(_ mode: PomodoroMode) -> Int {
    switch mode {
    case .shortBreak: return breakMinutes
    case .longBreak: return max(breakMinutes,15)
    default: return workMinutes
    }
  }
  var canAdjust: Bool { (selectedMode == .focus || activeMode == .custom) && (phase == .idle || phase == .paused) }
  var remaining: Int {
    if phase == .paused { return max(0,state["pausedRemainingMs"].int) }
    return max(0,state["endsAt"].int-now)
  }
  static func countdown(_ ms: Int) -> String {
    let seconds = Int((Double(max(0,ms))/1000).rounded())
    return String(format: "%02d:%02d",seconds/60,seconds%60)
  }
  var readout: String { Self.countdown(phase == .idle ? preview(activeMode)*60000 : remaining) }
  var dialMinutes: Double { phase == .idle ? Double(preview(activeMode)) : Double(remaining)/60000 }
  var cycle: Int {
    let count = state["todayCycleDate"].string == TodoDay(local: clock()).key ? state["todayCycleCount"].int : 0
    return max(1,count + (phase == .idle || phase == .rest ? 1 : 0))
  }
  func choose(_ mode: PomodoroMode) {
    customOpen = mode == .custom && !customOpen
    selectedMode = mode == .custom ? .focus : mode
    if phase != .idle { stop() } else { onChange?() }
  }
  func durations(work: Int, rest: Int, commit: Bool, dial: Bool = false) {
    set("workMinutes",min(60,max(1,work)))
    set("breakMinutes",min(20,max(5,rest)))
    if phase == .paused {
      set("phaseDurationMinutes",workMinutes)
      set("pausedRemainingMs",dial || state["pausedRemainingMs"] == .null ? workMinutes*60000 : min(remaining,workMinutes*60000))
    } else if (phase == .work || phase == .rest), state["startedAt"] != .null {
      let minutes = phase == .work ? workMinutes : breakMinutes
      set("phaseDurationMinutes",minutes)
      set("endsAt",state["startedAt"].int+minutes*60000)
    }
    if commit { persist() }
  }
  private func start(_ phase: PomodoroPhase, minutes: Int, duration: Int? = nil, retainingSnooze: Bool = false) {
    let start = now
    state["phase"] = .string(phase.rawValue)
    set("phaseDurationMinutes",minutes)
    set("startedAt",start)
    set("endsAt",start+(duration ?? minutes*60000))
    if !retainingSnooze { state["snoozeMinutes"] = phase == .snooze ? .number(Decimal(minutes)) : .null }
    state["pausedRemainingMs"] = .null
    persist()
    if phase == .rest { onOverlay?(.rest) }
  }
  func startWork() {
    state["sessionId"] = .string(String(now)+"-"+UUID().uuidString.lowercased())
    let task = state["activeTodo"] == .null ? state["selectedTodo"] : state["activeTodo"]
    state["selectedTodo"] = task
    state["activeTodo"] = task
    start(.work,minutes: workMinutes)
  }
  func startBreak(_ minutes: Int? = nil) { start(.rest,minutes: minutes ?? breakMinutes) }
  func snooze() { start(.snooze,minutes: 5) }
  func mainAction() {
    switch phase {
    case .work:
      let left = remaining
      guard left > 0 else { return }
      state["phase"] = .string(PomodoroPhase.paused.rawValue)
      state["startedAt"] = .null
      state["endsAt"] = .null
      set("pausedRemainingMs",left)
      persist()
    case .paused: start(.work,minutes: state["phaseDurationMinutes"] == .null ? workMinutes : state["phaseDurationMinutes"].int,duration: max(1000,state["pausedRemainingMs"] == .null ? workMinutes*60000 : remaining),retainingSnooze: true)
    case .workComplete: startBreak()
    case .breakComplete: startWork()
    default:
      if [.shortBreak,.longBreak].contains(selectedMode) { startBreak(preview(selectedMode)) } else { startWork() }
    }
  }
  func skip() {
    if phase == .rest { finish(.breakComplete) } else { startBreak() }
  }
  func reset() {
    if phase == .work || phase == .paused { start(.work,minutes: workMinutes,retainingSnooze: true) } else { stop() }
  }
  private func clear(to phase: PomodoroPhase) {
    state["phase"] = .string(phase.rawValue)
    for key in ["startedAt","endsAt","phaseDurationMinutes","pausedRemainingMs","snoozeMinutes"] { state[key] = .null }
  }
  func stop() { clear(to: .idle); persist() }
  var history: [JSONValue] {
    Self.read(defaults,Self.historyKey).array.filter {
      if case .number = $0["completedAt"], case .number = $0["minutes"] { return true }
      return false
    }
  }
  private func finish(_ next: PomodoroPhase) {
    if phase == .work && next == .workComplete {
      var rows = history
      let started = state["startedAt"] == .null ? "null" : String(state["startedAt"].int)
      let id = state["sessionId"].string.isEmpty ? "legacy-\(state["endsAt"].int)-\(started)" : state["sessionId"].string
      if !rows.contains(where: { $0["id"].string == id }) {
        let minutes = state["phaseDurationMinutes"].int
        rows.append(.object(["id":.string(id),"completedAt":state["endsAt"],"minutes":.number(Decimal(minutes > 0 ? minutes : workMinutes)),
          "task":.string(state["activeTodo"]["text"].string)]))
        store(.array(Array(rows.suffix(5000))),Self.historyKey)
      }
      let today = TodoDay(local: clock()).key
      set("todayCycleCount",1+(state["todayCycleDate"].string == today ? state["todayCycleCount"].int : 0))
      state["todayCycleDate"] = .string(today)
      set("cycleCount",state["cycleCount"].int+1)
    }
    clear(to: next)
    persist()
    onChime?()
    onOverlay?(next)
  }
  func tick() {
    if phase.running, state["endsAt"] != .null, now >= state["endsAt"].int {
      finish(phase == .rest ? .breakComplete : .workComplete)
    }
  }
}
