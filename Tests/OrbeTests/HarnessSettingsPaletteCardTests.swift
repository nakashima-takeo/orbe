import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `OrbeWindow` ＋ `PaletteCard` 上で、`customBodyFocusesCard` によるカード器キー捕捉境界
/// （`←`/`→`/`↵`/`⌫`）と、`InstructionTextEditor` の IME 変換中保護・`unmarkText()` 単独確定・
/// 6〜10 行レイアウト高さ契約を固定する。
///
/// 壊れると何が起きるか: 非 git 案内・チーム共有詳細面・合成プレビューで `←`/`↵`/`⌫` が効かない、
/// 逆に編集可能なローカル指示で `←` や `↵` をカード器が奪って文字編集や改行ができない、
/// 日本語 IME の変換なし確定（`unmarkText` 単独経路）がモデルへ届かず保存が抜ける、
/// または 6〜10 行の高さ枠が崩れてパレットが溢れる。
@MainActor
final class HarnessSettingsPaletteCardTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kBackspace: UInt16 = 51
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123
  private let kRight: UInt16 = 124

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

  struct PaletteFixture {
    let settings: SettingsPaletteModel
    let window: NSWindow
    let context: HarnessSettingsContext
  }

  func makePalette(
    store: HarnessConfigStore,
    dir: URL,
    userRoot: URL = TestScratch.caseDir,
    copyToClipboard: @escaping (String) -> Void = { _ in }
  ) throws -> PaletteFixture {
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: dir.path, tabCwd: dir.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: copyToClipboard)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    let window = mount(settings.render)
    settings.focus()
    flush(window)
    return PaletteFixture(settings: settings, window: window, context: ctx)
  }

  /// `customBodyFocusesCard == false` の編集可能ローカル指示では `←`/`↵` をカード器が奪わず、
  /// `customBodyFocusesCard == true` の非 git 案内・チーム共有詳細・合成プレビューではカード器が
  /// 実 `NSEvent` の `←`/`↵`/`⌫`/`⇥` を捕捉する。
  func testCustomBodyFocusesCardRoutesCardKeysWithoutStealingEditableEditorKeys() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let plainDir = try makeDir("card-plain", git: false)
    try Data("team-rule-body\n".utf8).write(to: plainDir.appendingPathComponent("CLAUDE.md"))
    let fx = try makePalette(store: store, dir: plainDir)
    let settings = fx.settings
    let window = fx.window
    let repoScope = try XCTUnwrap(fx.context.repositoryTarget?.scope)

    // 1. ローカル指示（非 git のため初期は編集可能な .workspace 層）: ← と ↵ がエディタへ届く。
    settings.openSubpalette(.harnessInstructions)
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "InstructionTextEditor が焦点を得る")
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)

    send(0, "a", to: window)
    send(11, "b", to: window)
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(textView.selectedRange().location, 1, "編集可能層では ← がキャレット移動に届く")
    XCTAssertNotNil(settings.activeSubpalette, "編集可能層では ← で root へ戻らない")

    send(kReturn, "\r", to: window)
    XCTAssertEqual(textView.string, "a\nb", "複数行エディタでは ↵ で改行が入る")

    // Tab×2 で非 git の .repository 層（customBodyFocusesCard == true）へ移り、← で root 復帰。
    send(kTab, "\t", to: window)  // .global
    send(kTab, "\t", to: window)  // .repository（非 git 案内）
    XCTAssertTrue(settings.render.customBodyFocusesCard)
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "案内表示で入力欄が降りる")
    send(kLeft, "\u{F702}", to: window)
    XCTAssertNil(settings.activeSubpalette, "customBodyFocusesCard=true では ← で root へ戻る")

    // 2. チーム共有詳細面（customBodyFocusesCard == true）: 実 ↵ で信頼、実 ⌫ で取消、実 ← で一覧復帰。
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    settings.openSubpalette(.harnessSharedRules)
    flush(window)
    let sharedCtrl = try XCTUnwrap(
      settings.activeSubpalette as? HarnessSharedRulesSubpaletteController)
    let statusIdx = try XCTUnwrap(sharedCtrl.overviewRows.firstIndex(of: .fileStatus(.claudeMd)))
    settings.render.selected = statusIdx
    settings.render.onActivate()
    flush(window)
    XCTAssertEqual(sharedCtrl.page, .fileDetail(.claudeMd))
    XCTAssertTrue(settings.render.customBodyFocusesCard)

    send(kReturn, "\r", to: window)
    XCTAssertNotNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "詳細面で実 ↵ により信頼付与される")
    send(kReturn, "\r", to: window)
    XCTAssertNotNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "信頼済み時の実 ↵ は誤取消しない")
    send(kBackspace, "\u{7F}", to: window)
    XCTAssertNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "詳細面で実 ⌫ により信頼取消される")
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(sharedCtrl.page, .overview, "詳細面で実 ← により一覧へ 1 段戻る")

    // 3. 合成プレビュー（customBodyFocusesCard == true）: 実 Tab で CLI 切替、実 ← で root 復帰。
    settings.openSubpalette(.harnessPromptPreview)
    flush(window)
    let previewCtrl = try XCTUnwrap(
      settings.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    send(kTab, "\t", to: window)
    XCTAssertEqual(previewCtrl.previewModel.activeAgent, .codex)
    send(kLeft, "\u{F702}", to: window)
    XCTAssertNil(settings.activeSubpalette)
  }

  /// 非 git 案内（`customBodyFocusesCard == true`）から `Tab` で編集可能層へ戻る復路で入力欄が焦点を
  /// 取り戻し、編集可能 `InstructionTextEditor` からの通常 `Esc` 1 回で二重発火せず同期保存して root
  /// 絞り込み欄へ焦点が戻ることを実ウィンドウ上で守る。
  func testInstructionEditorRegainsFocusAfterReadOnlyTabAndEscapesCleanly() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let plainDir = try makeDir("card-roundtrip", git: false)
    let fx = try makePalette(store: store, dir: plainDir)
    let settings = fx.settings
    let window = fx.window
    var dismissed = false
    settings.onDismiss = { dismissed = true }

    settings.openSubpalette(.harnessInstructions)
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "初期 .workspace 層で入力欄が焦点を得る")

    // .workspace → .global → .repository（非 git 案内: customBodyFocusesCard == true）→ .workspace（復路）。
    send(kTab, "\t", to: window)
    send(kTab, "\t", to: window)
    XCTAssertTrue(settings.render.customBodyFocusesCard)
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "非 git 案内で入力欄が降りる")

    send(kTab, "\t", to: window)
    XCTAssertFalse(settings.render.customBodyFocusesCard, "編集可能層への復路でカード器キー捕捉を解除")
    pumpMain(
      until: { window.firstResponder is MessageTextView }, "復路で InstructionTextEditor が焦点を回復")

    send(0, "a", to: window)
    send(11, "b", to: window)
    XCTAssertNil(
      store.instruction(scope: .workspace(fx.context.workspaceId)), "前提: Esc 前のデバウンス中は未保存")

    // 通常 Esc 1 回で二重発火せず同期保存して root へ戻り、root 絞り込み欄へ打鍵が届く。
    send(kEsc, "\u{1B}", to: window)
    XCTAssertFalse(dismissed, "通常 Esc 1 回で二重発火してパレットごと閉じない")
    XCTAssertNil(settings.activeSubpalette, "root へ戻る")
    XCTAssertEqual(
      store.instruction(scope: .workspace(fx.context.workspaceId)), "ab", "Esc 復帰前に同期保存される")
    awaitFieldFocus(window)
    send(0, "q", to: window)
    XCTAssertEqual(settings.render.query, "q", "root 復帰後は絞り込み欄へ打鍵が届く")
  }

  /// 一覧から詳細確認面への `Enter` 遷移直後に届くキーリピート（`.repeat`）で未確認のまま誤信頼せず、
  /// 詳細確認面での `⌫` キーリピートでも誤取消しないことを実 `NSEvent` で守る。
  func testSharedDetailSuppressesRepeatedReturnAndBackspaceAcrossTransition() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-repeat", git: true)
    try Data("untrusted-rule\n".utf8).write(to: repoDir.appendingPathComponent("CLAUDE.md"))
    let fx = try makePalette(store: store, dir: repoDir)
    let settings = fx.settings
    let window = fx.window
    let repoScope = try XCTUnwrap(fx.context.repositoryTarget?.scope)

    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    settings.openSubpalette(.harnessSharedRules)
    flush(window)
    let sharedCtrl = try XCTUnwrap(
      settings.activeSubpalette as? HarnessSharedRulesSubpaletteController)
    let statusIdx = try XCTUnwrap(sharedCtrl.overviewRows.firstIndex(of: .fileStatus(.claudeMd)))
    settings.render.selected = statusIdx
    flush(window)

    // 一覧の未信頼行で通常 Enter（詳細遷移）→ 直後のリピート Enter は信頼付与しない。
    send(kReturn, "\r", to: window)
    XCTAssertEqual(sharedCtrl.page, .fileDetail(.claudeMd), "前提: 詳細面へ遷移した")
    send(kReturn, "\r", repeating: true, to: window)
    XCTAssertNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "詳細遷移直後の Enter リピートで未確認誤信頼しない")

    // 押し直した通常 Enter では信頼付与され、直後の Backspace リピートでは取り消されない。
    send(kReturn, "\r", to: window)
    XCTAssertNotNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "押し直した通常 Enter で信頼付与される")
    send(kBackspace, "\u{7F}", repeating: true, to: window)
    XCTAssertNotNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "Backspace リピートで信頼を誤取消しない")
    send(kBackspace, "\u{7F}", to: window)
    XCTAssertNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "押し直した通常 Backspace で信頼取消される")
  }

  /// 設定 root からチーム共有ルール一覧への `→` 遷移直後に届くキーリピート（`.repeat`）で
  /// グローバル既定方針が貫通反転せず、一覧 CLI ポリシー行での `→` リピートでも連続反転しないことを実 `NSEvent` で守る。
  func testSharedRulesSuppressesRepeatedRightArrowAcrossRootTransitionAndPolicyToggle() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-right-repeat", git: true)
    let fx = try makePalette(store: store, dir: repoDir)
    let settings = fx.settings
    let window = fx.window

    let sharedRowIdx = try XCTUnwrap(
      settings.rootRowIndex(for: .subpalette(.harnessSharedRules)))
    settings.render.selected = sharedRowIdx
    flush(window)
    awaitFieldFocus(window)

    // 設定 root で通常 →（一覧へ遷移）→ 直後のリピート → はグローバル既定方針を貫通反転しない。
    send(kRight, "\u{F703}", to: window)
    let sharedCtrl = try XCTUnwrap(
      settings.activeSubpalette as? HarnessSharedRulesSubpaletteController)
    XCTAssertEqual(
      sharedCtrl.overviewRows[settings.render.selected],
      .cliPolicy(file: .claudeMd, agent: .claude),
      "前提: 遷移直後の初期選択は CLAUDE.md / claude ポリシー行")

    send(kRight, "\u{F703}", repeating: true, to: window)
    XCTAssertNil(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global),
      "設定 root からの → リピート貫通でグローバル既定方針を誤反転しない")

    // 押し直した通常 → では .orbeAppend へ反転し、直後のリピート → では連続反転しない。
    send(kRight, "\u{F703}", to: window)
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global),
      .orbeAppend, "押し直した通常 → で方針反転する")
    send(kRight, "\u{F703}", repeating: true, to: window)
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global),
      .orbeAppend, "CLI ポリシー行での → リピートでは連続反転しない")
    send(kRight, "\u{F703}", to: window)
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global),
      .cliNative, "再度押し直した通常 → で .cliNative へ戻る")
  }

  /// `InstructionTextEditor` の 6〜10 行（120〜200pt）レイアウト高さ境界を実ウィンドウ上で守る。
  func testInstructionTextEditorSixToTenLineHeightBounds() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let gitDir = try makeDir("card-height", git: true)
    let fx = try makePalette(store: store, dir: gitDir)
    let settings = fx.settings
    let window = fx.window

    settings.openSubpalette(.harnessInstructions)
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "InstructionTextEditor が焦点を得る")
    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessInstructionsSubpaletteController)
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)
    let scroll = try XCTUnwrap(textView.enclosingScrollView)

    XCTAssertEqual(scroll.frame.height, 120, accuracy: 1.0, "空でも最小 6 行（120pt）を保つ")
    ctrl.editor.currentDraft = Array(repeating: "line", count: 8).joined(separator: "\n")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 160, accuracy: 1.0, "8 行は 160pt")
    ctrl.editor.currentDraft = Array(repeating: "line", count: 14).joined(separator: "\n")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 200, accuracy: 1.0, "10 行超は 200pt で上限クランプ")
  }

  /// `InstructionTextEditor` の IME 変換中保護・変換中クリア時の汚染防止・
  /// `unmarkText()` 単独確定（`onComposition("")` 経路）・変換中タブ切替時の汚染防止を実ウィンドウ上で守る。
  func testInstructionTextEditorImePathsAndComposingClearGuard() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let gitDir = try makeDir("card-git", git: true)
    let fx = try makePalette(store: store, dir: gitDir)
    let settings = fx.settings
    let window = fx.window
    let commonDir = try XCTUnwrap(fx.context.repositoryTarget?.gitCommonDir)
    try store.setInstruction("保存済み指示", scope: .repository(commonDir))

    settings.openSubpalette(.harnessInstructions)
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "InstructionTextEditor が焦点を得る")
    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessInstructionsSubpaletteController)
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)
    ctrl.editor.currentDraft = ""
    flush(window)

    // 1. IME 変換中は didChangeText が発火してもモデルへ取り込まず、変換中の Tab / Esc で誤遷移しない。
    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    textView.didChangeText()
    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(ctrl.editor.currentDraft, "", "変換中の未確定文字はモデルへ同期しない")

    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.editor.activeLayer, .repository, "変換中の Tab で層切替しない")
    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    send(kEsc, "\u{1B}", to: window)
    XCTAssertNotNil(settings.activeSubpalette, "変換中の Esc で root へ戻らない")

    // 2. 保存済みあり・下書き空（text 不変・syncRevision のみ変化）で変換中クリアしても
    //    未確定文字が破棄され onComposition("") 逆流でモデルが汚染されない。
    XCTAssertTrue(ctrl.editor.canClear, "前提: 保存済み値があるため下書き空でも canClear == true")
    textView.setMarkedText(
      "変換中クリア", selectedRange: NSRange(location: 6, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(textView.hasMarkedText())
    ctrl.editor.clearActiveLayer()
    flush(window)
    XCTAssertFalse(textView.hasMarkedText(), "syncRevision 変化で変換状態が破棄される")
    XCTAssertEqual(ctrl.editor.currentDraft, "", "クリア時に未確定文字がモデルへ逆流汚染しない")
    XCTAssertEqual(textView.string, "", "クリア後に入力欄も空へ揃う")
    XCTAssertNil(store.instruction(scope: .repository(commonDir)))

    // 3. `textDidChange` が走らない `unmarkText()` 単独確定も `onComposition("")` 経路で同期する。
    textView.setMarkedText(
      "確定済み文言", selectedRange: NSRange(location: 6, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(ctrl.editor.currentDraft, "", "確定前はまだモデルへ反映されない")
    textView.unmarkText()
    flush(window)
    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(
      ctrl.editor.currentDraft, "確定済み文言",
      "unmarkText() 単独確定が onComposition(\"\") 経路でモデルへ取り込まれる")

    // 4. 変換中のままタブ切替しても新タブの下書きを汚染せず変換状態を解除する。
    textView.setMarkedText(
      "旧タブ未確定", selectedRange: NSRange(location: 6, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    ctrl.editor.selectLayer(.workspace)
    flush(window)
    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(ctrl.editor.currentDraft, "", "新タブの下書きが旧タブ未確定文字で汚染されない")
    XCTAssertEqual(textView.string, "")
  }
}
