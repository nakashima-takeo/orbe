import SwiftUI

/// 確認カードの許可型コンテンツ（枠なし単一プレビュー面・右上 `JSON` トグル・動的 3 段ボタン＋キーボード選択輪郭・右端自動許可リンク）。
struct HarnessInquiryPermissionView: View {
  let inquiryId: String
  let permission: HarnessPermissionInquiry
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  private static let previewSectionGap: CGFloat = 7
  private static let commandLineHeight: CGFloat = 1.48

  @Environment(\.localization) private var localization
  @State private var isRawToggleHovered = false

  var body: some View {
    let draft = model.permissionDraft(for: inquiryId)
    let blocks = HarnessPermissionPresentation.visibleContent(for: permission)
    let supplementaryTitle = HarnessPermissionPresentation.supplementaryTitle(
      for: permission, visibleContent: blocks)
    let hasPreview =
      supplementaryTitle != nil || !blocks.isEmpty || permission.contentTruncated
      || (permission.rawInput?.isEmpty == false)

    VStack(alignment: .leading, spacing: Theme.Layout.harnessInquiryCardGap) {
      if hasPreview {
        previewWell(
          blocks: blocks,
          supplementaryTitle: supplementaryTitle,
          draft: draft
        )
      }
      HarnessInquiryPermissionActionsView(
        inquiryId: inquiryId,
        options: permission.options,
        selectedButtonIndex: draft.selectedButtonIndex,
        model: model,
        stream: stream
      )
    }
  }

  private func previewWell(
    blocks: [HarnessACPToolContent],
    supplementaryTitle: String?,
    draft: HarnessInquiryDockModel.PermissionInquiryDraft
  ) -> some View {
    let rawInput = permission.rawInput.flatMap { $0.isEmpty ? nil : $0 }
    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Self.previewSectionGap) {
        if let supplementaryTitle {
          Text(verbatim: supplementaryTitle)
            .font(Font.theme.harnessInquirySource)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !blocks.isEmpty {
          ForEach(blocks.indices, id: \.self) { idx in
            contentSection(
              blocks[idx],
              showsRawToggle: idx == blocks.count - 1 && rawInput != nil,
              isRawExpanded: draft.isRawInputExpanded
            )
          }
          if permission.contentTruncated {
            truncationNotice
          }
          if let rawInput, draft.isRawInputExpanded {
            rawInputBody(rawInput, showsTopDivider: true)
          }
        } else {
          if permission.contentTruncated {
            truncationNotice
          }
          if let rawInput {
            rawInputBody(rawInput, showsTopDivider: supplementaryTitle != nil)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: Theme.Layout.harnessInquiryMaterialMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Theme.Layout.harnessInquiryCmdPadX)
    .padding(.vertical, Theme.Layout.harnessInquiryCmdPadY)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.harnessCodeBg)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCmdRadius))
  }

  @ViewBuilder
  private func contentSection(
    _ block: HarnessACPToolContent,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    switch block {
    case .diff(let path, let oldText, let newText):
      diffSection(
        path: path,
        result: model.cachedDiff(oldText: oldText, newText: newText),
        showsRawToggle: showsRawToggle,
        isRawExpanded: isRawExpanded
      )
    case .text(let text):
      textSection(
        text: text,
        showsRawToggle: showsRawToggle,
        isRawExpanded: isRawExpanded
      )
    }
  }

  private func diffSection(
    path: String,
    result: HarnessDiffResult,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    let displayPath = HarnessPermissionPresentation.diffSectionPath(for: path)
    let showsStats =
      !result.isInputTooLarge && !(result.rows.isEmpty && permission.contentTruncated)
    return VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text(verbatim: displayPath)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        Spacer(minLength: Theme.Space.step)
        if showsStats, result.addedCount > 0 || result.removedCount > 0 {
          HStack(spacing: Theme.Space.tick) {
            if result.addedCount > 0 {
              Text(verbatim: "+\(result.addedCount)")
                .font(Font.theme.harnessMeta)
                .foregroundStyle(Color.theme.diffAdded)
            }
            if result.removedCount > 0 {
              Text(verbatim: "−\(result.removedCount)")
                .font(Font.theme.harnessMeta)
                .foregroundStyle(Color.theme.diffRemoved)
            }
          }
          .fixedSize()
        }
        if showsRawToggle {
          rawInputToggleButton(expanded: isRawExpanded)
        }
      }
      HarnessDiffBlockView(
        path: path,
        result: result,
        allowsEditorInspect: false,
        isTruncatedSource: permission.contentTruncated,
        showsPathHeader: false
      )
    }
  }

  private func textSection(
    text: String,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    let label = HarnessPermissionPresentation.textSectionLabel(for: permission)
    let isCommand = HarnessPermissionPresentation.isCommandExecution(for: permission)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: Theme.Space.step) {
        Text(verbatim: label)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
        Spacer(minLength: Theme.Space.step)
        if showsRawToggle {
          rawInputToggleButton(expanded: isRawExpanded)
        }
      }
      if isCommand {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
          Text(verbatim: "$")
            .font(Font.theme.harnessInquiryCommand)
            .foregroundStyle(Color.theme.harnessTextSubtle)
          commandText(text)
        }
      } else {
        commandText(text)
      }
    }
  }

  private func commandText(_ text: String) -> some View {
    Text(verbatim: text)
      .font(Font.theme.harnessInquiryCommand)
      .lineSpacing(
        Theme.Typography.harnessInquiryCommand.extraLeading(lineHeight: Self.commandLineHeight)
      )
      .foregroundStyle(Color.theme.textPrimary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func rawInputToggleButton(expanded: Bool) -> some View {
    Button {
      model.togglePermissionRawInput()
    } label: {
      Text(
        localization.string(
          expanded ? .harnessInquiryHideRawInput : .harnessInquiryShowRawInput)
      )
      .font(Font.theme.harnessMeta)
      .foregroundStyle(isRawToggleHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { isRawToggleHovered = $0 }
  }

  @ViewBuilder
  private func rawInputBody(_ rawInput: String, showsTopDivider: Bool) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      if showsTopDivider {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
      Text(verbatim: rawInput)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if permission.rawInputTruncated {
        truncationNotice
      }
    }
  }

  private var truncationNotice: some View {
    Text(localization.string(.harnessInquiryTruncatedContent))
      .font(Font.theme.harnessInquiryMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle)
  }
}
