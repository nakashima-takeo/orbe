import AppKit

/// 知らせたが、まだ利用者が見ていたと言えないジョブの知らせ。1 件でもある間だけ、Orbe に届く利用者の操作を見張る。
final class MissedJobNotices {
  /// 古い順に並ぶ。
  var notices: [JobNotice] = [] { didSet { updateMonitor() } }
  /// 利用者が、キー・クリック・スクロールのどれかで操作した。
  var onOperation: ((NSEvent) -> Void)?
  private var monitor: Any?

  deinit { monitor.map(NSEvent.removeMonitor) }

  /// 同じきっかけの問題が、直ってからまた起きることがある。1 件に数え、並び順は新しい方に合わせる。
  func add(_ notice: JobNotice) { notices = notices.filter { $0 != notice } + [notice] }

  private func updateMonitor() {
    if notices.isEmpty {
      monitor.map(NSEvent.removeMonitor)
      monitor = nil
    } else if monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(
        matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
      ) { [weak self] event in
        self?.onOperation?(event)
        return event
      }
    }
  }
}
