import Foundation
import Network

struct NetworkWatch {
  // 止める処理を返す。
  let start: @MainActor (_ onChange: @escaping @MainActor () -> Void) -> () -> Void
}

extension NetworkWatch {
  static let system = NetworkWatch { onChange in
    let monitor = NWPathMonitor()
    // 始めた時にも、いまの状態が 1 回届く。
    nonisolated(unsafe) var isFirst = true
    monitor.pathUpdateHandler = { _ in
      MainActor.assumeIsolated {
        defer { isFirst = false }
        if !isFirst { onChange() }
      }
    }
    monitor.start(queue: .main)
    return { monitor.cancel() }
  }
}
