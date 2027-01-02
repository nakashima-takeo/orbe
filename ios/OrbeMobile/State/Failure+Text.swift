extension Mac.Obstacle {
  var reason: String? {
    switch self {
    case .noAnswer, .unresponsive: nil
    case .macAbsent: "Mac がスリープしていないか、Orbe が起動しているかを確認してください。"
    case .relayLimit: text(on: "Mac") + "日本時間の午前 9 時にリセットされます。"
    case .relayRefused:
      text(on: "Mac") + "Mac の「登録済みのデバイス」にこの iPhone が無い場合は、登録し直してください。"
    case .notRegistered: "この iPhone の登録がありません。登録し直してください。"
    case .outdatedOrbe: "Mac の Orbe を更新してください。"
    case .networkOff, .relayUnreachable, .tailscaleOff: text(on: "Mac")
    }
  }

  func text(on mac: String) -> String {
    switch self {
    case .networkOff: "iPhone がインターネットに接続されていません。"
    case .relayUnreachable: "中継サーバーに接続できません。"
    case .relayLimit: "中継サーバーの 1 日の利用量が、上限に達しました。"
    case .relayRefused: "中継サーバーが接続を受け付けません。"
    case .tailscaleOff: "iPhone の Tailscale が接続されていません。"
    case .macAbsent, .noAnswer, .unresponsive: "\(mac) に接続できません。"
    case .notRegistered: "\(mac) に、この iPhone の登録がありません。登録し直してください。"
    case .outdatedOrbe: "\(mac) の Orbe を更新してください。"
    }
  }
}

extension Failure {
  func text(on mac: String) -> String {
    switch self {
    case .unreachable(let obstacle): "送信できませんでした。" + obstacle.text(on: mac)
    case .noResponse: "\(mac) に届いたかを確認できません。通信状況を確認してください。"
    case .unlisted: "\(mac) に届いたかを確認できません。もう一度送信してください。"
    case .unconfirmed: "\(mac) に届いたかを確認できません。会話を確認してください。"
    case .beingSent: "送信の処理中の予約は、取り消せません。"
    case .undelivered(.closed): "会話が閉じられたため、回答を送信できませんでした。"
    case .undelivered(.agentEnded): "エージェントが終了したため、回答を送信できませんでした。"
    case .undelivered(.macOnly): "この問い合わせには、\(mac) でだけ回答できます。"
    case .unavailable: "\(mac) が受け付けませんでした。時間をおいて、もう一度送信してください。"
    case .invalid: "\(mac) が内容を受け付けませんでした。文章が長い場合は、短くして送信してください。"
    case .refused(let reason): reason
    }
  }
}

extension Failure {
  func text(of operation: AppState.Operation, on mac: String) -> String {
    guard case .cancelQueued = operation else { return text(on: mac) }
    let reason =
      switch self {
      case .unreachable(let obstacle): obstacle.text(on: mac)
      case .beingSent: text(on: mac)
      case .noResponse, .unlisted, .unconfirmed, .undelivered, .unavailable, .invalid, .refused:
        "もう一度取り消してください。"
      }
    return "取り消せませんでした。" + reason
  }
}

extension Failure {
  func textAfterEnding(on mac: String) -> String? {
    switch self {
    case .undelivered(.closed), .undelivered(.agentEnded): text(on: mac)
    case .noResponse, .unconfirmed: Failure.unconfirmed.text(on: mac)
    case .unreachable, .unlisted, .beingSent, .undelivered(.macOnly), .unavailable, .invalid,
      .refused:
      nil
    }
  }
}
