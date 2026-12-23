import AppKit
import KangarooCore

extension TodoDay {
  fileprivate var statisticsMondayIndex: Int { (weekday + 6) % 7 }
}

private struct FocusTotal {
  var count = 0
  var minutes = 0.0
  mutating func add(_ other: Self) {
    count += other.count
    minutes += other.minutes
  }
  var duration: String {
    let hours = (minutes / 60).rounded(.down)
    return String(
      format: NativeLanguage.current == "en" ? "%.0fh %02.0fm" : "%.0f时%02.0f分", hours, minutes.truncatingRemainder(dividingBy: 60).rounded())
  }
  var minuteText: String { NSDecimalNumber(value: minutes).stringValue }
}

private enum StatisticsPaint {
  static func color(_ hex: String) -> NSColor { RichText.color(hex)! }
  static func mix(_ key: String, _ hex: String, _ fraction: CGFloat) -> NSColor {
    let base = NativeTheme.color(key).usingColorSpace(.sRGB) ?? NativeTheme.color(key)
    let tint = color(hex)
    let retained = (1 - fraction) * base.alphaComponent
    let alpha = retained + fraction
    return NSColor(
      srgbRed: (base.redComponent * retained + tint.redComponent * fraction) / alpha,
      green: (base.greenComponent * retained + tint.greenComponent * fraction) / alpha,
      blue: (base.blueComponent * retained + tint.blueComponent * fraction) / alpha, alpha: alpha)
  }
  static func fill(
    _ rect: NSRect, radius: CGFloat, from: NSColor, to: NSColor? = nil,
    border: NSColor? = nil, shadow: NSColor? = nil
  ) {
    let path = NSBezierPath(
      roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    NSGraphicsContext.saveGraphicsState()
    if let shadow {
      let effect = NSShadow()
      effect.shadowColor = shadow
      effect.shadowBlurRadius = 5
      effect.shadowOffset = .init(width: 0, height: -2)
      effect.set()
    }
    if let to {
      NSGradient(starting: from, ending: to)?.draw(in: path, angle: 65)
    } else {
      from.setFill()
      path.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    if let border {
      border.setStroke()
      path.stroke()
    }
  }
}

private final class StatisticsButton: ThemedButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  var period = false
  override func draw(_ dirtyRect: NSRect) {
    defer { drawKeyboardFocus(radius: bounds.height / 2) }
    let active = period && state == .on
    if active {
      StatisticsPaint.fill(
        bounds, radius: bounds.height / 2, from: StatisticsPaint.color("#f5a24a"),
        to: StatisticsPaint.color("#d56719"),
        shadow: StatisticsPaint.color("#a7582b").withAlphaComponent(0.27))
    }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: period ? 11 : 18, weight: .semibold),
      .foregroundColor: active
        ? StatisticsPaint.color("#241308")
        : (period ? NativeTheme.color("text-soft") : StatisticsPaint.color("#db792f")),
    ]
    let title = title as NSString
    let size = title.size(withAttributes: attributes)
    title.draw(
      at: .init(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
      withAttributes: attributes)
  }
}

private final class StatisticsPopUp: NSPopUpButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  override func draw(_ dirtyRect: NSRect) {
    StatisticsPaint.fill(
      bounds, radius: bounds.height / 2, from: NativeTheme.color("panel"),
      border: NativeTheme.color("button-border"))
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NativeTheme.color("text-soft"),
    ]
    let title = (titleOfSelectedItem ?? "") as NSString
    let size = title.size(withAttributes: attributes)
    title.draw(at: .init(x: 6, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    let x = bounds.maxX - 8
    let y = bounds.midY
    let arrow = NSBezierPath()
    arrow.move(to: .init(x: x - 2.5, y: y - 1))
    arrow.line(to: .init(x: x, y: y + 1.5))
    arrow.line(to: .init(x: x + 2.5, y: y - 1))
    NativeTheme.color("text-soft").setStroke()
    arrow.stroke()
  }
}

/// Statistics use local calendar days and the persisted completion history, independent of the current timer phase.
final class PomodoroStatistics: NSView {
  override var isFlipped: Bool { true }
  private let model: PomodoroTimer
  private var today: TodoDay
  private var daily: [String: FocusTotal] = [:]
  private var period = 0, trendDays = 7
  private var selectedMonth: TodoDay?
  private var month: TodoDay { selectedMonth ?? today.firstOfMonth()! }
  private let periods = ["今天", "本周", "本月", "本年"]
  private var rangeButtons: [StatisticsButton] = []
  private let trendMenu = StatisticsPopUp()
  private let previous = StatisticsButton(), next = StatisticsButton()
  private var cards: [NSRect] = []
  private var periodRect = NSRect.zero, graphRect = NSRect.zero, summaryLine = NSRect.zero
  private var labels: [NSView] = []
  private var lastWidth: CGFloat = 0, lastHeight: CGFloat = 0
  private var lastTheme = "", lastMetricFont: CGFloat = 0
  private var changed = true
  var onHeightChange: (() -> Void)?

  init(_ model: PomodoroTimer) {
    self.model = model
    today = TodoDay(local: model.clock())
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(NativeLanguage.text("番茄钟统计"))
    for (index, title) in periods.enumerated() {
      let button = StatisticsButton(title: title, target: self, action: #selector(selectPeriod(_:)))
      button.period = true
      button.isBordered = false
      button.setButtonType(.pushOnPushOff)
      button.tag = index
      button.setAccessibilityLabel(title)
      addSubview(button)
      rangeButtons.append(button)
    }
    trendMenu.isBordered = false
    trendMenu.addItems(withTitles: ["最近 7 天", "最近 30 天"])
    trendMenu.target = self
    trendMenu.action = #selector(selectTrend)
    trendMenu.setAccessibilityLabel(NativeLanguage.text("趋势时间范围"))
    addSubview(trendMenu)
    for (button, title, label, offset) in [(previous, "‹", "上个月", -1), (next, "›", "下个月", 1)] {
      button.title = title
      button.tag = offset
      button.isBordered = false
      button.target = self
      button.action = #selector(changeMonth(_:))
      button.setAccessibilityLabel(label)
      addSubview(button)
    }
    refresh()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var english: Bool { NativeLanguage.current == "en" }
  func refresh() {
    setAccessibilityLabel(NativeLanguage.text("番茄钟统计"))
    for (button, name) in zip(rangeButtons, english ? ["Today", "Week", "Month", "Year"] : periods) {
      button.title = name
      button.setAccessibilityLabel(name)
    }
    trendMenu.setAccessibilityLabel(NativeLanguage.text("趋势时间范围"))
    for (item, name) in zip(trendMenu.itemArray, english ? ["7 days", "30 days"] : ["最近 7 天", "最近 30 天"]) {
      item.title = name
    }
    previous.setAccessibilityLabel(NativeLanguage.text("上个月"))
    next.setAccessibilityLabel(NativeLanguage.text("下个月"))
    previous.toolTip = previous.accessibilityLabel()
    next.toolTip = next.accessibilityLabel()
    let now = model.clock()
    today = TodoDay(local: now)
    daily.removeAll(keepingCapacity: true)
    for item in model.history {
      guard case .number(let stamp) = item["completedAt"],
        case .number(let duration) = item["minutes"]
      else { continue }
      let ms = NSDecimalNumber(decimal: stamp).doubleValue
      let minutes = NSDecimalNumber(decimal: duration).doubleValue
      guard ms.isFinite, minutes.isFinite, ms <= now.timeIntervalSince1970 * 1000,
        abs(ms) <= 8.64e15
      else { continue }
      let key = TodoDay(local: Date(timeIntervalSince1970: ms / 1000)).key
      daily[key, default: FocusTotal()].add(.init(count: 1, minutes: max(0, minutes)))
    }
    updateContents()
  }
  @objc private func selectPeriod(_ sender: NSButton) {
    period = sender.tag
    updateContents()
  }
  @objc private func selectTrend() {
    trendDays = trendMenu.indexOfSelectedItem == 1 ? 30 : 7
    updateContents()
  }
  @objc private func changeMonth(_ sender: NSButton) {
    guard let target = month.firstOfMonth(offset: sender.tag) else { return }
    selectedMonth = target
    updateContents()
  }
  private func updateContents() {
    changed = true
    guard lastWidth > 0 else { return }
    let old = lastHeight
    _ = layoutForWidth(lastWidth)
    if lastHeight != old {
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
      onHeightChange?()
    }
  }
  override var intrinsicContentSize: NSSize {
    .init(width: NSView.noIntrinsicMetric, height: lastHeight)
  }

  @discardableResult func layoutForWidth(_ width: CGFloat) -> CGFloat {
    guard width > 0 else { return 0 }
    let fontSize = min(20, max(13, (window?.contentView?.bounds.width ?? 1200) * 0.011))
    guard
      changed || width != lastWidth || NativeTheme.current.id != lastTheme
        || fontSize != lastMetricFont
    else { return lastHeight }
    changed = false
    lastWidth = width
    lastTheme = NativeTheme.current.id
    lastMetricFont = fontSize
    labels.forEach { $0.removeFromSuperview() }
    labels.removeAll(keepingCapacity: true)
    cards.removeAll(keepingCapacity: true)
    _ = label(
      NativeLanguage.text("统计"), rect: .init(x: 0, y: 0, width: width, height: 26.5), size: 19, weight: .heavy,
      alignment: .left)
    periodRect = .init(x: 0, y: 36.5, width: width, height: 35)
    let buttonWidth = max(1, (width - 8) / 4)
    for (i, button) in rangeButtons.enumerated() {
      button.frame = .init(x: 4 + CGFloat(i) * buttonWidth, y: 40.5, width: buttonWidth, height: 27)
      button.state = i == period ? .on : .off
      button.setAccessibilityValue(i == period ? 1 : 0)
      button.needsDisplay = true
    }
    let monday = today.adding(days: -today.statisticsMondayIndex) ?? today
    let start = [
      today.key, monday.key, today.firstOfMonth()!.key, String(format: "%04d-01-01", today.year),
    ][period]
    var total = FocusTotal()
    for (key, value) in daily where key >= start { total.add(value) }
    var streak = 0
    var day = daily[today.key] == nil ? today.adding(days: -1) : today
    while let date = day, daily[date.key] != nil {
      streak += 1
      day = date.adding(days: -1)
    }
    let values = [
      (icon: "🍅", value: String(total.count), unit: english ? "" : " 个", name: english ? "Sessions" : "完成番茄"),
      (icon: "◷", value: total.duration, unit: "", name: english ? "Focus" : "专注时长"),
      (icon: "🔥", value: String(streak), unit: english ? " d" : " 天", name: english ? "Streak" : "连续专注"),
    ]
    let metricWidth = max(1, (width - 12) / 3)
    for (i, metric) in values.enumerated() {
      let rect = NSRect(x: CGFloat(i) * (metricWidth + 6), y: 81.5, width: metricWidth, height: 116)
      cards.append(rect)
      let icon = label(
        metric.icon, rect: .init(x: rect.minX, y: rect.midY - 32, width: metricWidth, height: 27),
        size: i == 1 ? 25 : 21,
        color: i == 1 ? StatisticsPaint.color("#f38a1f") : nil)
      icon.setAccessibilityElement(false)
      let number = label(
        metric.value, rect: .init(x: rect.minX, y: rect.midY - 2, width: metricWidth, height: 19),
        size: fontSize, weight: .bold)
      let text = NSMutableAttributedString(
        string: metric.value,
        attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)])
      text.append(
        .init(
          string: metric.unit,
          attributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.62, weight: .bold)]))
      let alignment = NSMutableParagraphStyle()
      alignment.alignment = .center
      text.addAttributes(
        [.paragraphStyle: alignment, .foregroundColor: NativeTheme.color("text")],
        range: NSRange(location: 0, length: text.length))
      number.attributedStringValue = text
      number.setAccessibilityLabel(metric.name + " " + metric.value + metric.unit)
      _ = label(
        metric.name, rect: .init(x: rect.minX, y: rect.midY + 18, width: metricWidth, height: 15),
        size: 10, color: NativeTheme.color("text-soft"))
    }
    drawTrendContent(width: width)
    lastHeight = drawMonthContent(width: width)
    needsDisplay = true
    return lastHeight
  }

  private func drawTrendContent(width: CGFloat) {
    let inner = max(1, width - 26)
    let top: CGFloat = 207.5
    cards.append(.init(x: 0, y: top, width: width, height: 153))
    let selectWidth = min(82, inner * 0.48)
    cardTitle(
      NativeLanguage.text("专注趋势"), symbol: "chart.bar.fill", x: 13, y: top + 13, width: inner - selectWidth - 5,
      height: 23)
    trendMenu.frame = .init(
      x: width - 13 - selectWidth, y: top + 13, width: selectWidth, height: 23)
    trendMenu.selectItem(at: trendDays == 7 ? 0 : 1)
    trendMenu.needsDisplay = true
    graphRect = .init(x: 13, y: top + 50, width: inner, height: 90)
    let gap: CGFloat = trendDays == 7 ? 5 : 2
    let col = max(0.5, (inner - gap * CGFloat(trendDays - 1)) / CGFloat(trendDays))
    let dates = (0..<trendDays).compactMap { today.adding(days: $0 - trendDays + 1) }
    let maximum = max(1, dates.compactMap { daily[$0.key]?.minutes }.max() ?? 0)
    for (i, date) in dates.enumerated() {
      let info = daily[date.key] ?? FocusTotal()
      let x = graphRect.minX + CGFloat(i) * (col + gap)
      let tip = english ? "\(date.key) · \(info.minuteText) min · 🍅 \(info.count)"
        : "\(date.key) · \(info.minuteText) 分钟 · \(info.count) 个番茄"
      let column = FlippedView(frame: .init(x: x, y: graphRect.minY, width: col, height: 90))
      column.toolTip = tip
      column.setAccessibilityElement(true)
      column.setAccessibilityRole(.image)
      column.setAccessibilityLabel(tip)
      addSubview(column)
      labels.append(column)
      if info.minutes > 0 {
        let height = min(trendDays == 7 ? 75 : 90, 90 * max(0.04, info.minutes / maximum))
        let barWidth = max(2, min(24, col * 0.7))
        let bar = NSView(
          frame: .init(
            x: (col - barWidth) / 2, y: (trendDays == 7 ? 75 : 90) - height, width: barWidth,
            height: height))
        bar.wantsLayer = true
        bar.setAccessibilityElement(false)
        let gradient = CAGradientLayer()
        gradient.frame = bar.bounds
        gradient.colors = [
          StatisticsPaint.color("#f68d32").cgColor, StatisticsPaint.color("#f9b174").cgColor,
        ]
        gradient.startPoint = .init(x: 0.5, y: 1)
        gradient.endPoint = .init(x: 0.5, y: 0)
        gradient.cornerRadius = 4
        gradient.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        bar.layer?.addSublayer(gradient)
        column.addSubview(bar)
      }
      if trendDays == 7 {
        let dateLabel = label(
          "\(date.month)/\(date.day)",
          rect: .init(x: x - 2, y: graphRect.maxY - 12, width: col + 4, height: 12), size: 9,
          color: NativeTheme.color("text-muted"))
        dateLabel.toolTip = tip
        dateLabel.setAccessibilityElement(false)
      }
    }
  }

  private func drawMonthContent(width: CGFloat) -> CGFloat {
    let inner = max(1, width - 26)
    let top: CGFloat = 370.5
    cardTitle(NativeLanguage.text("专注日历"), symbol: "calendar", x: 13, y: top + 13, width: inner, height: 18.5)
    let title = english ? "\(CalendarPeriod.months[month.month-1].prefix(3)) \(month.year)" : "\(month.year) 年 \(month.month) 月"
    let monthFont = NSFont.systemFont(ofSize: 12, weight: .bold)
    let titleWidth = min(
      inner, max(1, ceil((title as NSString).size(withAttributes: [.font: monthFont]).width)))
    _ = label(
      title, rect: .init(x: (width - titleWidth) / 2, y: top + 41.5, width: titleWidth, height: 22),
      size: 12, weight: .bold)
    previous.frame = .init(x: (width - titleWidth) / 2 - 41, y: top + 41.5, width: 23, height: 22)
    next.frame = .init(x: (width + titleWidth) / 2 + 18, y: top + 41.5, width: 23, height: 22)
    let cell = max(1, (inner - 24) / 7)
    for (index, weekday) in (english ? ["M","T","W","T","F","S","S"] : ["一", "二", "三", "四", "五", "六", "日"]).enumerated() {
      _ = label(
        weekday,
        rect: .init(x: 13 + CGFloat(index) * (cell + 4), y: top + 70.5, width: cell, height: 14),
        size: 10, color: NativeTheme.color("text-muted"))
    }
    let days = (0..<month.daysInMonth).compactMap { month.adding(days: $0) }
    let maximum = max(1, days.compactMap { daily[$0.key]?.minutes }.max() ?? 0)
    var total = FocusTotal()
    var longest = 0
    var streak = 0
    let heat = ["#f9d4b2", "#f7b97e", "#f39a4d", "#e77925"]
    let ink = ["#6a3b20", "#61311a", "#53260e", "#ffffff"]
    for date in days {
      let index = month.statisticsMondayIndex + date.day - 1
      let info = daily[date.key] ?? FocusTotal()
      let rect = NSRect(
        x: 13 + CGFloat(index % 7) * (cell + 4), y: top + 89.5 + CGFloat(index / 7) * (cell + 4),
        width: cell, height: cell)
      let level = min(4, Int(ceil(info.minutes / maximum * 4)))
      let tip = english ? "\(date.key) · \(info.minuteText) min · 🍅 \(info.count)"
        : "\(date.key) · \(info.count) 个番茄 · \(info.minuteText) 分钟"
      let tile = FlippedView(frame: rect)
      tile.wantsLayer = true
      tile.layer?.cornerRadius = 6
      tile.layer?.backgroundColor =
        (level == 0
        ? StatisticsPaint.mix("panel-soft", "#f4b77c", 0.16)
        : StatisticsPaint.color(heat[level - 1])).cgColor
      if date == today {
        tile.layer?.borderWidth = 2
        tile.layer?.borderColor = StatisticsPaint.color("#dd7c2f").cgColor
      }
      tile.setAccessibilityElement(true)
      tile.setAccessibilityRole(.staticText)
      tile.setAccessibilityLabel(tip)
      tile.toolTip = tip
      addSubview(tile)
      labels.append(tile)
      let numeral = label(
        String(date.day), rect: rect, size: 10,
        color: level == 0 ? NativeTheme.color("text-soft") : StatisticsPaint.color(ink[level - 1]))
      numeral.setAccessibilityElement(false)
      numeral.toolTip = tip
      total.add(info)
      streak = info.count > 0 ? streak + 1 : 0
      longest = max(longest, streak)
    }
    let rows = (month.statisticsMondayIndex + month.daysInMonth + 6) / 7
    let bottom = top + 89.5 + CGFloat(rows) * (cell + 4) - 4
    summaryLine = .init(x: 13, y: bottom + 10, width: inner, height: 1)
    let parts = english ? ["Month", "🍅 \(total.count)", "◷ \(total.duration)", "🔥 \(longest)d"]
      : ["本月总览", "🍅 \(total.count) 个", "◷ \(total.duration)", "🔥 \(longest)天"]
    var x: CGFloat = 13
    var y = summaryLine.maxY + 9
    for (i, part) in parts.enumerated() {
      let font = NSFont.systemFont(ofSize: i == 0 ? 10 : 11, weight: i == 0 ? .regular : .bold)
      // The web badges place CJK, numbers and emoji without AppKit’s automatic inter-script spacing.
      let textWidth = part.reduce(CGFloat.zero) { sum, glyph in
        if glyph == "🍅" || glyph == "🔥" { return sum + font.pointSize * 1.055 }
        return sum + (String(glyph) as NSString).size(withAttributes: [.font: font]).width
      }
      if x > 13 && x + textWidth > width - 13 {
        x = 13
        y += 23
      }
      let item = label(
        part, rect: .init(x: x, y: y, width: min(inner, textWidth), height: 15),
        size: font.pointSize,
        weight: i == 0 ? .regular : .bold, color: i == 0 ? NativeTheme.color("text-soft") : nil,
        alignment: .left)
      let badge = NSMutableAttributedString(
        string: part, attributes: [.font: font, .foregroundColor: item.textColor!])
      if i == 1 || i == 3 {
        badge.addAttribute(
          .font, value: NSFont.systemFont(ofSize: 8),
          range: NSRange(part.startIndex...part.startIndex, in: part))
      }
      let naturalWidth = badge.size().width
      if naturalWidth > textWidth && badge.length > 1 {
        badge.addAttribute(
          .kern, value: -(naturalWidth - textWidth) / CGFloat(badge.length - 1),
          range: NSRange(location: 0, length: badge.length - 1))
      }
      item.attributedStringValue = badge
      if i == 3 { item.toolTip = NativeLanguage.text("本月最长连续专注") }
      x += textWidth + 8
    }
    let end = y + 15 + 13
    cards.append(.init(x: 0, y: top, width: width, height: end - top))
    return end
  }

  private func cardTitle(
    _ title: String, symbol: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat
  ) {
    let icon = NSImageView(frame: .init(x: x, y: y + (height - 13) / 2, width: 13, height: 13))
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.contentTintColor = StatisticsPaint.color("#e77c2c")
    icon.setAccessibilityElement(false)
    addSubview(icon)
    labels.append(icon)
    _ = label(
      title, rect: .init(x: x + 17, y: y, width: max(1, width - 17), height: height), size: 13,
      weight: .bold, alignment: .left)
  }
  private func label(
    _ text: String, rect: NSRect, size: CGFloat, weight: NSFont.Weight = .regular,
    color: NSColor? = nil, alignment: NSTextAlignment = .center
  ) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.alignment = alignment
    field.textColor = color ?? NativeTheme.color("text")
    field.lineBreakMode = .byClipping
    let height = field.intrinsicContentSize.height
    field.frame = .init(
      x: rect.minX - 2, y: rect.midY - height / 2, width: rect.width + 4, height: height)
    addSubview(field)
    labels.append(field)
    return field
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    let shadow = NativeTheme.color("shadow-color").withAlphaComponent(0.11)
    for rect in cards where rect.intersects(dirtyRect) {
      StatisticsPaint.fill(
        rect, radius: 15, from: StatisticsPaint.mix("panel", "#fff4e9", 0.08),
        to: StatisticsPaint.mix("panel-soft", "#f5d3b8", 0.06),
        border: StatisticsPaint.mix("button-border", "#e4bda2", 0.35), shadow: shadow)
    }
    StatisticsPaint.fill(
      periodRect, radius: 17.5, from: StatisticsPaint.mix("panel", "#f0cfb6", 0.13),
      border: StatisticsPaint.mix("button-border", "#d9ad88", 0.45), shadow: shadow)
    let border = NativeTheme.color("button-border")
    border.withAlphaComponent(border.alphaComponent * 0.5).setFill()
    for step in 1...3 {
      NSRect(
        x: graphRect.minX, y: graphRect.maxY - CGFloat(step) * 23, width: graphRect.width, height: 1
      ).fill()
    }
    NativeTheme.color("button-border").setFill()
    summaryLine.fill()
  }
}
