import XCTest

@testable import Orbe

/// 分類器の出力が満たす**不変条件**（個別ケースではなく直積の総当たりで主張する）。
///
/// 主張の面は「モデルの配列に入っているか」ではなく **「ユーザーが到達できるか」**。
/// `lossNotes` / `overflowNotes` はカーソルを置ける行（安全群・確認群）の下部プレビューでしか描かれないので、
/// 使用中の行に積んだだけの語は画面から消えているのと同じ——配列の上で不変条件を書くと、語の置き場（`lossNotes` / `overflowNotes`）を広げても
/// 「カーソルを置けない行」から別の語が落ち続ける。到達可能性の上に立てれば、その一群がまとめて落ちる。
extension WorktreeCleanClassifierTests {

  /// 直積は 1 度だけ走査し、不変条件ごとに、破った語とその行の形を集める。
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

      // 立った事実は、その行の状態で必ず画面から到達できる。右クラスタは常に描かれ、内訳と溢れはカーソルを置ける行の
      // 下部プレビューでだけ描かれる。カーソルを置けない行（使用中）に語を積んだら、それは不到達（＝消えている）。
      let reachable = r.chips + (r.group != .inUse ? r.lossNotes + r.overflowNotes : [])
      collect(r.vocabulary.filter { !reachable.contains($0) }, into: &unreachable)

      if r.group == .safe {
        // 安全群の行は損失を 1 つも名乗らない。安全行は初めからチェック済みで並ぶので、黄の語が立った時点で
        // 「安全の根拠を隠したまま警告だけ出す行」になる。
        collect(r.vocabulary.filter { $0.tone == .loss }, into: &lossOnSafe)
        // 安全群の行は安全の根拠を必ず右クラスタに出す。溢れに残るのは根拠の言い換えに限る。merged PR チップも
        // 根拠の表示として数える（証明由来のピルが溢れへ降りる行には、merged PR チップが必ず立つ）。
        let evidence = r.vocabulary.filter { $0.tone == .safe }
        collect(evidence.contains(where: r.chips.contains) ? [] : evidence, into: &hiddenEvidence)
        collect(r.overflowNotes.filter { $0.tone == .loss }, into: &hiddenEvidence)
      }

      // remote 上のコミットの在り方を語る 3 語は排他。`merged → <X>`（マージ済み）は `リモート反映済み`（remote に在る）を
      // 含意し、`未 push · ローカルのみ`（どこにも残らない）は両方と矛盾するので、2 つ以上が立てば余計か偽の語が混ざる。
      let presence = r.vocabulary.filter {
        if case .mergedInto = $0 { return true }
        return $0 == .onRemote || $0 == .unpushed
      }
      collect(presence.count > 1 ? presence : [], into: &contradictoryRemote)

      // 溢れの語は、右クラスタにも内訳にも無い（1 行の中で同じ語を 2 度書かない）。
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

  /// **安全群の行は損失を 1 つも名乗らない。** 安全確認を全部通った行に黄の語が立つのは、
  /// 語の意味が行の事実と食い違っているということ——安全行は初めからチェック済みで並ぶので、
  /// 立った時点で「安全の根拠を隠したまま警告だけ出す行」が作れてしまう。
  func testSafeRowsRaiseNoLoss() {
    var violations: [String] = []
    forEachShape { facts in
      let r = row(facts)
      guard r.group == .safe else { return }
      for chip in r.vocabulary where chip.tone == .loss {
        violations.append("\(chip.id) — \(describe(facts))")
      }
    }
    XCTAssertEqual(
      violations.count, 0,
      "安全行が損失を主張した（先頭 3 件）: \(violations.prefix(3).joined(separator: " / "))")
  }

  /// **安全群の行は安全の根拠を必ず右クラスタに出す。** 安全行の不可視 overflow に残るのは根拠の
  /// 言い換えに限る、というのが台帳 逸脱 18 の約束——merged PR チップも安全根拠の表示として数える
  /// （判定には使わない・表示上の根拠としては真の主張）。証明由来のピルが merged PR チップの行で
  /// overflow へ降りても、その行の右クラスタには merged PR チップが必ず立つ。
  ///
  func testSafeRowsAlwaysShowTheirEvidence() {
    var violations: [String] = []
    forEachShape { facts in
      let r = row(facts)
      guard r.group == .safe else { return }
      let evidence = r.vocabulary.filter { $0.tone == .safe }
      if !evidence.isEmpty, !evidence.contains(where: { r.chips.contains($0) }) {
        violations.append("根拠が右クラスタに無い — \(describe(facts))")
      }
      for chip in r.overflowNotes where chip.tone == .loss {
        violations.append("不到達の溢れが損失を含む: \(chip.id) — \(describe(facts))")
      }
    }
    XCTAssertEqual(
      violations.count, 0,
      "安全行が根拠を隠した（先頭 3 件）: \(violations.prefix(3).joined(separator: " / "))")
  }

  /// **remote 上のコミットの在り方を語る 3 語は排他。** `merged → \<X\>` はマージ済みを、
  /// `リモート反映済み` は remote に在ることを、`未 push · ローカルのみ` はどこにも残らないことを
  /// 主張する——前者ほど強く後者を含意/否定するので、2 つ以上が同じ行に立てばどれかが偽になる。
  func testRemotePresenceVocabularyIsExclusive() {
    var violations: [String] = []
    forEachShape { facts in
      let r = row(facts)
      let raised = r.vocabulary.filter {
        if case .mergedInto = $0 { return true }
        return $0 == .onRemote || $0 == .unpushed
      }
      if raised.count > 1 {
        violations.append("\(raised.map(\.id).joined(separator: "+")) — \(describe(facts))")
      }
    }
    XCTAssertEqual(
      violations.count, 0,
      "remote の在り方を 2 通りで語った（先頭 3 件）: \(violations.prefix(3).joined(separator: " / "))")
  }

  /// 2 つの置き場（`lossNotes` / `overflowNotes`）は重ならない（同じ語を下部プレビューに 2 度書かない）。
  func testTheTwoReceptaclesNeverOverlap() {
    var violations: [String] = []
    forEachShape { facts in
      let r = row(facts)
      for chip in r.overflowNotes where r.chips.contains(chip) || r.lossNotes.contains(chip) {
        violations.append("\(chip.id) — \(describe(facts))")
      }
    }
    XCTAssertEqual(
      violations.count, 0,
      "溢れが他の受け皿と重なった（先頭 3 件）: \(violations.prefix(3).joined(separator: " / "))")
  }

  /// 分類の入力になりうる形を総当たりする。
  /// **群を決めるフィールド（`isPrunable` / `isMain` / `occupancy` / `branch`）も振る**——
  /// 振らないと、不到達が最も起きやすい「安全行」「detached 行」「使用中行」が総当たりの外に残る。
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

  /// 群が決まった 1 つの形の下で、語彙を決めるフィールドを振る。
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
    for status in statuses {
      for operation in operations {
        for lockReason in [nil, "USB"] as [String?] {
          for upstream in [nil, "origin/feat/x"] as [String?] {
            for track in [nil, .gone, .counts(ahead: 3, behind: 0)] as [GitUpstreamTrack?] {
              for containment in containments {
                // 4 値すべてを振る——`.pending` / `.unverified`（確かめていない）も
                // 不変条件の対象で、そこだけ語が不到達になる形を作らせない。
                for openPR in [CleanOpenPR.pending, .unverified, .none, .open(139)] {
                  for merged in [nil, true, false] as [Bool?] {
                    let facts = WorktreeCleanFacts(
                      path: "/wt/x", branch: branch, isMain: isMain, isPrunable: isPrunable,
                      lockReason: lockReason, upstream: upstream, track: track,
                      closedPR: merged.map {
                        WorktreeCleanPR(number: 142, isMerged: $0, base: "main")
                      },
                      openPR: openPR, status: status, containment: containment,
                      operation: operation, occupancy: occupancy)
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
    lock=\(f.lockReason != nil) up=\(f.upstream ?? "nil") track=\(String(describing: f.track)) \
    containment=\(String(describing: f.containment)) openPR=\(f.openPR) \
    closedPR=\(String(describing: f.closedPR))
    """
  }
}
