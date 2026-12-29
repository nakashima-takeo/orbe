struct HarnessMarkdownLinkSpan: Sendable, Equatable {
  let link: HarnessMarkdownLink
  let id: Int?

  init(link: HarnessMarkdownLink, id: Int? = nil) {
    self.link = link
    self.id = id
  }
}

typealias HarnessMarkdownInlineRun = MarkdownInlineRun<HarnessMarkdownLinkSpan>
typealias HarnessMarkdownTable = MarkdownTable<HarnessMarkdownLinkSpan>
typealias HarnessMarkdownListItem = MarkdownListItem<HarnessMarkdownLinkSpan>
typealias HarnessMarkdownList = MarkdownList<HarnessMarkdownLinkSpan>
typealias HarnessMarkdownBlock = MarkdownBlock<HarnessMarkdownLinkSpan>

enum HarnessMarkdown {
  static func blocks(_ source: String) -> [HarnessMarkdownBlock] {
    MarkdownParser.parse(source, softBreak: .newline, resolver: HarnessMarkdownLinkResolver())
  }
}
