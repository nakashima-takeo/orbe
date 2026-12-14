import Foundation
import OrbeEditorCore

/// PR のコメントの層の、入力欄の主（キーと IME の行き先）の運び——並びを置き直した後に主を戻し、主が外れた空の欄を閉じる。
extension PrCommentLayer {
  /// 並びを置いた面を絵の差し込みへ写す（`old` は並列の古い側の面。インラインなら nil で、どの差し込みも `new` に置く）。
  /// 面に並びを置く取引の中で呼ぶ——入力欄の主の行き先は、面が確定した後に決める（→ `settlePlacing`）。
  func place(old: (any TextSurface)?, new: any TextSurface) {
    oldSurface = old
    func put(_ zone: PrCommentZone, on surface: any TextSurface) {
      if let primary = zone.primaryComposer, zone.surface !== surface {
        placing?.moved.append((zone, primary))
      }
      zone.surface = surface
    }
    for zone in threads.values {
      guard case .thread(let thread) = zone.subject else { continue }
      put(zone, on: thread.side == .old ? old ?? new : new)
    }
    for placement in Array(held.values) + drafts {
      put(placement.zone, on: placement.version == .old ? old ?? new : new)
    }
  }

  /// 並びを置いた面が確定した後に呼ぶ（前の面が、並びから外れた入力欄の場を閉じ終えている）。並びに載せた絵の入力欄は、主の
  /// まま別の面へ移った場合も、置く間に主が外れた場合も、置いた面で主にする（push を読んだ面の作り直し・見せ方の切り替え）。
  /// 並びに載らなかった絵と、絵から外れた欄の、置く間に外れた主は、ここで外れたものとして扱う。並びを組む中で失敗と決まった
  /// 見せる頼みも、面が確定したここで載せる側へ知らせる。
  func settlePlacing() {
    guard let placing else { return }
    self.placing = nil
    for (zone, composer) in placing.moved + placing.lost {
      if placing.zones.contains(where: { $0 === zone }), zone.holds(composer) {
        zone.surface?.focus(composer.field)
      } else if !composer.isPrimary {
        fieldDidLoseFocus(zone, composer)
      }
    }
    if let motion = placing.failedReveal { onRevealFail(motion) }
  }

  /// 主の入力欄を持つ欄の部品と、それが居る面（主の入力欄が無いか、絵が面に置かれていなければ nil）。
  var primaryField: (composer: PrCommentComposer, surface: any TextSurface)? {
    for zone in Array(threads.values) + drafts.map(\.zone) {
      guard let composer = zone.primaryComposer else { continue }
      return zone.surface.map { (composer, $0) }
    }
    return nil
  }

  /// 絵の差し込み `zone` の欄の部品 `composer` の入力欄が主になった・外れた。並びを置いている間に外れた主は、置いた面が確定するまで
  /// 取っておく。
  func fieldFocusDidChange(_ zone: PrCommentZone, _ composer: PrCommentComposer, primary: Bool) {
    guard !primary else { return }
    guard placing == nil else {
      placing?.lost.append((zone, composer))
      return
    }
    fieldDidLoseFocus(zone, composer)
  }

  /// 絵の差し込み `zone` の欄の部品 `composer` の入力欄の主が外れた。空の新しいコメントの欄は閉じ、置けなくなった・削除された
  /// スレッドは、書きかけ（返信と編集）が無く、絵のどの入力欄も主でなければ手放す。
  private func fieldDidLoseFocus(_ zone: PrCommentZone, _ composer: PrCommentComposer) {
    switch zone.subject {
    case .thread(let thread):
      guard state.commentDrafts.threads[thread.id] == nil, zone.primaryComposer == nil,
        release(thread.id, zone)
      else { return }
      onRowsChange(nil)
    case .draft:
      guard !composer.hasText, !zone.isWriting else { return }
      closeDraft(zone)
    }
  }
}
