import Foundation

extension L10n {
  static let remoteAccessTable: [L10nKey: (ja: String, en: String)] = [
    .settingsRemoteAccessLabel: ("ほかのデバイスからの接続", "Connections from Other Devices"),
    .settingsRemoteAccessNote: (
      "Tailscale でつながった iPhone などから Orbe を使います",
      "Use Orbe from an iPhone or other device on Tailscale"
    ),
    .settingsRemoteAccessBreadcrumb: (
      "‹ ほかのデバイスからの接続", "‹ Connections from Other Devices"
    ),
    .settingsRemoteAccessRegisterBreadcrumb: (
      "‹ ほかのデバイスからの接続 › 登録", "‹ Connections from Other Devices › Register"
    ),
    .settingsRemoteAccessDeviceBreadcrumb: (
      "‹ ほかのデバイスからの接続 › %@", "‹ Connections from Other Devices › %@"
    ),
    .settingsRemoteAccessListHint: (
      "↵/→ 切替・開く   ←/esc 戻る", "↵/→ Toggle / Open   ←/esc Back"
    ),
    .settingsRemoteAccessActionHint: ("↵ 実行   ←/esc 戻る", "↵ Run   ←/esc Back"),
    .settingsRemoteAccessAccept: ("接続を受け付ける", "Accept Connections"),
    .settingsRemoteAccessOff: (
      "登録済みのデバイスも接続できません", "Registered devices can’t connect either"
    ),
    .settingsRemoteAccessNoDevice: (
      "デバイスを登録すると接続できます", "Register a device to connect"
    ),
    .settingsRemoteAccessListening: (
      "Tailscale で待ち受け中（ポート %lld）", "Listening on Tailscale (port %lld)"
    ),
    .settingsRemoteAccessNoTailnet: ("Tailscale につながっていません", "Not connected to Tailscale"),
    .settingsRemoteAccessPortInUse: (
      "ポート %lld は、ほかのアプリが使用中です", "Port %lld is in use by another app"
    ),
    .settingsRemoteAccessFailed: (
      "待ち受けを開始できませんでした（%@）", "Couldn’t start listening (%@)"
    ),
    .settingsRemoteAccessRegister: ("デバイスを登録", "Register a Device"),
    .settingsRemoteAccessRegisterPaused: (
      "「接続を受け付ける」をオンにすると登録できます", "Turn on “Accept Connections” to register"
    ),
    .settingsRemoteAccessDevices: ("登録済みのデバイス", "Registered Devices"),
    .settingsRemoteAccessDeviceNote: (
      "登録 %@・最後の接続 %@", "Registered %@ · Last connected %@"
    ),
    .settingsRemoteAccessNeverConnected: ("なし", "never"),
    .settingsRemoteAccessScanNote: (
      "Orbe のアプリで QR コードを読み取ってください。", "Scan the QR code with the Orbe app."
    ),
    .settingsRemoteAccessKeepOpenNote: (
      "登録が終わるまで、この画面を開いたままにしてください。",
      "Keep this screen open until the registration is complete."
    ),
    .settingsRemoteAccessPowerNote: (
      "登録したデバイスは、この Mac で任意のコマンドを実行できるのと同じ権限を持ちます。",
      "A registered device has the same power as running any command on this Mac."
    ),
    .settingsRemoteAccessRemaining: ("残り %@", "%@ left"),
    .settingsRemoteAccessCopy: ("登録の情報をコピー", "Copy Registration Info"),
    .settingsRemoteAccessExpired: ("期限切れ", "Expired"),
    .settingsRemoteAccessRenew: ("新しい QR コードを表示", "Show New QR Code"),
    .settingsRemoteAccessRegistered: ("%@ を登録しました", "Registered %@"),
    .settingsRemoteAccessRegisterNoTailnet: (
      "この Mac が Tailscale につながっていません。つなぐと QR コードが表示されます。",
      "This Mac isn’t connected to Tailscale. The QR code appears once it connects."
    ),
    .settingsRemoteAccessUnregisterNote: (
      "接続がすぐに切れます。もう一度使うには、登録し直してください。",
      "Disconnects right away. Register the device again to use it."
    ),
    .settingsRemoteAccessUnregisterFailed: (
      "登録を解除できませんでした（%@）", "Couldn’t unregister (%@)"
    ),
    .settingsRemoteAccessSaveFailed: (
      "設定を保存できませんでした（%@）", "Couldn’t save the settings (%@)"
    ),
    .pushWaiting: ("エージェントが入力を待っています", "An agent is waiting for your input"),
    .pushJobWaiting: ("ジョブが確認を待っています", "A job is waiting for confirmation"),
    .pushDone: ("エージェントの応答が完了しました", "An agent finished responding"),
    .conversationStartQuitting: ("Orbe は終了処理中です。", "Orbe is quitting."),
    .conversationStartDetecting: (
      "使えるエージェントを検出しています。少し待ってから、もう一度始めてください。",
      "Orbe is still detecting agents. Try again in a moment."
    ),
    .conversationStartAgentUnavailable: (
      "選んだエージェントは、この workspace では使えません。",
      "The selected agent isn’t available in this workspace."
    ),
    .conversationStartTerminalsUnavailable: (
      "端末を開けません。Mac で Orbe の端末の状態を確認してください。",
      "Terminals can’t be opened. Check the terminal status in Orbe on your Mac."
    ),
    .conversationStartTabClosed: (
      "エージェントが終了したか、タブが閉じられました。",
      "The agent quit or its tab was closed."
    ),
    .conversationStartAgentExited: (
      "エージェントが起動の直後に終了しました。",
      "The agent quit right after starting."
    ),
    .conversationStartCancelled: ("接続が取り消されました。", "The connection was cancelled."),
  ]
}
