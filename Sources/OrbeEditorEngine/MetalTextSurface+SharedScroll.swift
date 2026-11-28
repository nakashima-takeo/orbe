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

  /// スクロールを共にするのをやめる（共にしていなければ何もしない）。どちらの面も、今の位置から、自分の範囲だけで動く。
  /// 2 面の 1 つの取引で行い、相手と同じ高さの空きは高さが 0 になり、見えている範囲は、その確定で知らせ直す。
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
        transaction?.leftPartner = true
        other.transaction?.leftPartner = true
        settleGaps()
        other.settleGaps()
      }
    }
  }
}
