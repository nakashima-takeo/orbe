import Darwin
import WebKit

@MainActor
struct RenderedProcess {
  private static let identifierKey = "_webProcessIdentifier"

  private let id: pid_t

  init?(of web: WKWebView) {
    guard web.responds(to: NSSelectorFromString(Self.identifierKey)),
      let id = web.value(forKey: Self.identifierKey) as? pid_t, id > 0
    else { return nil }
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard proc_pidpath(id, &path, UInt32(path.count)) > 0,
      URL(fileURLWithPath: String(cString: path)).lastPathComponent
        .hasPrefix("com.apple.WebKit.WebContent")
    else { return nil }
    self.id = id
  }

  var footprint: UInt64? {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(id, RUSAGE_INFO_V4, $0)
      }
    }
    return result == 0 ? usage.ri_phys_footprint : nil
  }

  func terminate() {
    kill(id, SIGKILL)
  }
}
