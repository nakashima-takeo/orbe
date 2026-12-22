import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 接続失敗バナーの描画とボタン結線を守る。
///
/// 壊れると何が起きるか。アダプタ設定の失敗理由・「ACP アダプタを設定」・再試行・ドラフトへ戻る操作が欠落し、
/// 押しても設定画面・再接続・入力欄の再送信へ届かない。
extension HarnessStreamStateAndMappingTests {
  /// `.adapterSetupRequired` の初回失敗バナー（`.fresh`）と再開失敗バナー（`.saved`）が日英双方で
  /// 診断文言・「ACP アダプタを設定…」主操作・再試行副操作・右端 `×` を描画し、押下で各コールバックを発火する。
  /// 初回失敗の再試行は、やり直す対象があるときだけ押せる。
  func testAdapterSetupRequiredBannersRenderLocalizedActionsAndInvokeCallbacks() throws {
    enableSwiftUIAccessibility()
    let setupError = HarnessAdapterError.corruptManagedAdapter(.claude, "broken")
    for lang in [Language.ja, .en] {
      let l10n = LocalizationStore(language: lang)
      let configureTitle = L10n.string(.harnessActionConfigureAdapter, lang)
      let retryTitle = L10n.string(.harnessActionRetry, lang)
      let dismissTitle = L10n.string(.harnessActionReturnToDraftHelp, lang)
      var openedKinds: [HarnessAgentKind?] = []
      var retryCount = 0
      var freshRetryCount = 0
      var dismissed: [HarnessStreamBanner.DismissAction] = []
      let actions = HarnessStreamActions(
        onRetryConnect: { retryCount += 1 },
        onOpenAdapterSettings: { openedKinds.append($0) })
      let stream = HarnessStreamModel.preview(screenMode: .stream(banner: nil))

      let freshView = HarnessStreamBannerView(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .adapterError(setupError),
          primaryAction: .configureAdapter(setupError.focusKind),
          secondaryActions: [.retryFreshSubmit], dismissAction: .returnToDraft),
        actions: actions,
        canRetryFreshSubmit: { stream.canRetryFreshInput },
        onRetryFreshSubmit: { freshRetryCount += 1 },
        onDismiss: { dismissed.append($0) }
      ).environment(\.localization, l10n)
      let freshWin = hostStreamView(freshView)
      let freshTexts = try accessibilityStaticTexts(in: freshWin)
      XCTAssertTrue(
        freshTexts.contains(setupError.localizedMessage(lang)), "\(lang): 診断文言が表示言語で描画される")
      _ = try XCTUnwrap(findButton(titled: retryTitle, in: accessibilityNodes(in: freshWin)))
        .performPress()
      XCTAssertEqual(freshRetryCount, 0, "\(lang): 入力欄が空なら再試行を押せない")
      stream.composer.replaceDraftProgrammatically("first-task", discardUndo: true)
      let freshNodes = try accessibilityNodes(in: freshWin)
      XCTAssertTrue(
        try XCTUnwrap(findButton(titled: configureTitle, in: freshNodes)).performPress())
      XCTAssertTrue(try XCTUnwrap(findButton(titled: retryTitle, in: freshNodes)).performPress())
      XCTAssertTrue(try XCTUnwrap(findButton(titled: dismissTitle, in: freshNodes)).performPress())
      XCTAssertEqual(freshRetryCount, 1, "\(lang): 初回失敗の再試行を呼び出し元へ渡す")
      XCTAssertEqual(dismissed, [.returnToDraft], "\(lang): 右端 × はドラフト復帰を渡す")

      let bannerView = HarnessStreamBannerView(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .raw("node-missing"),
          primaryAction: .configureAdapter(.codex), secondaryActions: [.retryConnect]),
        actions: actions
      ).environment(\.localization, l10n)
      let bannerWin = hostStreamView(bannerView)
      let bannerTexts = try accessibilityStaticTexts(in: bannerWin)
      XCTAssertTrue(bannerTexts.contains("node-missing"), "\(lang): バナー失敗詳細が描画される")
      let bannerNodes = try accessibilityNodes(in: bannerWin)
      XCTAssertTrue(
        try XCTUnwrap(findButton(titled: configureTitle, in: bannerNodes)).performPress())
      XCTAssertTrue(try XCTUnwrap(findButton(titled: retryTitle, in: bannerNodes)).performPress())

      XCTAssertEqual(openedKinds, [.claude, .codex], "\(lang): 設定ボタンが対象 kind を渡す")
      XCTAssertEqual(retryCount, 1, "\(lang): 再開失敗の再試行ボタンが発火する")
    }
  }

  private func hostStreamView<V: View>(_ view: V) -> NSWindow {
    let rect = NSRect(x: 0, y: 0, width: 640, height: 360)
    let window = NSWindow(
      contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: view.frame(width: rect.width, height: rect.height))
    host.frame = rect
    window.contentView = host
    _ = holdUntilTestEnds(window)
    return window
  }
}
