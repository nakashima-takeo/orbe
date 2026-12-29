import SwiftUI

@Observable final class HelpModel {
  enum Category: Hashable {
    case top
    case all
    case group(L10nKey)
  }

  var query = ""
  var category: Category = .top
  var fkey: String?
  var hoverRow: (id: String, combo: [String])?
  var pressed: Set<String> = []
  var pressConsumed = false
  private(set) var pressedRowIDs: Set<String> = []
  private(set) var revealRowID: String?
  private(set) var focusToken = 0
  var onDismiss: () -> Void = {}

  func focus() { focusToken &+= 1 }

  var trimmedQuery: String {
    query.trimmingCharacters(in: .whitespaces).lowercased()
  }

  var isTopView: Bool {
    category == .top && trimmedQuery.isEmpty && fkey == nil
  }

  func syncPressedMatch(_ l10n: LocalizationStore) {
    let combo = Set(pressed.map(Self.normalizedComboID))
    guard HelpCatalog.isTrialCombo(combo) else {
      pressedRowIDs = []
      revealRowID = nil
      return
    }
    if isTopView {
      let topIDs = HelpCatalog.topGroups.flatMap { group in
        group.rows.filter { Set($0.combo) == combo }
          .map { "top/\(group.title.rawValue)/\($0.key)" }
      }
      if !topIDs.isEmpty {
        pressedRowIDs = Set(topIDs)
        revealRowID = topIDs.first
        return
      }
      category = .all
    }
    var visible = matchedListIDs(combo, l10n)
    if visible.isEmpty {
      category = .all
      visible = matchedListIDs(combo, l10n)
    }
    if visible.isEmpty {
      query = ""
      fkey = nil
      visible = matchedListIDs(combo, l10n)
    }
    pressedRowIDs = Set(visible)
    revealRowID = visible.first
  }

  private func matchedListIDs(_ combo: Set<String>, _ l10n: LocalizationStore) -> [String] {
    filteredGroups(l10n).flatMap { group in
      group.rows.filter { Set($0.combo) == combo }.map { "\(group.title.rawValue)/\($0.key)" }
    }
  }

  private static func normalizedComboID(_ id: String) -> String {
    switch id {
    case "rcmd": "cmd"
    case "rshift": "shift"
    case "ropt": "opt"
    default: id
    }
  }

  func filteredGroups(_ l10n: LocalizationStore) -> [HelpCatalog.Group] {
    let q = trimmedQuery
    return HelpCatalog.all
      .filter { group in
        switch category {
        case .top, .all: true
        case .group(let title): group.title == title
        }
      }
      .map { group in
        HelpCatalog.Group(
          title: group.title,
          rows: group.rows.filter { row in
            (q.isEmpty || l10n.string(row.label).lowercased().contains(q)
              || row.key.lowercased().contains(q))
              && (fkey == nil || row.combo.contains(fkey!))
          })
      }
      .filter { !$0.rows.isEmpty }
  }
}
