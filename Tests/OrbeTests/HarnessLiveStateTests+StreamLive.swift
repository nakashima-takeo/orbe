import Foundation
import Observation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `HarnessHub` + `HarnessTabBody` + `HarnessStreamModel` 結合で、
/// 非表示子の無変化チャンクや親表示へ影響しないツール切替での不要再評価抑止と、表示中セッションの思考抜粋 1 行目追随を守る。
extension HarnessLiveStateTests {
  /// 実 `HarnessHub` + `HarnessTabBody` + `HarnessStreamModel` 結合で、非表示子の無変化チャンクや
  /// 親画面の表示に影響しないツール切替ではすべての公開プロパティへ更新通知が発火せず、
  /// 進捗のみ内部保持して `inspectSession` 切替時に最新ツールへ即追随することを守る。
  func testStreamModelSuppressesHiddenChildToolUpdatesUntilInspectSwitch() throws {
    let dir = TestScratch.caseDir
    let gateOut = dir.appendingPathComponent("stream-child-out").path
    let gateTool2 = dir.appendingPathComponent("stream-child-tool2").path
    let gateDone = dir.appendingPathComponent("stream-child-done").path
    let script = try makeChildToolGateScript(
      named: "stream_child.py", gateOut: gateOut, gateTool2: gateTool2, gateDone: gateDone)
    let registry = HarnessHubRegistry()
    defer {
      for path in [gateOut, gateTool2, gateDone] {
        FileManager.default.createFile(atPath: path, contents: Data())
      }
      Support.shutdownAll(registry)
    }

    let hub = try openHubWithScriptedChild(registry: registry, childScript: script)
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: dir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)

    hub.submitHuman(try Support.toolLine("Agent", ["role": "scripted", "prompt": "GO"]))
    pumpMain(
      until: {
        if case .waitingChildren(let children, _) = stream.liveActivity.mode {
          return children.first?.id == "s2"
            && stream.liveProgressById["s2"]?.tool
              == HarnessLiveToolDetail(verb: "Bash", summary: "swift build")
        }
        return false
      },
      "親閲覧中に非表示子 s2 の子待ち表示とツール 1 の内部進捗が同期する")

    verifyHiddenChildObservationIsolation(
      hub: hub, stream: stream, gateOut: gateOut, gateTool2: gateTool2, gateDone: gateDone)
  }

  /// 表示中セッションの思考中は 1 行目の更新だけ `liveActivity` へ追随し、2 行目以降の思考チャンクでは
  /// 表示列（`displayedItems`）も `liveActivity` も再評価・通知されないことを守る。
  func testStreamModelDisplayedSessionThoughtExcerptUpdatesFirstLineOnly() throws {
    let dir = TestScratch.caseDir
    let gateLine1 = dir.appendingPathComponent("thought-line1").path
    let gateLine2 = dir.appendingPathComponent("thought-line2").path
    let gateDone = dir.appendingPathComponent("thought-done").path
    let script = try makeRootThoughtGateScript(
      named: "root_thought.py", gateLine1: gateLine1, gateLine2: gateLine2, gateDone: gateDone)
    let registry = HarnessHubRegistry()
    defer {
      for path in [gateLine1, gateLine2, gateDone] {
        FileManager.default.createFile(atPath: path, contents: Data())
      }
      Support.shutdownAll(registry)
    }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(launcher: { _ in
          HarnessAdapterCommand(
            executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
        }))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: dir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)

    hub.submitHuman("THINK")
    verifyThoughtExcerptFirstLineAndSecondLineIsolation(
      hub: hub, stream: stream, gateLine1: gateLine1, gateLine2: gateLine2, gateDone: gateDone)
  }

  private func verifyThoughtExcerptFirstLineAndSecondLineIsolation(
    hub: HarnessHub,
    stream: HarnessStreamModel,
    gateLine1: String,
    gateLine2: String,
    gateDone: String
  ) {
    pumpMain(
      until: {
        if case .active(phase: .thinking, _, let excerpt, _) = stream.liveActivity.mode {
          return excerpt == "設計を"
        }
        return false
      },
      "1 チャンク目の思考抜粋が反映される")

    FileManager.default.createFile(atPath: gateLine1, contents: Data())
    pumpMain(
      until: {
        if case .active(phase: .thinking, _, let excerpt, _) = stream.liveActivity.mode {
          return excerpt == "設計を確認"
        }
        return false
      },
      "1 行目の追記が思考抜粋へ反映される")

    // 2 行目の思考チャンクではハブの pending へ追記されるが、表示列（displayedItems）も liveActivity も再描画しない。
    let liveChanged = trackObservation { _ = stream.liveActivity }
    let displayedChanged = trackObservation { _ = stream.displayedItems }
    FileManager.default.createFile(atPath: gateLine2, contents: Data())
    pumpMain(
      until: {
        hub.pendingEntries(forSession: "s1").contains {
          if case .thought(let text) = $0 { return text.contains("\n") }
          return false
        }
      },
      "2 行目の思考チャンクがハブの pending へ届く")
    XCTAssertFalse(displayedChanged.get(), "進行中思考の 2 行目チャンクで displayedItems を再評価しない")
    XCTAssertFalse(liveChanged.get(), "2 行目以降の思考継続チャンクでは liveActivity へ再代入しない")

    FileManager.default.createFile(atPath: gateDone, contents: Data())
    Support.waitForOutcomes(in: hub, atLeast: 1)
  }

  // MARK: - Helpers

  private func verifyHiddenChildObservationIsolation(
    hub: HarnessHub,
    stream: HarnessStreamModel,
    gateOut: String,
    gateTool2: String,
    gateDone: String
  ) {
    // 1. 無変化チャンク（端末出力追記）: s2 の出力到達後でも 3 プロパティすべてに変更通知が起きない。
    let outLive = trackObservation { _ = stream.liveActivity }
    let outItems = trackObservation { _ = stream.displayedItems }
    let outSessions = trackObservation { _ = stream.sessions }
    FileManager.default.createFile(atPath: gateOut, contents: Data())
    pumpMain(
      until: {
        hub.pendingEntries(forSession: "s2").contains {
          if case .tool(let entry) = $0 { return entry.output.contains("chunk-2") }
          return false
        }
      },
      "非表示子 s2 の端末出力チャンクがハブへ届く")
    XCTAssertFalse(outLive.get(), "無変化チャンクで liveActivity に更新通知が出ない")
    XCTAssertFalse(outItems.get(), "非表示子の無変化チャンクで親の表示列に触れない")
    XCTAssertFalse(outSessions.get(), "無変化チャンクで sessions を再代入しない")

    // 2. ツール切替: 親閲覧中の表示は変わらないため liveActivity を含む全公開プロパティへ通知せず内部進捗だけ更新する。
    let swapLive = trackObservation { _ = stream.liveActivity }
    let swapItems = trackObservation { _ = stream.displayedItems }
    let swapSessions = trackObservation { _ = stream.sessions }
    let swapCoarse = trackObservation {
      _ = stream.showsComposerLiveStatus
      _ = stream.isDisplayedStreaming
    }
    FileManager.default.createFile(atPath: gateTool2, contents: Data())
    pumpMain(
      until: {
        stream.liveProgressById["s2"]?.tool
          == HarnessLiveToolDetail(verb: "Read", summary: "README.md")
      },
      "非表示子 s2 のツール切替が liveProgressById へ反映される")
    XCTAssertFalse(swapLive.get(), "親画面の表記が変わらない非表示子ツール切替では liveActivity を再評価しない")
    XCTAssertFalse(swapItems.get(), "非表示子のツール切替で親の表示列に触れない")
    XCTAssertFalse(swapSessions.get(), "非表示子のツール切替で sessions を再代入しない")
    XCTAssertFalse(swapCoarse.get(), "詳細だけの更新ではコンポーザー上段進行中行・生成中キャレットの粗い真偽へ通知しない")

    // 3. 表示中セッションを s2 へ切り替えると .active へ即追随し、親復帰→完了で .hidden になる。
    stream.inspectSession("s2")
    if case .active(let phase, let tool, _, _) = stream.liveActivity.mode {
      XCTAssertEqual(phase, .runningTool)
      XCTAssertEqual(tool, HarnessLiveToolDetail(verb: "Read", summary: "README.md"))
    } else {
      XCTFail("s2 閲覧切替時は .active(.runningTool) になる")
    }
    stream.inspectSession(nil)
    XCTAssertEqual(stream.activeDisplayedSessionId, "s1")
    XCTAssertTrue(stream.liveActivity.showsInline)

    let finishLive = trackObservation { _ = stream.liveActivity }
    FileManager.default.createFile(atPath: gateDone, contents: Data())
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertTrue(
      finishLive.get(),
      "対照: 親画面の進行中表示が実際に変化する子完了遷移では liveActivity へ Observation 通知が発火する")
    XCTAssertEqual(stream.liveActivity.displayedPhase, .completed)
    XCTAssertEqual(stream.liveActivity.mode, .hidden)
    XCTAssertFalse(stream.liveActivity.showsInline, "ライブ表示が消えればストリーム末尾進行中行も畳む")
    XCTAssertFalse(stream.showsComposerLiveStatus)
  }

  private func trackObservation(_ access: () -> Void) -> LockedBox<Bool> {
    let changed = LockedBox<Bool>(false)
    withObservationTracking(access) {
      changed.set(true)
    }
    return changed
  }
}
