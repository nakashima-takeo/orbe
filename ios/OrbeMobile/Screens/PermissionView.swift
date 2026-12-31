import SwiftUI

struct PermissionView: View {
  let permission: Permission

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(permission.question)
        .textStyle(16, line: 25, weight: .semibold)
        .accessibilityAddTraits(.isHeader)
      if let folder = permission.folder { FolderLine(folder: folder) }
      if let title = permission.visibleTitle { MaterialText(text: title) }
      ForEach(permission.materials.indices, id: \.self) { index in
        switch permission.materials[index] {
        case .command(let excerpt): CommandBox(command: excerpt.text.markingBlankLines)
        case .text(let excerpt): MaterialText(text: excerpt.text)
        case .arguments(let excerpt):
          ArgumentsView(text: excerpt.text, isOpen: permission.isDescribedOnlyByTitle)
        case .diff(let diff): DiffView(diff: diff)
        }
      }
      if permission.isIncomplete { OmissionLine() }
    }
  }
}

struct FolderLine: View {
  let folder: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("作業フォルダー")
        .textStyle(13, line: 20)
        .foregroundStyle(Palette.textMuted)
      Text(folder)
        .textStyle(13, line: 20, isMono: true)
        .foregroundStyle(Palette.textSecondary)
    }
    .accessibilityElement(children: .combine)
  }
}

struct OmissionLine: View {
  var body: some View {
    Text("表示上限を超えたため一部の内容を省略しました。")
      .textStyle(14, line: 21)
      .foregroundStyle(Palette.textSecondary)
  }
}

private struct MaterialText: View {
  let text: String

  var body: some View {
    Text(text).textStyle(15, line: 23)
  }
}

private struct CommandBox: View {
  let command: String

  var body: some View {
    MonoBox {
      Text("\(Text("$ ").foregroundStyle(Palette.textMuted))\(command)")
    }
  }
}

private struct ArgumentsView: View {
  let text: String
  @State var isOpen: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        isOpen.toggle()
      } label: {
        HStack {
          Text("JSON").textStyle(14, line: 21, isMono: true)
          Spacer()
          Icon(.expand, size: 14, color: Palette.textMuted)
        }
        .foregroundStyle(Palette.textSecondary)
        .frame(minHeight: 44)
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityExpanded(isOpen)
      if isOpen { MonoBox { Text(text) } }
    }
  }
}
