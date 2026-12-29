import AppKit
import OrbeEditorCore

enum DiffStyle {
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
  static let threadOverride = 0
  static let draftOverride = 1
  static let selectedOverride = 0
  static let removedCharacters = 0
  static let addedCharacters = 1

  static let inline =
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingInline,
      signWidth: Theme.Layout.editorDiffSign, showsMarks: false, lineStyles: lineStyles,
      characterStyles: inlineCharacterStyles)

  static let side =
    SurfacePresentation(
      showsMinimap: false, numberWidth: Theme.Layout.editorDiffNumber,
      numberTrailing: Theme.Layout.editorDiffNumberTrailingSide, showsMarks: false,
      lineStyles: lineStyles, characterStyles: sideCharacterStyles, gapStyle: pad)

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

  static let pullRequestInline = commenting(inline)
  static let pullRequestSide = commenting(side)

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

  private static let sideCharacterStyles: [CharacterStyle] = [
    CharacterStyle(
      background: Theme.Color.editorDiffRemovedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
    CharacterStyle(
      background: Theme.Color.editorDiffAddedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
  ]

  private static let inlineCharacterStyles: [CharacterStyle] = [
    CharacterStyle(
      background: Theme.Color.editorDiffInlineRemovedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles, strikethrough: Theme.Color.diffRemoved),
    CharacterStyle(
      background: Theme.Color.editorDiffInlineAddedCharacter,
      roleColors: Theme.Color.editorDiffCharacterRoles),
  ]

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

  private static let lineOverrides: [LineOverride] = [
    LineOverride(background: Theme.Color.editorPrThreadRow),
    LineOverride(background: Theme.Color.editorPrDraftRow, markColor: Theme.Color.accentBright),
  ]

  private static let changesLineOverrides: [LineOverride] = [
    LineOverride(
      overlay: Theme.Color.editorDiffSelectedRowOverlay,
      numberBackground: Theme.Color.editorDiffSelectedNumberBackground,
      numberColor: Theme.Color.editorDiffSelectedNumberText)
  ]
}
