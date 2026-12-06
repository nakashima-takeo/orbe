import Darwin
import Foundation

/// プロセスの同一性（PID 再利用によるキャッシュ誤判定を防ぐため開始時刻を併記する）。
struct BrowserLiveProcessIdentity: Hashable, Sendable {
  let pid: pid_t
  let startSec: UInt64
  let startUsec: UInt64
}

/// ループバック限定の HTTP プローブ接続先アドレス。
enum BrowserLiveProbeAddress: Hashable, Sendable {
  case ipv4(String)
  case ipv6(String)

  var hostString: String {
    switch self {
    case .ipv4(let host), .ipv6(let host): host
    }
  }

  var isStandardLoopback: Bool {
    switch self {
    case .ipv4(let host): host == "127.0.0.1"
    case .ipv6(let host): host == "::1"
    }
  }
}

/// ループバック到達アドレスとソケットバインド種別（特定アドレス指定かワイルドカードか）。
struct BrowserLiveSocketBinding: Hashable, Sendable {
  let address: BrowserLiveProbeAddress
  let isWildcard: Bool

  static func specific(_ address: BrowserLiveProbeAddress) -> Self {
    Self(address: address, isWildcard: false)
  }

  static func wildcard(_ address: BrowserLiveProbeAddress) -> Self {
    Self(address: address, isWildcard: true)
  }
}

/// 同一ポート上の全自ユーザー PID のループバック待ち受け所有集合。
struct BrowserLivePortOwnership: Equatable, Sendable {
  var specificIPv6PIDs: Set<pid_t> = []
  var specificIPv4PIDs: Set<pid_t> = []
  var anyIPv6PIDs: Set<pid_t> = []
  var anyIPv4PIDs: Set<pid_t> = []

  mutating func record(pid: pid_t, bindings: [BrowserLiveSocketBinding]) {
    for binding in bindings {
      switch binding.address {
      case .ipv6("::1"):
        anyIPv6PIDs.insert(pid)
        if !binding.isWildcard {
          specificIPv6PIDs.insert(pid)
        }
      case .ipv4("127.0.0.1"):
        anyIPv4PIDs.insert(pid)
        if !binding.isWildcard {
          specificIPv4PIDs.insert(pid)
        }
      default:
        break
      }
    }
  }

  func hasOtherSpecificIPv6(excluding groupPIDs: Set<pid_t>) -> Bool {
    !specificIPv6PIDs.isSubset(of: groupPIDs)
  }

  func hasOtherSpecificIPv4(excluding groupPIDs: Set<pid_t>) -> Bool {
    !specificIPv4PIDs.isSubset(of: groupPIDs)
  }

  func hasOtherAnyIPv6(excluding groupPIDs: Set<pid_t>) -> Bool {
    !anyIPv6PIDs.isSubset(of: groupPIDs)
  }

  func hasOtherAnyIPv4(excluding groupPIDs: Set<pid_t>) -> Bool {
    !anyIPv4PIDs.isSubset(of: groupPIDs)
  }
}

/// OS 観測層（`BrowserLiveEngine`）の不変個体キー。
/// 標準ループバックは不変の `"localhost"`、非標準ループバックは実 IP を `baseHost` に持ち、動的 `displayHost` を含まない。
struct BrowserLiveObservedKey: Hashable, Comparable, Sendable {
  let worktreeRoot: String
  let baseHost: String
  let port: UInt16

  static func < (lhs: BrowserLiveObservedKey, rhs: BrowserLiveObservedKey) -> Bool {
    (lhs.worktreeRoot, lhs.baseHost, lhs.port) < (rhs.worktreeRoot, rhs.baseHost, rhs.port)
  }
}

/// workspace 投影層（`BrowserLiveStore`）の不変個体キー。動的 `displayHost` を含まない。
struct BrowserLiveEndpointKey: Hashable, Sendable {
  let workspaceId: UUID
  let worktreeRoot: String
  let baseHost: String
  let port: UInt16
}

/// 監視対象 worktree に一致したローカル TCP LISTEN ソケット（代表 PID へ畳み込み済み）。
struct BrowserLiveListeningSocket: Equatable, Sendable {
  let worktreeRoot: String
  let displayHost: String
  let port: UInt16
  let identity: BrowserLiveProcessIdentity
  let probeAddresses: [BrowserLiveProbeAddress]

  var observedKey: BrowserLiveObservedKey {
    BrowserLiveObservedKey(
      worktreeRoot: worktreeRoot,
      baseHost: BrowserLivePortFilter.baseHost(for: displayHost),
      port: port)
  }
}

/// HTML 応答が確認された稼働中サーバー（workspace 非依存）。
struct BrowserLiveObservedServer: Equatable, Sendable {
  let key: BrowserLiveObservedKey
  let displayHost: String
  let identity: BrowserLiveProcessIdentity
  let url: URL
  let isBaseline: Bool

  var worktreeRoot: String { key.worktreeRoot }
  var baseHost: String { key.baseHost }
  var port: UInt16 { key.port }
}

/// `BrowserLiveMonitor` から `BrowserSession` へ渡す OS 観測スナップショット。
struct BrowserLiveObservedSnapshot: Equatable, Sendable {
  let running: [BrowserLiveObservedServer]

  static let empty = BrowserLiveObservedSnapshot(running: [])
}

/// workspace ごとの監視対象 worktree ルート集合（正準化済みパス）。
struct BrowserLiveWorkspaceTarget: Equatable, Sendable {
  let workspaceId: UUID
  let roots: Set<String>
}

/// workspace 投影後の `LIVE` エントリ状態。
enum BrowserLiveEntryState: Equatable, Sendable {
  case running
  case stopped(stoppedAt: Date)
}

/// workspace ごとの `LIVE` 表示実体（DB 非永続・workspace 固有 `id`）。
struct BrowserLiveEntry: Identifiable, Equatable, Sendable {
  let id: UUID
  let workspaceId: UUID
  let worktreeRoot: String
  var displayHost: String
  let port: UInt16
  var url: URL
  var state: BrowserLiveEntryState

  var endpointKey: BrowserLiveEndpointKey {
    BrowserLiveEndpointKey(
      workspaceId: workspaceId,
      worktreeRoot: worktreeRoot,
      baseHost: BrowserLivePortFilter.baseHost(for: displayHost),
      port: port)
  }

  var isRunning: Bool {
    if case .running = state { return true }
    return false
  }

  var stoppedAt: Date? {
    if case .stopped(let date) = state { return date }
    return nil
  }

  /// 外部ブラウザ自動転送ルール照合用の正規化ホスト。
  var handoffHost: String? {
    BrowserURLInput.normalizedHost(for: url)
  }

  var hostPortLabel: String {
    BrowserLivePortFilter.hostPortLabel(displayHost: displayHost, port: port)
  }

  var worktreeLabel: String {
    BrowserLivePortFilter.worktreeLabel(for: worktreeRoot)
  }

  /// 指定 URL がこの LIVE サーバーと同一の平文 HTTP ループバック先かを判定する。
  func matchesServer(url target: URL) -> Bool {
    guard let components = URLComponents(url: target, resolvingAgainstBaseURL: true),
      components.scheme?.lowercased() == "http",
      let host = BrowserURLInput.normalizedHost(for: target)
    else { return false }
    let resolvedPort: Int
    if let portRange = components.rangeOfPort, !portRange.isEmpty {
      guard let explicitPort = components.port, (1...65535).contains(explicitPort) else {
        return false
      }
      resolvedPort = explicitPort
    } else {
      resolvedPort = 80
    }
    guard resolvedPort == Int(port) else { return false }
    return BrowserLivePortFilter.matchesDisplayHost(host, displayHost: displayHost)
  }
}

/// ローカル HTTP プローブの判定結果。
enum BrowserLiveProbeResult: Equatable, Sendable {
  case html(resolvedHost: String?)
  case nonHTML
  case retryable
}
