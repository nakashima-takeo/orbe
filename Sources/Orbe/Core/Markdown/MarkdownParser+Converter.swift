import Foundation
import cmark_gfm
import cmark_gfm_extensions

extension MarkdownParser {
  private enum Container<Link: Sendable & Equatable> {
    case document([MarkdownBlock<Link>])
    case blockQuote([MarkdownBlock<Link>])
    case list(kind: MarkdownListKind, isTight: Bool, items: [MarkdownListItem<Link>])
    case listItem(
      task: MarkdownTaskState?, blocks: [MarkdownBlock<Link>],
      deferredSiblings: [MarkdownListItem<Link>])
  }

  private enum ContainerAction {
    case popBlockQuote, popList, popRealListItem, popFlattenedListItem, transparent, flattenList
  }

  struct Converter<Resolver: MarkdownLinkResolver> {
    private let source: String
    private let softBreak: MarkdownSoftBreak
    private var resolver: Resolver
    private var sourceIndex: MarkdownFootnotes.SourceIndex?
    private var containers: [Container<Resolver.Link>] = [.document([])]
    private var containerDepth = 0
    private var actions: [ContainerAction] = []
    var table: TableBuilder<Resolver.Link>?
    private var collectingInlines = false
    private var inlineRuns: [MarkdownInlineRun<Resolver.Link>] = []
    private var pendingRun: PendingRun?
    private var strongDepth = 0
    private var emphasisDepth = 0
    private var strikeDepth = 0
    private var imageDepth = 0
    private var links: [ActiveLink] = []

    init(source: String, softBreak: MarkdownSoftBreak, resolver: Resolver) {
      self.source = source
      self.softBreak = softBreak
      self.resolver = resolver
    }

    var blocks: [MarkdownBlock<Resolver.Link>] {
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
      case CMARK_NODE_CODE: appendInlineCode(MarkdownFootnotes.literal(node))
      case CMARK_NODE_SOFTBREAK: appendInlineRun(softBreak == .space ? " " : "\n")
      case CMARK_NODE_LINEBREAK: appendInlineRun("\n")
      case CMARK_NODE_EMPH: emphasisDepth += 1
      case CMARK_NODE_STRONG: strongDepth += 1
      case CMARK_NODE_LINK:
        flushPendingRun()
        let link = resolver.resolveDestination(
          MarkdownParser.string(cmark_node_get_url(node)))
        links.append(ActiveLink(link: link))
      case CMARK_NODE_IMAGE:
        imageDepth += 1
        appendInlineRun("![")
      case CMARK_NODE_CUSTOM_INLINE:
        appendBareURL(MarkdownParser.string(cmark_node_get_on_enter(node)))
      case CMARK_NODE_HTML_INLINE:
        appendInlineRun(MarkdownHTMLComments.strip(MarkdownFootnotes.literal(node)))
      default:
        switch MarkdownFootnotes.typeName(node) {
        case "strikethrough": strikeDepth += 1
        case "table": enterTable(node)
        case "table_header", "table_row": enterTableRow(node)
        case "table_cell": enterTableCell()
        default:
          if collectingInlines { appendInlineRun(MarkdownFootnotes.literal(node)) }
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
        let url = MarkdownParser.string(cmark_node_get_url(node))
        let title = MarkdownParser.string(cmark_node_get_title(node))
        appendInlineRun("](\(url)\(title.isEmpty ? "" : " \"\(title)\""))")
        imageDepth = max(0, imageDepth - 1)
      default:
        exitExtension(node)
      }
    }

    private mutating func exitExtension(_ node: Node) {
      switch MarkdownFootnotes.typeName(node) {
      case "strikethrough": strikeDepth = max(0, strikeDepth - 1)
      case "table_cell": exitTableCell()
      case "table_header", "table_row": exitTableRow()
      case "table": exitTable(node)
      default: break
      }
    }

    private mutating func enterBlockQuote() {
      if containerDepth < MarkdownParser.maxDepth {
        containers.append(.blockQuote([]))
        containerDepth += 1
        actions.append(.popBlockQuote)
      } else {
        actions.append(.transparent)
      }
    }

    private mutating func enterList(_ node: Node) {
      let kind: MarkdownListKind =
        cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
        ? .ordered(start: Int(cmark_node_get_list_start(node))) : .bullet
      let isTight = cmark_node_get_list_tight(node) != 0
      let hasAncestorList = containers.contains {
        if case .list = $0 { return true }
        return false
      }
      if containerDepth < MarkdownParser.maxDepth || !hasAncestorList {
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

    private mutating func resolveTaskState(for node: Node) -> MarkdownTaskState? {
      guard MarkdownFootnotes.typeName(node) == "tasklist" else { return nil }
      let line = Int(cmark_node_get_start_line(node))
      let column = Int(cmark_node_get_start_column(node))
      if column >= 1, let slice = ensureSourceIndex().lineSlice(line) {
        let start = slice.startIndex + (column - 1)
        if let afterList = MarkdownFootnotes.consumeListMarker(in: slice, from: start),
          let parsed = MarkdownFootnotes.parseTaskListMarker(in: slice, from: afterList)
        {
          return parsed.isChecked ? .checked : .unchecked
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
          appendBlock(.list(MarkdownList(kind: kind, isTight: isTight, items: items)))
        }
      case .popRealListItem:
        guard
          case .listItem(let task, let blocks, let deferred) = containers.popLast(),
          case .list(let kind, let isTight, var items) = containers.popLast()
        else { return }
        items.append(MarkdownListItem(task: task, blocks: blocks))
        items.append(contentsOf: deferred)
        containers.append(.list(kind: kind, isTight: isTight, items: items))
      case .popFlattenedListItem:
        guard case .listItem(let task, let blocks, let deferred) = containers.popLast() else {
          return
        }
        appendDeferredSiblings([MarkdownListItem(task: task, blocks: blocks)] + deferred)
      }
    }

    private mutating func appendDeferredSiblings(_ items: [MarkdownListItem<Resolver.Link>]) {
      for index in stride(from: containers.count - 1, through: 0, by: -1) {
        switch containers[index] {
        case .listItem, .list:
          var slot: Container<Resolver.Link> = .document([])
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

    mutating func appendBlock(_ block: MarkdownBlock<Resolver.Link>) {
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
        items.append(MarkdownListItem(task: nil, blocks: [block]))
        containers.append(.list(kind: kind, isTight: isTight, items: items))
      case nil:
        return
      }
    }
  }
}

extension MarkdownParser.Converter {
  private struct PendingRun {
    var text: String
    let style: MarkdownInlineStyle
    let link: Resolver.Link?
  }

  private struct ActiveLink {
    let link: Resolver.Link?
  }

  private mutating func emitCodeBlock(_ node: MarkdownParser.Node) {
    let raw = MarkdownFootnotes.literal(node)
    let code = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
    let fence = MarkdownParser.string(cmark_node_get_fence_info(node))
    let token = fence.split(whereSeparator: \.isWhitespace).first.map(String.init)
    let language = token.flatMap { TextSanitizer.sanitizeOptionalTitle($0, limit: 64) }
    appendBlock(.codeBlock(language: language, code: code))
  }

  private mutating func emitHTMLBlock(_ node: MarkdownParser.Node) {
    let raw = MarkdownFootnotes.literal(node)
    let cleaned = MarkdownHTMLComments.strip(raw.hasSuffix("\n") ? String(raw.dropLast()) : raw)
    if !cleaned.isEmpty { appendBlock(.paragraph(runs: [MarkdownInlineRun(cleaned)])) }
  }

  mutating func ensureSourceIndex() -> MarkdownFootnotes.SourceIndex {
    if let existing = sourceIndex { return existing }
    let built = MarkdownFootnotes.SourceIndex(source: source)
    sourceIndex = built
    return built
  }

  mutating func beginInlineCollection() {
    collectingInlines = true
    inlineRuns = []
    pendingRun = nil
    resolver.beginInlineContainer()
  }

  mutating func finishInlineCollection() -> [MarkdownInlineRun<Resolver.Link>] {
    flushPendingRun()
    collectingInlines = false
    defer { inlineRuns = [] }
    return inlineRuns
  }

  private mutating func flushPendingRun() {
    if let pending = pendingRun {
      inlineRuns.append(
        MarkdownInlineRun(pending.text, style: pending.style, link: pending.link))
      pendingRun = nil
    }
  }

  private mutating func appendTextWithLinks(_ node: MarkdownParser.Node) {
    let string = MarkdownFootnotes.literal(node)
    guard collectingInlines, !string.isEmpty else { return }
    guard links.isEmpty, imageDepth == 0 else {
      appendInlineRun(string)
      return
    }
    var cursor = string.startIndex
    for match in resolver.detectLinks(
      in: string,
      continuesBefore: Self.continuesLine(cmark_node_previous(node)),
      continuesAfter: Self.continuesLine(cmark_node_next(node)))
    {
      guard match.range.lowerBound >= cursor, match.range.upperBound <= string.endIndex else {
        continue
      }
      if cursor < match.range.lowerBound {
        appendInlineRun(String(string[cursor..<match.range.lowerBound]))
      }
      links.append(ActiveLink(link: match.link))
      appendInlineRun(String(string[match.range]))
      links.removeLast()
      cursor = match.range.upperBound
    }
    if cursor < string.endIndex {
      appendInlineRun(String(string[cursor..<string.endIndex]))
    }
  }

  private mutating func appendBareURL(_ raw: String) {
    guard collectingInlines, !raw.isEmpty else { return }
    guard links.isEmpty, imageDepth == 0, let link = resolver.resolveBareURL(raw) else {
      appendInlineRun(raw)
      return
    }
    links.append(ActiveLink(link: link))
    appendInlineRun(raw)
    links.removeLast()
  }

  private static func continuesLine(_ sibling: MarkdownParser.Node?) -> Bool {
    guard let sibling else { return false }
    let type = cmark_node_get_type(sibling)
    return type != CMARK_NODE_SOFTBREAK && type != CMARK_NODE_LINEBREAK
  }

  private mutating func appendInlineCode(_ code: String) {
    guard collectingInlines, !code.isEmpty else { return }
    flushPendingRun()
    var style = currentInlineStyle()
    style.insert(.code)
    let link: Resolver.Link? =
      if let active = links.last {
        active.link
      } else if imageDepth == 0 {
        resolver.resolveInlineCode(code)
      } else {
        nil
      }
    inlineRuns.append(MarkdownInlineRun(code, style: style, link: link))
  }

  private func currentInlineStyle() -> MarkdownInlineStyle {
    var style = MarkdownInlineStyle()
    if strongDepth > 0 { style.insert(.strong) }
    if emphasisDepth > 0 { style.insert(.emphasis) }
    if strikeDepth > 0 { style.insert(.strikethrough) }
    return style
  }

  private mutating func appendInlineRun(_ text: String) {
    guard collectingInlines, !text.isEmpty else { return }
    let style = currentInlineStyle()
    let link = links.last?.link
    if pendingRun?.style == style, pendingRun?.link == link {
      pendingRun?.text += text
    } else {
      flushPendingRun()
      pendingRun = PendingRun(text: text, style: style, link: link)
    }
  }
}
