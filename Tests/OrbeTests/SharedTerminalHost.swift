import OrbePaths
import OrbeTestSupport

@testable import Orbe

enum SharedTerminalHost {
  private struct WeakTerminals {
    weak var terminals: HostTerminals?
  }

  private static let host = Result { try TestTerminalHost(at: TestScratch.root) }
  private nonisolated(unsafe) static var made: [WeakTerminals] = []

  // stopAll() は呼ばない。端末ホストを強制終了する処理が、テストのプロセスを終わらせる。
  static func makeTerminals() -> HostTerminals {
    if case .failure(let error) = host { fatalError("テスト用の端末ホストを始められない: \(error)") }
    let paths = TerminalHostPaths(stateDirectory: TestScratch.root)
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link)
    terminals.start(stoppingRemainingHost: false)
    made.append(WeakTerminals(terminals: terminals))
    return terminals
  }

  static func closeTerminals() {
    made.compactMap(\.terminals).flatMap(\.terminals).forEach { $0.close() }
    // 解放されないウィンドウは、テストが終わった後にも端末を作りうる。次のテストの後片付けで閉じるために残す。
    made.removeAll { $0.terminals == nil }
  }
}
