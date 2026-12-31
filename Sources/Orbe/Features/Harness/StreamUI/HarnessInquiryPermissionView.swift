import SwiftUI

struct HarnessInquiryPermissionView: View {
  let inquiryId: String
  let permission: HarnessPermissionInquiry
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  private static let previewSectionGap: CGFloat = 7

  @Environment(\.localization) private var localization
  @State private var isRawToggleHovered = false

  var body: some View {
    let draft = model.permissionDraft(for: inquiryId)
    let supplementaryTitle = HarnessPermissionPresentation.supplementaryTitle(for: permission)
    let hasPreview =
      supplementaryTitle != nil || !permission.materials.items.isEmpty
      || permission.materials.arguments != nil

    VStack(alignment: .leading, spacing: Theme.Layout.harnessInquiryCardGap) {
      if hasPreview {
        previewWell(supplementaryTitle: supplementaryTitle, draft: draft)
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
    supplementaryTitle: String?,
    draft: HarnessInquiryDraft.Permission
  ) -> some View {
    let materials = permission.materials.items
    let arguments = permission.materials.arguments
    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Self.previewSectionGap) {
        if let supplementaryTitle {
          Text(verbatim: supplementaryTitle)
            .font(Font.theme.harnessInquirySource)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array(materials.enumerated()), id: \.offset) { index, material in
          materialSection(
            material,
            showsRawToggle: index == materials.count - 1 && arguments != nil,
            isRawExpanded: draft.isRawInputExpanded
          )
        }
        if permission.materials.omittedCount > 0 {
          truncationNotice
        }
        if let arguments, materials.isEmpty || draft.isRawInputExpanded {
          argumentsBody(
            arguments, showsTopDivider: !materials.isEmpty || supplementaryTitle != nil)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: Theme.Layout.harnessInquiryMaterialMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .harnessDockWell()
  }

  @ViewBuilder
  private func materialSection(
    _ material: HarnessPermissionMaterial,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    switch material {
    case .command(let command):
      labeledSection(command, showsRawToggle: showsRawToggle, isRawExpanded: isRawExpanded) {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
          Text(verbatim: "$")
            .font(Font.theme.harnessInquiryCommand)
            .foregroundStyle(Color.theme.harnessTextSubtle)
          HarnessDockCommandText(text: command.text)
        }
      }
    case .diff(let diff):
      diffSection(diff, showsRawToggle: showsRawToggle, isRawExpanded: isRawExpanded)
    case .text(let text):
      if permission.materials.hasCommand {
        commandNoteSection(text, showsRawToggle: showsRawToggle, isRawExpanded: isRawExpanded)
      } else {
        labeledSection(text, showsRawToggle: showsRawToggle, isRawExpanded: isRawExpanded) {
          HarnessDockCommandText(text: text.text)
        }
      }
    }
  }

  private func diffSection(
    _ diff: HarnessPermissionDiff,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    let result = diff.result
    return VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text(verbatim: HarnessPermissionPresentation.diffSectionPath(for: diff.path))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        Spacer(minLength: Theme.Space.step)
        if result.addedCount > 0 || result.removedCount > 0 {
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
      HarnessDiffBlockView(path: diff.path, result: result, showsPathHeader: false)
      if diff.isPathTruncated || result.hasTruncatedLine {
        truncationNotice
      }
    }
  }

  private func labeledSection(
    _ text: HarnessPermissionText,
    showsRawToggle: Bool,
    isRawExpanded: Bool,
    @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: Theme.Space.step) {
        Text(verbatim: HarnessPermissionPresentation.sectionLabel(for: permission))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
        Spacer(minLength: Theme.Space.step)
        if showsRawToggle {
          rawInputToggleButton(expanded: isRawExpanded)
        }
      }
      content()
      if text.isTruncated {
        truncationNotice
      }
    }
  }

  private func commandNoteSection(
    _ text: HarnessPermissionText,
    showsRawToggle: Bool,
    isRawExpanded: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
        HarnessDockCommandText(text: text.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        if showsRawToggle {
          rawInputToggleButton(expanded: isRawExpanded)
        }
      }
      if text.isTruncated {
        truncationNotice
      }
    }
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

  private func argumentsBody(
    _ arguments: HarnessPermissionText, showsTopDivider: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      if showsTopDivider {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
      Text(verbatim: arguments.text)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if arguments.isTruncated {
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
