import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testComposerCardViewAppKitIntegrationHistoryCompletionUndoIMEAndSixLineCap() throws {
    let sharedSkill = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "shared"), source: .user,
      directoryPath: "/s", description: "shared",
      body: "", overridesUser: false)
    let actions = HarnessStreamActions(
      loadInputHistory: { _ in ["hist-latest", "hist-older"] },
      loadTrustedSkills: { _ in [sharedSkill] }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: stream.composer, inquiryDock: stream.inquiryDock, stream: stream
      )
      .frame(width: 640)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    window.contentView = hosting
    window.onFirstResponderChange = { [weak stream] responder in
      MainActor.assumeIsolated { stream?.syncFirstResponder(responder) }
    }
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout, "実 HarnessComposerTextField がマウントされる")
    let textView = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(textView)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    textView.moveUp(nil)
    flush(window)
    XCTAssertEqual(stream.composer.draft, "hist-latest")
    XCTAssertEqual(textView.string, "hist-latest")
    XCTAssertEqual(stream.composer.historyIndex, 0, "isSyncing 再入抑止で履歴モードを維持する")
    XCTAssertFalse(textView.undoManager?.canUndo ?? true, "履歴復元は discardUndo: true")
    textView.moveDown(nil)
    flush(window)
    XCTAssertEqual(textView.string, "")

    verifyMountedCompletionUndoIMEAndSixLineCap(
      stream: stream, textView: textView, hosting: hosting, window: window)
  }

  func testNarrowingSlashCandidatesAfterScrollingShowsAndAcceptsTheFirstMatch() throws {
    enableSwiftUIAccessibility()
    let commands = (0..<60).map { HarnessACPAvailableCommand(name: "task-\($0)", description: "") }
    let stream = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [], hasRunningTurn: false,
      actions: HarnessStreamActions(loadCLICommands: { _, _ in commands }))
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer
    composer.updateDraftFromUser("/")
    pumpMain(until: { composer.slashCandidates.count >= commands.count })

    let height = Theme.Layout.harnessSlashRowHeight * 4
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: height),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let host = NSHostingView(rootView: HarnessSlashPopupView(model: composer, maxHeight: height))
    window.contentView = host
    flush(window)
    let scroll = try XCTUnwrap(scrollView(in: host))
    let top = scroll.documentVisibleRect.minY
    composer.moveSlashSelection(delta: -1)
    pumpMain(until: { scroll.documentVisibleRect.minY > top + height })

    composer.updateDraftFromUser("/task-1")
    pumpMain(until: { scroll.documentVisibleRect.minY == top })
    XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).bounds.height, height)
    func visibleCandidates() throws -> [AXNode] {
      let nodes = try accessibilityNodes(in: window)
      let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
      return nodes.filter { node in
        let center = NSPoint(x: viewport.midX, y: node.frame.midY)
        return node.role == .button && node.frame.contains(center) && viewport.contains(center)
      }
    }
    let first = try XCTUnwrap(visibleCandidates().max { $0.frame.maxY < $1.frame.maxY })
    XCTAssertTrue(first.performPress())
    XCTAssertEqual(composer.draft, "/task-1 ")
    XCTAssertTrue(try visibleCandidates().isEmpty)
  }

  func testSlashEscAsyncNoResurrectExplicitAnchorHistorySuppressionAndFocusReload() {
    verifyEscAsyncNoResurrect()
    verifySameQueryAsyncExplicitAndImplicitSelection()
    verifyHistorySlashSuppressionAndFocusBlurReload()
  }

  private func verifyMountedCompletionUndoIMEAndSixLineCap(
    stream: HarnessStreamModel,
    textView: MessageTextView,
    hosting: NSHostingView<some View>,
    window: OrbeWindowFake
  ) {
    textView.insertText("/sh", replacementRange: NSRange(location: 0, length: 0))
    pumpMain(
      until: { stream.composer.slashCandidates.first?.name == "shared" },
      timeout: Support.timeout)
    textView.onCommit?()
    flush(window)
    XCTAssertEqual(stream.composer.draft, "/shared ")
    XCTAssertEqual(textView.string, "/shared ")
    XCTAssertTrue(textView.undoManager?.canUndo == true, "補完確定は discardUndo: false で Undo 可能")
    textView.undoManager?.undo()
    flush(window)
    XCTAssertEqual(textView.string, "/sh", "undo() で補完確定前の入力へ戻せる")

    textView.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(stream.composer.isComposing)
    XCTAssertFalse(stream.composer.isSlashPopupOpen)
    textView.unmarkText()
    XCTAssertFalse(stream.composer.isComposing)

    XCTAssertTrue(textView.undoManager?.canUndo == true)
    stream.composer.loadPersistedDraft("復元した文")
    flush(window)
    XCTAssertEqual(textView.string, "復元した文")
    XCTAssertFalse(textView.undoManager?.canUndo ?? true)
    let h1 = hosting.fittingSize.height
    stream.composer.replaceDraftProgrammatically(
      (1...6).map { "L\($0)" }.joined(separator: "\n"), discardUndo: true)
    flush(window)
    let h6 = hosting.fittingSize.height
    stream.composer.replaceDraftProgrammatically(
      (1...10).map { "L\($0)" }.joined(separator: "\n"), discardUndo: true)
    flush(window)
    let h10 = hosting.fittingSize.height
    XCTAssertGreaterThan(h6, h1, "複数行入力で入力欄が伸長する")
    XCTAssertEqual(h10, h6, accuracy: 0.5, "maxLines: 6 を超える行数では高さが頭打ちになる")
  }

  private func verifyEscAsyncNoResurrect() {
    let escGate = AsyncGate()
    defer { escGate.release() }
    var started = false
    var finished = false
    let deploy = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "deploy"), source: .user,
      directoryPath: "/d", description: "deploy",
      body: "", overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      started = true
      _ = await escGate.wait(resumeOnCancel: false)
      finished = true
      return [deploy]
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.updateDraftFromUser("/d")
    pumpMain(until: { started })
    composer.dismissSlashPopup()
    XCTAssertFalse(composer.isSlashPopupOpen)
    escGate.release()
    pumpMain(until: { finished })
    nextTurn()
    XCTAssertFalse(composer.isSlashPopupOpen, "Esc 後の非同期完了で同一トークンの補完を復活させない")
  }

  func testLiveCandidatesPlaceTheListOfTheConnectedCLIAfterOrbeSkills() throws {
    let list = { (names: [String]) in
      "[" + names.map { #"{"name":"\#($0)","description":""}"# }.joined(separator: ",") + "]"
    }
    let gate = AsyncGate()
    defer { gate.release() }
    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      _ = await gate.wait(resumeOnCancel: false)
      return [
        HarnessExtensionRuntimeSkill(
          name: .init(plugin: nil, localName: "deploy"), source: .user, directoryPath: "/d",
          description: "deploy", body: "", overridesUser: false)
      ]
    })
    let live = try makeLiveStream(
      actions: actions, kind: .codex,
      launcher: Support.fakeLauncher(
        defaultArgs: ["--commands-json", list(["compact", "deploy", "model", "$pdf"])]))
    let composer = live.stream.composer
    defer {
      live.stream.cancelBackgroundWork()
      live.body.detachForClose()
      Support.shutdown(live.hub)
    }
    live.stream.focusCoordinator.setSimulatedFocus(.composer)
    pumpMain(
      until: { !live.hub.rootSession.cliCommands.isEmpty }, timeout: Support.timeout, "一覧が届く")

    composer.updateDraftFromUser("/")
    XCTAssertEqual(
      composer.slashCandidates.map(\.name), ["model"], "同じ名前の Orbe スキルがあるか分かるまで、CLI のコマンドを出さない")
    gate.release()
    pumpMain(until: { composer.slashCandidates.count > 2 }, timeout: Support.timeout)
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model", "deploy", "compact", "pdf"])
    XCTAssertEqual(
      composer.slashCandidates.suffix(3).map(\.kind),
      [.skill(source: .user, overridesUser: false), .cliCommand(.codex), .cliCommand(.codex)])

    composer.moveSlashSelection(delta: -1)
    live.hub.submitHuman(
      "!commands-update " + list(["review", "compact", "$pdf"]) + "\n!hang")
    pumpMain(
      until: { composer.slashCandidates.contains { $0.name == "review" } },
      timeout: Support.timeout, "開いたままの候補に、送り直された一覧が出る")
    XCTAssertEqual(
      composer.slashCandidates.map(\.name), ["model", "deploy", "review", "compact", "pdf"])

    composer.completeSlashSelection(via: .enter)
    XCTAssertEqual(composer.draft, "/pdf ", "一覧が届いても、選んだ項目を選んだままにする")
  }

  func testHiddenCLICommandIsOfferedFirstOnlyWhenItsFullNameIsTyped() {
    let commands = ["update-config", "config-helper", "config", "usage", "model"].map {
      HarnessACPAvailableCommand(name: $0, description: "")
    }
    let usageSkill = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "usage"), source: .user, directoryPath: "/u",
      description: "", body: "", overridesUser: false)
    let stream = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [], hasRunningTurn: false,
      actions: HarnessStreamActions(
        loadCLICommands: { _, _ in commands }, loadTrustedSkills: { _ in [usageSkill] }))
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer
    func offered(_ draft: String) -> [String] {
      composer.updateDraftFromUser(draft)
      return composer.slashCandidates.map(\.name)
    }
    composer.updateDraftFromUser("/")
    pumpMain(until: { composer.slashCandidates.count > 1 }, timeout: Support.timeout)

    XCTAssertEqual(offered("/"), ["model", "usage", "update-config", "config-helper"])
    XCTAssertEqual(offered("/confi"), ["config-helper", "update-config"])
    XCTAssertEqual(offered("/plugin"), [], "一覧に無いコマンドは、名前を最後まで打っても候補に足さない")
    for name in ["usage", "model"] {
      XCTAssertEqual(offered("/\(name)"), [name])
      XCTAssertNotEqual(
        composer.slashCandidates.first?.kind, .cliCommand(.claude), "\(name) は、候補に Orbe のものだけを出す")
    }
    XCTAssertEqual(offered("/config"), ["config", "config-helper", "update-config"])

    stream.handleComposerCommit()
    XCTAssertEqual(composer.draft, "/config ")
  }

  private func verifySameQueryAsyncExplicitAndImplicitSelection() {
    let explicitGate = AsyncGate()
    let implicitGate = AsyncGate()
    defer {
      explicitGate.release()
      implicitGate.release()
    }
    var callCount = 0
    let deploy = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "deploy"), source: .user,
      directoryPath: "/d", description: "deploy",
      body: "", overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      callCount += 1
      let gate = callCount == 1 ? explicitGate : implicitGate
      _ = await gate.wait(resumeOnCancel: false)
      return [deploy]
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.updateDraftFromUser("/d")
    pumpMain(until: { callCount == 1 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model"])
    composer.moveSlashSelection(delta: 1)
    explicitGate.release()
    pumpMain(until: { composer.slashCandidates.count == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(
      composer.slashSelectedIndex, 1,
      "同一クエリの非同期到着時は明示選択済みの model 錨を維持する")

    composer.updateDraftFromUser("plain")
    composer.updateDraftFromUser("/d")
    pumpMain(until: { callCount == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model"])
    implicitGate.release()
    pumpMain(until: { composer.slashCandidates.count == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(
      composer.slashSelectedIndex, 0,
      "未操作のまま同一クエリへ非同期スキルが先頭到着したときは index 0（deploy）を選ぶ")

    composer.updateDraftFromUser("/")
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model", "deploy"])
    XCTAssertEqual(composer.slashSelectedIndex, 0)
    composer.updateDraftFromUser("/d")
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(composer.slashSelectedIndex, 0, "クエリ変化時は先頭一致 deploy へリセットする")
  }

  private func verifyHistorySlashSuppressionAndFocusBlurReload() {
    var availableSkills = [
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "alpha"), source: .user,
        directoryPath: "/a", description: "a",
        body: "", overridesUser: false)
    ]
    var loadCount = 0
    let actions = HarnessStreamActions(
      loadInputHistory: { _ in ["/model", "older-plain"] },
      loadTrustedSkills: { _ in
        loadCount += 1
        return availableSkills
      }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "/model")
    XCTAssertEqual(composer.historyIndex, 0)
    XCTAssertFalse(composer.isSlashPopupOpen, "履歴ブラウズ中は `/` 補完を抑止する")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "older-plain")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "/model")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "")

    composer.updateDraftFromUser("/")
    pumpMain(until: { composer.slashCandidates.contains { $0.name == "alpha" } })
    let loadsBeforeBlur = loadCount
    stream.focusCoordinator.setSimulatedFocus(.none)
    XCTAssertFalse(composer.isSlashPopupOpen, "フォーカス離脱で補完ポップアップを閉じる")
    availableSkills.append(
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "beta"), source: .user,
        directoryPath: "/b", description: "b",
        body: "", overridesUser: false))
    stream.focusCoordinator.setSimulatedFocus(.composer)
    pumpMain(until: {
      loadCount > loadsBeforeBlur && composer.slashCandidates.contains { $0.name == "beta" }
    })
    XCTAssertTrue(composer.slashCandidates.contains { $0.name == "beta" }, "フォーカス復帰で最新スキルを再読込")
  }
}
