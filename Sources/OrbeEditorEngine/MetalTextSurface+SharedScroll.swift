import AppKit
import OrbeEditorCore

/// スクロールを共にする・やめる（契約）。結ぶのも外すのも 2 面の 1 つの取引で行い、見えている範囲は、その確定で知らせ直す。
extension MetalTextSurface {
  /// スクロールの状態を `other` と共にする。位置はこの面のものを引き継ぎ、先に結んだ面はこの面だけになる。2 面の 1 つの
  /// 取引で行い、見えている範囲は、その確定で知らせ直す。
  func shareScroll(with other: any TextSurface) {
    guard let other = other as? MetalTextSurface, other !== self else {
      preconditionFailure("スクロールを共にできるのは、同じエンジンの別の面だけ")
    }
    precondition(partner == nil && other.partner == nil, "いまスクロールを共にしていない面どうしで結ぶ")
    transact {
      other.transact {
        flush()
        other.flush()
        scroll.share(with: other.scroll)
        partner = other
        other.partner = self
        leadsScroll = true
        other.leadsScroll = false
        other.transaction?.adoptsPosition = true
        settleGaps()
        other.settleGaps()
      }
    }
  }

  /// スクロールを共にするのをやめる（共にしていなければ何もしない）。どちらの面も、今の位置から、自分の範囲だけで動く。
  /// 2 面の 1 つの取引で行い、相手と同じ高さの空きは高さ 0 に移り、見えている範囲は、その確定で知らせ直す。
  func stopSharingScroll() {
    guard let other = partner else { return }
    transact {
      other.transact {
        flushPending()
        scroll.unshare(other.scroll)
        partner = nil
        other.partner = nil
        leadsScroll = false
        other.leadsScroll = false
        settleGaps()
        other.settleGaps()
      }
    }
  }
}
