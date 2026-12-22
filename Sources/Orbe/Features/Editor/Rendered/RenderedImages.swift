import UniformTypeIdentifiers
import WebKit

/// 整形表示のスキームで、殻のページと手元の画像を渡す。画像は、symlink を解いた実体が文書の属する作業ツリーの中に在り、種類が
/// 画像であるときだけ渡す。行き先は文書に書かれた綴りのまま受け、ディスクのパスを面へ出さない。
@MainActor
final class RenderedImages: NSObject, WKURLSchemeHandler {
  private let page: RenderedPage
  /// 見せた回 `number` の文書の URL（今の回でなければ nil）。
  var document: (_ number: Int) -> URL? = { _ in nil }
  /// 応えていない要求。止められた要求に応えると WebKit が例外を投げる。
  private var pending: Set<ObjectIdentifier> = []

  init(page: RenderedPage) {
    self.page = page
  }

  func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url else { return }
    pending.insert(ObjectIdentifier(urlSchemeTask))
    if let resource = page.resource(at: url.path) {
      return respond(to: urlSchemeTask, resource.data, type: resource.type)
    }
    guard let image = image(at: url) else {
      return fail(urlSchemeTask)
    }
    Task {
      let data = await Task.detached { Self.contents(of: image.file) }.value
      guard let data else { return fail(urlSchemeTask) }
      respond(to: urlSchemeTask, data, type: image.type)
    }
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
    pending.remove(ObjectIdentifier(urlSchemeTask))
  }

  /// `/image/<見せた回>?<書かれた行き先>` の画像。
  private func image(at url: URL) -> (file: URL, type: String)? {
    let path = url.pathComponents
    guard path.count == 3, path[1] == "image", let number = Int(path[2]),
      let raw = url.query(percentEncoded: true)?.removingPercentEncoding,
      let document = document(number)
    else { return nil }
    return Self.image(raw, in: document)
  }

  /// 文書 `document` に書かれた行き先 `raw` の画像と種類（渡せないものは nil）。
  static func image(_ raw: String, in document: URL) -> (file: URL, type: String)? {
    guard let file = RenderedReference(raw, from: document)?.file.resolvingSymlinksInPath(),
      file.path.hasPrefix(RenderedReference.root(of: document) + "/"),
      let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
      let name = type.preferredMIMEType
    else { return nil }
    return (file, name)
  }

  nonisolated private static func contents(of file: URL) -> Data? {
    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
      return nil
    }
    return try? Data(contentsOf: file)
  }

  private func respond(to task: any WKURLSchemeTask, _ data: Data, type: String) {
    guard pending.remove(ObjectIdentifier(task)) != nil, let url = task.request.url else { return }
    let headers = [
      "Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    ]
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: headers)
    else { return }
    task.didReceive(response)
    task.didReceive(data)
    task.didFinish()
  }

  private func fail(_ task: any WKURLSchemeTask) {
    guard pending.remove(ObjectIdentifier(task)) != nil else { return }
    task.didFailWithError(URLError(.resourceUnavailable))
  }
}
