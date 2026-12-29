import AppKit
import OrbeEditorCore
import cmark_gfm
import cmark_gfm_extensions

extension PrCommentMarkdown {
  typealias Node = UnsafeMutablePointer<cmark_node>

  struct Context {
    var indent: CGFloat = 0
    var quoteBars: [PrCommentBlock.QuoteBar] = []
    var quoted = false
    var depth = 0
    var capped: CGFloat?
  }

  struct Frame {
    let node: Node
    let context: Context
    var next = 0
    var listIndent: CGFloat = 0
    var numberWidths: [CGFloat] = []
    var blocksAtEntry = 0
  }

  struct Converter {
    let utf8: [UInt8]
    let lineStarts: [Int]
    var blocks: [PrCommentBlock] = []
    private var frames: [Frame] = []
    private var markers: [PrCommentBlock.Marker] = []
    private var block: PrCommentBlock?
    private var strong = 0
    private var emphasis = 0
    private var strike = 0
    private var links: [URL?] = []
    private var quotes = 0

    init(source: String) {
      utf8 = Array(source.utf8)
      var starts = [0]
      for (offset, byte) in utf8.enumerated() where byte == 0x0A {
        starts.append(offset + 1)
      }
      lineStarts = starts
    }

    private var context: Context { frames.last?.context ?? Context() }

    mutating func walk(_ document: Node) {
      guard let iterator = cmark_iter_new(document) else { return }
      defer { cmark_iter_free(iterator) }
      var skipping: Node?
      while true {
        let event = cmark_iter_next(iterator)
        if event == CMARK_EVENT_DONE { break }
        guard let node = cmark_iter_get_node(iterator) else { continue }
        if let skipped = skipping {
          if event == CMARK_EVENT_EXIT, node == skipped { skipping = nil }
          continue
        }
        if event == CMARK_EVENT_ENTER {
          if enter(node) { skipping = node }
        } else {
          exit(node)
        }
      }
    }

    private mutating func enter(_ node: Node) -> Bool {
      let type = cmark_node_get_type(node)
      switch type {
      case CMARK_NODE_DOCUMENT: return false
      case CMARK_NODE_PARAGRAPH, CMARK_NODE_HEADING:
        begin()
        if type == CMARK_NODE_HEADING { strong += 1 }
        return false
      case CMARK_NODE_CODE_BLOCK:
        let code = PrCommentMarkdown.literal(node)
        let body = code.hasSuffix("\n") ? String(code.dropLast()) : code
        let suggests = PrCommentMarkdown.string(cmark_node_get_fence_info(node)) == "suggestion"
        var text = ZoneStyledText()
        text.append(
          body,
          PrCommentMarkdown.style(Theme.Typography.editorPrThreadCode, Theme.Color.editorText))
        emit(
          PrCommentBlock(
            kind: suggests ? .suggestion(deletes: code.isEmpty) : .code, indent: context.indent,
            quoteBars: context.quoteBars, markers: [], text: text, links: [:], strikes: []))
        return false
      case CMARK_NODE_FOOTNOTE_DEFINITION:
        appendText("[^" + PrCommentMarkdown.literal(node) + "]: " + raw(node))
        return cmark_node_first_child(node) != nil
      case CMARK_NODE_HTML_BLOCK:
        let literal = PrCommentMarkdown.literal(node)
        let html = MarkdownHTMLComments.strip(
          literal.hasSuffix("\n") ? String(literal.dropLast()) : literal)
        if !html.isEmpty { appendText(html) }
        return false
      case CMARK_NODE_BLOCK_QUOTE:
        var inner = context
        if inner.depth < PrCommentMarkdown.maxDepth {
          inner.quoteBars.append(PrCommentBlock.QuoteBar(x: inner.indent, quote: quotes))
          inner.indent += Theme.Layout.editorPrBodyQuoteBar + Theme.Layout.editorPrBodyQuoteGap
          inner.depth += 1
          if inner.depth == PrCommentMarkdown.maxDepth { inner.capped = inner.indent }
        }
        quotes += 1
        inner.quoted = true
        frames.append(Frame(node: node, context: inner))
        return false
      case CMARK_NODE_LIST:
        frames.append(list(node))
        return false
      case CMARK_NODE_ITEM:
        item(node)
        return false
      default:
        return enterInline(node)
      }
    }

    private mutating func enterInline(_ node: Node) -> Bool {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_TEXT:
        addText(PrCommentMarkdown.literal(node))
        return false
      case CMARK_NODE_CODE:
        let code = PrCommentMarkdown.literal(node)
        guard !code.isEmpty, block != nil else { return false }
        mark(at: block!.text.styles.count)
        block!.text.append(
          code,
          ZoneTextStyle(
            font: Theme.Typography.editorPrThreadCode, color: Theme.Color.accentBright,
            padding: Theme.Layout.editorPrInlineCodePad))
        return false
      case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK:
        add("\n")
        return false
      case CMARK_NODE_EMPH:
        emphasis += 1
        return false
      case CMARK_NODE_STRONG:
        strong += 1
        return false
      case CMARK_NODE_LINK:
        links.append(PrCommentMarkdown.allowed(PrCommentMarkdown.string(cmark_node_get_url(node))))
        return false
      case CMARK_NODE_IMAGE:
        add("![")
        return false
      case CMARK_NODE_FOOTNOTE_REFERENCE:
        add("[^" + PrCommentMarkdown.literal(cmark_node_parent_footnote_def(node)) + "]")
        return false
      case CMARK_NODE_HTML_INLINE:
        add(MarkdownHTMLComments.strip(PrCommentMarkdown.literal(node)))
        return false
      default:
        if PrCommentMarkdown.typeName(node) == "strikethrough" {
          strike += 1
          return false
        }
        if block == nil {
          appendText(raw(node))
          return cmark_node_first_child(node) != nil
        }
        add(PrCommentMarkdown.literal(node))
        return false
      }
    }

    private mutating func exit(_ node: Node) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_PARAGRAPH:
        end()
      case CMARK_NODE_HEADING:
        strong -= 1
        end()
      case CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST:
        frames.removeLast()
      case CMARK_NODE_ITEM:
        let item = frames.removeLast()
        if blocks.count == item.blocksAtEntry {
          emit(
            PrCommentBlock(
              kind: .text, indent: item.context.indent, quoteBars: item.context.quoteBars,
              markers: [], text: ZoneStyledText(), links: [:], strikes: []))
        }
      case CMARK_NODE_EMPH: emphasis -= 1
      case CMARK_NODE_STRONG: strong -= 1
      case CMARK_NODE_LINK: links.removeLast()
      case CMARK_NODE_IMAGE:
        let url = PrCommentMarkdown.string(cmark_node_get_url(node))
        let title = PrCommentMarkdown.string(cmark_node_get_title(node))
        add("](" + url + (title.isEmpty ? "" : " \"\(title)\"") + ")")
      default:
        if PrCommentMarkdown.typeName(node) == "strikethrough" { strike -= 1 }
      }
    }

    private func list(_ node: Node) -> Frame {
      var frame = Frame(node: node, context: context)
      frame.next = Int(cmark_node_get_list_start(node))
      frame.listIndent = Theme.Layout.editorPrBodyListIndent
      guard cmark_node_get_list_type(node) == CMARK_ORDERED_LIST else { return frame }
      var child = cmark_node_first_child(node)
      while let item = child {
        frame.numberWidths.append(
          ZoneTextLayout.width([
            ZoneTextRun(
              "\(frame.next + frame.numberWidths.count).",
              font: Theme.Typography.editorPrThreadBody, color: .clear)
          ]))
        child = cmark_node_next(item)
      }
      frame.listIndent = max(
        frame.listIndent,
        (frame.numberWidths.max() ?? 0) + Theme.Layout.editorPrBodyListMarkerGap)
      return frame
    }

    private mutating func item(_ node: Node) {
      guard var list = frames.popLast() else { return }
      let base = list.context
      var inner = base
      let ordered = cmark_node_get_list_type(list.node) == CMARK_ORDERED_LIST
      let text = ordered ? "\(list.next)." : "•"
      let index = list.next - Int(cmark_node_get_list_start(list.node))
      list.next += 1
      frames.append(list)
      if base.depth < PrCommentMarkdown.maxDepth {
        inner.indent += list.listIndent
        inner.depth += 1
        if inner.depth == PrCommentMarkdown.maxDepth { inner.capped = inner.indent }
      } else {
        inner.indent = (base.capped ?? base.indent) + list.listIndent
      }
      let x: CGFloat
      if ordered {
        let width = list.numberWidths.indices.contains(index) ? list.numberWidths[index] : 0
        x = inner.indent - Theme.Layout.editorPrBodyListMarkerGap - width
      } else {
        x = inner.indent - list.listIndent
      }
      markers.append(PrCommentBlock.Marker(text: text, x: x))
      var frame = Frame(node: node, context: inner)
      frame.blocksAtEntry = blocks.count
      frames.append(frame)
    }

    private mutating func begin() {
      block = PrCommentBlock(
        kind: .text, indent: context.indent, quoteBars: context.quoteBars, markers: [],
        text: ZoneStyledText(), links: [:], strikes: [])
    }

    private mutating func end() {
      guard let finished = block else { return }
      block = nil
      emit(finished)
    }

    private mutating func emit(_ next: PrCommentBlock) {
      var next = next
      next.markers = markers
      markers = []
      blocks.append(next)
    }

    private mutating func appendText(_ text: String) {
      begin()
      add(text)
      end()
    }

    private mutating func addText(_ string: String) {
      guard links.isEmpty, LinkDetector.mayContainLinks(string.utf16) else {
        return add(string)
      }
      let units = string as NSString
      var location = 0
      for link in LinkDetector.links(in: string, schemes: .web) {
        add(
          units.substring(with: NSRange(location: location, length: link.range.location - location))
        )
        links.append(PrCommentMarkdown.allowed(link.raw))
        add(link.raw)
        links.removeLast()
        location = NSMaxRange(link.range)
      }
      add(units.substring(from: location))
    }

    private mutating func add(_ string: String) {
      guard !string.isEmpty, block != nil else { return }
      let font =
        strong > 0 ? Theme.Typography.editorPrThreadBodyStrong : Theme.Typography.editorPrThreadBody
      let link = links.last.flatMap { $0 }
      let color =
        link != nil
        ? Theme.Color.accentBright
        : context.quoted ? Theme.Color.editorMuted : Theme.Color.editorText
      mark(at: block!.text.styles.count)
      block!.text.append(
        string, PrCommentMarkdown.style(emphasis > 0 ? PrCommentMarkdown.italic(font) : font, color)
      )
    }

    private mutating func mark(at index: Int) {
      if strike > 0 { block!.strikes.insert(index) }
      if let link = links.last.flatMap({ $0 }) { block!.links[index] = link }
    }

    private func raw(_ node: Node) -> String {
      PrCommentMarkdown.writtenText(of: node, utf8: utf8, lineStarts: lineStarts)
    }
  }
}
