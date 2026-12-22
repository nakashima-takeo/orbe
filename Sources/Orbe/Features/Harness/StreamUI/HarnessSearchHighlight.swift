import AppKit
import SwiftUI

/// 末端の文字列へ渡す検索の表示。範囲は受け手が自分の文字列から求める。
struct HarnessSearchHighlight: Equatable {
  let needle: String
  /// この文字列の中の現在の一致（無ければ `nil`）。
  let currentOrdinal: Int?
}

/// 現在の一致を描くビュー。
@MainActor
protocol HarnessSearchMatchLocating: NSView {
  /// 現在の一致の矩形（自分の座標）。
  var currentSearchMatchRect: NSRect? { get }
}

/// 検索モデルと、この場所の文字列の所在。会話ストリームの外では渡らない。
struct HarnessSearchScope: Equatable {
  let model: HarnessStreamSearchModel
  let fragment: HarnessSearchFragmentID

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.model === rhs.model && lhs.fragment == rhs.fragment
  }

  @MainActor
  func report(_ view: any HarnessSearchMatchLocating, highlight: HarnessSearchHighlight?) {
    guard let ordinal = highlight?.currentOrdinal else { return }
    model.report(view, fragment: fragment, ordinal: ordinal)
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
        .background(alignment: .topLeading) {
          if let marked, let end = marked.currentEnd, let scope, let highlight {
            positionMarker(prefix: marked.text[..<end], scope: scope, highlight: highlight)
          }
        }
        // 省略された先にある現在の一致も、折り返して見せる。
        .transformEnvironment(\.lineLimit) { if marked?.currentEnd != nil { $0 = nil } }
    }
  }

  /// 現在の一致の行へ置く透明な目印。一致の終わりまでを同じ書式で組むと、その下端が一致の行に揃う。
  private func positionMarker(
    prefix: AttributedSubstring, scope: HarnessSearchScope, highlight: HarnessSearchHighlight
  ) -> some View {
    Text(AttributedString(prefix))
      .fixedSize(horizontal: false, vertical: true)
      .hidden()
      .overlay(alignment: .bottomLeading) {
        Text(verbatim: " ")
          .hidden()
          .overlay { HarnessSearchMatchMarker(scope: scope, highlight: highlight) }
      }
      .textSelection(.disabled)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  /// 一致に色を付けた文字列と、現在の一致の終わり。一致が無ければ `nil`。
  private func marked(
    _ highlight: HarnessSearchHighlight
  ) -> (text: AttributedString, currentEnd: AttributedString.Index?)? {
    let ranges = HarnessStreamSearchIndex.ranges(of: highlight.needle, in: string)
    guard !ranges.isEmpty else { return nil }
    var text = styled?() ?? AttributedString(string)
    var currentEnd: AttributedString.Index?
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
        currentEnd = target
      }
    }
    return (text, currentEnd)
  }
}

private struct HarnessSearchMatchMarker: NSViewRepresentable {
  let scope: HarnessSearchScope
  let highlight: HarnessSearchHighlight

  func makeNSView(context: Context) -> MarkerView { MarkerView() }

  func updateNSView(_ view: MarkerView, context: Context) {
    scope.report(view, highlight: highlight)
  }

  final class MarkerView: NSView, HarnessSearchMatchLocating {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 語の途中までで組むと、語ごと次の行へ送られる一致を 1 行上に数えることがあるため、次の行までを含める。
    var currentSearchMatchRect: NSRect? {
      NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height * 2)
    }
  }
}
