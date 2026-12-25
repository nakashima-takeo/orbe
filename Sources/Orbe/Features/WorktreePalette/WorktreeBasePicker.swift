import SwiftUI

@Observable final class WorktreeBasePickerModel {
  private let candidates: [WorktreeBaseCandidate]
  var query = "" {
    didSet {
      guard query != oldValue else { return }
      refreshItems()
      selected = 0
    }
  }
  private(set) var items: [WorktreeBaseCandidate] = []
  private var selection = ModalSelection(0)

  init(candidates: [WorktreeBaseCandidate]) {
    self.candidates = candidates
    refreshItems()
  }

  var selected: Int {
    get { selection.value }
    set { selection.value = newValue }
  }

  var inputModality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  var selectedItem: WorktreeBaseCandidate? {
    items.indices.contains(selected) ? items[selected] : nil
  }

  func move(_ direction: Int) {
    guard !items.isEmpty else { return }
    selected = (selected + direction + items.count) % items.count
  }

  func hoverSelect(_ index: Int) {
    guard items.indices.contains(index) else { return }
    selection.hoverSelect(index)
  }

  private func refreshItems() {
    items =
      query.isEmpty
      ? candidates : candidates.filter { $0.name.localizedCaseInsensitiveContains(query) }
  }
}

struct WorktreeBasePickerList: View {
  @Bindable var model: WorktreeBasePickerModel
  let onConfirm: (Int) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if model.items.isEmpty {
            WorktreePaletteEmptyNote(text: l10n.string(.worktreePaletteBaseNoMatch))
          }
          ForEach(Array(model.items.enumerated()), id: \.offset) { index, candidate in
            WorktreePaletteRowFrame(
              name: candidate.name, detail: candidate.relativeDate,
              selected: index == model.selected, onTap: { onConfirm(index) },
              onHoverEnter: { model.hoverSelect(index) },
              leading: {
                WorktreePaletteGlyph(
                  kind: candidate.isRemote ? .remote : .branch, color: Color.theme.textMuted)
              },
              trailing: { EmptyView() }
            )
            .id(index)
          }
        }
        .padding(6)
      }
      .scrollIndicators(.automatic)
      .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
    }
  }
}

struct WorktreeBasePickerFooter: View {
  @Bindable var model: WorktreeBasePickerModel
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if let name = model.selectedItem?.name {
        PaletteActionLine(
          key: "↵", template: l10n.string(.worktreePaletteBasePickEnter),
          slots: [.emphasis(name)])
      }
      Spacer(minLength: Theme.Space.step)
      HStack(spacing: Theme.Space.step + Theme.Space.hair) {
        if model.items.count >= 2 {
          PaletteKeyHint(key: "↑↓", label: l10n.string(.worktreePaletteHintSelect))
        }
        PaletteKeyHint(key: "esc", label: l10n.string(.worktreePaletteHintBack))
      }
      .font(Font.theme.sectionLabel)
      .foregroundStyle(Color.theme.textMuted)
      .fixedSize()
    }
  }
}
