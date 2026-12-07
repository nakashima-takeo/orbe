import AppKit
import OrbeEditorCore

/// diff の面の表示の構成と行の型（色は `Theme` のトークン）。行の型の番号は `DiffRows` が指す。字は型に依らず構文の色で、
/// 追加・削除は行の地と記号の列の ＋ / − で見分ける。並列で、左右の行を揃えるためだけに在る所——詰め物・対の行より
/// 段が少ない行の下の、字の無い段・スレッドの反対側の空き——は、どれも詰め物の型の斜線で出る。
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
  /// 行の上書きの番号——スレッドのある行（地だけを替える）と、書いている範囲（地と頭の線を替える。行の頭の印を引いている
  /// 範囲も同じ見え方）。
  static let threadOverride = 0
  static let draftOverride = 1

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
      lineStyles: lineStyles, gapStyle: pad)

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
      lineStyles: layeredLineStyles(withBar: true), gapStyle: pad)

  static let layeredSideRight =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: layeredLineStyles(withBar: false), gapStyle: pad)

  /// PR の diff のインラインと並列の片側——ほかの diff の構成に、行の頭のコメントの印と、行の上書きを足したもの。
  static let pullRequestInline = commenting(inline)
  static let pullRequestSide = commenting(side)

  private static func commenting(_ presentation: SurfacePresentation) -> SurfacePresentation {
    var presentation = presentation
    presentation.lineOverrides = lineOverrides
    presentation.leadingMark = PrCommentStyle.leadingMark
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

  /// スレッドのある行（地は accent の α `editorPrThreadRow`）と、書いている範囲（地は accent の α `editorPrDraftRow`、頭の線は
  /// `accentBright`）。
  private static let lineOverrides: [LineOverride] = [
    LineOverride(background: Theme.Color.editorPrThreadRow),
    LineOverride(background: Theme.Color.editorPrDraftRow, markColor: Theme.Color.accentBright),
  ]
}
