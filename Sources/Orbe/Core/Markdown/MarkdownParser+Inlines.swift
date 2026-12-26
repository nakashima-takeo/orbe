import Foundation
import cmark_gfm

extension MarkdownParser.Converter {
  struct PendingRun {
    var text: String
    let style: MarkdownInlineStyle
    let link: Resolver.Link?
  }

  struct PendingText {
    var text: String
    let firstNode: MarkdownParser.Node
    var lastNode: MarkdownParser.Node
  }

  struct ActiveLink {
    let link: Resolver.Link?
  }

  mutating func beginInlineCollection() {
    collectingInlines = true
    inlineRuns = []
    pendingRun = nil
    pendingText = nil
    resolver.beginInlineContainer()
  }

  mutating func finishInlineCollection() -> [MarkdownInlineRun<Resolver.Link>] {
    flushPendingText()
    flushPendingRun()
    collectingInlines = false
    defer { inlineRuns = [] }
    return inlineRuns
  }

  mutating func enterLink(_ node: MarkdownParser.Node) {
    flushPendingText()
    if imageDepth > 0 {
      links.append(links.last ?? ActiveLink(link: nil))
    } else {
      flushPendingRun()
      let link = resolver.resolveDestination(
        MarkdownParser.string(cmark_node_get_url(node)))
      links.append(ActiveLink(link: link))
    }
  }

  mutating func exitLink() {
    flushPendingText()
    if imageDepth == 0 { flushPendingRun() }
    if !links.isEmpty { links.removeLast() }
  }

  mutating func enterImage() {
    flushPendingText()
    imageDepth += 1
    appendInlineRun("![")
  }

  mutating func exitImage(_ node: MarkdownParser.Node) {
    flushPendingText()
    let url = MarkdownParser.string(cmark_node_get_url(node))
    let title = MarkdownParser.string(cmark_node_get_title(node))
    appendInlineRun("](\(url)\(title.isEmpty ? "" : " \"\(title)\""))")
    imageDepth = max(0, imageDepth - 1)
  }

  mutating func appendText(_ node: MarkdownParser.Node) {
    let string = MarkdownFootnotes.literal(node)
    guard collectingInlines, !string.isEmpty else { return }
    guard links.isEmpty, imageDepth == 0 else {
      appendInlineRun(string)
      return
    }
    bufferPendingText(string, node: node)
  }

  mutating func appendHTMLInline(_ node: MarkdownParser.Node) {
    guard collectingInlines else { return }
    let cleaned = MarkdownHTMLComments.strip(MarkdownFootnotes.literal(node))
    guard links.isEmpty, imageDepth == 0 else {
      appendInlineRun(cleaned)
      return
    }
    if cleaned.isEmpty {
      bufferPendingText("", node: node)
      return
    }
    flushPendingText()
    appendInlineRun(cleaned)
  }

  mutating func flushPendingText() {
    guard let pending = pendingText else { return }
    pendingText = nil
    guard !pending.text.isEmpty else { return }
    let string = pending.text
    var cursor = string.startIndex
    for match in resolver.detectLinks(
      in: string,
      before: Self.adjacentBoundary(from: pending.firstNode, forward: false),
      after: Self.adjacentBoundary(from: pending.lastNode, forward: true))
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

  mutating func appendInlineCode(_ code: String) {
    guard collectingInlines else { return }
    flushPendingText()
    guard !code.isEmpty else { return }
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

  mutating func appendInlineRun(_ text: String) {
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

  private mutating func bufferPendingText(_ string: String, node: MarkdownParser.Node) {
    if var pending = pendingText {
      pendingText = nil
      pending.text += string
      pending.lastNode = node
      pendingText = pending
    } else {
      pendingText = PendingText(text: string, firstNode: node, lastNode: node)
    }
  }

  private mutating func flushPendingRun() {
    if let pending = pendingRun {
      inlineRuns.append(
        MarkdownInlineRun(pending.text, style: pending.style, link: pending.link))
      pendingRun = nil
    }
  }

  private func currentInlineStyle() -> MarkdownInlineStyle {
    var style = MarkdownInlineStyle()
    if strongDepth > 0 { style.insert(.strong) }
    if emphasisDepth > 0 { style.insert(.emphasis) }
    if strikeDepth > 0 { style.insert(.strikethrough) }
    return style
  }

  private static func adjacentBoundary(
    from node: MarkdownParser.Node, forward: Bool
  ) -> MarkdownInlineBoundary {
    var candidate = nextAdjacentNode(after: node, forward: forward)
    while let current = candidate {
      switch cmark_node_get_type(current) {
      case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK:
        return .none
      case CMARK_NODE_TEXT:
        let literal = MarkdownFootnotes.literal(current)
        if let edge = forward ? literal.first : literal.last {
          return .character(edge)
        }
        candidate = nextAdjacentNode(after: current, forward: forward)
      case CMARK_NODE_HTML_INLINE:
        if MarkdownHTMLComments.strip(MarkdownFootnotes.literal(current)).isEmpty {
          candidate = nextAdjacentNode(after: current, forward: forward)
        } else {
          return .element
        }
      case CMARK_NODE_EMPH, CMARK_NODE_STRONG:
        candidate = descendOrAdvance(current, forward: forward)
      case CMARK_NODE_CODE, CMARK_NODE_LINK, CMARK_NODE_IMAGE:
        return .element
      default:
        guard MarkdownFootnotes.typeName(current) == "strikethrough" else { return .element }
        candidate = descendOrAdvance(current, forward: forward)
      }
    }
    return .none
  }

  private static func descendOrAdvance(
    _ node: MarkdownParser.Node, forward: Bool
  ) -> MarkdownParser.Node? {
    if let child = forward ? cmark_node_first_child(node) : cmark_node_last_child(node) {
      return child
    }
    return nextAdjacentNode(after: node, forward: forward)
  }

  private static func nextAdjacentNode(
    after node: MarkdownParser.Node, forward: Bool
  ) -> MarkdownParser.Node? {
    var current = node
    while true {
      if let sibling = forward ? cmark_node_next(current) : cmark_node_previous(current) {
        return sibling
      }
      guard let parent = cmark_node_parent(current), isInlineDecoration(parent) else {
        return nil
      }
      current = parent
    }
  }

  private static func isInlineDecoration(_ node: MarkdownParser.Node) -> Bool {
    switch cmark_node_get_type(node) {
    case CMARK_NODE_EMPH, CMARK_NODE_STRONG:
      return true
    case CMARK_NODE_PARAGRAPH, CMARK_NODE_HEADING, CMARK_NODE_LINK, CMARK_NODE_IMAGE,
      CMARK_NODE_DOCUMENT:
      return false
    default:
      return MarkdownFootnotes.typeName(node) == "strikethrough"
    }
  }
}
