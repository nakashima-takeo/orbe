import SwiftUI

struct WorkspacesScreen: View {
  let now: Date

  @Environment(AppState.self) private var state

  var body: some View {
    @Bindable var state = state
    let isSearching = !state.searchWord.isEmpty
    let sections = state.sections
    VStack(spacing: 0) {
      header
      if state.macs.all.isEmpty {
        FirstMacGuide()
      } else {
        SearchField(text: $state.query)
        if !isSearching, state.macs.all.count > 1 { MacPicker() }
        ScrollView {
          LazyVStack(spacing: 0) {
            if !isSearching, let outage = state.selectedMac?.outage {
              OutageLine(outage: outage, now: now)
                .padding(EdgeInsets(top: 16, leading: 20, bottom: 20, trailing: 20))
            }
            ForEach(sections) { WorkspaceSectionView(section: $0, now: now) }
            if isSearching, sections.isEmpty {
              Text("見つかりませんでした")
                .textStyle(15, line: 23)
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
          }
        }
        .scrollDismissesKeyboard(.immediately)
      }
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text("ワークスペース")
        .textStyle(21, line: 44, weight: .semibold)
        .accessibilityAddTraits(.isHeader)
      ConnectingMark()
      Spacer()
      Button {
        state.open(.settings())
      } label: {
        Icon(.gear, size: 22, color: Palette.textSecondary).frame(width: 44, height: 44)
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityLabel("設定")
    }
    .padding(EdgeInsets(top: 0, leading: 20, bottom: 2, trailing: 8))
  }
}

private struct SearchField: View {
  @Binding var text: String

  @FocusState private var isFocused: Bool

  var body: some View {
    TextField(
      "検索", text: $text, prompt: Text("検索").foregroundStyle(Palette.textMuted)
    )
    .font(Font(UIFont.text(16)))
    .foregroundStyle(Palette.text)
    .submitLabel(.search)
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .focused($isFocused)
    .padding(.horizontal, 14)
    .frame(minHeight: 44)
    .background(Palette.field, in: .rect(cornerRadius: 13, style: .circular))
    .contentShape(.rect)
    .onTapGesture { isFocused = true }
    .padding(.horizontal, 14)
    .padding(.bottom, 12)
  }
}

private struct MacPicker: View {
  @Environment(AppState.self) private var state

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 22) {
        ForEach(state.macs.all) { mac in
          let isSelected = mac.id == state.selectedMac?.id
          Button {
            state.select(mac.id)
          } label: {
            UnderlinedTab(title: mac.name, isSelected: isSelected) {
              if mac.outage != nil {
                Icon(
                  .unreachable, size: 16, color: Palette.textMuted, label: "接続できない Mac")
              }
            }
          }
          .buttonStyle(RowButtonStyle())
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }
      .padding(.horizontal, 20)
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .padding(.bottom, 1)
    .overlay(alignment: .bottom) { SeparatorLine() }
  }
}

private struct WorkspaceSectionView: View {
  let section: WorkspaceSection
  let now: Date

  @Environment(AppState.self) private var state

  var body: some View {
    VStack(spacing: 0) {
      header
      ForEach(section.tabs) { WorkspaceTabRow(row: $0, now: now) }
    }
    .padding(.top, 4)
    .padding(.bottom, 9)
    .overlay(alignment: .bottom) { SeparatorLine() }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text(section.name)
        .textStyle(16, line: 24, weight: .semibold, isMono: true)
        .layoutPriority(1)
        .accessibilityAddTraits(.isHeader)
      Text(section.path)
        .textStyle(13, line: 20, isMono: true)
        .foregroundStyle(Palette.textMuted)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let mac = section.mac {
        Text(mac)
          .textStyle(13, line: 20)
          .foregroundStyle(Palette.textMuted)
          .fixedSize()
          .padding(.leading, 10)
      }
      Button {
        state.openNewConversation(in: section.id)
      } label: {
        Icon(.plus, size: 20, color: Palette.text).frame(width: 48, height: 48)
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityLabel("\(section.name) で新しい会話")
    }
    .lineLimit(1)
    .padding(.leading, 20)
    .padding(.trailing, 6)
  }
}

private struct WorkspaceTabRow: View {
  let row: WorkspaceSection.Row
  let now: Date

  @Environment(AppState.self) private var state

  var body: some View {
    Button {
      state.open(.detail(.tab(row.id)))
    } label: {
      HStack(spacing: 11) {
        glyph.frame(width: 16)
        Text(row.title)
          .textStyle(15, line: 23)
          .foregroundStyle(isQuiet ? Palette.textSecondary : Palette.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        AgentName(name: row.agent)
        if row.isDormant {
          Text("休眠中")
            .textStyle(13, line: 20)
            .foregroundStyle(Palette.textMuted)
            .frame(width: 54, alignment: .trailing)
        } else {
          Elapsed(since: row.since, now: now)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 20)
      .frame(minHeight: 44)
    }
    .buttonStyle(RowButtonStyle())
  }

  private var isQuiet: Bool { row.state == nil || row.state == .idle }

  @ViewBuilder private var glyph: some View {
    if let state = row.state {
      StatusGlyph(kind: state.glyph, size: state == .idle ? 16 : 15)
    } else {
      Icon(
        .terminal, size: 18, color: Palette.textSecondary, label: row.agent == nil ? "シェル" : nil)
    }
  }
}
