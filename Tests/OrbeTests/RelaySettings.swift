import AppKit
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

// 中継を選べる設定画面。Cloudflare と中継は、どちらも代役につなぐ。
@MainActor
final class RelaySettings {
  static let url = "https://orbe-relay-0123456789abcdef.example.workers.dev"

  let relay: StandInRelay
  let mac: RemoteMac
  let cloudflare = CloudflareFake()
  let installer: RelayInstaller
  let palette: SettingsPaletteModel
  private let notifications = NotificationCenter()

  init(language: Language = .ja, isOnTailnet: Bool, pushKeys: PushKeyStore) throws {
    let relay = try StandInRelay()
    let installation = relay.installation
    let mac = RemoteMac(
      offersRelay: true,
      makeRelayChannel: { RelayChannel(to: installation, allowing: $1) })
    let installer = RelayInstaller(
      clientId: "client", program: try .forTest(), send: cloudflare.send,
      clock: mac.access.clock, notifications: notifications)
    installer.onChange = { [weak mac] in mac?.access.notify() }
    if !isOnTailnet { mac.monitor.change(to: nil) }
    self.relay = relay
    self.mac = mac
    self.installer = installer
    palette = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: [],
      localization: LocalizationStore(language: language),
      remoteAccess: RemoteAccessSettings(
        access: mac.access, installer: installer, pushKeys: pushKeys, chooseKeyFile: { nil }))
  }

  func stop() {
    palette.settleSubpalette()
    installer.leave()
    mac.stop()
    relay.stop()
  }

  var labels: [String] { palette.render.rows.map(\.label) }

  var selected: PaletteModel.RowItem? {
    let render = palette.render
    guard render.rows.indices.contains(render.selected) else { return nil }
    let row = render.rows[render.selected]
    return row.enabled ? row : nil
  }

  func row(_ label: String) -> PaletteModel.RowItem? {
    palette.render.rows.first { $0.label == label }
  }

  func open() { palette.openSubpalette(.remoteAccess) }

  func activate(_ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
    palette.render.selected = try XCTUnwrap(
      labels.firstIndex(of: label), "\(labels)", file: file, line: line)
    palette.render.onActivate()
  }

  func wait(for label: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { labels.contains(label) }, "\(labels)", file: file, line: line)
  }

  func waitUntilRevocationIsGivenUp(file: StaticString = #filePath, line: UInt = #line) {
    for gap in [3, 10, 30] { mac.clock.passPause(TimeInterval(gap), file: file, line: line) }
    pumpMain(
      until: { installer.needsManualRevocation }, "\(labels)", file: file, line: line)
  }

  func saveRelay(programHash: Data? = nil) throws {
    let url = try XCTUnwrap(URL(string: Self.url))
    cloudflare.workers = ["orbe-relay-0123456789abcdef"]
    try mac.access.saveRelay(
      RelayInstallation(
        url: url, token: .remoteNonce(), account: cloudflare.accounts[0],
        programHash: programHash ?? RelayProgram.forTest().hash))
  }

  func returnToOrbe() {
    notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    pumpMain(until: { installer.state.hasReturned }, "前面に戻ったことに気づかない")
  }

  static func answerAuthorization(_ result: [String: String] = ["code": "code"]) throws {
    guard case .url(let page)? = TestIsolation.openedExternally.last else {
      return XCTFail("許可の画面を開いていない")
    }
    let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let address = items.first { $0.name == "redirect_uri" }?.value.flatMap(URL.init(string:))
    let reply = try XCTUnwrap(address).appending(
      queryItems: items.filter { $0.name == "state" }
        + result.map { URLQueryItem(name: $0.key, value: $0.value) })
    _ = try ReturnVisit.open(reply)
  }
}

extension RelayInstaller.State {
  fileprivate var hasReturned: Bool {
    if case .running(_, .authorizing(hasReturned: true)) = self { true } else { false }
  }
}
