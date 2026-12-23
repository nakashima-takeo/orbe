import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// `cmark_iter` の非再帰走査で構造化ブロックツリー（`[HarnessMarkdownBlock]`）を構築する。
extension HarnessMarkdown {
  typealias Node = UnsafeMutablePointer<cmark_node>

  private enum Container {
    case document([HarnessMarkdownBlock])
    case blockQuote([HarnessMarkdownBlock])
    case list(kind: HarnessMarkdownListKind, isTight: Bool, items: [HarnessMarkdownListItem])
    case listItem(
      task: HarnessMarkdownTaskState?, blocks: [HarnessMarkdownBlock],
      deferredSiblings: [HarnessMarkdownListItem])
  }

  private enum ContainerAction {
    case popBlockQuote, popList, popRealListItem, popFlattenedListItem, transparent, flattenList
  }

  struct Converter {
    private let source: String
    private var sourceIndex: SourceIndex?
    private var containers: [Container] = [.document([])]
    private var containerDepth = 0
    private var actions: [ContainerAction] = []
    var table: TableBuilder?
    private var collectingInlines = false
    private var inlineRuns: [HarnessMarkdownInlineRun] = []
    private var pendingRun: PendingRun?
    private var strongDepth = 0
    private var emphasisDepth = 0
    private var strikeDepth = 0
    private var links: [LinkEntry] = []
    private var nextLinkId = 0

    init(source: String) {
      self.source = source
    }

    var blocks: [HarnessMarkdownBlock] {
      if case .document(let result) = containers.first { return result }
      return []
    }

    mutating func walk(_ document: Node) {
      guard let iterator = cmark_iter_new(document) else { return }
      defer { cmark_iter_free(iterator) }
      while true {
        let event = cmark_iter_next(iterator)
        if event == CMARK_EVENT_DONE { break }
        guard let node = cmark_iter_get_node(iterator) else { continue }
        if event == CMARK_EVENT_ENTER { enter(node) } else { exit(node) }
      }
    }

    private mutating func enter(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_DOCUMENT: return
      case CMARK_NODE_BLOCK_QUOTE: enterBlockQuote()
      case CMARK_NODE_LIST: enterList(node)
      case CMARK_NODE_ITEM: enterListItem(node)
      case CMARK_NODE_HEADING, CMARK_NODE_PARAGRAPH: beginInlineCollection()
      case CMARK_NODE_CODE_BLOCK: emitCodeBlock(node)
      case CMARK_NODE_THEMATIC_BREAK: appendBlock(.thematicBreak)
      case CMARK_NODE_HTML_BLOCK: emitHTMLBlock(node)
      default: enterInlineOrExtension(node)
      }
    }

    private mutating func enterInlineOrExtension(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_TEXT: appendTextWithLinks(node)
      case CMARK_NODE_CODE: appendInlineCode(HarnessMarkdown.literal(node))
      case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK: appendInlineRun("\n")
      case CMARK_NODE_EMPH: emphasisDepth += 1
      case CMARK_NODE_STRONG: strongDepth += 1
      case CMARK_NODE_LINK:
        flushPendingRun()
        let link = HarnessMarkdownLink.destination(
          HarnessMarkdown.string(cmark_node_get_url(node)))
        links.append(LinkEntry(link: link, id: link != nil ? allocateLinkId() : nil))
      case CMARK_NODE_IMAGE: appendInlineRun("![")
      case CMARK_NODE_HTML_INLINE:
        appendInlineRun(MarkdownHTMLComments.strip(HarnessMarkdown.literal(node)))
      default:
        switch HarnessMarkdown.typeName(node) {
        case "strikethrough": strikeDepth += 1
        case "table": enterTable(node)
        case "table_header", "table_row": enterTableRow(node)
        case "table_cell": enterTableCell()
        default:
          if collectingInlines { appendInlineRun(HarnessMarkdown.literal(node)) }
        }
      }
    }

    private mutating func exit(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST, CMARK_NODE_ITEM: exitContainer()
      case CMARK_NODE_HEADING:
        let level = min(6, max(1, Int(cmark_node_get_heading_level(node))))
        let runs = finishInlineCollection()
        if !runs.isEmpty { appendBlock(.heading(level: level, runs: runs)) }
      case CMARK_NODE_PARAGRAPH:
        let runs = finishInlineCollection()
        if !runs.isEmpty { appendBlock(.paragraph(runs: runs)) }
      case CMARK_NODE_EMPH: emphasisDepth = max(0, emphasisDepth - 1)
      case CMARK_NODE_STRONG: strongDepth = max(0, strongDepth - 1)
      case CMARK_NODE_LINK:
        flushPendingRun()
        if !links.isEmpty { links.removeLast() }
      case CMARK_NODE_IMAGE:
        let url = HarnessMarkdown.string(cmark_node_get_url(node))
        let title = HarnessMarkdown.string(cmark_node_get_title(node))
        appendInlineRun("](\(url)\(title.isEmpty ? "" : " \"\(title)\""))")
      default:
        exitExtension(node)
      }
    }

    private mutating func exitExtension(_ node: Node) {
      switch HarnessMarkdown.typeName(node) {
      case "strikethrough": strikeDepth = max(0, strikeDepth - 1)
      case "table_cell": exitTableCell()
      case "table_header", "table_row": exitTableRow()
      case "table": exitTable(node)
      default: break
      }
    }

    // MARK: - Containers & Depth Bounding

    private mutating func enterBlockQuote() {
      if containerDepth < HarnessMarkdown.maxDepth {
        containers.append(.blockQuote([]))
        containerDepth += 1
        actions.append(.popBlockQuote)
      } else {
        actions.append(.transparent)
      }
    }

    private mutating func enterList(_ node: Node) {
      let kind: HarnessMarkdownListKind =
        cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
        ? .ordered(start: Int(cmark_node_get_list_start(node))) : .bullet
      let isTight = cmark_node_get_list_tight(node) != 0
      let hasAncestorList = containers.contains {
        if case .list = $0 { return true }
        return false
      }
      // maxDepth 到達後は直近実リストへ兄弟展開し、全段引用直下のみ葉リスト 1 段を許容する。
      if containerDepth < HarnessMarkdown.maxDepth || !hasAncestorList {
        containers.append(.list(kind: kind, isTight: isTight, items: []))
        containerDepth += 1
        actions.append(.popList)
      } else {
        actions.append(.flattenList)
      }
    }

    private mutating func enterListItem(_ node: Node) {
      let task = resolveTaskState(for: node)
      let isFlattened = actions.last == .flattenList
      containers.append(.listItem(task: task, blocks: [], deferredSiblings: []))
      actions.append(isFlattened ? .popFlattenedListItem : .popRealListItem)
    }

    private mutating func resolveTaskState(for node: Node) -> HarnessMarkdownTaskState? {
      guard HarnessMarkdown.typeName(node) == "tasklist" else { return nil }
      let line = Int(cmark_node_get_start_line(node))
      let column = Int(cmark_node_get_start_column(node))
      if column >= 1, let slice = ensureSourceIndex().lineSlice(line) {
        let start = slice.startIndex + (column - 1)
        if let afterList = HarnessMarkdown.consumeListMarker(in: slice, from: start),
          let parsed = HarnessMarkdown.parseTaskListMarker(in: slice, from: afterList)
        {
          return parsed.state
        }
      }
      return cmark_gfm_extensions_get_tasklist_item_checked(node) ? .checked : .unchecked
    }

    private mutating func exitContainer() {
      guard let action = actions.popLast() else { return }
      switch action {
      case .transparent, .flattenList: return
      case .popBlockQuote:
        containerDepth -= 1
        if case .blockQuote(let blocks) = containers.popLast() {
          appendBlock(.blockQuote(blocks: blocks))
        }
      case .popList:
        containerDepth -= 1
        if case .list(let kind, let isTight, let items) = containers.popLast() {
          appendBlock(.list(HarnessMarkdownList(kind: kind, isTight: isTight, items: items)))
        }
      case .popRealListItem:
        guard
          case .listItem(let task, let blocks, let deferred) = containers.popLast(),
          case .list(let kind, let isTight, var items) = containers.popLast()
        else { return }
        items.append(HarnessMarkdownListItem(task: task, blocks: blocks))
        items.append(contentsOf: deferred)
        containers.append(.list(kind: kind, isTight: isTight, items: items))
      case .popFlattenedListItem:
        guard case .listItem(let task, let blocks, let deferred) = containers.popLast() else {
          return
        }
        appendDeferredSiblings([HarnessMarkdownListItem(task: task, blocks: blocks)] + deferred)
      }
    }

    private mutating func appendDeferredSiblings(_ items: [HarnessMarkdownListItem]) {
      for index in stride(from: containers.count - 1, through: 0, by: -1) {
        switch containers[index] {
        case .listItem, .list:
          var slot: Container = .document([])
          swap(&containers[index], &slot)
          switch consume slot {
          case .listItem(let task, let blocks, var deferred):
            deferred.append(contentsOf: items)
            containers[index] = .listItem(task: task, blocks: blocks, deferredSiblings: deferred)
          case .list(let kind, let isTight, var listItems):
            listItems.append(contentsOf: items)
            containers[index] = .list(kind: kind, isTight: isTight, items: listItems)
          case .document, .blockQuote:
            break
          }
          return
        case .document, .blockQuote: continue
        }
      }
    }

    mutating func appendBlock(_ block: HarnessMarkdownBlock) {
      switch containers.popLast() {
      case .document(var blocks)?:
        blocks.append(block)
        containers.append(.document(blocks))
      case .blockQuote(var blocks)?:
        blocks.append(block)
        containers.append(.blockQuote(blocks))
      case .listItem(let task, var blocks, let deferred)?:
        blocks.append(block)
        containers.append(.listItem(task: task, blocks: blocks, deferredSiblings: deferred))
      case .list(let kind, let isTight, var items)?:
        items.append(HarnessMarkdownListItem(task: nil, blocks: [block]))
        containers.append(.list(kind: kind, isTight: isTight, items: items))
      case nil:
        return
      }
    }
  }
}

extension HarnessMarkdown.Converter {
  private struct PendingRun {
    var text: String
    let style: HarnessMarkdownInlineStyle
    let link: HarnessMarkdownLink?
    let linkId: Int?
  }

  private struct LinkEntry {
    let link: HarnessMarkdownLink?
    let id: Int?
  }

  private mutating func emitCodeBlock(_ node: HarnessMarkdown.Node) {
    let raw = HarnessMarkdown.literal(node)
    let code = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
    let fence = HarnessMarkdown.string(cmark_node_get_fence_info(node))
    let token = fence.split(whereSeparator: \.isWhitespace).first.map(String.init)
    let language = token.flatMap { HarnessTextSanitizer.sanitizeOptionalTitle($0, limit: 64) }
    appendBlock(.codeBlock(language: language, code: code))
  }

  private mutating func emitHTMLBlock(_ node: HarnessMarkdown.Node) {
    let raw = HarnessMarkdown.literal(node)
    let cleaned = MarkdownHTMLComments.strip(raw.hasSuffix("\n") ? String(raw.dropLast()) : raw)
    if !cleaned.isEmpty { appendBlock(.paragraph(runs: [HarnessMarkdownInlineRun(cleaned)])) }
  }

  mutating func ensureSourceIndex() -> HarnessMarkdown.SourceIndex {
    if let existing = sourceIndex { return existing }
    let built = HarnessMarkdown.SourceIndex(source: source)
    sourceIndex = built
    return built
  }

  mutating func beginInlineCollection() {
    collectingInlines = true
    inlineRuns = []
    pendingRun = nil
    nextLinkId = 0
  }

  mutating func finishInlineCollection() -> [HarnessMarkdownInlineRun] {
    flushPendingRun()
    collectingInlines = false
    defer { inlineRuns = [] }
    return inlineRuns
  }

  private mutating func allocateLinkId() -> Int {
    let id = nextLinkId
    nextLinkId += 1
    return id
  }

  private mutating func flushPendingRun() {
    if let pending = pendingRun {
      inlineRuns.append(
        HarnessMarkdownInlineRun(
          pending.text, style: pending.style, link: pending.link, linkId: pending.linkId))
      pendingRun = nil
    }
  }

  private mutating func appendTextWithLinks(_ node: HarnessMarkdown.Node) {
    let string = HarnessMarkdown.literal(node)
    guard collectingInlines, !string.isEmpty else { return }
    guard links.isEmpty else {
      appendInlineRun(string)
      return
    }
    let units = string as NSString
    var location = 0
    for match in HarnessMarkdownLink.matches(
      in: string,
      continuesBefore: Self.continuesLine(cmark_node_previous(node)),
      continuesAfter: Self.continuesLine(cmark_node_next(node)))
    {
      appendInlineRun(
        units.substring(
          with: NSRange(location: location, length: match.range.location - location)))
      links.append(LinkEntry(link: match.link, id: allocateLinkId()))
      appendInlineRun(units.substring(with: match.range))
      links.removeLast()
      location = NSMaxRange(match.range)
    }
    appendInlineRun(units.substring(from: location))
  }

  private static func continuesLine(_ sibling: HarnessMarkdown.Node?) -> Bool {
    guard let sibling else { return false }
    let type = cmark_node_get_type(sibling)
    return type != CMARK_NODE_SOFTBREAK && type != CMARK_NODE_LINEBREAK
  }

  private mutating func appendInlineCode(_ code: String) {
    guard collectingInlines, !code.isEmpty else { return }
    flushPendingRun()
    var style: HarnessMarkdownInlineStyle = [.code]
    if strikeDepth > 0 { style.insert(.strikethrough) }
    let entry = links.last ?? linkEntry(forInlineCode: code)
    // 隣接するインラインコードランはチップ境界を保持するためマージしない。
    inlineRuns.append(
      HarnessMarkdownInlineRun(code, style: style, link: entry?.link, linkId: entry?.id))
  }

  private mutating func linkEntry(forInlineCode code: String) -> LinkEntry? {
    HarnessMarkdownLink.inlineCode(code).map { LinkEntry(link: $0, id: allocateLinkId()) }
  }

  private mutating func appendInlineRun(_ text: String) {
    guard collectingInlines, !text.isEmpty else { return }
    var style = HarnessMarkdownInlineStyle()
    if strongDepth > 0 { style.insert(.strong) }
    if emphasisDepth > 0 { style.insert(.emphasis) }
    if strikeDepth > 0 { style.insert(.strikethrough) }
    let activeLink = links.last
    let link = activeLink?.link
    let linkId = activeLink?.id
    if pendingRun?.style == style, pendingRun?.link == link, pendingRun?.linkId == linkId {
      pendingRun?.text += text
    } else {
      flushPendingRun()
      pendingRun = PendingRun(
        text: text, style: style, link: link, linkId: linkId)
    }
  }
}
