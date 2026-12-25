import AppKit
import SwiftUI

struct HarnessSearchHighlight: Equatable {
  let needle: String
  let currentOrdinal: Int?
}

@MainActor
protocol HarnessSearchTextLocating: NSView {
  var searchFragment: HarnessSearchFragmentID? { get }
  var searchString: String { get }
  func searchMatchRect(for range: NSRange) -> NSRect?
  func isSearchMatchTruncated(_ range: NSRange) -> Bool
}

struct HarnessSearchScope: Equatable {
  let model: HarnessStreamSearchModel
  let fragment: HarnessSearchFragmentID

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.model === rhs.model && lhs.fragment == rhs.fragment
  }
}

private struct HarnessSearchScopeKey: EnvironmentKey {
  static let defaultValue: HarnessSearchScope? = nil
}

extension EnvironmentValues {
  var harnessSearchScope: HarnessSearchScope? {
    get { self[HarnessSearchScopeKey.self] }
    set { self[HarnessSearchScopeKey.self] = newValue }
  }
}

extension View {
  func harnessSearchPart(_ part: HarnessSearchFragmentID.Part) -> some View {
    transformEnvironment(\.harnessSearchScope) { scope in
      scope = scope.map {
        HarnessSearchScope(model: $0.model, fragment: $0.fragment.appending(part))
      }
    }
  }
}

struct HarnessSearchHighlightReader<Content: View>: View {
  @ViewBuilder let content: (HarnessSearchHighlight?) -> Content

  @Environment(\.harnessSearchScope) private var scope

  var body: some View {
    content(scope.flatMap { $0.model.highlight(for: $0.fragment) })
  }
}

struct HarnessSearchableText: View {
  let string: String
  var plain: Text?
  var styled: (() -> AttributedString)?

  @Environment(\.harnessSearchScope) private var scope

  var body: some View {
    HarnessSearchHighlightReader { highlight in
      let isUnfolded = scope.map { $0.model.unfoldedFragment == $0.fragment } ?? false
      (highlight.flatMap(marked).map { Text($0) } ?? plain ?? Text(verbatim: string))
        .background {
          if let scope, scope.model.isPresented {
            HarnessSearchTextLocator(
              fragment: scope.fragment, string: string,
              styled: styled ?? { AttributedString(string) }
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }
        }
        .transformEnvironment(\.lineLimit) { if isUnfolded { $0 = nil } }
    }
  }

  func marked(_ highlight: HarnessSearchHighlight) -> AttributedString? {
    let ranges = HarnessStreamSearchIndex.ranges(of: highlight.needle, in: string)
    guard !ranges.isEmpty else { return nil }
    var text = styled?() ?? AttributedString(string)
    var source = string.startIndex
    var target = text.startIndex
    func advance(to utf16Offset: Int) {
      let next = String.Index(utf16Offset: utf16Offset, in: string)
      target = text.index(target, offsetByCharacters: string.distance(from: source, to: next))
      source = next
    }
    for (ordinal, range) in ranges.enumerated() {
      advance(to: range.location)
      let start = target
      advance(to: NSMaxRange(range))
      let isCurrent = ordinal == highlight.currentOrdinal
      text[start..<target].backgroundColor = Color(
        nsColor: isCurrent ? Theme.Color.editorFindMatchCurrent : Theme.Color.editorFindMatch)
      if isCurrent {
        text[start..<target].foregroundColor = Color.theme.textPrimary
      }
    }
    return text
  }
}

private struct HarnessSearchTextLocator: NSViewRepresentable {
  let fragment: HarnessSearchFragmentID
  let string: String
  let styled: () -> AttributedString

  func makeNSView(context: Context) -> LocatorView {
    LocatorView(content: self, environment: context.environment)
  }

  func updateNSView(_ view: LocatorView, context: Context) {
    view.content = self
    view.environment = context.environment
  }

  final class LocatorView: NSView, HarnessSearchTextLocating {
    var content: HarnessSearchTextLocator
    var environment: EnvironmentValues

    init(content: HarnessSearchTextLocator, environment: EnvironmentValues) {
      self.content = content
      self.environment = environment
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var searchFragment: HarnessSearchFragmentID? { content.fragment }
    var searchString: String { content.string }

    func searchMatchRect(for range: NSRange) -> NSRect? {
      guard bounds.width > 0, NSMaxRange(range) <= content.string.utf16.count else { return nil }
      let text = content.styled()
      let end = index(at: NSMaxRange(range), in: text)
      let line = size(of: AttributedString(" "), width: bounds.width)
      let bottom = min(
        size(of: AttributedString(text[..<end]), width: bounds.width).height, bounds.maxY)
      return NSRect(
        x: bounds.minX, y: bottom - line.height, width: line.width, height: line.height * 2)
    }

    func isSearchMatchTruncated(_ range: NSRange) -> Bool {
      guard bounds.width > 0, NSMaxRange(range) <= content.string.utf16.count else { return false }
      let text = content.styled()
      guard !fits(text, width: bounds.width) else { return false }
      let ellipsis = AttributedString("…")
      let head = AttributedString(text[..<index(at: NSMaxRange(range), in: text)]) + ellipsis
      guard environment.truncationMode == .middle else { return !fits(head, width: bounds.width) }
      let tail = ellipsis + text[index(at: range.location, in: text)...]
      return !fits(head, width: bounds.width / 2) && !fits(tail, width: bounds.width / 2)
    }

    private func index(at utf16Offset: Int, in text: AttributedString) -> AttributedString.Index {
      let string = content.string
      return text.index(
        text.startIndex,
        offsetByCharacters: string.distance(
          from: string.startIndex, to: String.Index(utf16Offset: utf16Offset, in: string)))
    }

    private func fits(_ text: AttributedString, width: CGFloat) -> Bool {
      let line = size(of: AttributedString(" "), width: width)
      return size(of: text, width: width).height < bounds.height + line.height / 2
    }

    private func size(of text: AttributedString, width: CGFloat) -> CGSize {
      NSHostingController(rootView: Text(text).lineLimit(nil).environment(\.self, environment))
        .sizeThatFits(in: CGSize(width: width.rounded(.up), height: .greatestFiniteMagnitude))
    }
  }
}
