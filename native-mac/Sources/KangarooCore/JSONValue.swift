import Foundation

/// A lossless schema envelope: unknown nodes, marks and metadata survive edits.
public enum JSONValue: Codable, Equatable, Sendable {
  case object([String: JSONValue])
  case array([JSONValue])
  case string(String)
  case number(Decimal)
  case bool(Bool)
  case null
  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let b = try? c.decode(Bool.self) {
      self = .bool(b)
    } else if let s = try? c.decode(String.self) {
      self = .string(s)
    } else if let a = try? c.decode([JSONValue].self) {
      self = .array(a)
    } else if let o = try? c.decode([String: JSONValue].self) {
      self = .object(o)
    } else {
      self = .number(try c.decode(Decimal.self))
    }
  }
  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .object(let v): try c.encode(v)
    case .array(let v): try c.encode(v)
    case .string(let v): try c.encode(v)
    case .number(let v): try c.encode(v)
    case .bool(let v): try c.encode(v)
    case .null: try c.encodeNil()
    }
  }
  public subscript(_ key: String) -> JSONValue {
    get {
      if case .object(let o) = self { return o[key] ?? .null }
      return .null
    }
    set {
      var o = object
      o[key] = newValue
      self = .object(o)
    }
  }
  public var object: [String: JSONValue] {
    if case .object(let v) = self { return v }
    return [:]
  }
  public var array: [JSONValue] {
    if case .array(let v) = self { return v }
    return []
  }
  public var string: String {
    if case .string(let v) = self { return v }
    return ""
  }
  public var int: Int {
    if case .number(let v) = self { return NSDecimalNumber(decimal: v).intValue }
    return 0
  }
  public var bool: Bool {
    if case .bool(let v) = self { return v }
    return false
  }
  public var type: String { self["type"].string }
  public var children: [JSONValue] { self["content"].array }
  public func node(at path: [Int]) -> JSONValue {
    guard let first = path.first else { return self }
    guard children.indices.contains(first) else { return .null }
    return children[first].node(at: Array(path.dropFirst()))
  }
  public mutating func replace(at path: [Int], with node: JSONValue) {
    guard let first = path.first else {
      self = node
      return
    }
    var c = children
    guard c.indices.contains(first) else { return }
    c[first].replace(at: Array(path.dropFirst()), with: node)
    self["content"] = .array(c)
  }
  public func encoded() throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var data = try e.encode(self)
    data.append(10)
    return data
  }
  public static func text(_ text: String) -> JSONValue {
    .object(["type": .string("text"), "text": .string(text)])
  }
  public static func paragraph(_ text: String = "") -> JSONValue {
    .object(["type": .string("paragraph"), "content": .array(text.isEmpty ? [] : [.text(text)])])
  }
  public static var emptyDocument: JSONValue {
    .object(["type": .string("doc"), "content": .array([.paragraph()])])
  }
}
