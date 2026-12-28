import OrbePaths
import OrbeTestSupport

@testable import Orbe

enum SharedTerminalHost {
  private struct WeakTerminals {
    weak var terminals: HostTerminals?
  }

  // 止めると、後のテストは端末を起動できない。止めた側も、相手であるテストのプロセスを強制終了する。
  private static let host = Result {
    try TestTerminalHost(
      at: TestScratch.root,
      onStop: { fatalError("すべてのテストで共有する端末ホストを止めた。止める動きは、代役の端末か、テストごとの端末ホストで確かめる") })
  }
  private nonisolated(unsafe) static var made: [WeakTerminals] = []

  static func makeTerminals() -> HostTerminals {
    if case .failure(let error) = host { fatalError("テスト用の端末ホストを始められない: \(error)") }
    let paths = TerminalHostPaths(stateDirectory: TestScratch.root)
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link, hostState: .connected)
    made.append(WeakTerminals(terminals: terminals))
    return terminals
  }

  static func closeTerminals() {
    made.compactMap(\.terminals).flatMap(\.terminals).forEach { $0.close() }
    // 解放されないウィンドウは、テストが終わった後にも端末を作りうる。次のテストの後片付けで閉じるために残す。
    made.removeAll { $0.terminals == nil }
  }
}
