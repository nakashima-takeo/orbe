import AppKit
import OrbeEditorCore

/// diff の面の表示の構成と行の型（色は `Theme` のトークン）。行の型の番号は `DiffRows` が指す。字は型に依らず構文の色で、
/// 追加・削除は行の地と記号の列の ＋ / − で見分ける。並列では、変わった字の地を濃くし、その上で読みにくい構文の色だけを
/// 置き換える。並列で、左右の行を揃えるためだけに在る所——詰め物・反対側の行より段が少ない行の下の、字の無い段・スレッドの
/// 反対側の空き——は、どれも詰め物の型の斜線で出る。
enum DiffStyle {
  /// 行の型の番号。
  static let added = 0
  static let removed = 1
  static let pad = 2
  static let stepStagedAdded = 3
  static let stepStagedRemoved = 4
  static let stepStagedContext = 5
  static let stepStagedPad = 6
  static let stepUnstagedAdded = 7
  static let stepUnstagedRemoved = 8
  static let stepUnstagedContext = 9
  static let stepUnstagedPad = 10
  static let stagedAdded = 11
  static let stagedRemoved = 12
  static let stagedPad = 13
  /// 行の上書きの番号——PR はスレッドのある行と書いている範囲、Changes は変更行選択。
  static let threadOverride = 0
  static let draftOverride = 1
  static let selectedOverride = 0
  /// 並列の変わった字の見え方の番号——消えた字と増えた字。
  static let removedCharacters = 0
  static let addedCharacters = 1

  /// インライン——番号 2 列（旧・新）・記号の列・印の列なし・ミニマップなし。値は 1 度だけ作る（色の値の同一性で面が
  /// 同じ構成の押し直しを見分ける）。
  static let inline =
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingInline,
      signWidth: Theme.Layout.editorDiffSign, showsMarks: false, lineStyles: lineStyles)

  /// 並列の片側——番号 1 列・記号の列なし・印の列なし・ミニマップなし。面が左右を揃えるために作る空きには、詰め物の型を
  /// 当てる。
  static let side =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: lineStyles, characterStyles: characterStyles, gapStyle: pad)

  /// 3 層差分（すべての変更）のインライン・並列左（左端縦バーあり）・並列右（左端縦バーなし）。
  static let layeredInline =
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingInline,
      signWidth: Theme.Layout.editorDiffSign, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: true))

  static let layeredSideLeft =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: true), characterStyles: characterStyles,
      gapStyle: pad)

  static let layeredSideRight =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: false), characterStyles: characterStyles,
      gapStyle: pad)

  /// PR の diff のインラインと並列の片側——ほかの diff の構成に、行の頭のコメントの印と、行の上書きを足したもの。
  static let pullRequestInline = commenting(inline)
  static let pullRequestSide = commenting(side)

  /// Changes の diff 構成（操作ガター・変更行選択上書き・ステージ済みハンク微か下地付き）。
  @MainActor static let changesInline = staging(inline, withGutter: true, withBar: false)
  @MainActor static let changesSideLeft = staging(side, withGutter: true, withBar: false)
  @MainActor static let changesSideRight = staging(side, withGutter: false, withBar: false)
  @MainActor static let changesLayeredInline = staging(inline, withGutter: true, withBar: true)
  @MainActor static let changesLayeredSideLeft = staging(side, withGutter: true, withBar: true)

  private static func commenting(_ presentation: SurfacePresentation) -> SurfacePresentation {
    var presentation = presentation
    presentation.lineOverrides = lineOverrides
    presentation.leadingMark = PrCommentStyle.leadingMark
    return presentation
  }

  @MainActor
  private static func staging(
    _ base: SurfacePresentation, withGutter: Bool, withBar: Bool
  ) -> SurfacePresentation {
    var presentation = base
    presentation.lineStyles = layeredLineStyles(withBar: withBar) + stagedHunkLineStyles
    presentation.lineOverrides = changesLineOverrides
    presentation.numberSelectHover = Theme.Color.editorDiffNumberSelectHover
    presentation.numberSelectDragOverride = selectedOverride
    if withGutter { presentation.actionGutter = DiffActionGutter.gutter }
    return presentation
  }

  private static let hatch = LineBackground.hatch(
    color: Theme.Color.editorDiffHatch, width: Theme.Layout.editorDiffHatchLine,
    spacing: Theme.Layout.editorDiffHatchSpacing)

  /// 追加（diff.added の地と ＋）・削除（diff.removed の地と −）・詰め物（斜線の模様）。
  private static let lineStyles: [LineStyle] =
    [
      LineStyle(
        background: .color(Theme.Color.editorDiffAddedRow), sign: "+",
        signColor: Theme.Color.diffAdded),
      LineStyle(
        background: .color(Theme.Color.editorDiffRemovedRow), sign: "−",
        signColor: Theme.Color.diffRemoved),
      LineStyle(background: hatch),
    ]

  /// 並列の変わった字——行の地に重ねる濃い地と、その上の字の色。
  private static let characterStyles: [CharacterStyle] = [
    CharacterStyle(
      background: Theme.Color.editorDiffRemovedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
    CharacterStyle(
      background: Theme.Color.editorDiffAddedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
  ]

  /// 3 層差分用の行の型（0〜2 は通常差分と共通、3〜6 は重なり上段、7〜10 は重なり下段）。
  private static func layeredLineStyles(withBar: Bool) -> [LineStyle] {
    let stagedBar =
      withBar
      ? LeadingBar(width: Theme.Layout.editorDiffStepBar, color: Theme.Color.accentPrimary) : nil
    let unstagedBar =
      withBar
      ? LeadingBar(
        width: Theme.Layout.editorDiffStepBar, color: Theme.Color.editorDiffStepUnstagedBar) : nil
    let stagedGround = Theme.Color.editorDiffStepStagedGround
    return lineStyles + [
      LineStyle(
        background: .color(Theme.Color.editorDiffStepStagedAddedRow), underlay: stagedGround,
        leadingBar: stagedBar, sign: "+", signColor: Theme.Color.diffAdded),
      LineStyle(
        background: .color(Theme.Color.editorDiffStepStagedRemovedRow), underlay: stagedGround,
        leadingBar: stagedBar, sign: "−", signColor: Theme.Color.diffRemoved),
      LineStyle(underlay: stagedGround, leadingBar: stagedBar),
      LineStyle(background: hatch, underlay: stagedGround, leadingBar: stagedBar),
      LineStyle(
        background: .color(Theme.Color.editorDiffAddedRow), leadingBar: unstagedBar, sign: "+",
        signColor: Theme.Color.diffAdded),
      LineStyle(
        background: .color(Theme.Color.editorDiffRemovedRow), leadingBar: unstagedBar, sign: "−",
        signColor: Theme.Color.diffRemoved),
      LineStyle(leadingBar: unstagedBar),
      LineStyle(background: hatch, leadingBar: unstagedBar),
    ]
  }

  /// ステージ済みハンクの微かな面下地を伴う行の型（11〜13）。
  private static let stagedHunkLineStyles: [LineStyle] = [
    LineStyle(
      background: .color(Theme.Color.editorDiffAddedRow),
      underlay: Theme.Color.editorDiffStagedHunkGround, sign: "+", signColor: Theme.Color.diffAdded),
    LineStyle(
      background: .color(Theme.Color.editorDiffRemovedRow),
      underlay: Theme.Color.editorDiffStagedHunkGround, sign: "−",
      signColor: Theme.Color.diffRemoved),
    LineStyle(background: hatch, underlay: Theme.Color.editorDiffStagedHunkGround),
  ]

  /// スレッドのある行（地は accent の α `editorPrThreadRow`）と、書いている範囲（地は accent の α `editorPrDraftRow`、頭の線は
  /// `accentBright`）。
  private static let lineOverrides: [LineOverride] = [
    LineOverride(background: Theme.Color.editorPrThreadRow),
    LineOverride(background: Theme.Color.editorPrDraftRow, markColor: Theme.Color.accentBright),
  ]

  /// Changes の変更行選択（行への紫重ね塗り・番号列の紫塗り＋白抜き文字）。
  private static let changesLineOverrides: [LineOverride] = [
    LineOverride(
      overlay: Theme.Color.editorDiffSelectedRowOverlay,
      numberBackground: Theme.Color.editorDiffSelectedNumberBackground,
      numberColor: Theme.Color.editorDiffSelectedNumberText)
  ]
}
