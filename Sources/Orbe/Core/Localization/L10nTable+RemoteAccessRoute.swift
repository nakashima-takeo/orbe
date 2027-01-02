import Foundation

extension L10n {
  static let remoteAccessRouteTable: [L10nKey: (ja: String, en: String)] = [
    .settingsRemoteAccessRegisterNote: (
      "iPhone などを QR コードで登録", "Register an iPhone or other device with a QR code"
    ),
    .settingsRoute: ("接続方法", "Connection Method"),
    .settingsRouteBreadcrumb: (
      "‹ ほかのデバイスとの接続 › 接続方法", "‹ Connections with Other Devices › Connection Method"
    ),
    .settingsRouteRelay: ("Cloudflare", "Cloudflare"),
    .settingsRouteTailscale: ("Tailscale", "Tailscale"),
    .settingsRouteQuestion: (
      "接続方法を選んでください。後から変更できます。",
      "Choose a connection method. You can change it later."
    ),
    .settingsRouteRelayNote: (
      "無料のアカウントで使えます。ブラウザーでの許可は、設置が終わると取り消します。",
      "Works with a free account. The browser authorization is revoked once setup is done."
    ),
    .settingsRouteTailscaleNote: (
      "この Mac と登録するデバイスの両方に必要です。",
      "Required on both this Mac and the device you register."
    ),
    .settingsRouteChangeNote: ("%@ での接続に変更します。", "Connections will use %@."),
    .settingsRouteChangeShowsCode: (
      "変更した後の QR コードを、登録済みのデバイスで読み取ってください。",
      "After the change, scan the QR code with your registered devices."
    ),
    .settingsRouteScanLater: (
      "「接続を受け付ける」をオンにし、「デバイスを登録」の QR コードを、"
        + "登録済みのデバイスで読み取ってください。",
      "Turn on “Accept Connections”, then scan the QR code in “Register a Device” with your "
        + "registered devices."
    ),
    .settingsRouteChanged: ("接続方法を変更しました。", "Changed the connection method."),
    .settingsRouteChange: ("変更", "Change"),
    .settingsRouteChangePermission: (
      "ブラウザーで Cloudflare の許可が必要です。",
      "Requires authorizing Cloudflare in the browser."
    ),
    .settingsRouteRescanNote: (
      "登録したデバイスで、「Mac を追加」から読み取ってください。",
      "On each registered device, open the screen for adding a Mac and scan the QR code."
    ),

    .settingsRelay: ("中継サーバー", "Relay Server"),
    .settingsRelayBreadcrumb: (
      "‹ ほかのデバイスとの接続 › 中継サーバー", "‹ Connections with Other Devices › Relay Server"
    ),
    .settingsRelayAuthorizing: (
      "ブラウザーで、Cloudflare の許可を待っています。",
      "Waiting for Cloudflare authorization in the browser."
    ),
    .settingsRelaySelectOneAccount: (
      "アカウントは 1 つだけ選択してください。自分だけのアカウントをお勧めします。",
      "Select only one account. We recommend one that only you use."
    ),
    .settingsRelaySelectAccount: ("「%@」だけを選択してください。", "Select only “%@”."),
    .settingsRelayStuck: (
      "許可した後もこの画面が進まない場合は、Cloudflare の「接続済みアプリケーション」で Orbe の許可を取り消してください。",
      "If this screen doesn’t move on after you authorize Orbe, "
        + "revoke Orbe’s authorization under Connected Applications in Cloudflare."
    ),
    .settingsRelayReopen: ("ブラウザーをもう一度開く", "Open the Browser Again"),
    .settingsRelayReopenNote: ("許可の画面を閉じた場合", "If you closed the authorization page"),
    .settingsRelayInstalling: ("中継サーバーを設置しています。", "Setting up the relay server."),
    .settingsRelayUninstalling: ("中継サーバーを削除しています。", "Deleting the relay server."),
    .settingsRelayConnecting: ("中継サーバーに接続しています。", "Connecting to the relay server."),
    .settingsRelayTakesMinutes: ("数分かかることがあります。", "This can take a few minutes."),
    .settingsRelayTryOtherNetwork: (
      "接続できない場合は、別の回線でお試しください。",
      "If it doesn’t connect, try another network."
    ),
    .settingsRelayInstalled: ("新しい中継サーバーを設置しました。", "Set up a new relay server."),
    .settingsRelayReplaced: (
      "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
      "The relay server had been deleted from Cloudflare, so a new one was set up. "
        + "Register your devices again."
    ),
    .settingsRelayMoved: (
      "中継サーバーの URL が変わりました。", "The relay server’s URL has changed."
    ),

    .settingsRelayDenied: (
      "Cloudflare の許可を得られませんでした", "Cloudflare authorization wasn’t granted"
    ),
    .settingsRelayTimedOut: (
      "Cloudflare の許可を確認できませんでした。"
        + "許可した場合は、「接続済みアプリケーション」で取り消し、"
        + "Workers に覚えの無い変更が無いか確かめてください。",
      "Couldn’t confirm the Cloudflare authorization. If you authorized it, revoke it under "
        + "Connected Applications and check your Workers for changes you didn’t make."
    ),
    .settingsRelaySeveralAccounts: (
      "複数のアカウントが許可されたため、設置を中止しました。"
        + "アカウントは 1 つだけ選択してください。",
      "More than one account was authorized, so setup was stopped. Select only one account."
    ),
    .settingsRelayReceiverFailed: (
      "Cloudflare の許可を受け取る準備ができませんでした（%@）",
      "Couldn’t get ready to receive the Cloudflare authorization (%@)"
    ),
    .settingsRelayNoAccount: (
      "中継サーバーを設置できるアカウントがありません", "No account can host the relay server"
    ),
    .settingsRelayAccountMissing: (
      "「%@」が許可されなかったため、変更しませんでした。許可の画面で、このアカウントを選択してください。",
      "“%@” wasn’t authorized, so nothing was changed. "
        + "Select this account on the authorization page."
    ),
    .settingsRelayUnknown: (
      "保存した中継サーバーの情報が正しくないため、変更できません。",
      "The saved relay server info isn’t valid, so the relay server can’t be changed."
    ),
    .settingsRelayMissing: (
      "中継サーバーが見つかりません。Cloudflare の画面で削除された可能性があります。",
      "The relay server wasn’t found. It may have been deleted in Cloudflare."
    ),
    .settingsRelayRefused: (
      "中継サーバーに拒否されました。もう一度設置してください。",
      "The relay server refused the connection. Set it up again."
    ),
    .settingsRelayUnreachable: ("Cloudflare に接続できませんでした", "Couldn’t connect to Cloudflare"),
    .settingsRelayInstallRejected: (
      "中継サーバーを設置できませんでした（%@）", "Couldn’t set up the relay server (%@)"
    ),
    .settingsRelayUninstallRejected: (
      "中継サーバーを削除できませんでした（%@）", "Couldn’t delete the relay server (%@)"
    ),
    .settingsRelayNotSaved: (
      "中継サーバーの情報を保存できませんでした（%@）", "Couldn’t save the relay server info (%@)"
    ),
    .settingsRelayLeftover: (
      "%1$@。Cloudflare の画面で、%2$@ を削除してください。", "%1$@. Delete %2$@ in Cloudflare."
    ),
    .settingsRelayNotRevoked: (
      "Cloudflare の許可を取り消せませんでした。"
        + "「接続済みアプリケーション」で取り消すか、1 時間で切れるまでお待ちください。",
      "Couldn’t revoke the Cloudflare authorization. Revoke it under Connected Applications, "
        + "or wait 1 hour for it to expire."
    ),
    .settingsRelayOpenConnectedApplications: (
      "「接続済みアプリケーション」を開く", "Open Connected Applications"
    ),

    .settingsRelayNewProgram: ("新しいプログラムがあります", "A new program is available"),
    .settingsRelayNeedsPermission: (
      "変更には、ブラウザーでの許可が必要です。", "Changes require authorization in the browser."
    ),
    .settingsRelayReinstall: ("もう一度設置", "Set Up Again"),
    .settingsRelayReinstallNote: (
      "この版の Orbe のプログラムに置き換えます。登録はそのまま使えます。",
      "Replaces the program with the one in this version of Orbe. Your registrations stay valid."
    ),
    .settingsRelayReinstallDeletesDevices: (
      "Cloudflare で削除されていた場合は、デバイスの登録もすべて削除されます。",
      "If it was deleted in Cloudflare, all device registrations are deleted too."
    ),
    .settingsRelayReplaceNote: ("新しい中継サーバーを設置します。", "Sets up a new relay server."),
    .settingsRelayUpdated: (
      "中継サーバーのプログラムを置き換えました。", "Replaced the relay server’s program."
    ),
    .settingsRelayDelete: ("削除", "Delete"),
    .settingsRelayDeletesDevices: (
      "デバイスの登録もすべて削除されます。", "All device registrations are deleted too."
    ),
    .settingsRelayDeleted: ("中継サーバーを削除しました。", "Deleted the relay server."),
    .settingsRelayForget: ("この Mac の情報だけを削除", "Delete Only This Mac’s Info"),
    .settingsRelayForgetNote: (
      "中継サーバーは残るので、Cloudflare の画面で削除してください。",
      "The relay server stays, so delete it in Cloudflare."
    ),
    .settingsRemoteAccessDeviceFailing: ("接続の失敗が続いています", "Connections keep failing"),
  ]
}
