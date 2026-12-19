import Foundation
import OrbeEditorCore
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

  private struct TableBuilder {
    let alignments: [HarnessMarkdownTableAlignment]
    var headers: [[HarnessMarkdownInlineRun]] = []
    var rows: [[[HarnessMarkdownInlineRun]]] = []
    var currentRow: [[HarnessMarkdownInlineRun]] = []
    var currentRowIsHeader = false

    func build() -> HarnessMarkdownTable? {
      let maxRowColumns = rows.map(\.count).max() ?? 0
      let columnCount = max(alignments.count, max(headers.count, maxRowColumns))
      guard columnCount > 0 else { return nil }
      let normalizedAlignments =
        alignments.count >= columnCount
        ? Array(alignments.prefix(columnCount))
        : alignments + Array(repeating: .leading, count: columnCount - alignments.count)
      let padRow: ([[HarnessMarkdownInlineRun]]) -> [[HarnessMarkdownInlineRun]] = { row in
        row.count >= columnCount
          ? Array(row.prefix(columnCount))
          : row + Array(repeating: [], count: columnCount - row.count)
      }
      return HarnessMarkdownTable(
        alignments: normalizedAlignments, headers: padRow(headers), rows: rows.map(padRow))
    }
  }

  struct Converter {
    private var containers: [Container] = [.document([])]
    private var containerDepth = 0
    private var actions: [ContainerAction] = []
    private var table: TableBuilder?
    private var activeHeadingLevel: Int?
    private var collectingInlines = false
    private var inlineRuns: [HarnessMarkdownInlineRun] = []
    private var strongDepth = 0
    private var emphasisDepth = 0
    private var strikeDepth = 0
    private var links: [URL?] = []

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
      case CMARK_NODE_HEADING:
        activeHeadingLevel = min(6, max(1, Int(cmark_node_get_heading_level(node))))
        beginInlineCollection()
      case CMARK_NODE_PARAGRAPH: beginInlineCollection()
      case CMARK_NODE_CODE_BLOCK: emitCodeBlock(node)
      case CMARK_NODE_THEMATIC_BREAK: appendBlock(.thematicBreak)
      case CMARK_NODE_HTML_BLOCK: emitHTMLBlock(node)
      default: enterInlineOrExtension(node)
      }
    }

    private mutating func enterInlineOrExtension(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_TEXT: appendTextWithAutolinks(HarnessMarkdown.literal(node))
      case CMARK_NODE_CODE: appendInlineCode(HarnessMarkdown.literal(node))
      case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK: appendInlineRun("\n")
      case CMARK_NODE_EMPH: emphasisDepth += 1
      case CMARK_NODE_STRONG: strongDepth += 1
      case CMARK_NODE_LINK:
        let destination = HarnessMarkdown.string(cmark_node_get_url(node))
        links.append(UntrustedLink(destination, localHosts: []).webURL)
      case CMARK_NODE_IMAGE: appendInlineRun("![")
      case CMARK_NODE_HTML_INLINE:
        appendInlineRun(MarkdownHTMLComments.strip(HarnessMarkdown.literal(node)))
      default:
        switch HarnessMarkdown.typeName(node) {
        case "strikethrough": strikeDepth += 1
        case "table": enterTable(node)
        case "table_header", "table_row":
          table?.currentRow = []
          table?.currentRowIsHeader = cmark_gfm_extensions_get_table_row_is_header(node) != 0
        case "table_cell": beginInlineCollection()
        default:
          if collectingInlines { appendInlineRun(HarnessMarkdown.literal(node)) }
        }
      }
    }

    private mutating func exit(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST, CMARK_NODE_ITEM: exitContainer()
      case CMARK_NODE_HEADING:
        let level = activeHeadingLevel ?? 1
        activeHeadingLevel = nil
        let runs = finishInlineCollection()
        if !runs.isEmpty { appendBlock(.heading(level: level, runs: runs)) }
      case CMARK_NODE_PARAGRAPH:
        let runs = finishInlineCollection()
        if !runs.isEmpty { appendBlock(.paragraph(runs: runs)) }
      case CMARK_NODE_EMPH: emphasisDepth = max(0, emphasisDepth - 1)
      case CMARK_NODE_STRONG: strongDepth = max(0, strongDepth - 1)
      case CMARK_NODE_LINK:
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
      case "table_cell":
        let runs = finishInlineCollection()
        table?.currentRow.append(runs)
      case "table_header", "table_row":
        guard var current = table else { return }
        if current.currentRowIsHeader {
          current.headers = current.currentRow
        } else {
          current.rows.append(current.currentRow)
        }
        current.currentRow = []
        table = current
      case "table":
        if let built = table?.build() { appendBlock(.table(built)) }
        table = nil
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
      let task: HarnessMarkdownTaskState? =
        HarnessMarkdown.typeName(node) == "tasklist"
        ? (cmark_gfm_extensions_get_tasklist_item_checked(node) ? .checked : .unchecked) : nil
      let isFlattened = actions.last == .flattenList
      containers.append(.listItem(task: task, blocks: [], deferredSiblings: []))
      actions.append(isFlattened ? .popFlattenedListItem : .popRealListItem)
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
        case .listItem(let task, let blocks, var deferred):
          deferred.append(contentsOf: items)
          containers[index] = .listItem(task: task, blocks: blocks, deferredSiblings: deferred)
          return
        case .list(let kind, let isTight, var listItems):
          listItems.append(contentsOf: items)
          containers[index] = .list(kind: kind, isTight: isTight, items: listItems)
          return
        case .document, .blockQuote: continue
        }
      }
    }

    private mutating func appendBlock(_ block: HarnessMarkdownBlock) {
      guard let last = containers.popLast() else { return }
      switch last {
      case .document(var blocks):
        blocks.append(block)
        containers.append(.document(blocks))
      case .blockQuote(var blocks):
        blocks.append(block)
        containers.append(.blockQuote(blocks))
      case .listItem(let task, var blocks, let deferred):
        blocks.append(block)
        containers.append(.listItem(task: task, blocks: blocks, deferredSiblings: deferred))
      case .list(let kind, let isTight, var items):
        items.append(HarnessMarkdownListItem(task: nil, blocks: [block]))
        containers.append(.list(kind: kind, isTight: isTight, items: items))
      }
    }

    // MARK: - Leaf Blocks & Inlines

    private mutating func emitCodeBlock(_ node: Node) {
      let raw = HarnessMarkdown.literal(node)
      let code = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
      let fence = HarnessMarkdown.string(cmark_node_get_fence_info(node))
      let token = fence.split(whereSeparator: \.isWhitespace).first.map(String.init)
      let language = token.flatMap { HarnessTextSanitizer.sanitizeOptionalTitle($0, limit: 64) }
      appendBlock(.codeBlock(language: language, code: code))
    }

    private mutating func emitHTMLBlock(_ node: Node) {
      let raw = HarnessMarkdown.literal(node)
      let cleaned = MarkdownHTMLComments.strip(raw.hasSuffix("\n") ? String(raw.dropLast()) : raw)
      if !cleaned.isEmpty { appendBlock(.paragraph(runs: [HarnessMarkdownInlineRun(cleaned)])) }
    }

    private mutating func enterTable(_ node: Node) {
      let columns = Int(cmark_gfm_extensions_get_table_columns(node))
      let ptr = cmark_gfm_extensions_get_table_alignments(node)
      let alignments: [HarnessMarkdownTableAlignment] = (0..<columns).map { col in
        switch ptr?[col] ?? 0 {
        case 0x63: .center
        case 0x72: .trailing
        default: .leading
        }
      }
      table = TableBuilder(alignments: alignments)
    }

    private mutating func beginInlineCollection() {
      collectingInlines = true
      inlineRuns = []
    }

    private mutating func finishInlineCollection() -> [HarnessMarkdownInlineRun] {
      collectingInlines = false
      defer { inlineRuns = [] }
      return inlineRuns
    }

    private mutating func appendTextWithAutolinks(_ string: String) {
      guard collectingInlines, !string.isEmpty else { return }
      guard links.isEmpty, LinkDetector.mayContainLinks(string.utf16) else {
        appendInlineRun(string)
        return
      }
      let units = string as NSString
      var location = 0
      for match in LinkDetector.links(in: string) {
        appendInlineRun(
          units.substring(
            with: NSRange(location: location, length: match.range.location - location))
        )
        let written = units.substring(with: match.range)
        links.append(UntrustedLink(written, localHosts: []).webURL)
        appendInlineRun(written)
        links.removeLast()
        location = NSMaxRange(match.range)
      }
      appendInlineRun(units.substring(from: location))
    }

    private mutating func appendInlineCode(_ code: String) {
      guard collectingInlines, !code.isEmpty else { return }
      var style: HarnessMarkdownInlineStyle = [.code]
      if strikeDepth > 0 { style.insert(.strikethrough) }
      // 隣接するインラインコードランはチップ境界を保持するためマージしない。
      inlineRuns.append(
        HarnessMarkdownInlineRun(code, style: style, link: links.last.flatMap { $0 }))
    }

    private mutating func appendInlineRun(_ text: String) {
      guard collectingInlines, !text.isEmpty else { return }
      var style = HarnessMarkdownInlineStyle()
      if strongDepth > 0 { style.insert(.strong) }
      if emphasisDepth > 0 { style.insert(.emphasis) }
      if strikeDepth > 0 { style.insert(.strikethrough) }
      let link = links.last.flatMap { $0 }
      if let last = inlineRuns.last,
        !last.style.contains(.code), last.style == style, last.link == link
      {
        inlineRuns[inlineRuns.count - 1] = HarnessMarkdownInlineRun(
          last.text + text, style: style, link: link)
      } else {
        inlineRuns.append(HarnessMarkdownInlineRun(text, style: style, link: link))
      }
    }
  }
}
