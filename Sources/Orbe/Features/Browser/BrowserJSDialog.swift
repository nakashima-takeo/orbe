import Foundation

/// ビュー内 JS ダイアログの種別。
enum BrowserJSDialogKind: Equatable, Sendable {
  static let maxTextLength = 2048

  case alert(message: String)
  case confirm(message: String)
  case prompt(message: String, defaultText: String)

  var sanitized: BrowserJSDialogKind {
    switch self {
    case .alert(let message):
      .alert(message: Self.sanitizeText(message, preservingNewlines: true))
    case .confirm(let message):
      .confirm(message: Self.sanitizeText(message, preservingNewlines: true))
    case .prompt(let message, let defaultText):
      .prompt(
        message: Self.sanitizeText(message, preservingNewlines: true),
        defaultText: Self.sanitizeText(defaultText, preservingNewlines: false))
    }
  }

  /// Bidi 書式文字と制御文字を除去し、文字数上限と O(1) 走査上限へ収める。
  /// 本文では改行 `\n`（および行・段落区切りの `\n` 正規化）のみ保持し、単一行入力では除去する。
  static func sanitizeText(
    _ raw: String, limit: Int = maxTextLength, preservingNewlines: Bool
  ) -> String {
    guard limit > 0, !raw.isEmpty else { return "" }
    let maxScanned = limit.multipliedReportingOverflow(by: 4).overflow ? Int.max : limit * 4
    var result = ""
    let capacityHint = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    result.reserveCapacity(min(capacityHint, maxScanned))
    var count = 0
    var scanned = 0
    for scalar in raw.unicodeScalars {
      if count >= limit || scanned >= maxScanned { break }
      scanned += 1
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control:
        if preservingNewlines && scalar == "\n" {
          result.unicodeScalars.append(scalar)
          count += 1
        }
      case .lineSeparator, .paragraphSeparator:
        if preservingNewlines {
          result.append("\n")
          count += 1
        }
      default:
        result.unicodeScalars.append(scalar)
        count += 1
      }
    }
    return result
  }
}

/// ビュー内 JS ダイアログへの応答。
enum BrowserJSDialogResponse: Equatable, Sendable {
  case ok(promptText: String?)
  case cancel
}

/// ビュー内 JS ダイアログの UI 表示用スナップショット（`WKUIDelegate` 完了トークンを保持しない値型）。
struct BrowserJSDialogPresentation: Equatable, Identifiable, Sendable {
  let id: UUID
  let kind: BrowserJSDialogKind
  let originHost: String?
  let showsSuppressOption: Bool
}

/// `WKUIDelegate` の `completionHandler` を必ず 1 回だけ呼び出す単一実行トークン。
/// 明示応答されず破棄されても `deinit` でキャンセル応答し、WebKit の未応答クラッシュを防ぐ。
@MainActor
private final class BrowserJSDialogRequest {
  let presentation: BrowserJSDialogPresentation

  private var isCompleted = false
  private var onComplete: (@MainActor (BrowserJSDialogResponse) -> Void)?

  init(
    presentation: BrowserJSDialogPresentation,
    onComplete: @escaping @MainActor (BrowserJSDialogResponse) -> Void
  ) {
    self.presentation = presentation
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
@MainActor
final class BrowserJSDialogQueue {
  static let maxQueuedCount = 4

  var current: BrowserJSDialogPresentation? { activeRequest?.presentation }
  private(set) var suppressDialogsForCurrentDocument = false

  private var activeRequest: BrowserJSDialogRequest?
  private var pending: [BrowserJSDialogRequest] = []
  private var documentDialogCount = 0
  var onChange: (() -> Void)?

  @discardableResult
  func enqueue(
    kind: BrowserJSDialogKind,
    originHost: String?,
    onComplete: @escaping @MainActor (BrowserJSDialogResponse) -> Void
  ) -> Bool {
    let queuedCount = (activeRequest != nil ? 1 : 0) + pending.count
    guard !suppressDialogsForCurrentDocument, queuedCount < Self.maxQueuedCount else {
      onComplete(.cancel)
      return false
    }
    documentDialogCount += 1
    let normalizedOrigin = originHost.flatMap { $0.isEmpty ? nil : $0 }
    let presentation = BrowserJSDialogPresentation(
      id: UUID(),
      kind: kind.sanitized,
      originHost: normalizedOrigin,
      showsSuppressOption: documentDialogCount >= 2)
    let request = BrowserJSDialogRequest(presentation: presentation, onComplete: onComplete)
    if activeRequest == nil {
      activeRequest = request
    } else {
      pending.append(request)
    }
    onChange?()
    return true
  }

  func respondToCurrent(_ response: BrowserJSDialogResponse, suppressFurther: Bool = false) {
    guard let active = activeRequest else { return }
    var dropped: [BrowserJSDialogRequest] = []
    if suppressFurther {
      suppressDialogsForCurrentDocument = true
      dropped = pending
      pending.removeAll()
      activeRequest = nil
    } else if !pending.isEmpty {
      activeRequest = pending.removeFirst()
    } else {
      activeRequest = nil
    }
    active.complete(response)
    for req in dropped {
      req.complete(.cancel)
    }
    onChange?()
  }

  func cancelAll() {
    let active = activeRequest
    activeRequest = nil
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
