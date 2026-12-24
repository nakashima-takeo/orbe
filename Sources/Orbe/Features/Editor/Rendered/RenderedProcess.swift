import Darwin
import WebKit

/// 整形表示の面の、描画の子プロセス。
///
/// 固まった子プロセスは、面を捨てても固まりが解けるまで終わらず、重い SVG ではその間もメモリが増え続ける。WebKit の公開 API には
/// 子プロセスを終わらせる手段も、その番号を得る手段も無いので、非公開の `_webProcessIdentifier` で番号を得て終わらせる。
/// `_webProcessIdentifier` が無い WebKit では何もせず、`RenderedDeadline` の時限だけが残る。
@MainActor
struct RenderedProcess {
  private static let identifierKey = "_webProcessIdentifier"

  private let id: pid_t

  /// `web` の描画の子プロセス。番号を得られないか、WebKit の描画の子プロセスだと確かめられなければ nil。終わったプロセスの番号は
  /// ほかのプロセスに使い回されるので、この値は持ち続けず、使う直前に作る。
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

  /// 使っているメモリ（バイト）。読めなければ nil。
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
