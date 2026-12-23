import Foundation
import KangarooCore

func runSearchCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: input))
  let result: [JSONValue] = cases.map { value in
    guard
      let match = SearchEngine.match(
        value["source"].string, query: value["query"].string, kind: value["kind"].string)
    else { return .null }
    return .object([
      "score": .number(Decimal(match.score)), "type": .string(match.type),
      "matchedBy": .string(match.matchedBy),
      "ranges": .array(
        match.ranges.map {
          .object(["start": .number(Decimal($0.location)), "end": .number(Decimal(NSMaxRange($0)))])
        }),
    ])
  }
  try JSONValue.array(result).encoded().write(to: output)
}

extension BundleStoreTests {
  func testSearchUnicodeRangesAndFolding() throws {
    for source in ["😀 中文", "İ 中文", "𠀀 中文"] {
      let result = SearchEngine.match(source, query: "zw")!
      let selected = result.ranges.map { (source as NSString).substring(with: $0) }.joined()
      XCTAssertEqual(selected, "中文")
    }
    let source = "😀 ＣＡＦÉ café"
    let result = SearchEngine.match(source, query: "cafe")!
    XCTAssertEqual((source as NSString).substring(with: result.ranges[0]), "ＣＡＦÉ")
    XCTAssertNil(SearchEngine.match(source, query: "!!!"))
    XCTAssertEqual(
      SearchEngine.match("alpha beta gamma", query: "gamma alpha")?.type, "mixed-token")
  }
  func testSearchPinyinRankingAndPolyphonicWords() throws {
    XCTAssertEqual(SearchEngine.match("重庆银行行长", query: "chongqing")?.matchedBy, "拼音")
    for term in ["chongqing", "CQ", "ongqing", "yh", "chang", "yxzz"] {
      let title = "重庆银行行长"
      XCTAssertEqual(SearchEngine.TitlePinyinQuery(term)?.matches(title),
        SearchEngine.match(title, query: term)?.type.hasPrefix("pinyin") ?? false)
    }
    XCTAssertNil(SearchEngine.TitlePinyinQuery(""))
    XCTAssertNil(SearchEngine.TitlePinyinQuery("中文"))
    XCTAssertEqual(SearchEngine.match("中文搜索", query: "zws")?.type, "pinyin-initials")
    XCTAssertEqual(
      SearchEngine.match("银行", query: "yinhagn", kind: "heading")?.type, "pinyin-fuzzy")
    XCTAssertNil(SearchEngine.match("银行", query: "yinhagn", kind: "body"))
    XCTAssertEqual(SearchEngine.match("中文", query: "中文", kind: "title")?.score, 160)
    XCTAssertEqual(SearchEngine.match("中文", query: "中文", kind: "task")?.score, 125)
  }
  func testDocumentSearchFindsNestedTasksAndPreservesData() throws {
    let document = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"""
        {"type":"doc","unknown":{"keep":true},"content":[
          {"type":"heading","attrs":{"level":2},"content":[{"type":"text","text":"旅行安排"}]},
          {"type":"taskList","content":[{"type":"taskItem","attrs":{"id":"parent"},"content":[
            {"type":"paragraph","content":[{"type":"text","text":"准备工作"}]},
            {"type":"taskList","content":[{"type":"taskItem","attrs":{"id":"child","calendar":{"startDate":"2026-11-30"}},"content":[{"type":"paragraph","content":[{"type":"text","text":"旅行车票"}]}]}]}
          ]}]},
          {"type":"kangarooAttachment","attrs":{"href":"attachments/旅行.pdf","label":"旅行资料"}}
        ]}
        """#.utf8))
    let bytes = try document.encoded()
    let matches = DocumentSearch.matches(document, title: "旅行文档", query: "旅行")
    XCTAssertEqual(matches.map(\.kind), ["title", "heading", "task", "attachment"])
    XCTAssertEqual(matches[2].path, [1, 0, 1, 0, 0])
    XCTAssertEqual(try document.encoded(), bytes)
    XCTAssertEqual(DocumentSearch.matches(document, title: "旅行", query: "旅行", limit: 2).count, 2)

    let image = JSONValue.object(["type": .string("image"), "attrs": .object([
      "src": .string("attachments/images/%E6%B5%B7%E5%B2%B8.jpg"), "alt": .string("落日")])])
    var album = document
    album["content"] = .array([image, .paragraph("银行")])
    for query in ["海岸", "落日"] {
      let hits = DocumentSearch.matches(album, title: "相册", query: query)
      XCTAssertEqual(hits.map(\.path), [[0]])
      XCTAssertEqual(hits.map(\.kind), ["attachment"])
    }
    XCTAssertEqual(DocumentSearch.matches(album, title: "相册", query: "yinhagn").count, 0)

    // A match below the first 201 rows can outrank every earlier paragraph.
    var long = document
    long["content"] = .array(Array(repeating: .paragraph("旅行计划"), count: 225) + [document.children[0]])
    let top = DocumentSearch.matches(long, title: "笔记", query: "旅行", limit: 3)
    XCTAssertEqual(top.map(\.path), [[225], [0], [1]])
    var results = DocumentSearch.Results<[Int]>(query: "旅行", limit: 2)
    let rows = DocumentSearch.index(long, title: "笔记")
    results.collect(rows, cancelled: { true }) { $0.path }
    XCTAssertEqual(results.totalCount, 0)
    results.collect(rows) { $0.path }
    results.collect(DocumentSearch.index(document, title: "旅行文档")) { $0.path }
    XCTAssertEqual(results.totalCount, 230)
    XCTAssertEqual(results.values, [[], [225]])
    XCTAssertThrowsError(try DocumentSearch.index(long, title: "笔记") { throw CancellationError() })

    let nested = try JSONDecoder().decode(JSONValue.self, from: Data(
      #"""
      {"type":"doc","content":[
        {"type":"blockquote","content":[{"type":"paragraph","content":[{"type":"text","text":"引文样本"}]}]},
        {"type":"table","content":[{"type":"tableRow","content":[{"type":"tableCell","content":[
          {"type":"paragraph","content":[{"type":"text","text":"表格样本"}]}
        ]}]}]},
        {"type":"taskList","content":[{"type":"taskItem","content":[{"type":"paragraph"},
          {"type":"taskList","content":[{"type":"taskItem","content":[
            {"type":"paragraph","content":[{"type":"text","text":"待办样本"}]}
          ]}]}
        ]}]}
      ]}
      """#.utf8))
    let samples = DocumentSearch.matches(nested, title: "笔记", query: "样本")
    XCTAssertEqual(samples.map(\.path), [[2, 0, 1, 0, 0], [0, 0], [1, 0, 0, 0]])
    let prefix = String(repeating: "👩‍🚀", count: 300)
    let large = JSONValue.object(["type": .string("doc"),
      "content": .array([.paragraph(prefix + "星河" + prefix)])])
    let snippet = DocumentSearch.matches(large, title: "笔记", query: "星河")[0].preview()
    XCTAssertEqual(snippet.text.utf16.count < 410, true)
    XCTAssertEqual((snippet.text as NSString).substring(with: snippet.match.ranges[0]), "星河")
    XCTAssertEqual(snippet.editorRange, NSRange(location: prefix.utf16.count, length: 2))
  }
}


extension BundleStoreTests {
  func testNativeThemePaletteCompleteness() throws {
    XCTAssertEqual(ThemePalette.all.map(\.id), [
      "dark-ocean", "dark-graphite", "dark-amber", "dark-terracotta", "dark-forest", "dark-pure-black",
      "light-luoxiaohei", "light-snow", "light-mist", "light-apricot", "light-garden",
    ])
    XCTAssertEqual(ThemePalette.named("dark-pure-black").id, "dark-pure-black")
    XCTAssertEqual(ThemePalette.named("missing").id, "dark-ocean")
    for theme in ThemePalette.all {
      XCTAssertEqual(theme.colors.count, 71)
      XCTAssertEqual(theme.colors["active-tab-fill"]?.count, 4)
      XCTAssertEqual(theme.colors["native-tab-outline"]?.count, 4)
      if theme.isDark {
        XCTAssertEqual(theme.colors["native-row-active"], theme.colors["active-tab-fill"])
      }
      XCTAssertEqual(theme.colors["accent-warm"]?.count, 4)
      XCTAssertEqual(theme.colors["muted"]?.count, 4)
      XCTAssertEqual(theme.colors["danger"]?.count, 4)
      XCTAssertEqual(theme.colors["sidebar-tab-active-start"]?.count, 4)
      XCTAssertEqual(theme.colors["sidebar-tab-active-end"]?.count, 4)
      XCTAssertEqual(theme.colors["syntax-link"]?.count, 4)
      for value in theme.colors.values {
        XCTAssertEqual(value.count, 4)
        XCTAssertEqual(value.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, true)
      }
    }
    for retired in ["light-navy-amber", "light-apple-notes", "light-liquid-glass", "light-parchment"] {
      XCTAssertEqual(ThemePalette.named(retired).id, "dark-ocean")
    }
  }
}
