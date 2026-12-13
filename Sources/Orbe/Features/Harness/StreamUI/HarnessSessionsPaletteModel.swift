import SwiftUI

/// ハーネス会話内の親・子・孫セッション閲覧切替パレット（`s1` 根 DFS 先行順・ID 錨追従）。
@MainActor
@Observable
final class HarnessSessionsPaletteModel {
  struct Row: Equatable {
    let summary: HarnessStreamSessionSummary
    let depth: Int
    let inquiryCount: Int
    let isCurrent: Bool
  }

  struct Snapshot: Equatable {
    let sessions: [HarnessStreamSessionSummary]
    let inquiries: [HarnessInquiry]
    let activeSessionId: String
  }

  let workspaceId: UUID
  let tabId: Int
  let render = PaletteModel()

  private(set) var rows: [Row] = []
  var onSelectSession: ((String?) -> Void)?
  var onDismiss: (() -> Void)?

  private let localization: LocalizationStore
  private var lastSnapshot: Snapshot?

  init(
    workspaceId: UUID,
    tabId: Int,
    snapshot: Snapshot,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.localization = localization

    render.breadcrumb = "sessions"
    render.headerPills = [PaletteModel.HeaderPill(label: "⌘⌥↑↓")]
    render.fieldVisible = false
    render.surface = .popup
    render.scrimStrength = .normal
    render.hintKeys = [
      PaletteModel.HintKey(
        key: "↵", label: localization.string(.harnessSessionsPaletteHintOpen)),
      PaletteModel.HintKey(
        key: "↑↓", label: localization.string(.harnessSessionsPaletteHintSelect)),
      PaletteModel.HintKey(
        key: "esc", label: localization.string(.harnessSessionsPaletteHintClose)),
    ]

    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] index in
      guard let self, self.rows.indices.contains(index) else { return }
      self.render.selected = index
      self.activate()
    }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onEscape = { [weak self] in self?.onDismiss?() }

    apply(snapshot: snapshot, isInitial: true)
  }

  func focus() { render.focus() }

  func update(snapshot: Snapshot) {
    guard lastSnapshot != snapshot else { return }
    apply(snapshot: snapshot, isInitial: false)
  }

  func activate() {
    guard rows.indices.contains(render.selected) else { return }
    let chosen = rows[render.selected].summary
    onSelectSession?(chosen.id == "s1" ? nil : chosen.id)
    onDismiss?()
  }

  /// `s1` を根とした DFS 先行順（同一親の兄弟は `seq` 昇順、親不在の孤立ノードは末尾へ `seq` 昇順、深さ上限 3）。
  static func buildRows(
    sessions: [HarnessStreamSessionSummary],
    inquiries: [HarnessInquiry],
    activeSessionId: String
  ) -> [Row] {
    let sorted = sessions.sorted { $0.seq < $1.seq }
    let validIds = Set(sorted.map(\.id))
    let inquiryCounts = Dictionary(grouping: inquiries, by: \.sessionId).mapValues(\.count)
    var childrenByParent: [String: [HarnessStreamSessionSummary]] = [:]
    for session in sorted {
      if let parentId = session.parentId, validIds.contains(parentId) {
        childrenByParent[parentId, default: []].append(session)
      }
    }

    var visited: Set<String> = []
    var result: [Row] = []

    func visit(_ node: HarnessStreamSessionSummary, depth: Int) {
      guard visited.insert(node.id).inserted else { return }
      result.append(
        Row(
          summary: node,
          depth: min(depth, 3),
          inquiryCount: inquiryCounts[node.id] ?? 0,
          isCurrent: node.id == activeSessionId
        )
      )
      for child in childrenByParent[node.id] ?? [] {
        visit(child, depth: depth + 1)
      }
    }

    if let root = sorted.first(where: { $0.id == "s1" }) {
      visit(root, depth: 0)
    }
    for node in sorted where node.parentId == nil && !visited.contains(node.id) {
      visit(node, depth: 0)
    }
    for node in sorted where !visited.contains(node.id) {
      visit(node, depth: 0)
    }
    return result
  }

  private func apply(snapshot: Snapshot, isInitial: Bool) {
    lastSnapshot = snapshot
    let anchorId =
      !isInitial && rows.indices.contains(render.selected) ? rows[render.selected].summary.id : nil
    rows = Self.buildRows(
      sessions: snapshot.sessions,
      inquiries: snapshot.inquiries,
      activeSessionId: snapshot.activeSessionId
    )
    render.rows =
      rows.isEmpty
      ? [
        PaletteModel.RowItem(
          label: localization.string(.harnessSessionsPaletteEmpty), chevron: false, enabled: false)
      ]
      : rows.map { row in
        PaletteModel.RowItem(
          label: row.summary.id,
          chevron: false,
          enabled: true,
          dimmed: row.summary.isSuspended,
          customContent: AnyView(HarnessSessionPaletteRowView(row: row))
        )
      }

    if isInitial {
      let initial = rows.firstIndex { $0.summary.id == snapshot.activeSessionId } ?? 0
      render.place(initial)
    } else if let anchorId, let idx = rows.firstIndex(where: { $0.summary.id == anchorId }) {
      render.restoreSelection(idx)
    } else {
      render.clampSelection()
    }
  }
}
