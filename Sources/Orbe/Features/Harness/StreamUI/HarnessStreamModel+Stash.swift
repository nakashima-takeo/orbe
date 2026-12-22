import Foundation

/// 会話の Stash の表示・保存・削除と、配信されなかった入力の戻し先。
extension HarnessStreamModel {
  /// 画面に示す Stash。初回接続中に送っている項目は、結果が決まるまで除く。
  var displayedStashItems: [HarnessStashItem] {
    guard let connectingStashSeq else { return stash.items }
    return stash.items.filter { $0.seq != connectingStashSeq }
  }

  /// 入力欄の文を Stash へ移せるか。
  var canStashComposer: Bool { canCompose && composer.hasSubmittableText }

  /// 入力欄の文を Stash へ移す。確認カードを操作している間に入力欄が空になったら最小入力欄を畳む。
  func stashComposer() {
    focusCoordinator.composerTextView?.confirmComposition()
    guard canStashComposer, stash.add(composer.draft) != nil else { return }
    composer.clearAfterSubmit()
    let focus = focusCoordinator.activeFocus
    if focus == .dock || focus == .dockOther {
      collapseEmptyComposerIfNeeded(movingToOther: focus == .dockOther)
    }
  }

  /// `⌃S`。書いている文があれば Stash へ移し、無ければポップオーバーを開く。
  func handleStashKey() {
    if canStashComposer {
      stashComposer()
    } else {
      openStashPopover()
    }
  }

  /// 入力欄のカードが無い中央の状態表示では開かない。
  func openStashPopover() {
    guard !screenMode.isStatePanel else { return }
    actions.onOpenStashPopover()
  }

  /// 項目を取り除く。失敗した初回送信の対象なら、やり直す対象も消す（次に加えた項目が同じ `seq` を取りうるため）。
  func removeStashItem(seq: Int) {
    stash.remove(seq: seq)
    if case .stash(let failed) = freshRetryTarget, failed.seq == seq {
      freshRetryTarget = .removedStash
    }
  }

  /// 配信されなかった入力を戻す。入力欄が空なら改行でつないで入力欄へ、書きかけがあれば 1 件ずつ、先に送るはず
  /// だったものが上に来る順で Stash へ入れる。
  func restoreUndelivered(_ deliveries: [HarnessDelivery]) {
    guard !deliveries.isEmpty else { return }
    let texts = deliveries.map(\.shown)
    if composer.restoreRecoveredInput(texts.joined(separator: "\n")) { return }
    for text in texts.reversed() { stash.add(text) }
  }
}
