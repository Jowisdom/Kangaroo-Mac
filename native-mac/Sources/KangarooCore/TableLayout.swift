import Foundation

/// Matches table-layout.js; rendering never writes inferred widths into the document.
public enum TableLayout {
  public static let minimumWidth = 60
  public static let defaultWidth = 96
  public static let maximumWidth = 10_000

  private static func numeric(_ value: JSONValue) -> Double? {
    switch value {
    case .number(let number): return NSDecimalNumber(decimal: number).doubleValue
    case .string(let string):
      let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? 0 : Double(trimmed)
    case .bool(let value): return value ? 1 : 0
    case .null: return 0
    case .array(let values):
      return values.isEmpty ? 0 : values.count == 1 ? numeric(values[0]) : nil
    default: return nil
    }
  }

  public static func validWidth(_ value: JSONValue) -> Int? {
    guard let number = numeric(value), number.isFinite, number > 0 else { return nil }
    return Int(min(Double(maximumWidth), max(Double(minimumWidth), floor(number + 0.5))))
  }

  public static func storedWidths(_ table: JSONValue) throws -> [Int] {
    storedWidths(try TableGrid(table))
  }

  public static func storedWidths(_ grid: TableGrid) -> [Int] {
    return (0..<grid.columns).map { column in
      for row in 0..<grid.rows {
        guard let cell = grid.cell(row: row, column: column) else { continue }
        let widths = cell.node["attrs"]["colwidth"].array
        let offset = column - cell.column
        if widths.indices.contains(offset), let width = validWidth(widths[offset]) { return width }
      }
      return defaultWidth
    }
  }

  public static func fit(_ weights: [Int], to available: Double) -> [Int] {
    guard !weights.isEmpty else { return [] }
    let widths = weights.map { Double(max(1, $0 == 0 ? defaultWidth : $0)) }
    let requested =
      available.isFinite && available != 0
      ? floor(available + 0.5) : Double(weights.count * defaultWidth)
    // AppKit geometry and JSON inputs are bounded before conversion to Int.
    let target = Int(max(Double(weights.count * minimumWidth), min(1_000_000_000, requested)))
    var result = [Int](repeating: 0, count: weights.count)
    var pending = Array(weights.indices)
    var remaining = target
    while !pending.isEmpty {
      let total = pending.reduce(0.0) { $0 + widths[$1] }
      let small = pending.filter { Double(remaining) * widths[$0] / total < Double(minimumWidth) }
      if small.isEmpty {
        let shares = pending.map { (index: $0, exact: Double(remaining) * widths[$0] / total) }
        for share in shares { result[share.index] = Int(floor(share.exact)) }
        let remainder = remaining - pending.reduce(0) { $0 + result[$1] }
        let ranked = shares.sorted {
          let a = $0.exact - floor($0.exact)
          let b = $1.exact - floor($1.exact)
          return a == b ? $0.index < $1.index : a > b
        }
        for offset in 0..<remainder { result[ranked[offset].index] += 1 }
        break
      }
      let removed = Set(small)
      for index in small {
        result[index] = minimumWidth
        remaining -= minimumWidth
      }
      pending.removeAll { removed.contains($0) }
    }
    return result
  }

  public static func resized(_ initial: [Int], boundary: Int, delta: Int) -> [Int] {
    guard initial.indices.contains(boundary) else { return initial }
    if boundary == initial.count - 1 {
      let total = initial.reduce(0, +)
      let maximum = floor(Double(total) * Double(maximumWidth) / Double(initial.max() ?? 1))
      return fit(initial, to: min(maximum, Double(total) + Double(delta)))
    }
    var result = initial
    let movement = max(
      minimumWidth - initial[boundary], min(initial[boundary + 1] - minimumWidth, delta))
    result[boundary] += movement
    result[boundary + 1] -= movement
    return result
  }

  public static func applying(_ widths: [Int], to table: JSONValue, fixed: Bool = true) throws
    -> JSONValue
  {
    let grid = try TableGrid(table)
    guard widths.count == grid.columns,
      widths.allSatisfy({ $0 > 0 })
    else {
      throw BundleFailure("表格列宽超出有效范围。")
    }
    let widths = widths.map { min(maximumWidth, max(minimumWidth, $0)) }
    var result = table
    result["attrs"]["layoutMode"] = .string(fixed ? "fixed" : "auto")
    for cell in grid.cells {
      var node = cell.node
      node["attrs"]["colwidth"] = .array(
        widths[cell.column..<cell.column + cell.columnSpan].map { .number(Decimal($0)) })
      result.replace(at: [cell.row, cell.childIndex], with: node)
    }
    return result
  }
}
