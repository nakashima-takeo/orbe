import Foundation

extension L10n {
  static let remoteAccessTable: [L10nKey: (ja: String, en: String)] = [
    .relayAuthorizationReceived: (
      "許可の結果を Orbe で受け取りました。この画面を閉じて、Orbe に戻ってください。",
      "Orbe received the result of the authorization. Close this page and return to Orbe."
    ),
    .settingsRemoteAccessLabel: ("ほかのデバイスとの接続", "Connections with Other Devices"),
    .settingsRemoteAccessNote: (
      "iPhone などのデバイスから、この Mac の Orbe を使います",
      "Use Orbe on this Mac from an iPhone or other device"
    ),
    .settingsRemoteAccessBreadcrumb: (
      "‹ ほかのデバイスとの接続", "‹ Connections with Other Devices"
    ),
    .settingsRemoteAccessRegisterBreadcrumb: (
      "‹ ほかのデバイスとの接続 › 登録", "‹ Connections with Other Devices › Register"
    ),
    .settingsRemoteAccessDeviceBreadcrumb: (
      "‹ ほかのデバイスとの接続 › %@", "‹ Connections with Other Devices › %@"
    ),
    .settingsRemoteAccessListHint: (
      "↵/→ 切替・開く   ←/esc 戻る", "↵/→ Toggle / Open   ←/esc Back"
    ),
    .settingsRemoteAccessActionHint: ("↵ 実行   ←/esc 戻る", "↵ Run   ←/esc Back"),
    .settingsRemoteAccessAccept: ("接続を受け付ける", "Accept Connections"),
    .settingsRemoteAccessOff: (
      "登録済みのデバイスは接続できず、通知も届きません",
      "Registered devices can’t connect or get notifications"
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
    .settingsRemoteAccessRelayConnecting: (
      "中継サーバーに接続しています", "Connecting to the relay server"
    ),
    .settingsRemoteAccessRelayWaiting: ("接続を待っています", "Waiting for connections"),
    .settingsRemoteAccessRelayUnreachable: (
      "中継サーバーに接続できません", "Can’t connect to the relay server"
    ),
    .settingsRemoteAccessRelayMissing: (
      "中継サーバーが見つかりません。「中継サーバー」から、もう一度設置してください。",
      "The relay server wasn’t found. Set it up again from “Relay Server”."
    ),
    .settingsRemoteAccessRelayRefused: (
      "中継サーバーに拒否されました。「中継サーバー」から、もう一度設置してください。",
      "The relay server refused the connection. Set it up again from “Relay Server”."
    ),
    .settingsRemoteAccessRelayLimitReached: (
      "Cloudflare の無料枠の上限に達しました。%@に戻ります。",
      "The Cloudflare free plan limit has been reached. It resets at %@."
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
    .settingsRemoteAccessPowerNote: (
      "登録したデバイスは、この Mac でコマンドを実行できます。",
      "A registered device can run commands on this Mac."
    ),
    .settingsRemoteAccessRemaining: ("残り %@", "%@ left"),
    .settingsRemoteAccessCopy: ("QR コードの内容をコピー", "Copy QR Code Content"),
    .settingsRemoteAccessCopyNote: ("カメラで読み取れない場合", "If the camera can’t scan it"),
    .settingsRemoteAccessExpired: ("期限切れ", "Expired"),
    .settingsRemoteAccessConfirmNote: (
      "デバイスに同じ番号が表示されていることを確認してください。",
      "Check that the device shows the same number."
    ),
    .settingsRemoteAccessReconnecting: (
      "デバイスとの接続が切れています。再接続を待っています。",
      "The device is disconnected. Waiting for it to reconnect."
    ),
    .settingsRemoteAccessDecline: ("登録しない", "Don’t Register"),
    .settingsRemoteAccessDifferentCode: (
      "番号が違う場合、またはデバイスに番号が表示されていない場合",
      "If the number is different or the device shows no number"
    ),
    .settingsRemoteAccessApprove: ("登録", "Register"),
    .settingsRemoteAccessSameCode: ("番号が同じ場合", "If the number is the same"),
    .settingsRemoteAccessApproved: (
      "登録しました。デバイスに番号が表示されている場合は、「同じ番号が表示されている」を選んでください。",
      "Registered. If the device still shows the number, confirm there that it’s the same."
    ),
    .settingsRemoteAccessHadDifferentCode: (
      "番号が違っていた場合、またはデバイスに番号が一度も表示されなかった場合",
      "If the number was different or never appeared on the device"
    ),
    .settingsRemoteAccessClose: ("閉じる", "Close"),
    .settingsRemoteAccessDeclined: ("QR コードを無効にしました", "The QR code is no longer valid"),
    .settingsRemoteAccessTriedTooOften: (
      "登録を何度もやり直したため、QR コードを無効にしました",
      "Registration was retried too many times, so the QR code is no longer valid"
    ),
    .settingsRemoteAccessUnregistered: ("登録を解除しました", "Unregistered"),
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
    .settingsSaveFailed: ("設定を保存できませんでした（%@）", "Couldn’t save the settings (%@)"),
    .settingsRemoteAccessNotSaved: (
      "設定を保存できませんでした（%@）。次に変更したときと、Orbe の終了時に、もう一度保存します。",
      "Couldn’t save the settings (%@). Orbe tries again at the next change and when you quit."
    ),
    .settingsRemoteAccessRegisterNotSaved: (
      "設定を保存できなかったため、デバイスを登録できませんでした（%@）。もう一度登録してください。",
      "Couldn’t save the settings, so the device wasn’t registered (%@). Register it again."
    ),
    .settingsRemoteAccessKeyFailed: (
      "暗号化に使う鍵を作成できませんでした（%@）。"
        + "再試行しても作成できない場合は、Mac を再起動してください。",
      "Couldn’t create the encryption key (%@). If retrying doesn’t help, restart your Mac."
    ),
    .pushWaiting: ("エージェントが入力を待っています", "An agent is waiting for your input"),
    .pushJobWaiting: ("ジョブが確認を待っています", "A job is waiting for confirmation"),
    .pushDone: ("エージェントのターンが終わりました", "An agent’s turn has ended"),
    .pushConnectFailed: ("エージェントの接続に失敗しました", "An agent couldn’t connect"),
    .settingsPushKey: ("iPhone への通知", "iPhone Notifications"),
    .settingsPushKeyBreadcrumb: (
      "‹ ほかのデバイスとの接続 › iPhone への通知",
      "‹ Connections with Other Devices › iPhone Notifications"
    ),
    .settingsPushKeyNone: ("未設定", "Not Set Up"),
    .settingsPushKeySet: ("設定済み", "Set Up"),
    .settingsPushKeyId: ("鍵の ID: %@", "Key ID: %@"),
    .settingsPushKeyRejected: ("Apple に拒否されました: %@", "Rejected by Apple: %@"),
    .settingsPushKeyNote: (
      "Apple Developer で作った鍵（.p8）を取り込むと、待ちと完了が iPhone に届きます。",
      "Import a key (.p8) created on Apple Developer to get notified on your iPhone when an "
        + "agent is waiting or done."
    ),
    .settingsPushKeyChoose: ("鍵のファイルを選択", "Choose Key File"),
    .settingsPushKeyDelete: ("鍵を削除", "Delete Key"),
    .settingsPushKeyDeleteNote: (
      "この Mac からの通知が止まります。戻すには、元のファイルが必要です。",
      "Stops notifications from this Mac. Restoring needs the original file."
    ),
    .settingsPushKeyDeleteFailed: ("鍵を削除できませんでした（%@）", "Couldn’t delete the key (%@)"),
    .settingsPushKeyUnknownId: (
      "ファイル名から鍵の ID を読み取れません。ダウンロードしたときの名前（AuthKey_ で始まる名前）に戻してください。",
      "Can’t read the key ID from the file name. Restore the name it was downloaded with (starting with AuthKey_)."
    ),
    .settingsPushKeyUnreadable: (
      "このファイルは、鍵として読み取れません", "Can’t read this file as a key"
    ),
    .settingsPushStatus: ("通知", "Notifications"),
    .settingsPushNoDestination: (
      "宛先が未登録です。デバイスで Orbe のアプリを開き、通知を許可してください。",
      "No destination yet. Open the Orbe app on the device and allow notifications."
    ),
    .settingsPushDestinationInvalid: (
      "宛先が無効になりました。デバイスで Orbe のアプリを開くと、登録し直されます。",
      "The destination is no longer valid. Open the Orbe app on the device to renew it."
    ),
    .settingsPushLastSent: ("最後の通知 %@", "Last notification %@"),
    .settingsPushNothingSent: ("まだ通知はありません", "No notifications yet"),
    .settingsPushFailed: ("送れませんでした（%1$@）: %2$@", "Couldn’t send (%1$@): %2$@"),
    .settingsPushReasonInvalidKey: (
      "鍵が無効か、アプリとは別のチームの鍵です", "The key is invalid or belongs to another team"
    ),
    .settingsPushReasonOtherEnvironment: (
      "鍵の環境（開発用・本番用）が、アプリと合っていません",
      "The key is for a different environment (development or production)"
    ),
    .settingsPushReasonOtherApp: ("この鍵では Orbe のアプリに送れません", "This key can’t send to the Orbe app"),
    .settingsPushReasonClock: (
      "Mac の時刻がずれています。時刻を直してからデバイスで Orbe のアプリを開くと、送信を再開します。",
      "This Mac’s clock is off. Fix it, then open the Orbe app on the device to resume."
    ),
    .conversationStartQuitting: (
      "Orbe を終了したため、始められませんでした。", "Couldn’t start because Orbe quit."
    ),
    .conversationStartStopped: ("取り消しました。", "Cancelled."),
    .conversationStartDetecting: (
      "使えるエージェントを検出しています。少し待ってから、もう一度始めてください。",
      "Orbe is still detecting agents. Try again in a moment."
    ),
    .conversationStartAgentUnavailable: (
      "このエージェントは、この workspace では使えません。",
      "This agent isn’t available in this workspace."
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
    .conversationStartNotSaved: ("この会話は保存されていません。", "This conversation isn’t saved."),
    .conversationStartSourceNotFound: (
      "選んだ候補が見つかりません。一覧を読み込み直してください。",
      "The selected item wasn’t found. Reload the list."
    ),
    .conversationStartWorktreeBusy: (
      "worktree（%@）を作成または削除しています。終わってから、もう一度始めてください。",
      "The worktree (%@) is being created or deleted. Start again after that finishes."
    ),
    .conversationStartWorktreeIncomplete: (
      "worktree（%@）の作成が完了していないため、始められません。Mac で確認してください。",
      "Can’t start because the worktree (%@) hasn’t finished being created. Check it on your Mac."
    ),
    .conversationStartWorkspaceClosed: (
      "workspace が閉じられました。", "The workspace was closed."
    ),
    .conversationStartWorktreeLeft: (
      "作成した worktree を削除できませんでした: %@", "Couldn’t delete the worktree that was created: %@"
    ),
    .conversationStartBranchLeft: (
      "作成したブランチを削除できませんでした: %@", "Couldn’t delete the branch that was created: %@"
    ),
    .instructionQueueFull: (
      "予約した指示が %lld 件あります。送られるか取り消されると、追加できます。",
      "%lld instructions are already queued. Add more after one is sent or cancelled."
    ),
    .startSourcesOverdue: (
      "取得に時間がかかっています。読み込み直すと、続きが表示されます。",
      "This is taking a while. Reload to see the rest."
    ),
  ]
}
