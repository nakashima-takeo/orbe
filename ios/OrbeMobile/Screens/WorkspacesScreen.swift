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
        SearchField(prompt: "検索", text: $state.query).padding(.bottom, 12)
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
      if !section.isClosed { header }
      ForEach(section.rows) { WorkspaceRow(row: $0, now: now) }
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

private struct WorkspaceRow: View {
  let row: WorkspaceSection.Row
  let now: Date

  @Environment(AppState.self) private var state

  var body: some View {
    Button {
      state.open(.detail(row.id))
    } label: {
      HStack(spacing: 11) {
        mark.frame(width: 16)
        Text(row.title)
          .textStyle(15, line: 23)
          .foregroundStyle(isQuiet ? Palette.textSecondary : Palette.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        AgentName(name: row.agent)
        switch row.note {
        case .since(let date): Elapsed(since: date, now: now)
        case .status(let text):
          Text(text)
            .textStyle(13, line: 20)
            .foregroundStyle(Palette.textMuted)
            .frame(width: 54, alignment: .trailing)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 20)
      .frame(minHeight: 44)
    }
    .buttonStyle(RowButtonStyle())
  }

  private var isQuiet: Bool {
    switch row.mark {
    case .state(let state): state == .idle
    case .terminal: true
    case .warning: false
    }
  }

  @ViewBuilder private var mark: some View {
    switch row.mark {
    case .state(let state): StatusGlyph(kind: state.glyph, size: state == .idle ? 16 : 15)
    case .terminal(let isShell):
      Icon(.terminal, size: 18, color: Palette.textSecondary, label: isShell ? "シェル" : nil)
    case .warning: Icon(.warning, size: 16, color: Palette.danger)
    }
  }
}
