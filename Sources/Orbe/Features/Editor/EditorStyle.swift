import AppKit
import OrbeEditorCore
import OrbeEditorEngine

/// エディターの見え方を `Theme` から組む唯一の場所。
enum EditorStyle {
  /// 印のバーと三角の不透明度（diff 色の 0.85）。
  private static let markAlpha: CGFloat = 0.85

  /// 折り返す字の量の上限（UTF-8 のバイト数）。窓の幅を変えたときに全部の行を折り返し直す main の 1 回の仕事が、関門で
  /// 測る本文——和文の Markdown（spec の写し）と、短い行を連ねた ASCII の Swift——で 1 コマ（16ms）に収まる大きさ（書式
  /// 文字が字の 3 つに 1 つを占める本文は、上限のすぐ下で 2 コマ（33ms）まで）。
  /// 字の数でなくバイト数で数えるのは、折り返しの字 1 つあたりの手間が和文の字で重く、バイト数の方が字の
  /// 数より手間に近い物差しだから（手間は揃わない——同じバイト数で、和文の Markdown は ASCII の Swift の約 1.8 倍かかる）。
  /// この大きさを確かめる関門（`LineWrapPerfTests`）は、同じ値を `EngineTestCase.wrapLimit` に持つ。変えるときは両方を変える。
  static let wrapLimit = 2_400_000

  static func make() -> TextSurfaceStyle {
    TextSurfaceStyle(
      font: Theme.Typography.editorCode,
      lineHeight: Theme.Typography.editorLineHeight,
      wrapLimit: wrapLimit,
      topInset: Theme.Space.tick,
      textColor: Theme.Color.editorText,
      backgroundColor: Theme.Color.bgBase,
      caretColor: Theme.Color.accentBright,
      caretSize: CGSize(width: 1.5, height: 14),
      selectionColor: Theme.Color.editorSelection,
      inactiveSelectionColor: Theme.Color.editorSelectionInactive,
      gutterFont: Theme.Typography.editorLineNumber,
      gutterTextColor: Theme.Color.editorLineNumber,
      gutterWidth: Theme.Layout.editorLineNumberGutter,
      gutterTrailingInset: Theme.Space.step,
      roleColors: Theme.Color.syntaxRoleColors,
      marks: TextSurfaceStyle.Marks(
        gutterWidth: Theme.Layout.editorMarkGutter, barWidth: 3, barInset: 2, barRadius: 1,
        triangleSize: 6, added: Theme.Color.diffAdded.withAlphaComponent(markAlpha),
        modified: Theme.Color.diffModified.withAlphaComponent(markAlpha),
        removed: Theme.Color.diffRemoved.withAlphaComponent(markAlpha)),
      decorations: TextSurfaceStyle.Decorations(
        whitespaceColor: Theme.Color.editorWhitespace, whitespaceDiameter: 2,
        linkUnderlineThickness: 1, linkUnderlineOffset: 3, strikethroughThickness: 1),
      highlights: TextSurfaceStyle.Highlights(
        findMatch: Theme.Color.editorFindMatch,
        currentFindMatch: Theme.Color.editorFindMatchCurrent,
        currentFindLine: Theme.Color.editorFindLine,
        selectionOccurrence: Theme.Color.editorSelectionOccurrence,
        selectionOccurrenceInactive: scaledAlpha(Theme.Color.editorSelectionOccurrence, 0.5),
        wordOccurrence: Theme.Color.editorWordOccurrence),
      overview: overview())
  }

  /// 俯瞰の見え方（VS Code の既定。色は Dark Modern / Light Modern、git は Orbe の diff.*——ミニマップは α 1、スクロール
  /// バーの印は VS Code と同じ α .6。キャレットの印はキャレット色 α .7）。
  private static func overview() -> TextSurfaceStyle.Overview {
    TextSurfaceStyle.Overview(
      minimap: TextSurfaceStyle.Minimap(
        maxWidth: Theme.Layout.editorMinimapMaxWidth, slider: Theme.Color.editorMinimapSlider,
        sliderHover: Theme.Color.editorMinimapSliderHover,
        sliderActive: Theme.Color.editorMinimapSliderActive,
        selection: Theme.Color.editorSelection, findMatch: Theme.Color.editorFindMatch,
        wordOccurrence: Theme.Color.editorSelectionOccurrence, added: Theme.Color.diffAdded,
        modified: Theme.Color.diffModified, removed: Theme.Color.diffRemoved),
      scrollbar: TextSurfaceStyle.Scrollbar(
        width: Theme.Layout.editorScrollbar,
        horizontalHeight: Theme.Layout.editorHorizontalScrollbar,
        slider: Theme.Color.editorScrollbarSlider,
        sliderHover: Theme.Color.editorScrollbarSliderHover,
        sliderActive: Theme.Color.editorScrollbarSliderActive, border: hairline(0.07),
        findMatch: Theme.Color.editorRulerFind, wordOccurrence: Theme.Color.editorRulerOccurrence,
        added: Theme.Color.diffAdded.withAlphaComponent(0.6),
        modified: Theme.Color.diffModified.withAlphaComponent(0.6),
        removed: Theme.Color.diffRemoved.withAlphaComponent(0.6),
        caret: Theme.Color.accentBright.withAlphaComponent(0.7)),
      topShadow: Theme.Color.editorScrollShadow, minimapShadow: Theme.Color.editorMinimapShadow,
      fadeIn: Theme.Motion.editorSliderFadeIn, fadeOut: Theme.Motion.editorScrollbarFadeOut,
      hideDelay: Theme.Motion.editorScrollbarHideDelay)
  }

  /// `fill(α)` を外観で換算した塗り（`EditorInk.fill` の NSColor 版。換算は `EditorInk.fillAlpha`）。
  static func fill(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.surfaceInk.withAlphaComponent(
        EditorInk.fillAlpha(alpha, dark: isDark(appearance)))
    }
  }

  /// `hairline(α)` を外観で換算した縁（`EditorInk.hairline` の NSColor 版）。
  static func hairline(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.borderInk.withAlphaComponent(
        isDark(appearance) ? alpha : alpha * Theme.Opacity.editorHairlineLight)
    }
  }

  /// `sunk(α)` を外観で換算した沈み面（`EditorInk.sunk` の NSColor 版）。
  static func sunk(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.sunkInk.withAlphaComponent(
        isDark(appearance) ? alpha : alpha * Theme.Opacity.editorSunkLight)
    }
  }

  /// 外観ごとの α に `factor` を掛けた色。
  static func scaledAlpha(_ color: NSColor, _ factor: CGFloat) -> NSColor {
    NSColor(name: nil) { appearance in
      var resolved = color
      appearance.performAsCurrentDrawingAppearance {
        resolved = color.usingColorSpace(.sRGB) ?? color
      }
      return resolved.withAlphaComponent(resolved.alphaComponent * factor)
    }
  }

  private static func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }
}

/// テキスト面を作れず、文書を開けない（Metal の装置が取れない）。
enum EditorSurfaceError: Error, Equatable {
  case noMetalDevice
}

/// セッションが文書を開くときに使う、queries の所在と面の作り方と、整形表示の面。テキストエンジン（OrbeEditorEngine）と合成する唯一の
/// 場所。テストは fake の面を作るものを渡せる。
struct EditorSurfaces {
  let registry: LanguageRegistry
  /// 面を作る。作れなければ nil（文書は開けない）。
  let make: @MainActor () -> (any TextSurface)?
  /// 俯瞰の出し方を決めて面の並びを作る。作れなければ nil（文書も diff も開けない）。
  let makeStack: @MainActor (StackOverview) -> (any SurfaceStack)?
  /// 描画のスレッドとシェーダを裏で先に用意する（エディター面が初めて見えたときに呼ばれる。何度呼んでもよい）——最初の
  /// 面を出すときにシェーダのコンパイルの待ちを見せない。
  let prepare: @MainActor () -> Void
  /// 面の上に描く文言（打ち切った行の印・PR のスレッド）の言語。
  let language: @MainActor () -> Language
  /// 整形表示の面。無ければ、どの文書もコード表示だけになる。
  let rendered: RenderedView?
  /// いくつかの面への操作を 1 つの取引にまとめる口（→ `transact`）。
  private let batch: @MainActor (() -> Void, (() -> Void)?) -> Void

  init(
    registry: LanguageRegistry, make: @escaping @MainActor () -> (any TextSurface)?,
    makeStack: @escaping @MainActor (StackOverview) -> (any SurfaceStack)? = { _ in nil },
    prepare: @escaping @MainActor () -> Void = {},
    language: @escaping @MainActor () -> Language = { .systemDefault },
    rendered: RenderedView? = nil,
    batch: @escaping @MainActor (() -> Void, (() -> Void)?) -> Void = { body, then in
      body()
      then?()
    }
  ) {
    self.registry = registry
    self.make = make
    self.makeStack = makeStack
    self.prepare = prepare
    self.language = language
    self.rendered = rendered
    self.batch = batch
  }

  /// 文書 `url` を整形表示にできるなら、その種類。
  func format(of url: URL) -> RenderedFormat? {
    rendered == nil ? nil : RenderedFormat(url)
  }

  /// いくつかの面への操作を、1 つの取引にまとめる——`body` の中で触れた面（並びの view の枠の変更を含む）は（閉じた面を
  /// 除き）、どれも `body` の終わりに 1 回だけ、まとめて確定する（入れ子なら、一番外側の終わり）。見え方を載せる・面の枠を
  /// 置く、を 1 つにまとめれば、面は最後の姿で 1 回だけ折り返す。`body` の中で面から読む位置と
  /// 見えている範囲は、確定の前の値——並びから位置を計算して置く仕事は、確定の後に行う `then` に渡す（入れ子なら、一番
  /// 外側の確定の後）。
  @MainActor
  func transact(_ body: () -> Void, then: (() -> Void)? = nil) {
    batch(body, then)
  }

  /// 本物の面を、指定の `registry` で組む。打ち切った行の印の文言は面を作る時点の UI の言語（`language`）で、
  /// 印の数の書き方は面を作る時点の地域で決まる。`style` は面を作るときの見え方（省けば `EditorStyle.make`）。
  init(
    registry: LanguageRegistry,
    language: @escaping @MainActor () -> Language = { .systemDefault },
    style: @escaping @MainActor () -> TextSurfaceStyle = EditorStyle.make,
    rendered: RenderedView? = nil
  ) {
    self.init(
      registry: registry,
      make: {
        let label = EditorStyle.OmittedLabel(language: language(), locale: .current)
        return makeMetalTextSurface(style: style(), omittedLabel: { label($0) })
      },
      makeStack: { makeMetalSurfaceStack(style: style(), overview: $0) },
      prepare: prepareMetalTextEngine, language: language, rendered: rendered,
      batch: { body, then in transactMetalTextSurfaces(body, then: then) })
  }

  /// 本物の面を、指定の根の queries で組む。
  init(
    queriesRoot: URL?, language: @escaping @MainActor () -> Language = { .systemDefault },
    style: @escaping @MainActor () -> TextSurfaceStyle = EditorStyle.make,
    rendered: RenderedView? = nil
  ) {
    self.init(
      registry: LanguageRegistry(queriesRoot: queriesRoot), language: language, style: style,
      rendered: rendered)
  }

  /// queries は `.app` の同梱物（`BundledResources.root` 直下の資源バンドル）から解く。
  static let shared = EditorSurfaces(queriesRoot: BundledResources.root)
}

/// 並びの view は、変換中の ⌘ キーを IME へ先に渡す窓の根の口に答える。
extension TextSurfaceInputView: InputMethodKeyEquivalents {}
