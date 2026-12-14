import AppKit
import OrbeEditorCore

/// Changes 差分の操作ガター（幅 52pt）の見た目構成とアイコン `NSImage` キャッシュ。
@MainActor
enum DiffActionGutter {
  /// ガター塗りの添字（`ActionGutter.fills`）。
  nonisolated static let stagedFill = 0
  nonisolated static let selectedFill = 1

  /// ガターボタンスタイルの添字（`ActionGutter.buttons`）。
  nonisolated static let discard = 0
  nonisolated static let stage = 1
  nonisolated static let stageSelected = 2
  nonisolated static let unstage = 3
  nonisolated static let unstageSelected = 4

  /// 操作ガター構成。アイコン参照を固定するため 1 度だけ生成する。
  static let gutter = ActionGutter(
    width: Theme.Layout.editorDiffActionGutter,
    lineColor: Theme.Color.editorDiffGutterLine,
    fills: [
      ActionGutter.Fill(
        background: Theme.Color.editorDiffGutterStagedFill,
        lineColor: Theme.Color.editorDiffGutterAccentLine),
      ActionGutter.Fill(
        background: Theme.Color.editorDiffGutterSelectedFill,
        lineColor: Theme.Color.editorDiffGutterAccentLine),
    ],
    buttonSize: CGSize(
      width: Theme.Layout.editorDiffGutterButtonWidth,
      height: Theme.Layout.editorDiffGutterButtonHeight),
    buttonGap: Theme.Layout.editorDiffGutterButtonGap,
    buttonRadius: Theme.Layout.editorDiffGutterButtonRadius,
    iconSize: CGSize(
      width: Theme.Layout.editorDiffGutterIcon,
      height: Theme.Layout.editorDiffGutterIcon),
    buttons: [
      ActionGutter.ButtonStyle(
        icon: discardNormal,
        hoverBackground: Theme.Color.editorDiffGutterDiscardHover,
        hoverIcon: discardHover),
      ActionGutter.ButtonStyle(
        background: Theme.Color.editorDiffGutterStageFill,
        border: Theme.Color.editorDiffGutterStageBorder,
        icon: plusNormal,
        hoverBackground: Theme.Color.accentPrimary,
        hoverIcon: plusOnAccent),
      ActionGutter.ButtonStyle(
        background: Theme.Color.accentPrimary,
        icon: plusOnAccent,
        hoverBackground: Theme.Color.accentBright,
        hoverIcon: plusOnAccent),
      ActionGutter.ButtonStyle(
        background: Theme.Color.accentPrimary,
        icon: checkOnAccent,
        hoverBackground: Theme.Color.editorDiffGutterUnstageHover,
        hoverBorder: Theme.Color.editorDiffGutterUnstageHoverBorder,
        hoverIcon: minusAccent),
      ActionGutter.ButtonStyle(
        background: Theme.Color.accentPrimary,
        icon: checkOnAccent,
        hoverBackground: Theme.Color.editorDiffGutterUnstageHover,
        hoverBorder: Theme.Color.editorDiffGutterUnstageHoverBorder,
        hoverIcon: minusAccent),
    ])

  private static let iconSide = Theme.Layout.editorDiffGutterIcon
  private static let discardNormal = EditorGlyphs.image(
    EditorGlyphs.stageDiscard, size: iconSide, color: Theme.Color.editorDiffGutterDiscardIcon)
  private static let discardHover = EditorGlyphs.image(
    EditorGlyphs.stageDiscard, size: iconSide, color: Theme.Color.danger)
  private static let plusNormal = EditorGlyphs.image(
    EditorGlyphs.stagePlus, size: iconSide, color: Theme.Color.textPrimary)
  private static let plusOnAccent = EditorGlyphs.image(
    EditorGlyphs.stagePlus, size: iconSide, color: Theme.Color.onAccent)
  private static let checkOnAccent = EditorGlyphs.image(
    EditorGlyphs.stageCheck, size: iconSide, color: Theme.Color.onAccent)
  private static let minusAccent = EditorGlyphs.image(
    EditorGlyphs.stageMinus, size: iconSide, color: Theme.Color.accentBright)
}
