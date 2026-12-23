import Foundation

public struct DocumentEdit {
  public var document: JSONValue
  public var focusPath: [Int]
}

/// Structural list operations leave unrelated nodes and metadata untouched.
public enum ListEditing {
  private static let itemTypes = ["listItem", "taskItem"]
  private static let listTypes = ["bulletList", "orderedList", "taskList"]

  private static func slice(_ list: JSONValue, from start: Int, to end: Int) -> JSONValue {
    var result = list
    result["content"] = .array(Array(list.children[start..<end]))
    if list.type == "orderedList" {
      result["attrs"]["start"] = .number(Decimal(max(1, list["attrs"]["start"].int) + start))
    }
    return result
  }

  public static func split(
    _ document: JSONValue, blockPath: [Int], left: JSONValue, right: JSONValue, atEnd: Bool
  ) -> DocumentEdit? {
    guard blockPath.count >= 3, let blockIndex = blockPath.last else { return nil }
    let itemPath = Array(blockPath.dropLast())
    let listPath = Array(blockPath.dropLast(2))
    let itemIndex = itemPath.last!
    var item = document.node(at: itemPath)
    var list = document.node(at: listPath)
    guard itemTypes.contains(item.type), listTypes.contains(list.type),
      item.children.indices.contains(blockIndex)
    else { return nil }
    if item.children.count == 1 && left.children.isEmpty && right.children.isEmpty {
      return lift(document, itemPath: itemPath)
    }
    var successor = item
    // Stable identities and schedules describe the old task, never its successor.
    var attrs = successor["attrs"].object
    for key in ["id", "calendar", "completedAt"] { attrs.removeValue(forKey: key) }
    if item.type == "taskItem" {
      attrs["checked"] = .bool(false)
      attrs["calendarDiaryOwned"] = .bool(false)
    }
    if !attrs.isEmpty {
      successor["attrs"] = .object(attrs)
    } else {
      var object = successor.object
      object.removeValue(forKey: "attrs")
      successor = .object(object)
    }
    if item.type == "taskItem" && blockIndex == 0 && atEnd {
      // Kangaroo Enter at a task's end inserts a sibling after its entire subtree.
      successor["content"] = .array([right])
    } else {
      item["content"] = .array(Array(item.children.prefix(blockIndex)) + [left])
      successor["content"] = .array(
        [right] + Array(document.node(at: itemPath).children.dropFirst(blockIndex + 1)))
    }
    var items = list.children
    items[itemIndex] = item
    items.insert(successor, at: itemIndex + 1)
    list["content"] = .array(items)
    var result = document
    result.replace(at: listPath, with: list)
    return DocumentEdit(document: result, focusPath: listPath + [itemIndex + 1, 0])
  }

  public static func indent(_ document: JSONValue, itemPath: [Int]) -> DocumentEdit? {
    guard itemPath.count >= 2, let index = itemPath.last, index > 0 else { return nil }
    let listPath = Array(itemPath.dropLast())
    var list = document.node(at: listPath)
    let item = document.node(at: itemPath)
    guard listTypes.contains(list.type), itemTypes.contains(item.type),
      list.children.indices.contains(index)
    else { return nil }
    var items = list.children
    var previous = items[index - 1]
    var children = previous.children
    let nestedIndex: Int
    if var nested = children.last, nested.type == list.type {
      nestedIndex = children.count - 1
      let insertedIndex = nested.children.count
      nested["content"] = .array(nested.children + [item])
      children[nestedIndex] = nested
      previous["content"] = .array(children)
      items[index - 1] = previous
      items.remove(at: index)
      list["content"] = .array(items)
      var result = document
      result.replace(at: listPath, with: list)
      return DocumentEdit(
        document: result, focusPath: listPath + [index - 1, nestedIndex, insertedIndex, 0])
    }
    nestedIndex = children.count
    children.append(.object(["type": .string(list.type), "content": .array([item])]))
    previous["content"] = .array(children)
    items[index - 1] = previous
    items.remove(at: index)
    list["content"] = .array(items)
    var result = document
    result.replace(at: listPath, with: list)
    return DocumentEdit(document: result, focusPath: listPath + [index - 1, nestedIndex, 0, 0])
  }

  public static func lift(_ document: JSONValue, itemPath: [Int]) -> DocumentEdit? {
    guard itemPath.count >= 2, let index = itemPath.last else { return nil }
    let listPath = Array(itemPath.dropLast())
    let parentPath = Array(itemPath.dropLast(2))
    let list = document.node(at: listPath)
    var item = document.node(at: itemPath)
    var parent = document.node(at: parentPath)
    guard listTypes.contains(list.type), itemTypes.contains(item.type),
      let listIndex = listPath.last
    else { return nil }
    if itemTypes.contains(parent.type) {
      // Nested lists are lifted into their enclosing list. Later siblings remain
      // below the lifted item so their visible order and content stay intact.
      guard parentPath.count >= 2, listIndex == parent.children.count - 1,
        let parentIndex = parentPath.last
      else { return nil }
      let outerPath = Array(parentPath.dropLast())
      var outer = document.node(at: outerPath)
      guard outer.type == list.type else { return nil }
      var parentChildren = parent.children
      if index > 0 {
        parentChildren[listIndex] = slice(list, from: 0, to: index)
      } else {
        parentChildren.remove(at: listIndex)
      }
      parent["content"] = .array(parentChildren)
      if index + 1 < list.children.count {
        item["content"] = .array(
          item.children + [slice(list, from: index + 1, to: list.children.count)])
      }
      var outerItems = outer.children
      outerItems[parentIndex] = parent
      outerItems.insert(item, at: parentIndex + 1)
      outer["content"] = .array(outerItems)
      var result = document
      result.replace(at: outerPath, with: outer)
      return DocumentEdit(document: result, focusPath: outerPath + [parentIndex + 1, 0])
    }
    var replacements: [JSONValue] = []
    if index > 0 { replacements.append(slice(list, from: 0, to: index)) }
    let focusIndex = listIndex + replacements.count
    replacements.append(contentsOf: item.children)
    if index + 1 < list.children.count {
      replacements.append(slice(list, from: index + 1, to: list.children.count))
    }
    var siblings = parent.children
    siblings.replaceSubrange(listIndex...listIndex, with: replacements)
    parent["content"] = .array(siblings)
    var result = document
    result.replace(at: parentPath, with: parent)
    return DocumentEdit(document: result, focusPath: parentPath + [focusIndex])
  }
}
