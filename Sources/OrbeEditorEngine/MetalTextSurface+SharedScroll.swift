import AppKit
import OrbeEditorCore

/// スクロールを共にする・面を閉じる（契約）。結ぶのは 2 面の 1 つの取引で、閉じて共有が外れるのは残る面の取引で行い、
/// 見えている範囲は、その確定で知らせ直す。
extension MetalTextSurface {
  /// スクロールの状態を `other` と共にする。位置はこの面のものを引き継ぎ、先に結んだ面はこの面だけになる。2 面の 1 つの
  /// 取引で行い、見えている範囲は、その確定で知らせ直す。
  func shareScroll(with other: any TextSurface) {
    guard let other = other as? MetalTextSurface, other !== self else {
      preconditionFailure("スクロールを共にできるのは、同じエンジンの別の面だけ")
    }
    precondition(partner == nil && other.partner == nil, "いまスクロールを共にしていない面どうしで結ぶ")
    precondition(!isClosed && !other.isClosed, "閉じた面は結べない")
    transact {
      other.transact {
        place.flushPending()
        other.place.flushPending()
        place.scroll.share(with: other.place.scroll)
        partner = other
        other.partner = self
        leadsScroll = true
        other.leadsScroll = false
        other.transaction?.adoptsPosition = true
        transaction?.unpaired.all = true
        settleGaps()
        other.settleGaps()
      }
    }
  }

  /// スクロールを共にしていた相手の面が閉じた——相手と同じ高さの空きの高さを 0 にし、項目の高さを段の数へ戻す。
  func partnerDidClose() {
    transact {
      transaction?.leftPartner = true
      settleGaps()
    }
  }

  /// 面を閉じる。この面の取引は、この後は確定しない（確定を待っていた取引も捨てる——手放す面で、全部の行を折り返し
  /// 直さない）。スクロールを共にしていれば、残る面の取引で共有を外す——残る面は、今の位置から、自分の範囲だけで動き、
  /// 相手と同じ高さの空きは高さが 0 になり、見えている範囲は、その確定で知らせ直す。
  func close() {
    guard !isClosed else { return }
    isClosed = true
    SurfaceTransactions.forget(self)
    guard let other = partner else { return }
    other.transact {
      place.flushPending()
      place.scroll.unshare(other.place.scroll)
      partner = nil
      other.partner = nil
      leadsScroll = false
      other.leadsScroll = false
      other.partnerDidClose()
    }
  }
}
