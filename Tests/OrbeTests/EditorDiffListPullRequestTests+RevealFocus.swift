import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// スレッド・行ジャンプ時の主と `keySurface` の復帰、画面外見出しの遅延維持、`EditorDiffLead` の伝播と再描画結線。
///
/// 壊れると何が起きるか。概要の題を選択した状態からスレッドへ飛ぶと矢印キーが効かず ⌘C が画面外の概要をコピーする。
/// 先頭以外のファイルへ飛んでも `keySurface` が先頭ファイルに残り `c` で別ファイルにコメント欄が開く。別ファイルの返信欄へ
/// 入力中から飛ぶと打鍵が元の返信欄へ誤入力される。画面外の確認済み切替で未導出見出しが全件導出される。
extension EditorDiffListPullRequestTests {
  /// 概要の題を選択して `.stackText` が主になっている状態からスレッドへ飛ぶと、主がジャンプ先面の本文へ戻り、矢印キーが本体で
  /// 効き、⌘C で画面外の概要テキストをコピーしない。
  func testRevealFromOverviewTextSelectionRestoresBodyPrimaryAndDoesNotCopyOverview() throws {
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let overview = try XCTUnwrap(list.lead as? PrOverviewZone)
    let view = stack.place.view
    scene.pane.focusEditor()
    selectOverviewTitle(overview, in: stack)
    XCTAssertEqual(stack.place.primary, .stackText, "前提: 概要の題を選択して主になっている")

    overview.zone(.pressed(PrOverviewControl.show("T_ren")))
    XCTAssertEqual(stack.place.primary, .keySurface, "reveal 入口で直ちに並びの絵の文の選択を解く")
    pumpMain(
      until: {
        self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true
          && self.list.stack.keySurface === self.list.diff(of: readme)?.newSurface
      }, "ジャンプ先の面がキー行き先になり強調される")
    let readmeSurface = try XCTUnwrap(list.diff(of: readme)?.newSurface as? MetalTextSurface)
    XCTAssertTrue(stack.isBodyPrimary)
    XCTAssertTrue(stack.keySurface === readmeSurface)

    let pb = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { pb.releaseGlobally() }
    view.pasteboard = pb
    pb.clearContents()
    pb.setString("sentinel", forType: .string)
    view.copy(nil)
    let copied = pb.string(forType: .string) ?? ""
    let overviewTitle = scene.panel.state?.content?.title ?? ""
    XCTAssertFalse(
      overviewTitle.isEmpty || overviewTitle.contains(copied), "画面外の概要テキストをコピーしない: \(copied)")
    XCTAssertEqual(copied, "# agent hooks\n", "⌘C はジャンプ先本体の行をコピーする")

    let before = readmeSurface.selectedRange
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    view.keyDown(with: .key(down, []))
    XCTAssertNotEqual(readmeSurface.selectedRange, before, "矢印キーがジャンプ先の本文で効く")
  }

  /// 先頭以外のファイルのスレッドへ飛ぶと `keySurface` がジャンプ先の面へ移り、`c` キーがジャンプ先ファイルへコメント欄を開く。
  func testRevealToNonFirstFileMovesKeySurfaceAndCommentKeyTargetsDestination() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    pumpMain(
      until: { self.list.diff(of: hooks)?.content == .ready }, "前提: 先頭ファイルが用意済み")
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface)
    scene.pane.focusDiff(hooksSurface)
    XCTAssertTrue(stack.keySurface === hooksSurface, "前提: 先頭ファイルがキー行き先")

    let overview = try XCTUnwrap(list.lead as? PrOverviewZone)
    overview.zone(.pressed(PrOverviewControl.show("T_ren")))
    pumpMain(
      until: {
        self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true
          && self.list.diff(of: readme)?.comments?.isSettled == true
          && self.list.stack.keySurface === self.list.diff(of: readme)?.newSurface
      }, "ジャンプ先 README.md がキー行き先になりコメント層も揃う")

    let readmeDiff = try XCTUnwrap(list.diff(of: readme))
    let readmeSurface = try XCTUnwrap(readmeDiff.newSurface)
    let text = try XCTUnwrap(readmeDiff.newRevision?.text ?? readmeDiff.document?.text)
    XCTAssertEqual(list.keySection, readme)
    readmeSurface.selectedRange = NSRange(location: text.lineStart(0), length: 0)
    XCTAssertTrue(scene.pane.handleCommentKey(.key("c", [])), "ジャンプ先の行で c が効く")
    XCTAssertNotNil(readmeDiff.comments?.draft(at: .at(.new, 0)), "ジャンプ先ファイルに欄が開く")
    XCTAssertNil(list.diff(of: hooks)?.comments?.draft(at: .at(.new, 0)), "先頭ファイルには開かない")
  }

  /// 別ファイルの返信欄に入力中の状態から他ファイルのスレッドへ飛ぶと、元の返信欄の主が直ちに外れ、打鍵が元の返信欄へ入らない。
  func testRevealWhileTypingInAnotherFileReplyFieldDropsFieldFocus() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.zone(thread: "T_sora") != nil
      }, "前提: 先頭ファイルのスレッドが置かれている")
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface as? MetalTextSurface)
    let soraZone = try XCTUnwrap(list.diff(of: hooks)?.comments?.zone(thread: "T_sora"))
    scene.pane.focusDiff(hooksSurface)
    hooksSurface.setPrimary(.field(soraZone.composer.field.id))
    XCTAssertFalse(stack.isBodyPrimary, "前提: 別ファイルの返信欄が主")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    XCTAssertEqual(hooksSurface.primary, .body, "reveal 入口で元の返信欄の主が即座に外れる")
    pumpMain(
      until: {
        self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true
          && self.list.stack.keySurface === self.list.diff(of: readme)?.newSurface
      }, "ジャンプ先の面がキー行き先になる")
    stack.place.view.insertText("誤入力")
    XCTAssertTrue(soraZone.composer.field.string.isEmpty, "打鍵が元の別ファイルの返信欄へ入らない")
  }

  /// `.line` の reveal および `revealDidFail` フォールバックでも、`keySurface` と主が本文側へ正しく揃う。
  func testLineRevealAndRevealDidFailRestoreBodyPrimaryAndKeySurface() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let overview = try XCTUnwrap(list.lead as? PrOverviewZone)
    list.followMarks { _ in false }
    pumpMain(until: { self.list.diff(of: hooks)?.content == .ready }, "前提: 先頭ファイルが用意済み")

    selectOverviewTitle(overview, in: stack)
    list.reveal(.line(DiffLine(version: .new, line: 0)), in: readme, motion: .editorSmooth)
    pumpMain(
      until: { self.list.stack.keySurface === self.list.diff(of: readme)?.newSurface },
      ".line reveal でジャンプ先面がキー行き先になる")
    XCTAssertTrue(stack.isBodyPrimary)

    // 用意済み .ready 区画での置けないスレッド（revealDidFail フォールバック）でも対象区画の面がキー行き先になる。
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface)
    stack.keySurface = hooksSurface
    selectOverviewTitle(overview, in: stack)
    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        stack.place.flush()
        return self.list.stack.visibleSections.contains(AnyHashable(readme))
          && self.list.stack.keySurface === self.list.diff(of: readme)?.newSurface
      }, "revealDidFail フォールバックでも対象区画の面がキー行き先になる")
    XCTAssertTrue(stack.isBodyPrimary)
  }

  /// `followMarks` は画面外の未導出区画の見出しを導出せず、`derivedHeaders` を肥大させない。
  func testFollowMarksDoesNotDeriveHeadersForOffscreenSections() throws {
    let readme = try key("README.md")
    list.followMarks { _ in false }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    pumpMain(
      until: { !self.list.stack.nearbySections.contains(AnyHashable(readme)) },
      "前提: README.md は近くの区画の外")
    XCTAssertFalse(list.derivedHeaders.contains(readme), "前提: 画面外区画の見出しは未導出")

    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "画面外区画自体は畳まれる")
    XCTAssertFalse(list.derivedHeaders.contains(readme), "画面外の未導出区画は derivedHeaders へ増えない")
  }

  /// `EditorDiffList` は `EditorDiffLead` へ `setWatching` を重複抑止しつつ伝播し、`close()` で停止、`redraw` も結線する。
  func testEditorDiffListPropagatesWatchingDeduplicatesStopsOnCloseAndWiresRedraw() throws {
    let lead = StubDiffLead()
    let surfaces = scene.group.editor.surfaces
    let sampleKey = try key("README.md")
    let custom = try EditorDiffList(
      shape: .files, lead: lead, files: [sampleKey], surfaces: surfaces,
      documentStack: { self.scene.group.editor.documentStack(of: $0) },
      makeDiff: { id in
        try EditorDiff(
          id: id, documents: self.scene.group.editor.diffSideDocuments, surfaces: surfaces)
      })
    defer { custom.close() }
    let stack = try XCTUnwrap(custom.stack as? MetalSurfaceStack)
    stack.view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    stack.place.flush()
    let beforePictures = lead.pictureCalls
    XCTAssertGreaterThan(beforePictures, 0, "前提: 初回描画で picture が呼ばれる")

    lead.redraw()
    stack.place.flush()
    XCTAssertGreaterThan(lead.pictureCalls, beforePictures, "lead.redraw が stack の再描画へ結線されている")

    custom.setWatching(true)
    custom.setWatching(true)
    XCTAssertEqual(lead.watchingEvents, [true], "同じ値の連続呼び出しは重複抑止される")
    custom.setWatching(false)
    XCTAssertEqual(lead.watchingEvents, [true, false])
    custom.setWatching(true)
    custom.close()
    XCTAssertEqual(lead.watchingEvents, [true, false, true, false], "close() で観測を停止する")
  }

  /// 未完了のスレッド reveal 待機中に `c` キーでコメント欄を開くと、未完了の頼みが破棄され、後続の到着で空欄が強制閉鎖されない。
  func testCommentKeyCancelsPendingRevealSoOpeningDraftIsNotClosedOnArrival() throws {
    let pane = scene.pane
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    list.setCollapsed(true, of: readme)
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
      }, "前提: 先頭ファイル StateHooks.swift の差分とコメント層が揃う")
    let hooksDiff = try XCTUnwrap(list.diff(of: hooks))
    let hooksSurface = try XCTUnwrap(hooksDiff.newSurface as? MetalTextSurface)
    let text = try XCTUnwrap(hooksDiff.newRevision?.text ?? hooksDiff.document?.text)
    pane.focusDiff(hooksSurface)
    hooksSurface.selectedRange = NSRange(location: text.lineStart(11), length: 0)

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    let readmeDiff = try XCTUnwrap(list.diff(of: readme))
    XCTAssertEqual(list.revealing, readme, "前提: 別区画への reveal が進行中")
    XCTAssertTrue(readmeDiff.hasPendingReveal, "前提: 宛先区画に未完了の頼みがある")

    XCTAssertTrue(pane.handleCommentKey(.key("c", [])), "c キーで新しいコメント欄を開く")
    XCTAssertNil(list.revealing, "c キーで未完了の reveal 宛先を破棄する")
    XCTAssertFalse(readmeDiff.hasPendingReveal, "宛先区画の未完了の頼みも破棄される")
    let draft = try XCTUnwrap(hooksDiff.comments?.draft(at: .at(.new, 11)))
    XCTAssertTrue(draft.composer.isPrimary, "開いたばかりの空のコメント欄が主になっている")

    pumpMain(
      until: {
        self.list.diff(of: readme)?.content == .ready
          && self.list.diff(of: readme)?.comments?.isSettled == true
      }, "別区画の差分とコメント層のロードが完了する")
    XCTAssertNotNil(
      hooksDiff.comments?.draft(at: .at(.new, 11)), "後続のロード完了で空のコメント欄が強制閉鎖されない")
    XCTAssertTrue(draft.composer.isPrimary, "開いたコメント欄の主が奪われない")
    XCTAssertTrue(stack.keySurface === hooksSurface, "キーの行き先も元区画に留まる")
  }

  /// `.instant` による置けないスレッド失敗でも `onRevealFail` → `revealDidFail` の後処理（`revealing` 解消と宛先面への
  /// `keySurface` 移動）が働く。
  func testInstantRevealFailureStillSettlesKeySurfaceAndClearsRevealing() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
      }, "前提: 先頭ファイル StateHooks.swift が用意済み")
    let hooksSurface = try XCTUnwrap(list.diff(of: hooks)?.newSurface)

    list.stack.scroll(toSection: AnyHashable(readme), motion: .instant)
    stack.place.flush()
    pumpMain(
      until: {
        self.list.diff(of: readme)?.content == .ready
          && self.list.diff(of: readme)?.comments?.isSettled == true
      }, "前提: README.md が用意済み")
    let readmeSurface = try XCTUnwrap(list.diff(of: readme)?.newSurface)
    stack.keySurface = hooksSurface
    XCTAssertEqual(list.keySection, hooks, "前提: 元のキー行き先は StateHooks.swift")
    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .instant)
    XCTAssertNil(list.revealing, ".instant 失敗でも revealing が解消される")
    XCTAssertTrue(stack.keySurface === readmeSurface, ".instant 失敗でも宛先区画の面へ keySurface が移る")
    XCTAssertEqual(list.keySection, readme)
  }

  /// 表示不可区画への失敗着地では、`.editorSmooth`・`.instant` のどちらでも画面外の元区画の `keySurface`/`keySection` が外れる。
  func testRevealDidFailOnUnavailableSectionClearsPreviousKeySurfaceAndSection() throws {
    let docs = try key("docs/spec/hooks.md")
    let readme = try key("README.md")
    let state = try XCTUnwrap(scene.panel.state)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    try Data([0xFF, 0x00, 0xFE, 0x0A]).write(
      to: scene.directory.appendingPathComponent("README.md"))
    try FixtureGit(directory: scene.directory)(["commit", "-qam", "binary readme"])
    let headOutput = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: scene.directory.path)
    XCTAssertTrue(headOutput.isSuccess)
    let binaryHead = try XCTUnwrap(String(bytes: headOutput.stdout, encoding: .utf8))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    state.reload()
    pumpMain(until: { state.diffEnds?.head == binaryHead }, "前提: バイナリコミットへ両端が進む")
    list.followMarks { _ in false }

    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    pumpMain(
      until: { self.list.diff(of: docs)?.content == .ready },
      "前提: 先頭ファイル docs/spec/hooks.md が用意済み")
    let docsSurface = try XCTUnwrap(list.diff(of: docs)?.newSurface)
    stack.keySurface = docsSurface
    XCTAssertEqual(list.keySection, docs, "前提: 元区画 docs/spec/hooks.md がキー行き先")

    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        stack.place.flush()
        if case .unavailable? = self.list.diff(of: readme)?.content {
          return self.list.stack.visibleSections.contains(AnyHashable(readme))
        }
        return false
      }, "表示不可の README.md へ着地する")
    XCTAssertFalse(
      stack.visibleSections.contains(AnyHashable(docs)), "前提: 元区画 docs/spec/hooks.md は画面外")
    XCTAssertFalse(
      stack.keySurface === docsSurface, "表示不可区画への失敗着地で画面外の元区画が keySurface に残らない")
    XCTAssertNotEqual(list.keySection, docs, "表示不可区画への失敗着地で画面外の元区画が keySection に残らない")
    XCTAssertNil(list.revealing)

    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    pumpMain(until: { self.list.diff(of: docs)?.content == .ready }, "前提: 先頭ファイルへ戻る")
    let docsSurface2 = try XCTUnwrap(list.diff(of: docs)?.newSurface)
    stack.keySurface = docsSurface2
    XCTAssertEqual(list.keySection, docs)
    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .instant)
    pumpMain(
      until: {
        stack.place.flush()
        if case .unavailable? = self.list.diff(of: readme)?.content {
          return self.list.revealing == nil
        }
        return false
      }, ".instant の表示不可区画失敗でも revealDidFail が完了する")
    XCTAssertFalse(stack.keySurface === docsSurface2, ".instant 失敗でも画面外の元区画が keySurface に残らない")
    XCTAssertNotEqual(list.keySection, docs, ".instant 失敗でも画面外の元区画が keySection に残らない")
  }

  private func selectOverviewTitle(_ overview: PrOverviewZone, in stack: MetalSurfaceStack) {
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    guard let entry = stack.drawnEntry(of: ObjectIdentifier(overview)),
      let titleLine = entry.hits.lines(of: "title").first
    else { return XCTFail("前提: 概要の題が描画されている") }
    let view = stack.place.view
    let from = CGPoint(x: titleLine.x(of: 0) + 0.5, y: titleLine.origin.y - 3)
    let to = CGPoint(x: titleLine.x(of: 4) + 0.5, y: titleLine.origin.y - 3)
    view.mouseDown(with: NSEvent.mouse(.leftMouseDown, at: view.convert(from, to: nil), in: window))
    view.mouseDragged(
      with: NSEvent.mouse(.leftMouseDragged, at: view.convert(to, to: nil), in: window))
    view.mouseUp(with: NSEvent.mouse(.leftMouseUp, at: view.convert(to, to: nil), in: window))
  }
}

@MainActor
private final class StubDiffLead: EditorDiffLead {
  var redraw: () -> Void = {}
  var pictureCalls = 0
  var watchingEvents: [Bool] = []

  func setWatching(_ on: Bool) { watchingEvents.append(on) }

  func picture(width: CGFloat) -> ZonePicture {
    pictureCalls += 1
    return ZonePicture(height: 80)
  }

  func zone(_ event: ZoneEvent) {}
}
