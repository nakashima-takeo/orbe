import AppKit
import SwiftUI

/// 末端の文字列へ渡す検索の表示。範囲は受け手が自分の文字列から求める。
struct HarnessSearchHighlight: Equatable {
  let needle: String
  /// この文字列の中の現在の一致（無ければ `nil`）。
  let currentOrdinal: Int?
}

/// 検索対象の文字列 1 つを描くビュー。一致の位置を、色の反映を待たずに答える。
@MainActor
protocol HarnessSearchTextLocating: NSView {
  /// 会話ストリームの外では `nil`。
  var searchFragment: HarnessSearchFragmentID? { get }
  var searchString: String { get }
  /// `searchString` の範囲の矩形（自分の座標）。
  func searchMatchRect(for range: NSRange) -> NSRect?
}

/// 検索モデルと、この場所の文字列の所在。会話ストリームの外では渡らない。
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
  /// この中の文字列の所在へ `part` を足す。
  func harnessSearchPart(_ part: HarnessSearchFragmentID.Part) -> some View {
    transformEnvironment(\.harnessSearchScope) { scope in
      scope = scope.map {
        HarnessSearchScope(model: $0.model, fragment: $0.fragment.appending(part))
      }
    }
  }
}

/// 検索の表示を読む末端。一致の移動で描き直すのはこの中だけに留める。
struct HarnessSearchHighlightReader<Content: View>: View {
  @ViewBuilder let content: (HarnessSearchHighlight?) -> Content

  @Environment(\.harnessSearchScope) private var scope

  var body: some View {
    content(scope.flatMap { $0.model.highlight(for: $0.fragment) })
  }
}

/// 検索の一致を塗る `Text`。一致が無ければ渡された `Text` をそのまま描く。
struct HarnessSearchableText: View {
  let string: String
  var plain: Text?
  /// 一致があるときに使う、書式付きの文字列。
  var styled: (() -> AttributedString)?

  @Environment(\.harnessSearchScope) private var scope

  var body: some View {
    HarnessSearchHighlightReader { highlight in
      let marked = highlight.flatMap(marked)
      (marked.map { Text($0.text) } ?? plain ?? Text(verbatim: string))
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
        // 省略された先にある現在の一致も、折り返して見せる。
        .transformEnvironment(\.lineLimit) { if marked?.hasCurrent == true { $0 = nil } }
    }
  }

  /// 一致に色を付けた文字列と、現在の一致を含むか。一致が無ければ `nil`。
  private func marked(
    _ highlight: HarnessSearchHighlight
  ) -> (text: AttributedString, hasCurrent: Bool)? {
    let ranges = HarnessStreamSearchIndex.ranges(of: highlight.needle, in: string)
    guard !ranges.isEmpty else { return nil }
    var text = styled?() ?? AttributedString(string)
    var source = string.startIndex
    var target = text.startIndex
    // 位置は直前の一致から進めて求める。字形の割り当てが異体字セレクタを足すことがあるので、文字の数で対応させる。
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
    return (text, highlight.currentOrdinal.map(ranges.indices.contains) ?? false)
  }
}

/// `Text` の背後に同じ大きさで置き、その中の一致の位置を答える透明なビュー。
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

    /// 範囲の終わりまでを同じ書式と幅で組むと、その下端が一致の行に揃う。省略された先の一致は、見えている最後の行にあるとみなす。
    /// 語の途中までで組むと、語ごと次の行へ送られる一致を 1 行上に数えることがあるため、次の行までを含める。
    func searchMatchRect(for range: NSRange) -> NSRect? {
      let string = content.string
      guard bounds.width > 0, NSMaxRange(range) <= string.utf16.count else { return nil }
      let text = content.styled()
      // 字形の割り当てが異体字セレクタを足すことがあるので、文字の数で対応させる。
      let end = text.index(
        text.startIndex,
        offsetByCharacters: string.distance(
          from: string.startIndex, to: String.Index(utf16Offset: NSMaxRange(range), in: string)))
      let line = size(of: Text(verbatim: " "))
      let bottom = min(size(of: Text(AttributedString(text[..<end]))).height, bounds.maxY)
      return NSRect(
        x: bounds.minX, y: bottom - line.height, width: line.width, height: line.height * 2)
    }

    private func size(of text: Text) -> CGSize {
      NSHostingController(rootView: text.lineLimit(nil).environment(\.self, environment))
        .sizeThatFits(
          in: CGSize(width: bounds.width.rounded(.up), height: .greatestFiniteMagnitude))
    }
  }
}
