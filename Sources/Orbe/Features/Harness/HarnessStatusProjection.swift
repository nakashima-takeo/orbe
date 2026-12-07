import Foundation

/// ハーネス状態投影が運ぶ構造化メッセージ（UI 言語切替に即時追従するため固定文言はキー相当で保持）。
enum HarnessProjectedMessage: Equatable, Sendable {
  case text(String)
  case deadlock
  case turnFailed

  func resolve(with localization: LocalizationStore) -> String {
    switch self {
    case .text(let value):
      value
    case .deadlock:
      localization.string(.harnessAttentionDeadlock)
    case .turnFailed:
      localization.string(.harnessAttentionTurnFailed)
    }
  }
}

/// `HarnessHub` の内部 10 値状態・問い合わせ待ち行列・未読完了フラグ・膠着判定から、
/// chrome・Attention・通知・タスク画面・制御 API が共有する 4 値状態を導出する純関数。
struct HarnessStatusProjection: Equatable, Sendable {
  let state: String
  let message: HarnessProjectedMessage?
  let inquirySessionId: String?
  let inquiryCount: Int

  @MainActor
  static func derive(from hub: HarnessHub) -> Self? {
    guard !hub.isClosing else { return nil }
    let sessions = hub.sessions
    let inquiries = hub.inquiries
    let head = hub.currentInquiry
    let deadlocked = !hub.deadlockedChildIds.isEmpty

    if !inquiries.isEmpty
      || sessions.contains(where: { $0.state == .permission || $0.state == .waitingUser })
    {
      return Self(
        state: "waiting",
        message: waitingMessage(for: head),
        inquirySessionId: head?.sessionId,
        inquiryCount: inquiries.count
      )
    }
    if sessions.contains(where: { $0.state == .connecting || $0.state == .working }) {
      return Self(state: "working", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    if hub.hasUnreadCompletion {
      return Self(
        state: "done",
        message: doneMessage(from: hub, deadlocked: deadlocked, rootState: sessions.first?.state),
        inquirySessionId: nil,
        inquiryCount: 0
      )
    }
    if deadlocked {
      return Self(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    if sessions.contains(where: { $0.state == .waitingChild || $0.state == .waitingParent }) {
      return Self(state: "working", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    return Self(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0)
  }

  private static func waitingMessage(for inquiry: HarnessInquiry?) -> HarnessProjectedMessage? {
    guard let inquiry else { return nil }
    switch inquiry.kind {
    case .permission(let permission):
      return sanitize(permission.title).map(HarnessProjectedMessage.text)
    case .question(let questions):
      guard let first = questions.first else { return nil }
      return (sanitize(first.question) ?? sanitize(first.header)).map(HarnessProjectedMessage.text)
    }
  }

  @MainActor
  private static func doneMessage(
    from hub: HarnessHub,
    deadlocked: Bool,
    rootState: HarnessSessionState?
  ) -> HarnessProjectedMessage? {
    if deadlocked { return .deadlock }
    if rootState == .failed { return .turnFailed }
    return sanitize(hub.rootSession.transcript.finalMessage()).map(HarnessProjectedMessage.text)
  }

  private static func sanitize(_ raw: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
