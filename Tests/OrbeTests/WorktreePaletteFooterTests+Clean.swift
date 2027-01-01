import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteFooterTests {
  func testCancelButtonStatesAndSeparationFromRetry() throws {
    for language in Language.allCases {
      let model = DesignSceneFixtures.worktreeCleanMultiFailureModel()
      let window = mountFooter(model, language: language)
      defer { window.contentView = nil }
      let stop = language == .ja ? "中断" : "Stop"
      let stopping = language == .ja ? "中断中…" : "Stopping…"
      let retry = language == .ja ? "失敗分を再試行" : "Retry the failures"
      let first = try XCTUnwrap(model.clean.failureTargetPath)
      model.retryClean()
      model.clean.markRunning(path: first)
      let states = model.clean.run?.states
      let cancel = try button(stop, key: "esc", in: window)
      let cancelFrame = cancel.frame
      XCTAssertTrue(cancel.performPress())
      XCTAssertEqual(model.clean.run?.states, states)
      XCTAssertEqual(model.clean.cancelState, .accepted)
      _ = try button(stopping, enabled: false, in: window)
      model.clean.markFinished(path: first, outcome: .succeeded(branch: nil, pruned: false))
      _ = try button(stopping, enabled: false, in: window)

      model.settleCleanRun()
      let retryButton = try button(retry, key: "↵", in: window)
      XCTAssertLessThan(retryButton.frame.maxX, cancelFrame.minX, "\(language) の中断と全件再試行")
      let last = try XCTUnwrap(model.clean.failureTargetPath)
      XCTAssertTrue(retryButton.performPress())
      model.clean.markRunning(path: last)
      _ = try button(stop, enabled: false, in: window)
    }
  }

  func testTargetsAndTabHintAppearInListAndCleanFailureOnly() throws {
    let list = DesignSceneFixtures.worktreePaletteModel()
    let failed = DesignSceneFixtures.worktreeCleanFailureModel()
    let selection = DesignSceneFixtures.worktreeCleanModel()
    let rail = DesignSceneFixtures.worktreeCleanRailModel()
    let deleting = DesignSceneFixtures.worktreeCleanDeletingModel()
    let unreadable = DesignSceneFixtures.worktreePaletteModel(from: .failed(.timedOut))
    for model in [list, failed, selection, rail, deleting, unreadable] {
      let window = mountFooter(model, language: .ja)
      defer { window.contentView = nil }
      let nodes = try accessibilityNodes(in: window)
      let visible = model === list || model === failed
      for target in model.targets {
        XCTAssertEqual(findButton(titled: target.name, in: nodes) != nil, visible, target.name)
      }
      let texts = try accessibilityStaticTexts(in: window)
      XCTAssertEqual(texts.contains("起動先:"), visible)
      XCTAssertEqual(texts.contains("⇥"), visible)
    }
  }

  func testRetryOfAnUnreadableRepositoryKeepsItsKeyInANarrowWindow() throws {
    for language in Language.allCases {
      let window = mountFooter(
        DesignSceneFixtures.worktreePaletteModel(from: .failed(.timedOut)), language: language)
      defer { window.contentView = nil }
      window.setContentSize(NSSize(width: 388, height: 40))
      _ = try button(language == .ja ? "再試行" : "Retry", key: "↵", in: window)
    }
  }

  func testDeletingFooterFitsNarrowWindowAndShowsBothNotesAtStandardWidth() throws {
    for language in Language.allCases {
      let model = DesignSceneFixtures.worktreeCleanDeletingModel()
      let window = mountFooter(model, language: language)
      defer { window.contentView = nil }
      let progress =
        language == .ja
        ? "2 / 4 件 · 実行済みは戻りません · 未選択の行は畳んで非表示"
        : "2 / 4 · Deletions cannot be undone · Unselected rows are collapsed"
      let nodes = try accessibilityNodes(in: window)
      let center = try XCTUnwrap(
        nodes.first {
          $0.role == .staticText && ($0.stringValue == progress || $0.title == progress)
        })
      XCTAssertGreaterThanOrEqual(center.frame.width, textWidth(progress, in: window) - 0.5)
      XCTAssertEqual(center.frame.minX, window.frame.minX + 14, accuracy: 0.5)
      window.setContentSize(NSSize(width: 388, height: 40))
      for state in [CleanCancelState.available, .accepted, .unavailable] {
        if state == .accepted { model.clean.cancelRun() }
        if state == .unavailable {
          model.clean.endRun()
          let request = try XCTUnwrap(model.clean.requests().first)
          model.clean.beginRun([request])
          model.clean.markRunning(path: request.path)
        }
        XCTAssertEqual(model.clean.cancelState, state)
        let size = footerSize(
          model, width: 388, language: language, displayScale: window.backingScaleFactor)
        XCTAssertEqual(size.width, 388, accuracy: 0.5)
        XCTAssertEqual(size.height, 33, accuracy: 0.01)
        let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
        XCTAssertEqual(buttons.count, 1)
        let cancel = try XCTUnwrap(buttons.first)
        XCTAssertEqual(cancel.frame.maxX, window.frame.maxX - 14, accuracy: 0.5)
      }
    }
  }

  func testDeleteAndRetryDropKeyBeforeCollapsingTheFullLabel() throws {
    for language in Language.allCases {
      let selection = DesignSceneFixtures.worktreePaletteModel()
      selection.classification = WorktreeCleanClassifier.classify(
        (1...12).map { index in
          WorktreeCleanFacts(
            path: "/wt/\(index)", branch: "feat/\(index)", track: .gone, openPR: .none,
            status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
            unreferencedCommits: 0)
        })
      selection.selectCategory(.clean)
      let delete =
        language == .ja ? "worktree 12 件とローカルブランチ 12 件を削除" : "Delete 12 worktrees (+12 branches)"
      try assertActionWidths(selection, language: language, label: delete, key: "⌘↵")
      try assertActionWidths(
        DesignSceneFixtures.worktreeCleanFailureModel(), language: language,
        label: language == .ja ? "失敗分を再試行" : "Retry the failures", key: "↵")
    }
  }

  func testCheckingSafeRowAndMovingToRailPreserveDeleteButton() throws {
    for language in Language.allCases {
      let model = DesignSceneFixtures.worktreeCleanEmptyModel()
      let window = mountFooter(model, language: language)
      defer { window.contentView = nil }
      let row = try XCTUnwrap(
        model.clean.rows.first { $0.group == .safe && $0.deletesBranchImplicitly })
      let empty = language == .ja ? "worktree 0 件を削除" : "Delete 0 worktrees"
      let selected =
        language == .ja ? "worktree 1 件とローカルブランチ 1 件を削除" : "Delete 1 worktree (+1 branch)"
      for width: CGFloat in [568, 388] {
        window.setContentSize(NSSize(width: width, height: 40))
        _ = try button(empty, enabled: false, in: window)
        model.clean.toggle(at: row.id)
        _ = try button(selected, key: "⌘↵", in: window)
        model.focusRail()
        _ = try button(selected, in: window)
        model.focusList()
        _ = try button(selected, key: "⌘↵", in: window)
        model.clean.toggle(at: row.id)
        _ = try button(empty, enabled: false, in: window)
      }
    }
  }

  func testVeryNarrowFooterCollapsesDeleteButtonWhenBranchCountIsAdded() throws {
    let model = DesignSceneFixtures.worktreeCleanEmptyModel()
    let window = mountFooter(model, language: .ja)
    defer { window.contentView = nil }
    window.setContentSize(NSSize(width: 268, height: 40))
    let row = try XCTUnwrap(
      model.clean.rows.first { $0.group == .safe && $0.deletesBranchImplicitly })
    _ = try button("worktree 0 件を削除", enabled: false, in: window)

    model.clean.toggle(at: row.id)
    XCTAssertEqual(model.clean.selectedCount, 1)
    XCTAssertEqual(model.clean.branchDeleteCount, 1)
    XCTAssertFalse(try accessibilityNodes(in: window).contains { $0.role == .button })
    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertEqual(Set(texts), ["space 選択", "esc", "閉じる"])

    model.clean.toggle(at: row.id)
    _ = try button("worktree 0 件を削除", enabled: false, in: window)
  }

  private func assertActionWidths(
    _ model: WorktreePaletteModel, language: Language, label: String, key: String
  ) throws {
    let window = mountFooter(model, language: language)
    defer { window.contentView = nil }
    let selecting = model.clean.phase == .selecting
    let scale = window.backingScaleFactor
    let minimum = footerSize(model, width: 1, language: language, displayScale: scale).width
    let labelWidth = textWidth(label, in: window) + 16
    let threshold = minimum + 10 + labelWidth
    let wide: CGFloat = selecting ? 388 : 768
    window.setContentSize(NSSize(width: wide, height: 40))
    let keyed = try button(label, key: key, in: window)
    XCTAssertEqual(keyed.frame.width, labelWidth + textWidth(key, in: window) + 4, accuracy: 1)
    XCTAssertEqual(
      footerSize(model, width: wide, language: language, displayScale: scale).width, wide,
      accuracy: 0.5)

    window.setContentSize(NSSize(width: threshold + 3, height: 40))
    let compact = try button(label, in: window)
    XCTAssertEqual(compact.frame.width, labelWidth, accuracy: 0.5)
    if selecting {
      model.focusRail()
      _ = try button(label, in: window)
      model.focusList()
      _ = try button(label, in: window)
    }
    for width in [threshold - 2, minimum + 60] {
      window.setContentSize(NSSize(width: width, height: 40))
      let count = selecting ? 0 : model.targets.count
      let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
      XCTAssertEqual(buttons.count, count, "全文が収まらない幅ではボタンを枠ごと畳む")
      XCTAssertEqual(
        footerSize(model, width: width, language: language, displayScale: scale).height, 33,
        accuracy: 0.01)
      if selecting {
        model.focusRail()
        XCTAssertFalse(try accessibilityNodes(in: window).contains { $0.role == .button })
        model.focusList()
      }
    }
  }

  private func mountFooter(_ model: WorktreePaletteModel, language: Language) -> NSWindow {
    enableSwiftUIAccessibility()
    model.targets.insert(.agent(.harness), at: model.targets.count - 1)
    XCTAssertEqual(model.targets.count, 5)
    let window = NSWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 768, height: 40)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let footer = WorktreePaletteFooter(model: model)
      .environment(\.localization, LocalizationStore(language: language))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    let host = NSHostingView(rootView: footer)
    host.sizingOptions = []
    window.contentView = host
    placeOffscreen(window)
    return window
  }

  private func textWidth(_ text: String, in window: NSWindow) -> CGFloat {
    let label = Text(text).font(Font.theme.meta).fixedSize()
      .environment(\.displayScale, window.backingScaleFactor)
    return NSHostingView(rootView: label).fittingSize.width
  }

  private func button(
    _ label: String, key: String? = nil, enabled: Bool = true, in window: NSWindow
  ) throws -> AXNode {
    let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
    let node = try XCTUnwrap(
      buttons.first { buttonText($0).contains(label) },
      "「\(label)」を含むボタン。表示中のボタンは \(buttons.map(buttonText))")
    let text = buttonText(node)
    if let key {
      XCTAssertTrue(text.contains(key), text)
    } else {
      XCTAssertFalse(text.contains("esc") || text.contains("↵"), text)
      XCTAssertTrue([node.label, node.title].contains(label), text)
    }
    let getter = try XCTUnwrap(
      ["isAccessibilityEnabled", "accessibilityEnabled"].first {
        node.raw.responds(to: NSSelectorFromString($0))
      })
    XCTAssertEqual(node.raw.value(forKey: getter) as? Bool, enabled, text)
    XCTAssertGreaterThan(node.frame.width, 0)
    return node
  }

  private func buttonText(_ node: AXNode) -> String {
    [node.label, node.title].compactMap { $0 }.joined(separator: " ")
  }
}
