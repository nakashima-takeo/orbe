extension Mac.Obstacle {
  var reason: String? {
    switch self {
    case .noAnswer, .unresponsive: nil
    case .notRegistered: "この iPhone の登録がありません。登録し直してください。"
    case .outdatedOrbe: "Mac の Orbe を更新してください。"
    case .networkOff, .relayUnreachable, .relayLimit, .relayRefused, .macAbsent, .tailscaleOff:
      text(on: "Mac")
    }
  }

  private static let absenceChecks =
    "Mac がスリープしていないか、Orbe が起動しているか、「接続を受け付ける」がオンかを確認してください。"
    + "Mac でこの iPhone の登録を解除した場合や、接続方法を変更した場合は、"
    + "Mac で「デバイスを登録」を選択し、QR コードを読み取ってください。"

  func text(on mac: String) -> String {
    switch self {
    case .networkOff: "iPhone がインターネットに接続されていません。"
    case .relayUnreachable:
      "中継サーバーに接続できません。Mac の Orbe で中継サーバーを削除した場合は、登録し直してください。"
    case .relayLimit: "中継サーバーの 1 日の利用量が、上限に達しました。"
    case .relayRefused:
      "中継サーバーが接続を受け付けません。"
        + "\(mac) の「登録済みのデバイス」にこの iPhone が無い場合は、登録し直してください。"
    case .macAbsent: "\(mac) が応答できる状態ではありません。" + Self.absenceChecks
    case .tailscaleOff: "iPhone の Tailscale が接続されていません。"
    case .noAnswer, .unresponsive: "\(mac) に接続できません。"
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
  func textAfterEnding(on mac: String) -> String? {
    switch self {
    case .undelivered(.closed), .undelivered(.agentEnded): text(on: mac)
    case .noResponse, .unconfirmed: Failure.unconfirmed.text(on: mac)
    case .unreachable, .unlisted, .undelivered(.macOnly), .unavailable, .invalid, .refused: nil
    }
  }
}
