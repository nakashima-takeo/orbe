import AppKit
import Foundation
import XCTest

@testable import Orbe

@MainActor
final class HarnessPopoverContractTests: OrbeTestCase {
  private let now = Date(timeIntervalSince1970: 1_780_000_000)

  private func window(_ percent: Double?, status: HarnessQuotaWindowStatus? = nil)
    -> HarnessQuotaWindow
  {
    HarnessQuotaWindow(
      usedFraction: percent.map { $0 / 100 }, resetsAt: now.addingTimeInterval(3_600),
      status: status)!
  }

  func testUsageTonesAndFormatting() {
    typealias Usage = HarnessUsagePresentation
    XCTAssertEqual(
      [69, 70, 89, 90].map(Usage.contextTone(percent:)), [.normal, .warning, .warning, .danger])
    XCTAssertEqual(
      [0, 79, 80, 94, 95, 100].map { Usage.quotaTone(window($0), threshold: .limitOnly) },
      [.normal, .normal, .warning, .warning, .danger, .danger])
    XCTAssertEqual(Usage.quotaTone(window(20, status: .warning), threshold: .limitOnly), .warning)
    XCTAssertEqual(
      [84, 85].map { Usage.quotaTone(window($0), threshold: .percent85) }, [.warning, .danger],
      "退避しきい値へ届いた枠は危険で示す")
    XCTAssertEqual(Usage.quotaTone(window(40, status: .exceeded), threshold: .limitOnly), .danger)
    XCTAssertEqual(Usage.usedPercent(window(14.2)), 14)
    XCTAssertEqual(Usage.usedPercent(window(nil, status: .exceeded)), 100, "計測値の無い超過は満杯で示す")
    XCTAssertEqual(Usage.quotaTone(window(nil, status: .exceeded), threshold: .limitOnly), .danger)
    XCTAssertEqual([Usage.windowLabel(.fiveHour), Usage.windowLabel(.weekly)], ["5h", "7d"])

    XCTAssertEqual(
      [999, 64_200, 200_000, 1_250_000].map(Usage.formatTokens), ["999", "64.2k", "200k", "1.3M"])
    XCTAssertEqual(Usage.formatCost(HarnessContextCost(amount: 0.4249, currency: "USD")), "$0.42")
    XCTAssertEqual(Usage.formatCost(HarnessContextCost(amount: 3, currency: "EUR")), "3.00 EUR")

    let reset = {
      Usage.formatResetRemaining(resetsAt: self.now.addingTimeInterval($0), now: self.now)
    }
    XCTAssertEqual(reset(30), "<1m")
    XCTAssertEqual(reset(42 * 60), "42m")
    XCTAssertEqual(reset(3 * 3_600 + 5 * 60), "3h 05m")
    XCTAssertEqual(reset(4 * 86_400 + 6 * 3_600), "4d 6h")
    XCTAssertNil(reset(-1), "失効済みのリセット時刻は出さない")
  }

  func testOrderedActivePoolsPutsPrimaryFirst() {
    let pools = DesignSceneFixtures.harnessPreviewQuotaPools(tight: false)[.agy] ?? []
    let quota = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: pools, updatedAt: now, isRefreshing: false)
    XCTAssertEqual(
      HarnessUsagePresentation.orderedActivePools(
        quota: quota, forModel: "gemini-3-pro", hints: .empty, at: now
      ).map(\.id), ["gemini", "claude"])
    XCTAssertEqual(
      HarnessUsagePresentation.orderedActivePools(
        quota: quota, forModel: "claude-sonnet-4-6", hints: .empty, at: now
      ).map(\.id), ["claude", "gemini"])

    let claudePools = [
      HarnessQuotaPool(
        id: "seven_day_sonnet", label: "Sonnet", fiveHour: nil, weekly: window(20)),
      HarnessQuotaPool(
        id: "seven_day_opus", label: "Opus", fiveHour: nil, weekly: window(85)),
    ]
    let claudeQuota = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: claudePools, updatedAt: now, isRefreshing: false)
    let opusHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    XCTAssertEqual(
      HarnessUsagePresentation.orderedActivePools(
        quota: claudeQuota, forModel: "default", hints: opusHints, at: now
      ).map(\.id), ["seven_day_opus", "seven_day_sonnet"],
      "基本枠が無いとき claude default の実体モデル週間枠を先頭にする")
    XCTAssertEqual(
      HarnessUsagePresentation.orderedActivePools(
        quota: claudeQuota, forModel: "default", hints: .empty, at: now
      ).map(\.id), ["seven_day_sonnet", "seven_day_opus"])
  }

  func testUsagePoolLayoutListsEveryUnlabeledPoolWithReserveToggle() {
    let pools = [
      HarnessQuotaPool(
        id: "codex", label: nil,
        fiveHour: HarnessQuotaWindow(usedFraction: 0.1, resetsAt: nil, status: nil),
        weekly: nil),
      HarnessQuotaPool(
        id: "gpt-5.4", label: nil,
        fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: nil, status: nil),
        weekly: nil),
      HarnessQuotaPool(
        id: "gpt-5.3-codex", label: nil,
        fiveHour: HarnessQuotaWindow(usedFraction: 0.3, resetsAt: nil, status: nil), weekly: nil),
    ]
    let quota = HarnessCLIQuota(
      kind: .codex, state: .loaded, pools: pools, updatedAt: now, isRefreshing: false)

    let layout = HarnessUsagePoolLayout(
      quota: quota, pools: pools, reservedPoolIds: ["gpt-5.3-codex", "gpt-5.2"])

    XCTAssertEqual(layout.basePool?.id, "codex")
    XCTAssertEqual(layout.baseToggleId, "codex")
    XCTAssertEqual(layout.subheads.map(\.poolId), ["gpt-5.4", "gpt-5.3-codex", "gpt-5.2"])
    XCTAssertEqual(layout.subheads.map(\.label), ["gpt-5.4", "gpt-5.3-codex", "gpt-5.2"])
    XCTAssertEqual(layout.subheads.map { $0.pool?.id }, ["gpt-5.4", "gpt-5.3-codex", nil])
  }

  func testModelPairParts() {
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "claude-opus-4-7"), "opus-4-7")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "CLAUDE-Sonnet-4-6"),
      "Sonnet-4-6", "大文字小文字無視で接頭辞を除き、残りの大文字小文字は保つ")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "claude-"), "claude-",
      "除去後に空になる場合は原本を維持する")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "CLAUDE-"), "CLAUDE-")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "claude"), "claude",
      "ハイフン無しは除去しない")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .claude, model: "claude_opus"), "claude_opus")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(kind: .agy, model: "claude-sonnet-4-6"),
      "claude-sonnet-4-6", "別 CLI の接頭辞は除去しない")
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(
        kind: .claude, model: "\u{202E}claude-\u{0007}opus-4-7"),
      "opus-4-7", "制御文字・Bidi を無害化した後に接頭辞を除去する")
    XCTAssertNil(HarnessModelPairParts.displayModelName(kind: .claude, model: nil))
    XCTAssertNil(HarnessModelPairParts.displayModelName(kind: .claude, model: ""))
    XCTAssertNil(HarnessModelPairParts.displayModelName(kind: .claude, model: "  \u{202E}\n\t  "))
    XCTAssertEqual(
      HarnessModelPairParts.displayModelName(
        kind: .claude, model: "claude-1234567890", limit: 12),
      "12345")

    func plain(_ kind: HarnessAgentKind, _ model: String?, unset: String? = nil) -> String {
      HarnessModelPairParts.modelPair(kind: kind, model: model, unsetLabel: unset).plainText
    }
    XCTAssertEqual(plain(.claude, "claude-opus-4-7"), "opus-4-7 (claude)")
    XCTAssertEqual(plain(.codex, "gpt-5.4"), "gpt-5.4 (codex)")
    XCTAssertEqual(plain(.agy, "claude-sonnet-4-6"), "claude-sonnet-4-6 (agy)")
    XCTAssertEqual(plain(.claude, "claude-"), "claude- (claude)")
    XCTAssertEqual(plain(.agy, nil, unset: "既定"), "既定 (agy)")
    XCTAssertEqual(plain(.agy, nil), "agy")
    XCTAssertEqual(plain(.codex, "gpt\u{202E}-5"), "gpt-5 (codex)")
  }

  func testPopoverLayoutAnchorsToCardAndClampsInside() {
    let windowSize = CGSize(width: 920, height: 680)
    let card = CGRect(x: 90, y: 520, width: 740, height: 120)
    let trigger = CGRect(x: 110, y: 600, width: 120, height: 22)
    let model = HarnessPopoverLayout.compute(
      kind: .model, anchor: .init(card: card, trigger: trigger, placement: .above),
      windowSize: windowSize, topSafeInset: 40)
    XCTAssertEqual(model.x, trigger.minX)
    XCTAssertEqual(model.edgeY, card.minY - Theme.Layout.harnessPopoverCardGap)
    XCTAssertEqual(model.maxHeight, model.edgeY - 40)
    XCTAssertEqual(model.frameMinY, model.edgeY - model.maxHeight)

    let sessions = HarnessPopoverLayout.compute(
      kind: .sessions, anchor: .init(card: card, trigger: trigger, placement: .above),
      windowSize: windowSize, topSafeInset: 40)
    XCTAssertEqual(sessions.width, Theme.Layout.harnessPopoverSessionsWidth)
    XCTAssertEqual(sessions.x, trigger.minX)

    let farTrigger = CGRect(x: 800, y: 600, width: 30, height: 22)
    let clamped = HarnessPopoverLayout.compute(
      kind: .model, anchor: .init(card: card, trigger: farTrigger, placement: .above),
      windowSize: windowSize, topSafeInset: 40)
    XCTAssertLessThanOrEqual(
      clamped.x + clamped.width, card.maxX - Theme.Layout.harnessPopoverCardInset,
      "右寄りのトリガーでもカードの内側へ収める")

    let footer = CGRect(x: 96, y: 646, width: 728, height: 20)
    let usage = HarnessPopoverLayout.compute(
      kind: .usage, anchor: .init(card: card, trigger: footer, placement: .above),
      windowSize: windowSize, topSafeInset: 40)
    XCTAssertEqual(usage.x + usage.width, card.maxX - Theme.Layout.harnessPopoverUsageInset)
    XCTAssertEqual(usage.edgeY, footer.minY - Theme.Layout.harnessPopoverFooterGap)

    let centered = CGRect(x: 90, y: 280, width: 740, height: 120)
    let below = HarnessPopoverLayout.compute(
      kind: .model, anchor: .init(card: centered, trigger: nil, placement: .below),
      windowSize: windowSize, topSafeInset: 40)
    XCTAssertEqual(below.placement, .below)
    XCTAssertEqual(below.frameMinY, centered.maxY + Theme.Layout.harnessPopoverCardGap)
    XCTAssertEqual(
      below.maxHeight, windowSize.height - Theme.Layout.harnessPopoverWindowInset - below.frameMinY)
  }

  func testStashPopoverKeepsMinimumHeightByOverlappingCard() {
    let minHeight = Theme.Layout.harnessPopoverStashMinHeight
    let windowSize = CGSize(width: 920, height: 480)
    let compute = { (kind: HarnessPopoverAnchorKind, cardY: CGFloat) in
      let card = CGRect(x: 90, y: cardY, width: 740, height: 120)
      return HarnessPopoverLayout.compute(
        kind: kind, anchor: .init(card: card, trigger: nil, placement: .above),
        windowSize: windowSize, topSafeInset: 40)
    }
    let tight = compute(.stash, 120)
    XCTAssertEqual(tight.frameMinY, 40)
    XCTAssertEqual(tight.maxHeight, minHeight)
    XCTAssertEqual(
      compute(.model, 120).edgeY, 120 - Theme.Layout.harnessPopoverCardGap, "ほかの種別は重ねない")

    let roomy = compute(.stash, 320)
    XCTAssertEqual(roomy.edgeY, 320 - Theme.Layout.harnessPopoverCardGap)
    XCTAssertGreaterThan(roomy.maxHeight, minHeight)
  }

  func testPopoverLayoutStaysInsideNarrowWindowAndFallsBackToBottomCenter() {
    let inset = Theme.Layout.harnessPopoverWindowInset
    let narrow = CGSize(width: 260, height: 400)
    let card = CGRect(x: 24, y: 300, width: 212, height: 80)
    for (kind, trigger) in [
      (HarnessPopoverAnchorKind.model, CGRect(x: 150, y: 356, width: 60, height: 22)),
      (.sessions, CGRect(x: 150, y: 356, width: 60, height: 22)),
      (.usage, CGRect(x: 30, y: 386, width: 200, height: 20)),
    ] {
      let frame = HarnessPopoverLayout.compute(
        kind: kind, anchor: .init(card: card, trigger: trigger, placement: .above),
        windowSize: narrow, topSafeInset: 40)
      XCTAssertGreaterThanOrEqual(frame.x, inset, "\(kind) は窓の左端からはみ出さない")
      XCTAssertLessThanOrEqual(frame.x + frame.width, narrow.width - inset, "\(kind) は窓の右端からはみ出さない")
    }

    let windowSize = CGSize(width: 920, height: 680)
    let fallback = HarnessPopoverLayout.fallbackAnchor(windowSize: windowSize, placement: .above)
    XCTAssertEqual(fallback.card.midX, windowSize.width / 2)
    XCTAssertGreaterThan(fallback.card.minY, windowSize.height / 2, "仮置きのカードは下部に置く")
    XCTAssertLessThanOrEqual(fallback.card.maxY, windowSize.height)
    let frame = HarnessPopoverLayout.compute(
      kind: .model, anchor: fallback, windowSize: windowSize, topSafeInset: 40)
    XCTAssertGreaterThan(frame.maxHeight, 0)
    XCTAssertGreaterThanOrEqual(frame.frameMinY, 40)
    XCTAssertLessThanOrEqual(frame.edgeY, fallback.card.minY)
  }

  func testCommandMKeyEquivalent() throws {
    func event(_ chars: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 46) throws
      -> NSEvent
    {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: keyCode))
    }
    typealias Key = HarnessStreamKeyAction
    XCTAssertEqual(Key.keyEquivalent(for: try event("m", .command)), .toggleModelPalette)
    XCTAssertEqual(Key.keyEquivalent(for: try event("M", .command)), .toggleModelPalette)
    XCTAssertEqual(Key.keyEquivalent(for: try event("", .command)), .toggleModelPalette)
    XCTAssertNil(Key.keyEquivalent(for: try event("m", [.command, .shift])))
    XCTAssertNil(Key.keyEquivalent(for: try event("m", [.command, .option])))
    XCTAssertNil(Key.keyEquivalent(for: try event("k", .command, keyCode: 40)))
    XCTAssertNil(
      Key.keyEquivalent(for: try event(",", .command)), "仮想キー 46 が別の文字になる配列（AZERTY の `,`）では扱わない")
  }

  func testModelPopoverKeyActionHandlesCommandMAndCommandRWithoutLeakingToStream() throws {
    func event(_ chars: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 15) throws
      -> NSEvent
    {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: keyCode))
    }
    typealias PopoverKey = HarnessModelPopoverKeyAction
    XCTAssertEqual(PopoverKey.action(for: try event("m", .command, keyCode: 46)), .dismiss)
    XCTAssertEqual(PopoverKey.action(for: try event("M", .command, keyCode: 46)), .dismiss)
    XCTAssertEqual(PopoverKey.action(for: try event("", .command, keyCode: 46)), .dismiss)
    XCTAssertEqual(PopoverKey.action(for: try event("r", .command)), .fetchModels)
    XCTAssertEqual(PopoverKey.action(for: try event("R", .command)), .fetchModels)
    XCTAssertEqual(PopoverKey.action(for: try event("", .command)), .fetchModels)

    XCTAssertNil(PopoverKey.action(for: try event("r", [])))
    XCTAssertNil(PopoverKey.action(for: try event("r", [.command, .shift])))
    XCTAssertNil(PopoverKey.action(for: try event("r", [.command, .option])))
    XCTAssertNil(PopoverKey.action(for: try event("r", [.command, .control])))
    XCTAssertNil(
      PopoverKey.action(for: try event("p", .command)), "物理キー 15 が別文字に写像される配列では扱わない")
    XCTAssertNil(PopoverKey.action(for: try event("k", .command, keyCode: 40)))

    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: try event("r", .command)))
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: try event("R", .command)))
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: try event("", .command)))
  }

  func testParentHandoffDividerProjectionAndExpansion() throws {
    let model = DesignSceneFixtures.harnessHandoffStreamModel()
    let found: [(String, HarnessParentHandoffItem)] = model.displayedItems.compactMap {
      guard case .parentHandoff(let handoff) = $0.kind else { return nil }
      return ($0.id, handoff)
    }
    let (id, item) = try XCTUnwrap(found.first)
    XCTAssertEqual(found.count, 1)
    XCTAssertEqual(item.fromPair.plainText, "opus-4-7 (claude)")
    XCTAssertEqual(item.toPair.plainText, "gpt-5.4 (codex)")
    XCTAssertEqual(item.recentTurnCount, 6)
    XCTAssertEqual(item.changedFiles.count, 2)
    XCTAssertEqual(item.totalChangedFileCount, 5)
    XCTAssertEqual(item.resumableChildren.map(\.id), ["s2", "s3"])
    XCTAssertEqual(item.resumableChildren.map(\.canOpen), [true, false], "会話に居る子だけを開ける")

    XCTAssertFalse(model.isLogExpanded(id))
    model.toggleLogExpanded(id)
    XCTAssertTrue(model.isLogExpanded(id))
    model.toggleExpandAllLogs()
    model.toggleExpandAllLogs()
    XCTAssertFalse(model.isLogExpanded(id), "⌃O の全折りたたみで境界線も畳む")
  }

  func testTransientHandoffErrorBanner() throws {
    let model = DesignSceneFixtures.harnessUsageStreamModel()
    XCTAssertNil(model.transientHandoffBanner)
    model.presentTransientHandoffError("切替\u{202E}失敗\n詳細")
    let banner = try XCTUnwrap(model.transientHandoffBanner)
    XCTAssertEqual(banner.tone, .danger)
    XCTAssertEqual(banner.message, .raw("切替失敗 詳細"))
    XCTAssertNil(banner.primaryAction)
    XCTAssertEqual(banner.dismissAction, .dismissTransientError, "閉じる操作は右端 × のスロットに置く")
    model.clearTransientHandoffError()
    XCTAssertNil(model.transientHandoffBanner)
  }
}
