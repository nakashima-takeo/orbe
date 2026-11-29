import Foundation
import Observation

/// ビュー内 JS ダイアログの種別。
enum BrowserJSDialogKind: Equatable, Sendable {
  case alert(message: String)
  case confirm(message: String)
  case prompt(message: String, defaultText: String)
}

/// ビュー内 JS ダイアログへの応答。
enum BrowserJSDialogResponse: Equatable, Sendable {
  case ok(promptText: String?)
  case cancel
}

/// `WKUIDelegate` の `completionHandler` を必ず 1 回だけ呼び出す単一実行トークン。
/// 明示応答されず破棄されても `deinit` でキャンセル応答し、WebKit の未応答クラッシュを防ぐ。
@MainActor
final class BrowserJSDialogRequest: Identifiable {
  let id = UUID()
  let kind: BrowserJSDialogKind
  let originHost: String
  let showsSuppressOption: Bool

  private var isCompleted = false
  private var onComplete: (@MainActor (BrowserJSDialogResponse) -> Void)?

  init(
    kind: BrowserJSDialogKind,
    originHost: String,
    showsSuppressOption: Bool,
    onComplete: @escaping @MainActor (BrowserJSDialogResponse) -> Void
  ) {
    self.kind = kind
    self.originHost = originHost
    self.showsSuppressOption = showsSuppressOption
    self.onComplete = onComplete
  }

  deinit {
    let pending = onComplete
    let completed = isCompleted
    if !completed, let pending {
      if Thread.isMainThread {
        MainActor.assumeIsolated { pending(.cancel) }
      } else {
        DispatchQueue.main.async {
          pending(.cancel)
        }
      }
    }
  }

  func complete(_ response: BrowserJSDialogResponse) {
    guard !isCompleted else { return }
    isCompleted = true
    let callback = onComplete
    onComplete = nil
    callback?(response)
  }
}

/// タブ単位の JS ダイアログキューと同一文書内連続ダイアログ抑止状態。
@Observable @MainActor
final class BrowserJSDialogQueue {
  static let maxQueuedCount = 4

  private(set) var current: BrowserJSDialogRequest?
  private(set) var suppressDialogsForCurrentDocument = false

  @ObservationIgnored private var pending: [BrowserJSDialogRequest] = []
  @ObservationIgnored private var documentDialogCount = 0
  @ObservationIgnored var onChange: (() -> Void)?

  var hasActiveDialog: Bool { current != nil }

  @discardableResult
  func enqueue(
    kind: BrowserJSDialogKind,
    originHost: String,
    onComplete: @escaping @MainActor (BrowserJSDialogResponse) -> Void
  ) -> Bool {
    let queuedCount = (current != nil ? 1 : 0) + pending.count
    guard !suppressDialogsForCurrentDocument, queuedCount < Self.maxQueuedCount else {
      onComplete(.cancel)
      return false
    }
    documentDialogCount += 1
    let request = BrowserJSDialogRequest(
      kind: kind,
      originHost: originHost,
      showsSuppressOption: documentDialogCount >= 2,
      onComplete: onComplete)
    if current == nil {
      current = request
    } else {
      pending.append(request)
    }
    onChange?()
    return true
  }

  func respondToCurrent(_ response: BrowserJSDialogResponse, suppressFurther: Bool = false) {
    guard let active = current else { return }
    var dropped: [BrowserJSDialogRequest] = []
    if suppressFurther {
      suppressDialogsForCurrentDocument = true
      dropped = pending
      pending.removeAll()
      current = nil
    } else if !pending.isEmpty {
      current = pending.removeFirst()
    } else {
      current = nil
    }
    active.complete(response)
    for req in dropped {
      req.complete(.cancel)
    }
    onChange?()
  }

  func cancelAll() {
    let active = current
    current = nil
    let dropped = pending
    pending.removeAll()
    active?.complete(.cancel)
    for req in dropped {
      req.complete(.cancel)
    }
    if active != nil || !dropped.isEmpty {
      onChange?()
    }
  }

  func resetForNewDocument() {
    cancelAll()
    documentDialogCount = 0
    suppressDialogsForCurrentDocument = false
  }
}
