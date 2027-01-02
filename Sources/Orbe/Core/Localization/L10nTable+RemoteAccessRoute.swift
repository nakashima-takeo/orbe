import Foundation

extension L10n {
  static let remoteAccessRouteTable: [L10nKey: (ja: String, en: String)] = [
    .settingsRemoteAccessRegisterNote: (
      "iPhone などのデバイスを、QR コードで登録します。",
      "Register an iPhone or other device with a QR code."
    ),
    .settingsRoute: ("接続方法", "Connection Method"),
    .settingsRouteBreadcrumb: (
      "‹ ほかのデバイスからの接続 › 接続方法", "‹ Connections from Other Devices › Connection Method"
    ),
    .settingsRouteRelay: ("Cloudflare", "Cloudflare"),
    .settingsRouteTailscale: ("Tailscale", "Tailscale"),
    .settingsRouteQuestion: (
      "登録するデバイスでも、Tailscale を使用していますか。",
      "Is Tailscale also in use on the device you’re registering?"
    ),
    .settingsRouteUsesTailscale: ("使用している", "In Use"),
    .settingsRouteUsesTailscaleNote: (
      "この Mac と直接つなぎます。次の画面に QR コードを表示します。",
      "Connects directly to this Mac. The next screen shows a QR code."
    ),
    .settingsRouteNoTailscale: ("使用していない、または分からない", "Not in Use, or Not Sure"),
    .settingsRouteRegisterWithTailscale: ("Tailscale を使用して登録", "Register with Tailscale"),
    .settingsRouteRegisterWithTailscaleNote: (
      "Cloudflare のアカウントは必要ありません。この Mac とデバイスの両方で、Tailscale に接続してください。",
      "No Cloudflare account needed. Connect both this Mac and the device to Tailscale."
    ),
    .settingsRouteRegisterWithoutTailscale: (
      "Tailscale を使用せずに登録", "Register without Tailscale"
    ),
    .settingsRouteChangeToTailscale: (
      "Tailscale での接続に変更します。この Mac とデバイスの両方で、Tailscale に接続してください。",
      "Connections will use Tailscale. Connect both this Mac and your devices to Tailscale."
    ),
    .settingsRouteChangeToRelay: (
      "Cloudflare を使用した接続に変更します。", "Connections will go through Cloudflare."
    ),
    .settingsRouteChangeKeepsDevices: (
      "登録はそのまま使えます。変更した後に表示する QR コードを、登録したデバイスで読み取ってください。",
      "Your registrations stay valid. After the change, scan the QR code shown here "
        + "with each registered device."
    ),
    .settingsRouteChange: ("変更", "Change"),
    .settingsRouteRescanNote: (
      "登録したデバイスで、「Mac を追加」から読み取ってください。",
      "On each registered device, open the screen for adding a Mac and scan the QR code."
    ),

    .settingsRelay: ("中継サーバー", "Relay Server"),
    .settingsRelayBreadcrumb: (
      "‹ ほかのデバイスからの接続 › 中継サーバー", "‹ Connections from Other Devices › Relay Server"
    ),
    .settingsRelayPermission: (
      "Cloudflare のアカウント（無料で作成できます）を使用して、iPhone などのデバイスとつなぎます。"
        + "ブラウザーで、選択したアカウントのすべての Workers を作成・変更・削除でき、"
        + "そこから使用できるデータも読み書きできる許可を求めます。許可は、準備が終わると取り消します。"
        + "アカウントは 1 つだけ選択してください。"
        + "ほかの Workers やデータを置いていない、自分だけのアカウントをお勧めします。",
      "Connects an iPhone or other device through your Cloudflare account (free to create). "
        + "In the browser, Orbe asks for authorization to create, change, and delete all Workers "
        + "in the account you select, and to read and write the data they can use. "
        + "Orbe revokes the authorization once setup is done. Select only one account. "
        + "We recommend an account that only you use, with no other Workers or data."
    ),
    .settingsRelayAccountPermission: (
      "ブラウザーで、「%@」のすべての Workers を作成・変更・削除でき、そこから使用できるデータも読み書きできる許可を求め、"
        + "終わると取り消します。許可の画面では、このアカウントだけを選択してください。",
      "In the browser, Orbe asks for authorization to create, change, and delete all Workers "
        + "in “%@”, and to read and write the data they can use, and revokes it when done. "
        + "Select only this account on the authorization page."
    ),
    .settingsRelayAuthorizing: (
      "ブラウザーで、Cloudflare の許可を待っています。アカウントを 1 つだけ選択して許可し、この画面に戻ってください。",
      "Waiting for Cloudflare authorization in the browser. "
        + "Select only one account, authorize Orbe, and return to this screen."
    ),
    .settingsRelayAccountAuthorizing: (
      "ブラウザーで、Cloudflare の許可を待っています。「%@」だけを選択して許可し、この画面に戻ってください。",
      "Waiting for Cloudflare authorization in the browser. "
        + "Select only “%@”, authorize Orbe, and return to this screen."
    ),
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
      "この回線から接続できない可能性があります。別の回線でお試しください。",
      "This network may be blocking the connection. Try another network."
    ),
    .settingsRelayInstalled: (
      "中継サーバーを「%@」に設置しました。", "The relay server is set up in “%@”."
    ),
    .settingsRelayReplaced: (
      "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
      "The relay server had been deleted from Cloudflare, so a new one was set up. "
        + "Register your devices again."
    ),
    .settingsRelayMoved: (
      "中継サーバーの URL が変わりました。登録したデバイスで、「Mac を追加」から読み取ってください。",
      "The relay server’s URL has changed. "
        + "On each registered device, open the screen for adding a Mac and scan the QR code."
    ),

    .settingsRelayDenied: (
      "Cloudflare の許可を得られませんでした", "Cloudflare authorization wasn’t granted"
    ),
    .settingsRelayTimedOut: (
      "Cloudflare の許可を確認できませんでした。", "Couldn’t confirm the Cloudflare authorization."
    ),
    .settingsRelaySeveralAccounts: (
      "複数のアカウントが許可されたため、設置を中止しました。"
        + "アカウントを 1 つだけ選択して、もう一度許可してください。",
      "More than one account was authorized, so setup was stopped. "
        + "Select only one account and authorize Orbe again."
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
        + "Cloudflare の「接続済みアプリケーション」（Connected Applications）で、Orbe の許可を取り消してください。"
        + "取り消さなくても、許可は 1 時間で切れます。",
      "Couldn’t revoke the Cloudflare authorization. "
        + "Revoke Orbe’s authorization under Connected Applications in Cloudflare. "
        + "Even if you don’t, the authorization expires in 1 hour."
    ),
    .settingsRelayOpenConnectedApplications: (
      "「接続済みアプリケーション」を開く", "Open Connected Applications"
    ),

    .settingsRelayNewProgram: ("新しいプログラムがあります", "A new program is available"),
    .settingsRelayReinstall: ("もう一度設置", "Set Up Again"),
    .settingsRelayReinstallNote: (
      "中継サーバーのプログラムを、この版の Orbe のものに置き換えます。登録はそのまま使えます。",
      "Replaces the relay server’s program with the one in this version of Orbe. "
        + "Your registrations stay valid."
    ),
    .settingsRelayReinstallDeletesDevices: (
      "中継サーバーが Cloudflare から削除されていた場合は、新しく設置し、デバイスの登録をすべて削除します。",
      "If the relay server was deleted from Cloudflare, Orbe sets up a new one "
        + "and deletes all device registrations."
    ),
    .settingsRelayReplaceNote: (
      "新しい中継サーバーを設置します。デバイスの登録はすべて削除されるため、登録し直してください。",
      "Sets up a new relay server. All device registrations are deleted, so register them again."
    ),
    .settingsRelayUpdated: (
      "中継サーバーのプログラムを置き換えました。", "Replaced the relay server’s program."
    ),
    .settingsRelayDelete: ("削除", "Delete"),
    .settingsRelayDeleteNote: (
      "Cloudflare から中継サーバーを削除します。", "Deletes the relay server from Cloudflare."
    ),
    .settingsRelayDeletesDevices: (
      "デバイスの登録もすべて削除されます。", "All device registrations are deleted too."
    ),
    .settingsRelayDeleted: ("中継サーバーを削除しました。", "Deleted the relay server."),
    .settingsRelayForget: ("この Mac の情報だけを削除", "Delete Only This Mac’s Info"),
    .settingsRelayForgetNote: (
      "中継サーバーは Cloudflare に残ります。Cloudflare の画面で削除してください。",
      "The relay server stays in Cloudflare. Delete it there."
    ),
    .settingsRelayForgetsDevices: (
      "デバイスの登録はすべて削除されます。", "All device registrations are deleted."
    ),
    .settingsRemoteAccessDeviceFailing: ("接続の失敗が続いています", "Connections keep failing"),
  ]
}
