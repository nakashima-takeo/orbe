import AppKit

extension Theme.Typography {
  static let editorPrCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrProgress = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrOverviewMeta = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrOverviewPill = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
  static let editorPrOverviewLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorPrOverviewTitle = NSFont.systemFont(ofSize: 24, weight: .semibold)
  static let editorPrOverviewTitleLineHeight: CGFloat = 1.25
  static let editorPrOverviewTitleTracking: CGFloat = -0.36
  static let editorPrAvatar = NSFont.systemFont(ofSize: 9, weight: .semibold)
  static let editorPrSection = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrSectionCount = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  static let editorPrSectionNote = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrStatusRow = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrStatusLabel = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrStatusValue = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrStatusStrong = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorPrReviewerState = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrTodoText = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let editorPrTodoAuthor = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let editorPrTodoPlace = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorPrTodoAvatar = NSFont.systemFont(ofSize: 11, weight: .semibold)
}

extension Theme.Layout {
  static let editorPrFilterField: CGFloat = 26
  static let editorPrFilterButton: CGFloat = 24
  static let editorPrFilterButtonRadius: CGFloat = 6
  static let editorPrProgressBar: CGFloat = 3
  static let editorPrOverviewRowGap: CGFloat = 3
  static let editorPrRowGlyph: CGFloat = 14
  static let editorPrRowCommentGlyph: CGFloat = 12
  static let editorPrCheckbox: CGFloat = 14
  static let editorPrCheckboxRadius: CGFloat = 4
  static let editorPrOverviewTop: CGFloat = 20
  static let editorPrOverviewTrailing: CGFloat = 24
  static let editorPrOverviewBottom: CGFloat = 16
  static let editorPrOverviewLeading: CGFloat = 22
  static let editorPrOverviewMaxWidth: CGFloat = 940
  static let editorPrPill: CGFloat = 20
  static let editorPrPillPadX: CGFloat = 9
  static let editorPrPillDot: CGFloat = 6
  static let editorPrAvatar: CGFloat = 16
  static let editorPrBranchChip: CGFloat = 22
  static let editorPrBranchChipPadX: CGFloat = 8
  static let editorPrBranchChipRadius: CGFloat = 6
  static let editorPrOverviewGlyph: CGFloat = 12
  static let editorPrOverviewMetaGap: CGFloat = 8
  static let editorPrOverviewAvatarGap: CGFloat = 6
  static let editorPrOverviewLinesGap: CGFloat = 6
  static let editorPrPillDotGap: CGFloat = 6
  static let editorPrOverviewChipGlyphGap: CGFloat = 5
  static let editorPrOverviewDriftLeading: CGFloat = 6
  static let editorPrOverviewTitleTop: CGFloat = 8
  static let editorPrOverviewBranchTop: CGFloat = 10
  static let editorPrOverviewDriftTop: CGFloat = 8
  static let editorPrOverviewDescriptionTop: CGFloat = 12
  static let editorPrSectionTop: CGFloat = 16
  static let editorPrSection: CGFloat = 24
  static let editorPrSectionGap: CGFloat = 8
  static let editorPrStatusTop: CGFloat = 8
  static let editorPrStatusRadius: CGFloat = 10
  static let editorPrStatusRow: CGFloat = 40
  static let editorPrStatusGap: CGFloat = 12
  static let editorPrStatusPadLeading: CGFloat = 14
  static let editorPrStatusPadTrailing: CGFloat = 10
  static let editorPrStatusLabel: CGFloat = 64
  static let editorPrStatusValue: CGFloat = 152
  static let editorPrStatusValueGap: CGFloat = 7
  static let editorPrStatusGlyph: CGFloat = 13
  static let editorPrStatusDetailGap: CGFloat = 8
  static let editorPrReviewerChip: CGFloat = 22
  static let editorPrReviewerChipPadLeading: CGFloat = 3
  static let editorPrReviewerChipPadTrailing: CGFloat = 10
  static let editorPrReviewerChipGap: CGFloat = 6
  static let editorPrCheckRow: CGFloat = 32
  static let editorPrTodoTop: CGFloat = 8
  static let editorPrTodoGap: CGFloat = 4
  static let editorPrTodoRow: CGFloat = 48
  static let editorPrTodoPadX: CGFloat = 10
  static let editorPrTodoRadius: CGFloat = 10
  static let editorPrTodoRowGap: CGFloat = 8
  static let editorPrTodoAvatar: CGFloat = 26
  static let editorPrTodoBodyLeading: CGFloat = 4
  static let editorPrTodoBodyTrailing: CGFloat = 6
  static let editorPrTodoLineGap: CGFloat = 1
  static let editorPrTodoAuthorGap: CGFloat = 8
  static let editorPrTodoTextLine: CGFloat = 18
  static let editorPrTodoPlaceLine: CGFloat = 16
  static let editorPrTodoUnderlineOffset: CGFloat = 2
  static let editorPrBarGlyph: CGFloat = 12
  static let editorPrBarCountGap: CGFloat = 3
}

extension Theme.Color {
  static let editorPrCheckGround = prDynAB(light: (0x3a3151, 0.03), dark: (0x000000, 0.16))
  static let editorPrStatusLine = editorPerAppearance(
    light: borderInk.withAlphaComponent(0.14), dark: borderInk.withAlphaComponent(0.08))
}

extension Theme.Color {
  static let editorPrThreadRow = accentPrimary.withAlphaComponent(0.14)
  static let editorPrDraftRow = accentPrimary.withAlphaComponent(0.22)
  static let editorPrMarkLine = accentPrimary.withAlphaComponent(0.55)
  static let editorPrThreadGround = prDynAB(light: (0xffffff, 0.85), dark: (0x1e1a26, 0.85))
  static let editorPrThreadBorder = accentPrimary.withAlphaComponent(0.35)
  static let editorPrThreadShadow = prDynAB(light: (0x5a4696, 0.35), dark: (0x000000, 0.35))
  static let editorPrThreadHighlightRing = accentPrimary.withAlphaComponent(0.25)
  static let editorPrThreadHighlightShadow = NSColor.black.withAlphaComponent(0.3)
  static let editorPrInlineCode = accentPrimary.withAlphaComponent(0.12)
  static let editorPrFieldFocus = accentPrimary.withAlphaComponent(0.6)
  static let editorPrFieldSelection = accentPrimary.withAlphaComponent(0.35)
  static let editorPrFieldSelectionInactive = accentPrimary.withAlphaComponent(0.18)
  static let editorPrPendingBorder = editorWaitingInk.withAlphaComponent(0.5)
  static let editorPrFailureBand = danger.withAlphaComponent(0.12)
  static let editorPrFailureBandLine = danger.withAlphaComponent(0.32)
  static let editorPrConflictBand = editorWaitingInk.withAlphaComponent(0.12)
  static let editorPrConflictBandLine = editorWaitingInk.withAlphaComponent(0.35)
  static let editorPrSuggestionRow = diffAdded.withAlphaComponent(0.05)

  private static func prDynAB(light: (Int, CGFloat), dark: (Int, CGFloat)) -> NSColor {
    NSColor(name: nil) { ap in
      let (hex, alpha) = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
  }
}

extension Theme.Typography {
  static let editorPrThreadHead = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadPending = NSFont.systemFont(ofSize: 11, weight: .medium)
  static let editorPrThreadAvatar = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorPrThreadAuthor = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorPrThreadBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrThreadBodyStrong = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrThreadCode = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadButton = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadPrimaryButton = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorPrThreadKeyCap = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
  static let editorPrThreadHint = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorPrThreadBand = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadBandLineHeight: CGFloat = 1.5
  static let editorPrThreadBodyLineHeight: CGFloat = 1.6
  static let editorPrReplyField = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrReplyFieldLine: CGFloat = 18
  static let editorPrEditField = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrEditFieldLine: CGFloat = 20
  static let editorPrSuggestionHead = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrPopupHeading = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorPrPopupField = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrPopupFieldLine: CGFloat = 20
  static let editorPrPopupRow = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrPopupRef = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrPopupEvent = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrPopupEventSelected = NSFont.systemFont(ofSize: 12, weight: .semibold)
}

extension Theme.Layout {
  static let editorPrThreadTop: CGFloat = 6
  static let editorPrThreadRight: CGFloat = 14
  static let editorPrThreadBottom: CGFloat = 10
  static let editorPrThreadMaxWidth: CGFloat = 680
  static let editorPrThreadMinWidth: CGFloat = 240
  static let editorPrThreadRadius: CGFloat = 9
  static let editorPrThreadShadowY: CGFloat = 8
  static let editorPrThreadShadowBlur: CGFloat = 22
  static let editorPrThreadHighlightStroke: CGFloat = 1.5
  static let editorPrThreadHighlightRing: CGFloat = 3
  static let editorPrThreadHighlightShadowY: CGFloat = 10
  static let editorPrThreadHighlightShadowBlur: CGFloat = 26
  static let editorPrThreadHead: CGFloat = 34
  static let editorPrThreadPadX: CGFloat = 12
  static let editorPrThreadGap: CGFloat = 8
  static let editorPrThreadDot: CGFloat = 6
  static let editorPrThreadListTop: CGFloat = 10
  static let editorPrThreadListBottom: CGFloat = 8
  static let editorPrThreadCommentGap: CGFloat = 18
  static let editorPrThreadAvatar: CGFloat = 22
  static let editorPrThreadAvatarGap: CGFloat = 10
  static let editorPrThreadMetaGap: CGFloat = 8
  static let editorPrThreadBodyTop: CGFloat = 3
  static let editorPrComposerTop: CGFloat = 6
  static let editorPrComposerRight: CGFloat = 10
  static let editorPrComposerBottom: CGFloat = 10
  static let editorPrComposerGap: CGFloat = 8
  static let editorPrFieldPadY: CGFloat = 5
  static let editorPrFieldPadX: CGFloat = 9
  static let editorPrButton: CGFloat = 24
  static let editorPrButtonPadX: CGFloat = 9
  static let editorPrButtonRadius: CGFloat = 6
  static let editorPrButtonGap: CGFloat = 6
  static let editorPrKeyCap: CGFloat = 15
  static let editorPrKeyCapPadX: CGFloat = 4
  static let editorPrKeyCapRadius: CGFloat = 5
  static let editorPrKeyCapGap: CGFloat = 5
  static let editorPrSpinner: CGFloat = 10
  static let editorPrSpinnerStroke: CGFloat = 1.5
  static let editorPrSpinnerGap: CGFloat = 5
  static let editorPrHintDotGap: CGFloat = 5
  static let editorPrBandPadY: CGFloat = 8
  static let editorPrBandPadX: CGFloat = 12
  static let editorPrBodyBlockGap: CGFloat = 6
  static let editorPrBodyListIndent: CGFloat = 16
  static let editorPrBodyListMarkerGap: CGFloat = 6
  static let editorPrBodyQuoteBar: CGFloat = 2
  static let editorPrBodyQuoteGap: CGFloat = 8
  static let editorPrBodyCodePad: CGFloat = 8
  static let editorPrBodyCodeRadius: CGFloat = 4
  static let editorPrInlineCodePad: CGFloat = 5
  static let editorPrInlineCodeRadius: CGFloat = 4
  static let editorPrCommentButtonGap: CGFloat = 8
  static let editorPrEditTop: CGFloat = 4
  static let editorPrEditBottom: CGFloat = 8
  static let editorPrSuggestionRadius: CGFloat = 8
  static let editorPrSuggestionHead: CGFloat = 24
  static let editorPrSuggestionHeadPadX: CGFloat = 10
  static let editorPrSuggestionLine: CGFloat = 18
  static let editorPrSuggestionNumber: CGFloat = 40
  static let editorPrSuggestionNumberPad: CGFloat = 8
  static let editorPrSuggestionSign: CGFloat = 20
  static let editorPrMarkColumn: CGFloat = 24
  static let editorPrMarkLineWidth: CGFloat = 3
  static let editorPrMarkButton: CGFloat = 16
  static let editorPrMarkButtonRadius: CGFloat = 4
  static let editorPrMarkPlus: CGFloat = 10
  static let editorPrMarkPlusStroke: CGFloat = 1.5
  static let editorPrPopupPad: CGFloat = 12
  static let editorPrPopupSectionGap: CGFloat = 6
  static let editorPrPopupHeadingPadX: CGFloat = 2
  static let editorPrPopupFieldPadX: CGFloat = 12
  static let editorPrPopupFieldPadY: CGFloat = 5
  static let editorPrPopupFieldHeight: CGFloat = 30
  static let editorPrPopupFieldRadius: CGFloat = 9
  static let editorPrPopupRow: CGFloat = 26
  static let editorPrPopupRowGap: CGFloat = 10
  static let editorPrPopupRowPadX: CGFloat = 8
  static let editorPrPopupRowRadius: CGFloat = 6
  static let editorPrPopupRows = 6
  static let editorPrPopupRefPadX: CGFloat = 6
  static let editorPrPopupRefRadius: CGFloat = 4
  static let editorPrPopupFooterGap: CGFloat = 10
  static let editorPrPopupEvent: CGFloat = 30
  static let editorPrPopupEventPadLeading: CGFloat = 9
  static let editorPrPopupEventPadTrailing: CGFloat = 11
  static let editorPrPopupEventRadius: CGFloat = 8
  static let editorPrPopupEventGap: CGFloat = 6
  static let editorPrPopupEventGlyph: CGFloat = 13
  static let editorPrPopupBandPadX: CGFloat = 14
  static let editorPrPopupBandPadTop: CGFloat = 9
  static let editorPrPopupBandPadBottom: CGFloat = 10
}

extension Theme.Opacity {
  static let editorPrField: Double = 0.065
  static let editorPrFieldFocused: Double = 0.08
  static let editorPrButtonFill: Double = 0.08
  static let editorPrButtonFillHover: Double = 0.13
  static let editorPrStatusGround: Double = 0.045
  static let editorPrReviewerChip: Double = 0.07
  static let editorPrPillGround: Double = 0.17
  static let editorPrBranchChip: Double = 0.07
  static let editorPrSuggestionHead: Double = 0.045
  static let editorPrSuggestionBorder: Double = 0.15
  static let editorPrPopupField: Double = 0.05
  static let editorPrPopupLine: Double = 0.15
  static let editorPrPopupEventOn: Double = 0.1
  static let editorPrPopupEventOnBorder: Double = 0.3
  static let editorPrPopupApproveOn: Double = 0.16
  static let editorPrPopupApproveOnBorder: Double = 0.65
  static let editorPrPopupChangesOn: Double = 0.14
  static let editorPrPopupChangesOnBorder: Double = 0.6
  static let editorPrPopupRef: Double = 0.2
  static let editorPrPopupBand: Double = 0.1
  static let editorPrPopupBandLine: Double = 0.3
}

extension Theme.Motion {
  static let editorPrThreadHighlight: Double = 2
}
