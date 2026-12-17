import Foundation

/// 親セッション単位で組（`group`）の開閉・保留報告・一括配信を追跡する。
@MainActor
final class HarnessGroupTracker {
  struct PendingReport {
    let childId: String
    let delivery: HarnessDelivery
  }

  enum ReportResolution {
    case notGrouped
    case held(group: String, waitingFor: HarnessGroupWaitingFor)
    case delivered(group: String, children: [String], reports: [PendingReport])
  }

  enum CloseResolution {
    case held(waitingFor: HarnessGroupWaitingFor)
    case delivered(children: [String], reports: [PendingReport])
  }

  struct CloseEvent {
    let group: String
    let resolution: CloseResolution
  }

  struct CollectedReport {
    let parentId: String
    let childId: String
    let delivery: HarnessDelivery
    let isChildPending: Bool
  }

  struct GroupSnapshot: Equatable, Sendable {
    let parentId: String
    let name: String
    let isOpen: Bool
    let members: [String]
    let pendingMembers: Set<String>

    var reportedMemberCount: Int {
      members.count { !pendingMembers.contains($0) }
    }
  }

  private struct GroupKey: Hashable {
    let parentId: String
    let name: String
  }

  private struct Group {
    let parentId: String
    let name: String
    var open = true
    var memberOrder: [String] = []
    var pending: Set<String> = []
    var reports: [PendingReport] = []

    var pendingInOrder: [String] {
      memberOrder.filter { pending.contains($0) }
    }
  }

  private var groups: [GroupKey: Group] = [:]
  private var groupOrder: [GroupKey] = []
  private var childToGroup: [String: GroupKey] = [:]

  /// 開いている組・未フラッシュの組がひとつも無いか。
  var isEmpty: Bool { groups.isEmpty }

  func assertOpen(parentId: String, name: String) throws {
    let key = GroupKey(parentId: parentId, name: name)
    guard let group = groups[key], !group.open else { return }
    throw HarnessHubError.toolRejected(
      message: HarnessMessages.groupClosedError(name: name, pending: group.pendingInOrder),
      reason: nil
    )
  }

  func join(parentId: String, name: String, childId: String) {
    let key = GroupKey(parentId: parentId, name: name)
    var group = groups[key] ?? Group(parentId: parentId, name: name)
    if groups[key] == nil { groupOrder.append(key) }
    if !group.memberOrder.contains(childId) { group.memberOrder.append(childId) }
    group.pending.insert(childId)
    groups[key] = group
    childToGroup[childId] = key
  }

  /// 未フラッシュ組内の報告済み子へ `group` なしで `resume` された場合、既報を保ったまま未報告へ戻す。
  func reopenPendingIfGrouped(childId: String) {
    guard let key = childToGroup[childId], var group = groups[key] else { return }
    group.pending.insert(childId)
    groups[key] = group
  }

  func groupName(forChild childId: String) -> String? {
    childToGroup[childId]?.name
  }

  func activeGroups(forParent parentId: String) -> [GroupSnapshot] {
    groupOrder.compactMap { key in
      guard key.parentId == parentId, let group = groups[key] else { return nil }
      return GroupSnapshot(
        parentId: group.parentId,
        name: group.name,
        isOpen: group.open,
        members: group.memberOrder,
        pendingMembers: group.pending
      )
    }
  }

  func recordReport(childId: String, delivery: HarnessDelivery) -> ReportResolution {
    guard let key = childToGroup[childId], var group = groups[key] else { return .notGrouped }
    group.pending.remove(childId)
    group.reports.append(PendingReport(childId: childId, delivery: delivery))
    if group.open {
      groups[key] = group
      return .held(group: group.name, waitingFor: .turnEnd)
    }
    let remaining = group.pendingInOrder
    if !remaining.isEmpty {
      groups[key] = group
      return .held(group: group.name, waitingFor: .sessions(remaining))
    }
    removeGroup(key, group: group)
    return .delivered(group: group.name, children: group.memberOrder, reports: group.reports)
  }

  func closeOpenGroups(forParent parentId: String) -> [CloseEvent] {
    var events: [CloseEvent] = []
    let keys = groupOrder.filter { $0.parentId == parentId }
    for key in keys {
      guard var group = groups[key], group.open else { continue }
      group.open = false
      let remaining = group.pendingInOrder
      if group.reports.isEmpty {
        if remaining.isEmpty {
          removeGroup(key, group: group)
        } else {
          groups[key] = group
        }
        continue
      }
      if !remaining.isEmpty {
        groups[key] = group
        events.append(
          CloseEvent(group: group.name, resolution: .held(waitingFor: .sessions(remaining)))
        )
      } else {
        removeGroup(key, group: group)
        events.append(
          CloseEvent(
            group: group.name,
            resolution: .delivered(children: group.memberOrder, reports: group.reports)
          )
        )
      }
    }
    return events
  }

  func drainAll() -> [CollectedReport] {
    let keys = groupOrder
    return drain(keys: keys)
  }

  func drain(forParents parentIds: Set<String>) -> [CollectedReport] {
    guard !parentIds.isEmpty else { return [] }
    let keys = groupOrder.filter { parentIds.contains($0.parentId) }
    return drain(keys: keys)
  }

  private func drain(keys: [GroupKey]) -> [CollectedReport] {
    var collected: [CollectedReport] = []
    for key in keys {
      guard let group = groups[key] else { continue }
      for report in group.reports {
        collected.append(
          CollectedReport(
            parentId: group.parentId,
            childId: report.childId,
            delivery: report.delivery,
            isChildPending: group.pending.contains(report.childId)
          )
        )
      }
      removeGroup(key, group: group)
    }
    return collected
  }

  private func removeGroup(_ key: GroupKey, group: Group) {
    groups.removeValue(forKey: key)
    groupOrder.removeAll { $0 == key }
    for childId in group.memberOrder where childToGroup[childId] == key {
      childToGroup.removeValue(forKey: childId)
    }
  }
}
