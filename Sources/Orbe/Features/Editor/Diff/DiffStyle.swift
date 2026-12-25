import AppKit
import OrbeEditorCore

/// diff の面の表示の構成と行の型（色は `Theme` のトークン）。行の型の番号は `DiffRows` が指す。字は型に依らず構文の色で、
/// 追加・削除は行の地と記号の列の ＋ / − で見分ける。インラインで 1 行にまとめた書き換えは、行の地を持たず、記号の列の ± と
/// 変わった字の地で見分ける。変わった字の地の上では、読みにくい構文の色だけを置き換える。並列で、左右の行を揃えるためだけに
/// 在る所——詰め物・反対側の行より段が少ない行の下の字の無い段・スレッドの反対側の空き——は、どれも詰め物の型の斜線で出る。
enum DiffStyle {
  /// 行の型の番号。
  static let added = 0
  static let removed = 1
  static let modified = 2
  static let pad = 3
  static let stepStagedAdded = 4
  static let stepStagedRemoved = 5
  static let stepStagedModified = 6
  static let stepStagedContext = 7
  static let stepStagedPad = 8
  static let stepUnstagedAdded = 9
  static let stepUnstagedRemoved = 10
  static let stepUnstagedModified = 11
  static let stepUnstagedContext = 12
  static let stepUnstagedPad = 13
  static let stagedAdded = 14
  static let stagedRemoved = 15
  static let stagedModified = 16
  static let stagedPad = 17
  /// 行の上書きの番号——PR はスレッドのある行と書いている範囲、Changes は変更行選択。
  static let threadOverride = 0
  static let draftOverride = 1
  static let selectedOverride = 0
  /// 変わった字の見え方の番号——消えた字と増えた字（インラインと並列で共通）。
  static let removedCharacters = 0
  static let addedCharacters = 1

  /// インライン——番号 2 列（旧・新）・記号の列・印の列なし・ミニマップなし。値は 1 度だけ作る（色の値の同一性で面が
  /// 同じ構成の押し直しを見分ける）。
  static let inline =
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingInline,
      signWidth: Theme.Layout.editorDiffSign, showsMarks: false, lineStyles: lineStyles,
      characterStyles: inlineCharacterStyles)

  /// 並列の片側——番号 1 列・記号の列なし・印の列なし・ミニマップなし。面が左右を揃えるために作る空きには、詰め物の型を
  /// 当てる。
  static let side =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: lineStyles, characterStyles: sideCharacterStyles, gapStyle: pad)

  /// 3 層差分（すべての変更）のインライン・並列左（左端縦バーあり）・並列右（左端縦バーなし）。
  static let layeredInline =
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingInline,
      signWidth: Theme.Layout.editorDiffSign, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: true), characterStyles: inlineCharacterStyles)

  static let layeredSideLeft =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: true), characterStyles: sideCharacterStyles,
      gapStyle: pad)

  static let layeredSideRight =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: false), characterStyles: sideCharacterStyles,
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

  private static let modifiedSign = "±"

  private static let hatch = LineBackground.hatch(
    color: Theme.Color.editorDiffHatch, width: Theme.Layout.editorDiffHatchLine,
    spacing: Theme.Layout.editorDiffHatchSpacing)

  /// 追加（diff.added の地と ＋）・削除（diff.removed の地と −）・1 行にまとめた書き換え（±）・詰め物（斜線の模様）。
  private static let lineStyles: [LineStyle] =
    [
      LineStyle(
        background: .color(Theme.Color.editorDiffAddedRow), sign: "+",
        signColor: Theme.Color.diffAdded),
      LineStyle(
        background: .color(Theme.Color.editorDiffRemovedRow), sign: "−",
        signColor: Theme.Color.diffRemoved),
      LineStyle(sign: modifiedSign, signColor: Theme.Color.diffModified),
      LineStyle(background: hatch),
    ]

  /// 並列の変わった字——行の地に重ねる濃い地と、その上の字の色。
  private static let sideCharacterStyles: [CharacterStyle] = [
    CharacterStyle(
      background: Theme.Color.editorDiffRemovedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
    CharacterStyle(
      background: Theme.Color.editorDiffAddedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
  ]

  /// インラインの変わった字——1 行の中に並ぶ消えた字（地と取り消し線）と増えた字（地）と、その上の字の色。
  private static let inlineCharacterStyles: [CharacterStyle] = [
    CharacterStyle(
      background: Theme.Color.editorDiffInlineRemovedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles, strikethrough: Theme.Color.diffRemoved),
    CharacterStyle(
      background: Theme.Color.editorDiffInlineAddedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
  ]

  /// 3 層差分用の行の型（0〜3 は通常差分と共通、4〜8 は重なり上段、9〜13 は重なり下段）。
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
      LineStyle(
        underlay: stagedGround, leadingBar: stagedBar, sign: modifiedSign,
        signColor: Theme.Color.diffModified),
      LineStyle(underlay: stagedGround, leadingBar: stagedBar),
      LineStyle(background: hatch, underlay: stagedGround, leadingBar: stagedBar),
      LineStyle(
        background: .color(Theme.Color.editorDiffAddedRow), leadingBar: unstagedBar, sign: "+",
        signColor: Theme.Color.diffAdded),
      LineStyle(
        background: .color(Theme.Color.editorDiffRemovedRow), leadingBar: unstagedBar, sign: "−",
        signColor: Theme.Color.diffRemoved),
      LineStyle(
        leadingBar: unstagedBar, sign: modifiedSign, signColor: Theme.Color.diffModified),
      LineStyle(leadingBar: unstagedBar),
      LineStyle(background: hatch, leadingBar: unstagedBar),
    ]
  }

  /// ステージ済みハンクの微かな面下地を伴う行の型（14〜17）。
  private static let stagedHunkLineStyles: [LineStyle] = [
    LineStyle(
      background: .color(Theme.Color.editorDiffAddedRow),
      underlay: Theme.Color.editorDiffStagedHunkGround, sign: "+", signColor: Theme.Color.diffAdded),
    LineStyle(
      background: .color(Theme.Color.editorDiffRemovedRow),
      underlay: Theme.Color.editorDiffStagedHunkGround, sign: "−",
      signColor: Theme.Color.diffRemoved),
    LineStyle(
      underlay: Theme.Color.editorDiffStagedHunkGround, sign: modifiedSign,
      signColor: Theme.Color.diffModified),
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
