import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

  func testEveryShapeKeepsTheInvariants() {
    var unreachable: [String] = []
    var lossOnSafe: [String] = []
    var hiddenEvidence: [String] = []
    var contradictoryRemote: [String] = []
    var overlapping: [String] = []
    forEachShape { facts in
      let r = row(facts)
      func collect(_ chips: [CleanChip], into violations: inout [String]) {
        guard !chips.isEmpty else { return }
        violations.append("\(chips.map(\.id).joined(separator: "+")) — \(describe(facts))")
      }

      let reachable = r.chips + (r.group != .inUse ? r.lossNotes + r.overflowNotes : [])
      collect(r.vocabulary.filter { !reachable.contains($0) }, into: &unreachable)

      if r.group == .safe {
        collect(r.vocabulary.filter { $0.tone == .loss }, into: &lossOnSafe)
        let evidence = r.vocabulary.filter { $0.tone == .safe }
        collect(evidence.contains(where: r.chips.contains) ? [] : evidence, into: &hiddenEvidence)
        collect(r.overflowNotes.filter { $0.tone == .loss }, into: &hiddenEvidence)
      }

      let presence = r.vocabulary.filter {
        if case .mergedInto = $0 { return true }
        return $0 == .onRemote || $0 == .unpushed
      }
      collect(presence.count > 1 ? presence : [], into: &contradictoryRemote)

      collect(
        r.overflowNotes.filter { r.chips.contains($0) || r.lossNotes.contains($0) },
        into: &overlapping)
    }
    assertNone(unreachable, "立った語に画面へ出る経路が無い")
    assertNone(lossOnSafe, "安全行が損失を主張した")
    assertNone(hiddenEvidence, "安全行が根拠を隠した")
    assertNone(contradictoryRemote, "remote の在り方を 2 通りで語った")
    assertNone(overlapping, "溢れが他の受け皿と重なった")
  }

  private func assertNone(_ violations: [String], _ message: String, line: UInt = #line) {
    XCTAssertEqual(
      violations.count, 0,
      "\(message)（先頭 3 件）: \(violations.prefix(3).joined(separator: " / "))", line: line)
  }

  private func forEachShape(_ body: (WorktreeCleanFacts) -> Void) {
    let occupancies: [WorktreeOccupancy?] = [nil, .tab(cwd: "/wt/x", agentState: "waiting")]
    for branch in [nil, "feat/x"] as [String?] {
      for isPrunable in [false, true] {
        for isMain in [false, true] {
          for occupancy in occupancies {
            forEachDetail(branch, isPrunable, isMain, occupancy, body)
          }
        }
      }
    }
  }

  private struct Leftovers {
    var submodules: Int? = 0
    var unreferenced: Int? = 0
    var innerWorktrees: Set<String> = []
  }

  private func forEachDetail(
    _ branch: String?, _ isPrunable: Bool, _ isMain: Bool, _ occupancy: WorktreeOccupancy?,
    _ body: (WorktreeCleanFacts) -> Void
  ) {
    let statuses: [GitWorktreeStatusCounts?] = [
      nil, clean, GitWorktreeStatusCounts(modified: 2, untracked: 3),
    ]
    let operations: [GitWorktreeOperationState] = [.none, .unknown, .inProgress(.rebase)]
    let containments: [GitBranchContainment?] = [
      nil, .patchEquivalent(target: "main"), .reachable(mergedInto: "main"),
      .reachable(mergedInto: nil), .unmerged(count: 4),
    ]
    let leftovers: [Leftovers] = [
      .init(submodules: nil), .init(unreferenced: nil), .init(), .init(submodules: 2),
      .init(unreferenced: 2), .init(innerWorktrees: ["/wt/x/in"]),
    ]
    for (status, left) in statuses.flatMap({ status in leftovers.map { (status, $0) } }) {
      for operation in operations {
        for lockReason in [nil, "USB"] as [String?] {
          for upstream in [nil, "origin/feat/x"] as [String?] {
            for track in [nil, .gone, .counts(ahead: 3, behind: 0)] as [GitUpstreamTrack?] {
              for containment in containments {
                for openPR in [CleanOpenPR.pending, .unverified, .none, .open(139)] {
                  for merged in [nil, true, false] as [Bool?] {
                    let facts = WorktreeCleanFacts(
                      path: "/wt/x", branch: branch, isMain: isMain, isPrunable: isPrunable,
                      lockReason: lockReason, upstream: upstream, track: track,
                      closedPR: merged.map {
                        WorktreeCleanPR(number: 142, isMerged: $0, base: "main")
                      },
                      openPR: openPR, status: status, containment: containment,
                      operation: operation, submoduleCommits: left.submodules,
                      unreferencedCommits: left.unreferenced,
                      innerWorktrees: left.innerWorktrees, occupancy: occupancy)
                    body(facts)
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  private func describe(_ f: WorktreeCleanFacts) -> String {
    """
    branch=\(f.branch ?? "nil") prunable=\(f.isPrunable) main=\(f.isMain) \
    tab=\(f.occupancy != nil) status=\(String(describing: f.status)) op=\(f.operation) \
    submodules=\(String(describing: f.submoduleCommits)) \
    unreferenced=\(String(describing: f.unreferencedCommits)) \
    inner=\(f.innerWorktrees.count) \
    lock=\(f.lockReason != nil) up=\(f.upstream ?? "nil") track=\(String(describing: f.track)) \
    containment=\(String(describing: f.containment)) openPR=\(f.openPR) \
    closedPR=\(String(describing: f.closedPR))
    """
  }
}
