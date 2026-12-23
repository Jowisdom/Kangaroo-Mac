import Foundation
import KangarooCore

func documentFindModelChecks() throws {
  func check(_ value: Bool, _ label: String) throws {
    if !value { throw BundleFailure("Document find model: " + label) }
  }
  let document = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
  {"type":"doc","content":[
    {"type":"heading","attrs":{"level":2},"content":[
      {"type":"text","text":"😀 "},{"type":"text","text":"月","extra":"A","marks":[{"type":"bold"}]},
      {"type":"text","text":"光","marks":[{"type":"italic"}]},
      {"type":"text","text":"月光 月光"}]},
    {"type":"taskList","content":[{"type":"taskItem","attrs":{"id":"find-id","checked":true},
      "content":[{"type":"paragraph","content":[{"type":"text","text":"月光"}]}]}]},
    {"type":"table","content":[{"type":"tableRow","content":[{"type":"tableCell",
      "content":[{"type":"paragraph","content":[{"type":"text","text":"月光"}]}]}]}]},
    {"type":"paragraph","content":[
      {"type":"text","text":"月"},{"type":"kangarooInlineMath","attrs":{"latex":"月光"}},
      {"type":"text","text":"光月"},{"type":"hardBreak"},{"type":"text","text":"光月光"}]},
    {"type":"paragraph","content":[
      {"type":"text","text":"[月光](attachments/月光.pdf)","marks":[{"type":"link","attrs":{"href":"attachments/月光.pdf"}}]}]},
    {"type":"codeBlock","attrs":{"language":"txt"},"content":[{"type":"text","text":"月光\nMoon Moonlight moon"}]},
    {"type":"kangarooAttachment","attrs":{"href":"attachments/月光.pdf","label":"月光"}}
  ]}
  """#.utf8))
  func find(_ query: String, in source: JSONValue? = nil, sensitive: Bool = false) -> DocumentFindMatches {
    DocumentFindMatches(document: source ?? document, query: query, caseSensitive: sensitive)
  }
  let search = find("月光")
  try check(search.hits.map(\.path) == [[0],[0],[0],[1,0,0],[2,0,0,0],[3],[4],[5]],
    "all inline matches in order, excluding atoms, labels of attachments and link targets")
  try check(search.hits.map { $0.range.location } == [3,5,8,0,0,6,1,0], "UTF-16 offsets")
  try check(find("moon").hits.count == 3 && find("moon", sensitive: true).hits.count == 1, "case toggle")
  try check(find("yueguang").hits.isEmpty && find("attachments").hits.isEmpty, "literal text only")
  let first = try search.replacing(0, with: "星河")
  let changed = first.document.children[0].children
  try check(first.count == 1 && changed[1]["text"].string == "星" && changed[1]["extra"].string == "A"
    && changed[2]["text"].string == "河" && changed[1]["marks"] == document.children[0].children[1]["marks"]
    && changed[2]["marks"] == document.children[0].children[2]["marks"], "mixed formatting and unknown fields")
  let all = try search.replacing(nil, with: "星河")
  try check(all.count == 8 && find("月光", in: all.document).hits.isEmpty
    && find("星河", in: all.document).hits.count == 8, "all occurrences, including adjacent runs")
  for path in [[1,0],[3,1],[4,0],[5],[6]] {
    for key in ["attrs", "marks"] {
      try check(all.document.node(at: path)[key] == document.node(at: path)[key], "attributes \(path)")
    }
  }
  try check(all.document.node(at: [4,0])["text"].string == "[星河](attachments/月光.pdf)", "link destination")
  do {
    _ = try search.replacing(nil, with: "")
    throw BundleFailure("An invalid empty Markdown link was created")
  } catch DocumentFindMatches.Failure.invalidLink {}
  let sample = JSONValue.object(["type": .string("doc"), "content": .array([
    .paragraph("👩‍🚀中文 e\u{301}"), .paragraph("aa aaa aa"), .paragraph(String(repeating: "x", count: 20000))])])
  try check(find("👩", in: sample).hits.isEmpty && find("é", in: sample).hits.first?.range.length == 2,
    "composed characters")
  let removed = try find("aa", in: sample).replacing(nil, with: "")
  try check(removed.count == 3 && removed.document.node(at: [1,0])["text"].string == " a ", "deletion")
  let bulk = try find("x", in: sample).replacing(nil, with: "xx")
  try check(bulk.count == 20000 && bulk.document.node(at: [2,0])["text"].string.count == 40000,
    "one pass over original occurrences, replacement containing query")
  print("PASS native document find model: marks, links, metadata, tables, tasks, Unicode and 20,000 replacements.")
}
