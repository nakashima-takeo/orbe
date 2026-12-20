import SwiftUI

/// カード直結のセッション一覧ポップオーバー（`s1` 根 DFS 先行順・ID 錨追従）。
@MainActor
@Observable
final class HarnessSessionsPaletteModel {
  struct Row: Equatable {
    let summary: HarnessStreamSessionSummary
    let depth: Int
    let isRoot: Bool
    /// 一覧内で同一役割の非ルートセッションが 2 件以上あるときだけ添える識別用 ID。
    let disambiguationId: String?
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

  private(set) var rows: [Row] = []
  private var selection = ModalSelection<String?>(nil)
  private(set) var focusToken = 0
  var onSelectSession: ((String?) -> Void)?
  var onDismiss: (() -> Void)?

  private var lastSnapshot: Snapshot?

  init(workspaceId: UUID, tabId: Int, snapshot: Snapshot) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    apply(snapshot: snapshot, isInitial: true)
  }

  var selectedId: String? { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  func focus() { focusToken &+= 1 }

  func update(snapshot: Snapshot) {
    guard lastSnapshot != snapshot else { return }
    apply(snapshot: snapshot, isInitial: false)
  }

  func move(_ direction: Int) {
    let ids = rows.map(\.summary.id)
    guard !ids.isEmpty else { return }
    let index = selection.value.flatMap { ids.firstIndex(of: $0) } ?? (direction < 0 ? 0 : -1)
    selection.value = ids[(index + direction + ids.count) % ids.count]
  }

  func jump(_ direction: Int) {
    selection.value = direction < 0 ? rows.first?.summary.id : rows.last?.summary.id
  }

  func hover(_ id: String) { selection.hoverSelect(id) }

  func tap(_ id: String) {
    selection.value = id
    activate()
  }

  func activate() {
    guard let id = selection.value, let row = rows.first(where: { $0.summary.id == id }) else {
      return
    }
    onSelectSession?(row.isRoot ? nil : row.summary.id)
    onDismiss?()
  }

  private static func isRootSession(_ summary: HarnessStreamSessionSummary) -> Bool {
    summary.id == "s1" || summary.parentId == nil
  }

  /// `s1` を根とした DFS 先行順（同一親の兄弟は `seq` 昇順、親不在の孤立ノードは末尾へ `seq` 昇順、
  /// 深さ上限 `HarnessSession.maxNestingDepth`）。
  static func buildRows(
    sessions: [HarnessStreamSessionSummary],
    inquiries: [HarnessInquiry],
    activeSessionId: String
  ) -> [Row] {
    let sorted = sessions.sorted { $0.seq < $1.seq }
    let validIds = Set(sorted.map(\.id))
    let inquiryCounts = Dictionary(grouping: inquiries, by: \.sessionId).mapValues(\.count)
    var roleCounts: [String: Int] = [:]
    var childrenByParent: [String: [HarnessStreamSessionSummary]] = [:]
    for session in sorted {
      if !isRootSession(session), let role = session.role, !role.isEmpty {
        roleCounts[role, default: 0] += 1
      }
      if let parentId = session.parentId, validIds.contains(parentId) {
        childrenByParent[parentId, default: []].append(session)
      }
    }

    var visited: Set<String> = []
    var result: [Row] = []

    func visit(_ node: HarnessStreamSessionSummary, depth: Int) {
      guard visited.insert(node.id).inserted else { return }
      let isRoot = isRootSession(node)
      let disambiguationId: String? =
        if !isRoot, let role = node.role, (roleCounts[role] ?? 0) >= 2 {
          node.id
        } else {
          nil
        }
      result.append(
        Row(
          summary: node,
          depth: min(depth, HarnessSession.maxNestingDepth),
          isRoot: isRoot,
          disambiguationId: disambiguationId,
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

  /// 行が変わったときは選択中のセッションを ID で追い、消えていれば同じ位置（末尾で頭打ち）の行へ移す。
  private func apply(snapshot: Snapshot, isInitial: Bool) {
    lastSnapshot = snapshot
    let previousIndex = selection.value.flatMap { id in rows.firstIndex { $0.summary.id == id } }
    rows = Self.buildRows(
      sessions: snapshot.sessions,
      inquiries: snapshot.inquiries,
      activeSessionId: snapshot.activeSessionId
    )
    let ids = rows.map(\.summary.id)
    if isInitial {
      selection.value = ids.first { $0 == snapshot.activeSessionId } ?? ids.first
    } else if let anchor = selection.value, ids.contains(anchor) {
      return
    } else if ids.isEmpty {
      selection.restore(nil)
    } else {
      selection.restore(ids[min(previousIndex ?? 0, ids.count - 1)])
    }
  }
}
