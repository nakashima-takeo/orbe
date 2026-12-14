import Foundation
import Observation
import OrbeTestSupport
import XCTest
import os

@testable import Orbe

/// 設定パレット root の「スキル」「役割」非同期件数集計・世代管理・閉鎖キャンセル・パレット間セッション分離を守る。
///
/// 壊れると何が起きるか: 非同期集計の完了でユーザーの絞り込みクエリや選択位置がリセットされる、
/// 先行した古い走査結果がサブパレット操作後の最新件数を巻き戻す、パレット閉鎖後もバックグラウンド走査が残る、
/// または同一コンテキストから生成した複数パレット間で集計状態が相互汚染する。
private struct SummaryScanEntry {
  let id: UUID
  var continuation: CheckedContinuation<HarnessCatalogSummary, Never>?
  var cancelled: Bool
}

private final class SummaryScanGate: @unchecked Sendable {
  private var entries: [SummaryScanEntry] = []
  private(set) var callCount = 0
  private(set) var cancelledCount = 0
  private(set) var completedCount = 0

  func scan(fallback: HarnessCatalogSummary) async -> HarnessCatalogSummary {
    let id = UUID()
    let result = await withTaskCancellationHandler {
      await MainActor.run { self.callCount += 1 }
      return await withCheckedContinuation { cont in
        Task { @MainActor in
          if let idx = self.entries.firstIndex(where: { $0.id == id }),
            self.entries[idx].cancelled
          {
            cont.resume(returning: fallback)
          } else {
            self.entries.append(SummaryScanEntry(id: id, continuation: cont, cancelled: false))
          }
        }
      }
    } onCancel: {
      Task { @MainActor in self.markCancelled(id: id, fallback: fallback) }
    }
    await MainActor.run { self.completedCount += 1 }
    return result
  }

  private func markCancelled(id: UUID, fallback: HarnessCatalogSummary) {
    cancelledCount += 1
    if let idx = entries.firstIndex(where: { $0.id == id }) {
      entries[idx].cancelled = true
      if let cont = entries[idx].continuation {
        entries[idx].continuation = nil
        cont.resume(returning: fallback)
      }
    } else {
      entries.append(SummaryScanEntry(id: id, continuation: nil, cancelled: true))
    }
  }

  var pendingCount: Int { entries.filter { $0.continuation != nil }.count }

  func resolveAll(with summary: HarnessCatalogSummary) {
    for idx in entries.indices where entries[idx].continuation != nil {
      let cont = entries[idx].continuation
      entries[idx].continuation = nil
      cont?.resume(returning: summary)
    }
  }
}

@MainActor
final class HarnessCatalogSettingsSummaryTests: OrbeTestCase {
  func makeDir(_ name: String, git: Bool) throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(
      "\(name)-\(UUID().uuidString)", isDirectory: true)
    if git {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(".git", isDirectory: true),
        withIntermediateDirectories: true)
    } else {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    return dir
  }

  func writeSkill(at dir: URL, name: String, desc: String = "desc", body: String = "body") throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: \(desc)\n---\n\(body)\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func writeRole(at file: URL, yaml: String = "description: role\n", body: String = "body") throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\n\(yaml)---\n\(body)\n".utf8).write(to: file)
  }

  func makeContext(
    store: HarnessConfigStore,
    dir: URL?,
    userRoot: URL? = nil,
    workspaceRootPath: String? = nil,
    tabCwd: String? = nil,
    loadCatalogSummaryAsync: (
      @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary
    )? = nil
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    let effectiveRoot = workspaceRootPath ?? dir?.path ?? ""
    let effectiveUserRoot =
      userRoot
      ?? TestScratch.caseDir.appendingPathComponent(
        "user-\(UUID().uuidString)", isDirectory: true)
    return HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main-ws",
      workspaceRootPath: effectiveRoot, tabCwd: tabCwd ?? dir?.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: effectiveUserRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in },
      loadCatalogSummaryAsync: loadCatalogSummaryAsync ?? {
        await HarnessSettingsContext.defaultLoadCatalogSummary($0)
      })
  }

  func makePalette(
    context: HarnessSettingsContext, language: Language = .ja
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language), harnessContext: context)
  }

  /// root 表示中の非同期件数完了が最大 1 回のみ起動し、絞り込みクエリと選択位置を維持したまま
  /// スキル・役割行の `detail` だけを更新すること、および各件数・DB 不可・一部未読込の整形規則を検証する。
  func testAsyncSummaryUpdatesRootDetailPreservingQueryAndSelection() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-root", git: true)
    let gate = SummaryScanGate()
    let ctx = makeContext(
      store: store, dir: repoDir,
      loadCatalogSummaryAsync: { _ in
        await gate.scan(fallback: HarnessCatalogSummary(isConfigAvailable: true))
      })

    let palette = makePalette(context: ctx)
    let skillsIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    let rolesIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertNil(palette.render.rows[skillsIdx].detail, "集計完了前は補足空")
    XCTAssertNil(palette.render.rows[rolesIdx].detail)

    // 2 回呼んでもバックグラウンド走査は 1 回限り。
    palette.startHarnessCatalogScan()
    palette.startHarnessCatalogScan()
    pumpMain(until: { gate.pendingCount == 1 }, "初回非同期スキャンが開始される")
    XCTAssertEqual(gate.callCount, 1, "startHarnessCatalogScan は 1 開封につき最大 1 回")

    // root で絞り込みクエリと選択位置を動かした状態で非同期結果が到着しても維持される。
    palette.render.query = "役割"
    palette.render.onQueryChange()
    let filteredRoleIdx = try XCTUnwrap(
      palette.render.rows.firstIndex(where: { $0.label == "役割" }))
    palette.render.selected = filteredRoleIdx

    let expected = HarnessCatalogSummary(
      isConfigAvailable: true,
      untrustedSkillCount: 2, invalidSkillCount: 1, skippedSkillCount: 3,
      untrustedRoleCount: 0, invalidRoleCount: 0, skippedRoleCount: 0,
      hasIncompleteRoles: true)
    gate.resolveAll(with: expected)
    pumpMain(
      until: { palette.harnessSession?.catalogSummary.summary == expected },
      "非同期サマリがセッションと root 行へ反映される")

    XCTAssertEqual(palette.render.query, "役割", "非同期反映でクエリをリセットしない")
    XCTAssertEqual(palette.render.selected, filteredRoleIdx, "非同期反映で選択位置を維持する")
    XCTAssertEqual(palette.render.rows[filteredRoleIdx].detail, "一部未読込")

    // クエリ解除するとスキル行にも未信頼・不正・未読込の連結補足が表示される。
    palette.render.query = ""
    palette.render.onQueryChange()
    let restoredSkillIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertEqual(
      palette.render.rows[restoredSkillIdx].detail, "未信頼 2 · 不正 1 · 未読込 3")

    // 整形境界: DB 利用不可・全正常（nil）・英語表記。
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    XCTAssertEqual(
      HarnessCatalogSummary(isConfigAvailable: false, untrustedSkillCount: 5)
        .skillsRootDetail(l10n: ja), "DB 利用不可")
    XCTAssertNil(HarnessCatalogSummary(isConfigAvailable: true).skillsRootDetail(l10n: ja))
    XCTAssertEqual(
      HarnessCatalogSummary(
        isConfigAvailable: true, untrustedRoleCount: 1, invalidRoleCount: 2, skippedRoleCount: 3
      ).rolesRootDetail(l10n: en), "1 untrusted · 2 invalid · 3 unread")
  }

  /// 非同期完了前にサブパレットへ入場・操作した場合に古い走査結果が世代不一致で破棄され、
  /// `settleSubpalette()` で進行中スキャンがキャンセルされて反映されないことを検証する。
  func testAsyncSummaryDiscardsStaleGenerationAndCancelsOnSettle() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-gen", git: true)
    let userRoot = try makeDir("summary-gen-user", git: false)
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/alpha"), name: "alpha")

    // 1. サブパレット入場・信頼操作で最新件数へ更新された後、先行していた古い走査が完了しても巻き戻らない。
    let staleGate = SummaryScanGate()
    let ctx1 = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        await staleGate.scan(
          fallback: HarnessCatalogSummary(isConfigAvailable: true, untrustedSkillCount: 9))
      })
    let p1 = makePalette(context: ctx1)
    p1.startHarnessCatalogScan()
    pumpMain(until: { staleGate.pendingCount == 1 }, "先行走査が待機中")

    p1.openSubpalette(.harnessSkills)
    let skillCtrl = try XCTUnwrap(p1.activeSubpalette as? HarnessSkillsSubpaletteController)
    let alphaIdx = try XCTUnwrap(
      skillCtrl.listRows.firstIndex(
        of: .skill(HarnessSkillIdentity(name: "alpha", source: .repository))))
    p1.render.selected = alphaIdx
    p1.render.onActivate()  // 詳細へ
    p1.render.onActivate()  // 信頼付与 → untrustedSkillCount == 0
    p1.render.onLeft()  // 一覧へ
    p1.render.onLeft()  // root へ

    // キャンセル済み＋世代不一致になった先行ゲートを完了させても最新結果（nil）が巻き戻らない。
    pumpMain(
      until: { staleGate.cancelledCount == 1 && staleGate.completedCount == 1 },
      "サブパレット入場で先行タスクがキャンセル・終了される")
    nextTurn()
    let skillRootIdx = try XCTUnwrap(p1.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertNil(
      p1.render.rows[skillRootIdx].detail, "信頼済みの最新結果（0 件）が古い先行結果で巻き戻らない")

    // 2. settleSubpalette() でバックグラウンド走査がキャンセルされ、root に結果が反映されない。
    let cancelGate = SummaryScanGate()
    let ctx2 = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        await cancelGate.scan(
          fallback: HarnessCatalogSummary(isConfigAvailable: true, untrustedSkillCount: 4))
      })
    let p2 = makePalette(context: ctx2)
    p2.startHarnessCatalogScan()
    pumpMain(until: { cancelGate.pendingCount == 1 }, "スキャンが進行中")

    p2.settleSubpalette()
    pumpMain(
      until: { cancelGate.cancelledCount == 1 && cancelGate.completedCount == 1 },
      "settleSubpalette で走査タスクがキャンセル・終了される")
    nextTurn()
    let skillRootIdx2 = try XCTUnwrap(p2.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertNil(p2.render.rows[skillRootIdx2].detail, "キャンセル後は完了結果が root へ反映されない")
  }

  /// 同一 `HarnessSettingsContext` から生成した 2 つの `SettingsPaletteModel` が独立した
  /// `HarnessSettingsSession` を所有し、片方の非同期完了・サブパレット更新が他方を汚染しない。
  func testSeparatePalettesSharingContextOwnIndependentSessions() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-iso", git: true)
    let userRoot = try makeDir("summary-iso-user", git: false)
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/beta"), name: "beta")

    let sharedGate = SummaryScanGate()
    let sharedContext = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        await sharedGate.scan(fallback: HarnessCatalogSummary(isConfigAvailable: true))
      })

    let paletteA = makePalette(context: sharedContext)
    let paletteB = makePalette(context: sharedContext)
    XCTAssertFalse(
      paletteA.harnessSession === paletteB.harnessSession,
      "同一コンテキストから別々のセッションインスタンスが生成される")

    // パレット A のみ非同期集計を完了させてもパレット B の root 補足は空のまま。
    paletteA.startHarnessCatalogScan()
    pumpMain(until: { sharedGate.pendingCount == 1 })
    let expectedA = HarnessCatalogSummary(isConfigAvailable: true, untrustedSkillCount: 3)
    sharedGate.resolveAll(with: expectedA)
    pumpMain(
      until: { paletteA.harnessSession?.catalogSummary.summary == expectedA },
      "パレット A の非同期サマリが反映される")

    let idxA = try XCTUnwrap(paletteA.rootRowIndex(for: .subpalette(.harnessSkills)))
    let idxB = try XCTUnwrap(paletteB.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertEqual(paletteA.render.rows[idxA].detail, "未信頼 3")
    XCTAssertNil(paletteB.render.rows[idxB].detail, "パレット A の非同期完了がパレット B へ漏れない")

    // パレット B でサブパレット入場（実カタログ 1 件）してもパレット A の件数は変わらない。
    paletteB.openSubpalette(.harnessSkills)
    paletteB.render.onLeft()
    XCTAssertEqual(paletteB.render.rows[idxB].detail, "未信頼 1")
    XCTAssertEqual(
      paletteA.render.rows[idxA].detail, "未信頼 3",
      "パレット B のサブパレット更新がパレット A を汚染しない")
  }
}

extension HarnessCatalogSettingsSummaryTests {
  private func startGatedPalette(
    store: HarnessConfigStore, dir: URL
  ) -> (SettingsPaletteModel, SummaryScanGate) {
    let gate = SummaryScanGate()
    let palette = makePalette(
      context: makeContext(
        store: store, dir: dir,
        loadCatalogSummaryAsync: { _ in
          await gate.scan(fallback: HarnessCatalogSummary(isConfigAvailable: true))
        }))
    palette.startHarnessCatalogScan()
    pumpMain(until: { gate.pendingCount == 1 })
    return (palette, gate)
  }

  /// 他サブパレット（`.theme`・委譲サブパレット）滞在中に非同期件数が到着しても `render` を
  /// 再描画・干渉せず、root 復帰後に最新件数が反映されることを検証する。
  func testAsyncSummaryDoesNotInterfereOutsideRootAndAppliesOnReturnToRoot() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-other-sub", git: true)
    let (palette, gate) = startGatedPalette(store: store, dir: repoDir)
    palette.render.selected = try XCTUnwrap(palette.rootRowIndex(for: .setting(.theme)))
    palette.render.onActivate()
    palette.render.onDown()
    let (themeRows, themeSel) = (palette.render.rows.map(\.label), palette.render.selected)
    let themeChanged = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking(
      { _ = palette.render.rows }, onChange: { themeChanged.withLock { $0 = true } })
    let expectedTheme = HarnessCatalogSummary(
      isConfigAvailable: true, untrustedSkillCount: 2, invalidRoleCount: 1)
    gate.resolveAll(with: expectedTheme)
    pumpMain(
      until: { palette.harnessSession?.catalogSummary.summary == expectedTheme },
      "他サブパレット滞在中の非同期サマリがセッションへ保存される")
    XCTAssertFalse(themeChanged.withLock { $0 }, "他サブパレット（.theme）滞在中は render を再描画しない")
    XCTAssertEqual(palette.render.rows.map(\.label), themeRows)
    XCTAssertEqual(palette.render.selected, themeSel)
    palette.render.onEscape()
    let skIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    let rlIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertEqual(palette.render.rows[skIdx].detail, "未信頼 2")
    XCTAssertEqual(palette.render.rows[rlIdx].detail, "不正 1")

    let (p2, gate2) = startGatedPalette(store: store, dir: repoDir)
    p2.openSubpalette(.harnessInstructions)
    let instCrumb = p2.render.breadcrumb
    let instChanged = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking(
      { _ = p2.render.customBody }, onChange: { instChanged.withLock { $0 = true } })
    let expectedInst = HarnessCatalogSummary(isConfigAvailable: true, untrustedRoleCount: 4)
    gate2.resolveAll(with: expectedInst)
    pumpMain(
      until: { p2.harnessSession?.catalogSummary.summary == expectedInst },
      "委譲サブパレット滞在中の非同期サマリがセッションへ保存される")
    XCTAssertFalse(instChanged.withLock { $0 }, "委譲サブパレット滞在中は customBody を再生成しない")
    XCTAssertEqual(p2.render.breadcrumb, instCrumb)
    p2.render.onEscape()
    let rlIdx2 = try XCTUnwrap(p2.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertEqual(p2.render.rows[rlIdx2].detail, "未信頼 4")
  }

  /// `settleSubpalette()` 非経由の `deinit` でも循環参照なく解放され進行中走査がキャンセルされる。
  func testAsyncSummaryCancelsInFlightScanOnDeinitWithoutSettle() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-deinit", git: true)
    let gate: SummaryScanGate
    weak var weakPalette: SettingsPaletteModel?
    weak var weakSession: HarnessCatalogSummarySession?
    do {
      let pair = startGatedPalette(store: store, dir: repoDir)
      weakPalette = pair.0
      weakSession = pair.0.harnessSession?.catalogSummary
      gate = pair.1
    }
    pumpMain(
      until: { gate.cancelledCount == 1 && gate.completedCount == 1 },
      "deinit で進行中走査タスクがキャンセル・終了される")
    XCTAssertNil(weakPalette, "SettingsPaletteModel が循環参照なく解放される")
    XCTAssertNil(weakSession, "HarnessCatalogSummarySession が循環参照なく解放される")
  }
}
