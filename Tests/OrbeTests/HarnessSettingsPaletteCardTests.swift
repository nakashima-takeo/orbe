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

  private func makeDir(_ name: String, git: Bool) throws -> URL {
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

  private struct PaletteFixture {
    let settings: SettingsPaletteModel
    let window: NSWindow
    let context: HarnessSettingsContext
  }

  private func makePalette(store: HarnessConfigStore, dir: URL) throws -> PaletteFixture {
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: dir.path, tabCwd: dir.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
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

  /// `InstructionTextEditor` の IME 変換中保護・`unmarkText()` 単独確定（`onComposition("")` 経路）・
  /// 変換中タブ切替/クリア時の汚染防止・6〜10 行（120〜200pt）レイアウト高さを実ウィンドウ上で守る。
  func testInstructionTextEditorImePathsAndSixToTenLineHeightBounds() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let gitDir = try makeDir("card-git", git: true)
    let fx = try makePalette(store: store, dir: gitDir)
    let settings = fx.settings
    let window = fx.window

    settings.openSubpalette(.harnessInstructions)
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "InstructionTextEditor が焦点を得る")
    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessInstructionsSubpaletteController)
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)
    let scroll = try XCTUnwrap(textView.enclosingScrollView)

    // 1. 6〜10 行（120〜200pt）の高さ境界。
    XCTAssertEqual(scroll.frame.height, 120, accuracy: 1.0, "空でも最小 6 行（120pt）を保つ")
    ctrl.editor.currentDraft = Array(repeating: "line", count: 8).joined(separator: "\n")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 160, accuracy: 1.0, "8 行は 160pt")
    ctrl.editor.currentDraft = Array(repeating: "line", count: 14).joined(separator: "\n")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 200, accuracy: 1.0, "10 行超は 200pt で上限クランプ")

    ctrl.editor.clearActiveLayer()
    flush(window)

    // 2. IME 変換中は didChangeText が発火してもモデルへ取り込まず、変換中の Tab / Esc で誤遷移しない。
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

    ctrl.editor.clearActiveLayer()
    flush(window)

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
