import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 本文の選択中・選択解除後・ホスト面に焦点がある状態から、打鍵と `⌘V` で入力欄へ戻る契約を守る。
///
/// 壊れると何が起きるか。選択してコピーした後に打ち始めた文字が捨てられてビープが鳴る。確認カードや
/// 別の入力欄で打った文字が下部の入力欄へ流れる。
extension HarnessWindowFocusAndRoutingTests {
  func testTypingAndPasteReturnFocusToComposerFromHostAndReadOnlyText() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    let host = env.body.hostView
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      }, timeout: Support.timeout, "入力欄が表示される")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    let selectable = HarnessSelectableTextView()
    selectable.string = "選択できる本文"
    host.addSubview(selectable)

    window.makeFirstResponder(host)
    deliverKeyDown(.key("a", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "ホスト面からの打鍵で入力欄へ移る")
    XCTAssertEqual(composer.string, "a", "移る契機の 1 文字目を失わない")

    window.makeFirstResponder(selectable)
    selectable.setSelectedRange(NSRange(location: 0, length: 3))
    deliverKeyDown(.key(" ", []), to: window)
    XCTAssertTrue(window.firstResponder === composer)
    XCTAssertEqual(composer.string, "a ")

    AppPasteboard.copy("貼り付け\n2 行目")
    window.makeFirstResponder(selectable)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("v")))
    XCTAssertTrue(window.firstResponder === composer)
    XCTAssertEqual(composer.string, "a 貼り付け\n2 行目")
    XCTAssertEqual(stream.composer.draft, composer.string, "下書きへ反映される")

    window.makeFirstResponder(selectable)
    selectable.setSelectedRange(NSRange(location: 0, length: 3))
    XCTAssertFalse(window.performKeyEquivalent(with: .key("c")), "⌘C は選択ビューへ渡す")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("a")), "⌘A は選択ビューへ渡す")
    XCTAssertTrue(window.firstResponder === selectable)

    let editable = NSTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    host.addSubview(editable)
    window.makeFirstResponder(editable)
    deliverKeyDown(.key("b", []), to: window)
    XCTAssertTrue(window.firstResponder === editable, "別の入力欄からは焦点を奪わない")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("v")))
  }

  /// 入力欄を編集できない過去ログの閲覧中は、打鍵と `⌘V` で焦点を移さず入力欄も書き換えない。
  func testTypingAndPasteDoNotReturnToUneditableComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    let host = env.body.hostView
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    env.body.binding = .failed(
      "crashed", snapshot: HarnessConversationSnapshot(cwd: env.hub.cwd, sessions: []))
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      }, timeout: Support.timeout, "編集できない入力欄が表示される")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    let selectable = HarnessSelectableTextView()
    host.addSubview(selectable)
    AppPasteboard.copy("貼り付け")

    for responder in [host, selectable] {
      window.makeFirstResponder(responder)
      deliverKeyDown(.key("a", []), to: window)
      XCTAssertFalse(window.performKeyEquivalent(with: .key("v")))
      XCTAssertTrue(window.firstResponder === responder)
    }
    XCTAssertEqual(composer.string, "")
  }

  /// `PageUp` は入力欄が溢れているときだけ入力欄へ渡し、`⌘↑` は入力欄の編集中でも会話を動かす。
  func testComposerKeepsPageKeysOnlyWhileItOverflows() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.screenMode.isStream
          && stream.focusCoordinator.composerTextView?.window != nil
      }, timeout: Support.timeout, "ストリームと入力欄が表示される")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)

    AppPasteboard.copy("1 行だけ")
    composer.paste(nil)
    flush(window)
    XCTAssertFalse(composer.canScrollVertically)
    XCTAssertTrue(stream.handleLocalKeyDown(.specialKey(.home)))

    AppPasteboard.copy((0..<20).map { "行 \($0)" }.joined(separator: "\n"))
    composer.paste(nil)
    XCTAssertTrue(composer.canScrollVertically, "貼り付け直後の描画前でも溢れを判定する")
    flush(window)
    XCTAssertTrue(composer.canScrollVertically)
    XCTAssertFalse(stream.handleLocalKeyDown(.specialKey(.pageUp)))

    let tracker = stream.scrollTracker(for: "s1")
    tracker.isPinnedToBottom = true
    XCTAssertTrue(window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertTrue(window.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertTrue(window.firstResponder === composer)
  }

  /// 確認カードの「その他」欄も、溢れているときだけページ／端移動キーを受ける。
  func testInquiryOtherFieldKeepsPageKeysOnlyWhileItOverflows() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    env.hub.submitHuman(try makeSingleChoiceAskLine())
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let other = try awaitMountedDockOther(stream: stream, window: window)
    window.makeFirstResponder(other)
    let tracker = stream.scrollTracker(for: "s1")
    tracker.isPinnedToBottom = true

    XCTAssertTrue(stream.handleLocalKeyDown(.specialKey(.home)))
    XCTAssertFalse(tracker.isPinnedToBottom, "溢れていなければ会話を動かす")
    XCTAssertTrue(window.firstResponder === other)

    AppPasteboard.copy((0..<20).map { "行 \($0)" }.joined(separator: "\n"))
    other.paste(nil)
    XCTAssertFalse(stream.handleLocalKeyDown(.specialKey(.home)))
  }

  /// 確認カードに焦点がある間、打鍵と `⌘V` は入力欄へ移らず、`⌘↑` と `PageUp` は焦点を動かさず会話だけを動かす。
  func testInquiryDockKeepsFocusForTypingPasteAndScrollKeys() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    env.hub.submitHuman("!permission keyboard-scroll")
    _ = try Support.waitForPermission(in: env.hub, title: "keyboard-scroll", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === dock, "前提: 到着した確認カードへ自動着地する")

    AppPasteboard.copy("貼り付け")
    deliverKeyDown(.key("a", []), to: window)
    XCTAssertFalse(window.performKeyEquivalent(with: .key("v")))
    XCTAssertTrue(window.firstResponder === dock)

    window.makeFirstResponder(env.body.hostView)
    deliverKeyDown(.key("a", []), to: window)
    XCTAssertTrue(window.firstResponder === env.body.hostView, "畳まれた入力欄は展開しない")
    XCTAssertFalse(stream.showsComposerInput)
    XCTAssertEqual(stream.composer.draft, "")

    window.makeFirstResponder(dock)
    let tracker = stream.scrollTracker(for: "s1")
    tracker.isPinnedToBottom = true
    XCTAssertTrue(window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertTrue(stream.handleLocalKeyDown(.specialKey(.pageUp)))
    XCTAssertTrue(window.firstResponder === dock)
  }

  /// 確認待ち中は、下書き入りの最小入力欄が見えていても、会話本文・確認カード内の選択した文字・ホスト面のどこからも
  /// 打鍵と `⌘V` で焦点を移さない。確認カードへの回答のつもりの `1` → `Enter` で書きかけの下書きを送信しない。
  func testTypingAndPasteDoNotReturnToComposerWhileInquiryIsPending() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    let host = env.body.hostView
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)
    composer.insertText("下書き", replacementRange: NSRange(location: NSNotFound, length: 0))
    env.hub.submitHuman("!permission pending-inquiry")
    _ = try Support.waitForPermission(in: env.hub, title: "pending-inquiry", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    XCTAssertTrue(stream.showsComposerInput, "前提: 最小入力欄が見えている")

    AppPasteboard.copy("貼り付け")
    var responders: [NSView] = [host]
    for region in [HarnessFocusCoordinator.ContentRegion.stream, .dock] {
      let anchor = try awaitRegionAnchor(region, stream: stream, window: window)
      let selectable = makeRegionOtherView(matching: anchor, in: host, withSelection: true)
      selectable.isEditable = false
      XCTAssertEqual(stream.focusCoordinator.otherResponderRegion(selectable, in: host), region)
      responders.append(selectable)
    }
    defer { responders.dropFirst().forEach { $0.removeFromSuperview() } }

    for responder in responders {
      window.makeFirstResponder(responder)
      deliverKeyDown(.key("1", []), to: window)
      XCTAssertFalse(window.performKeyEquivalent(with: .key("v")))
      XCTAssertTrue(window.firstResponder === responder)
      deliverKeyDown(.key("\r", []), to: window)
      XCTAssertEqual(stream.composer.draft, "下書き")
      XCTAssertEqual(stream.inquiries.count, 1)
    }
  }

  /// 貼り付けと文字入力の開始の分類と、機能キー・制御文字・`⌘` / `⌃` 付きの除外。
  func testPasteAndTypingKeyClassification() throws {
    XCTAssertTrue(HarnessStreamKeyAction.isPasteKeyEquivalent(.key("v")))
    XCTAssertFalse(HarnessStreamKeyAction.isPasteKeyEquivalent(.key("v", [.command, .shift])))
    XCTAssertFalse(HarnessStreamKeyAction.isPasteKeyEquivalent(.key("c")))
    for (characters, isPaste) in [("", true), ("k", false)] {
      let physicalV = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: 9))
      XCTAssertEqual(
        HarnessStreamKeyAction.isPasteKeyEquivalent(physicalV), isPaste,
        "V の物理キーは文字が空のときだけ貼り付けとみなす: \(characters)")
    }

    for text in ["a", "あ", " ", "1"] {
      XCTAssertTrue(HarnessStreamKeyAction.isTypingTrigger(.key(text, [])), text)
    }
    XCTAssertTrue(HarnessStreamKeyAction.isTypingTrigger(.key("A", .shift)))
    XCTAssertFalse(HarnessStreamKeyAction.isTypingTrigger(.key("", [])), "英数・かな")
    let accentKey = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "e", isARepeat: false,
        keyCode: 14))
    XCTAssertTrue(HarnessStreamKeyAction.isTypingTrigger(accentKey), "⌥ によるアクセント合成")
    for text in ["\r", "\u{7f}", "\u{1b}", "\t"] {
      XCTAssertFalse(HarnessStreamKeyAction.isTypingTrigger(.key(text, [])))
    }
    XCTAssertFalse(HarnessStreamKeyAction.isTypingTrigger(.key("c")))
    XCTAssertFalse(HarnessStreamKeyAction.isTypingTrigger(.key("a", .control)))
    for event in [NSEvent.specialKey(.rightArrow, .shift), .specialKey(.pageUp)] {
      XCTAssertFalse(HarnessStreamKeyAction.isTypingTrigger(event))
    }
  }
}
