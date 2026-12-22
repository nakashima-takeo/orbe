import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 表示不可区画や未用意区画への見せる頼みが失敗したときのキーの行き先の復帰と、なめらかな送り中の自動選定抑止。
extension EditorDiffListPullRequestTests {
  /// 未用意区画への置けないスレッド reveal 失敗で、非同期の面確定後の `settlePlacing()` 経由で宛先面へ `keySurface`・
  /// `keySection`・本文主が移り、`revealing` が解消される。見えていなかった宛先の区画の頭へ送る。
  func testUnpreparedSectionRevealFailureSettlesKeySurfaceViaSettlePlacing() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
          && !stack.visibleSections.contains(AnyHashable(readme))
      }, "前提: 先頭側の StateHooks.swift が用意済みで、README.md は見えていない")
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface)
    stack.keySurface = hooksSurface
    XCTAssertEqual(list.keySection, hooks, "前提: 元区画 StateHooks.swift がキー行き先")

    // README.md を畳んで未用意（prepared[readme] == nil）にする。
    list.setCollapsed(true, of: readme)
    XCTAssertNil(list.diff(of: readme), "前提: README.md は未用意")
    XCTAssertFalse(
      stack.visibleSections.contains(AnyHashable(readme)), "前提: 畳んでも README.md は見えていない")

    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        stack.place.flush()
        return !stack.isGliding && self.list.revealing == nil
          && self.list.diff(of: readme)?.content == .ready
          && self.list.diff(of: readme)?.comments?.isSettled == true
      }, "未用意区画 README.md の非同期解決・settlePlacing() 経由の失敗通知と着地が完了する")

    let readmeSurface = try XCTUnwrap(list.diff(of: readme)?.newSurface)
    XCTAssertTrue(
      stack.keySurface === readmeSurface,
      "settlePlacing() 経由の失敗着地で keySurface が宛先区画の新しい側の面へ移る")
    XCTAssertTrue(stack.visibleSections.contains(AnyHashable(readme)), "宛先区画の頭へ送る")
    XCTAssertEqual(list.keySection, readme)
    XCTAssertTrue(stack.isBodyPrimary)
    XCTAssertNil(list.revealing)
  }

  /// `reduceMotion == false` で 1 画面以内の元区画から表示不可区画へ `.editorSmooth` 失敗着地するとき、送り中は元区画を
  /// 拾わず `keySurface`/`keySection` を空に保ち、着地後に着地先の先頭面区画へ揃う。
  func testRevealDidFailOnUnavailableSectionClearsPreviousKeySurfaceAndSection() throws {
    let emit = try key("src/agent/EmitBuffer.swift")
    let registry = try key("src/agent/HookRegistry.swift")
    let hooks = try key("src/agent/StateHooks.swift")
    let stack = try prepareBinarySections(["src/agent/HookRegistry.swift"])

    stack.scroll(toSection: AnyHashable(emit), motion: .instant)
    stack.place.flush()
    pumpMain(
      until: {
        self.list.diff(of: emit)?.content == .ready
          && self.list.diff(of: hooks)?.content == .ready
      }, "前提: EmitBuffer.swift と StateHooks.swift が用意済み")
    let emitSurface = try XCTUnwrap(list.diff(of: emit)?.newSurface)
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface)
    let emitIndex = try XCTUnwrap(stack.index(of: AnyHashable(emit)))
    let registryIndex = try XCTUnwrap(stack.index(of: AnyHashable(registry)))
    XCTAssertLessThan(
      stack.geometry.top(registryIndex) - stack.geometry.top(emitIndex),
      Double(stack.place.view.bounds.height),
      "前提: 元区画と表示不可区画の距離が 1 画面以内")
    stack.keySurface = emitSurface

    startUnavailableRevealFail(in: registry, thread: "T_gone", comment: "C_gone", stack: stack)
    XCTAssertTrue(stack.isGliding, "前提: reduceMotion == false でなめらかな送りが進行中")
    XCTAssertTrue(stack.visibleSections.contains(AnyHashable(emit)), "前提: 送り開始直後は元区画が見えている")
    XCTAssertNil(stack.keySurface, "送り中は 1 画面以内の元区画を誤って拾わず nil を保つ")
    XCTAssertNil(list.keySection)

    pumpMain(
      until: {
        stack.place.flush()
        return !stack.isGliding
      }, "なめらかな送りが着地する")
    XCTAssertFalse(stack.visibleSections.contains(AnyHashable(emit)), "前提: 着地後は元区画が画面外")
    XCTAssertTrue(stack.keySurface === hooksSurface, "着地後に着地先の先頭面区画へ揃う")
    XCTAssertEqual(list.keySection, hooks)
  }

  /// 着地先に見えている区画に面を持てるものが無ければ行き先無しのままになり、`.instant` の表示不可区画失敗でも画面外の
  /// 元区画は残らない。
  func testUnavailableRevealFailLeavesKeyNilWhenNoFaceVisibleAndClearsOnInstant() throws {
    let docs = try key("docs/spec/hooks.md")
    let emit = try key("src/agent/EmitBuffer.swift")
    let registry = try key("src/agent/HookRegistry.swift")
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try prepareBinarySections(["README.md"])

    for key in [docs, emit, registry, hooks] { list.setCollapsed(true, of: key) }
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        stack.place.flush()
        return !stack.isGliding && self.list.revealing == nil
          && self.list.stack.visibleSections.contains(AnyHashable(readme))
      }, "面を持てる区画が無い着地先へ着地する")
    XCTAssertNil(stack.keySurface, "着地先に面を持てる区画が無ければ keySurface は nil のまま")
    XCTAssertNil(list.keySection)

    for key in [docs, emit, registry, hooks] { list.setCollapsed(false, of: key) }
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    pumpMain(
      until: {
        self.list.diff(of: docs)?.content == .ready
          && self.list.diff(of: emit)?.content == .ready
          && self.list.diff(of: registry)?.content == .ready
          && self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
      }, "前提: 先頭側の全ファイルとコメント組版が揃う")
    let docsSurface = try XCTUnwrap(list.diff(of: docs)?.newSurface)
    stack.keySurface = docsSurface
    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .instant)
    pumpMain(
      until: {
        stack.place.flush()
        if case .unavailable? = self.list.diff(of: readme)?.content {
          return self.list.revealing == nil
        }
        return false
      }, ".instant の表示不可区画失敗が完了する")
    XCTAssertFalse(
      stack.visibleSections.contains(AnyHashable(docs)), "前提: 着地後は元区画 docs/spec/hooks.md が画面外")
    XCTAssertFalse(stack.keySurface === docsSurface)
    XCTAssertNotEqual(list.keySection, docs)
  }

  /// 表示不可区画への `.editorSmooth` 失敗着地を通過途中で `stopGlide()` や利用者スクロールで中断すると、送り中は通過区画を
  /// 拾わず、中断後に止まった位置で見えている先頭の面を持てる区画の新しい側の面へ揃う。
  func testInterruptingSmoothUnavailableRevealFailSettlesKeyAtStoppedPosition() throws {
    let docs = try key("docs/spec/hooks.md")
    let readme = try key("README.md")
    let stack = try prepareBinarySections(["README.md"])

    let interrupts: [(String, () -> Void)] = [
      ("stopGlide", { stack.stopGlide() }),
      (
        "userScroll",
        {
          stack.place.scroll(
            ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
        }
      ),
    ]
    for (label, interrupt) in interrupts {
      stack.scrollToDocumentEdge(end: false)
      stack.place.flush()
      pumpMain(until: { self.list.diff(of: docs)?.content == .ready }, "\(label): 前提: 先頭へ戻る")
      let docsSurface = try XCTUnwrap(list.diff(of: docs)?.newSurface)
      stack.keySurface = docsSurface
      XCTAssertEqual(list.keySection, docs)

      startUnavailableRevealFail(in: readme, thread: "T_ren", comment: "C_21", stack: stack)
      XCTAssertTrue(stack.isGliding, "\(label): 前提: 送り進行中")
      XCTAssertNil(stack.keySurface, "\(label): 送り中は通過区画を拾わない")
      XCTAssertNil(list.keySection, "\(label): 送り中は keySection も nil")

      interrupt()
      XCTAssertFalse(stack.isGliding, "\(label): 中断で送りが止まる")
      pumpMain(
        until: { self.firstVisibleReadyFace(in: stack) != nil },
        "\(label): 止まった位置の先頭面区画が用意済みになる")
      let expected = try XCTUnwrap(firstVisibleReadyFace(in: stack))
      XCTAssertTrue(
        stack.keySurface === expected.1,
        "\(label): 中断後は止まった位置の先頭面区画（\(expected.0.path)）へ揃う")
      XCTAssertEqual(list.keySection, expected.0)
    }
  }

  private func prepareBinarySections(_ paths: [String]) throws -> MetalSurfaceStack {
    let state = try XCTUnwrap(scene.panel.state)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.place.reduceMotion = false
    for path in paths {
      try Data([0xFF, 0x00, 0xFE, 0x0A]).write(to: scene.directory.appendingPathComponent(path))
    }
    try FixtureGit(directory: scene.directory)(["commit", "-qam", "binary sections"])
    let headOutput = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: scene.directory.path)
    XCTAssertTrue(headOutput.isSuccess)
    let binaryHead = try XCTUnwrap(String(bytes: headOutput.stdout, encoding: .utf8))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    state.reload()
    pumpMain(until: { state.diffEnds?.head == binaryHead }, "前提: バイナリコミットへ両端が進む")
    list.followMarks { _ in false }
    return stack
  }

  private func startUnavailableRevealFail(
    in target: EditorDiff.Key, thread: String, comment: String, stack: MetalSurfaceStack
  ) {
    list.reveal(.thread(thread, comment: comment), in: target, motion: .editorSmooth)
    pumpMain(
      until: {
        if case .unavailable? = self.list.diff(of: target)?.content {
          return self.list.revealing == nil
        }
        return false
      }, "前提: \(target.path) の表示不可解決で revealDidFail が発火する")
    stack.place.flush()
  }

  private func firstVisibleReadyFace(in stack: MetalSurfaceStack) -> (
    EditorDiff.Key, any TextSurface
  )? {
    for id in stack.visibleSections {
      guard let key = id.base as? EditorDiff.Key, !list.isCollapsed(key),
        let diff = list.diff(of: key), diff.content == .ready, let surface = diff.newSurface
      else { continue }
      return (key, surface)
    }
    return nil
  }
}
