import OrbeEditorCore
import UniformTypeIdentifiers
import WebKit

/// 整形表示のスキームで、殻のページ・文書の絵・手元の画像を渡す。絵は、今の回の文書が面に見せようとしている本文を、描くものが
/// あるときだけ渡す。手元の画像は、symlink を解いた実体が文書の属する作業ツリーの中に在り、種類が画像であるときだけ渡す。行き先は
/// 文書に書かれた綴りのまま受け、ディスクのパスを面へ出さない。渡した画像のファイルが変わったら知らせる。
@MainActor
final class RenderedImages: NSObject, WKURLSchemeHandler {
  private let page: RenderedPage
  /// 見せた回 `number` の文書の URL（今の回でなければ nil）。
  var document: (_ number: Int) -> URL? = { _ in nil }
  /// 見せた回 `number` の文書の、版 `version` の本文（今の回の、面に見せようとしている版でなければ nil）。
  var picture: (_ number: Int, _ version: Int) -> TextRope? = { _, _ in nil }
  /// 見せている画像のファイルが変わった。`references` は、そのファイルを指す行き先（URL の `?` より後ろ）。
  var onChange: (_ references: [String]) -> Void = { _ in }
  /// 見せている文書の属する根。
  private var files: RootFiles?
  /// 今の回に要求された画像——ファイルのパスと、そのファイルを指す行き先（URL の `?` より後ろ）。
  private var requested: [String: Set<String>] = [:]
  /// 応えていない要求。止められた要求に応えると WebKit が例外を投げる。
  private var pending: Set<ObjectIdentifier> = []

  init(page: RenderedPage) {
    self.page = page
  }

  /// 見せる文書が `document` に替わった（nil なら無くなった）。
  func follow(_ document: URL?) {
    requested = [:]
    files?.removeObserver(self)
    files = document.map { RootFiles.shared(for: RenderedReference.root(of: $0)) }
    files?.addObserver(self)
  }

  /// 見せている文書の場所が `document` に替わった。文書の属する根ごと移ると、前の根の監視にはその後の変化が届かないので、
  /// 監視する根を替え、要求された画像のファイルを新しい場所から引き直す。
  func documentDidMove(to document: URL) {
    let references = Set(requested.values.joined())
    follow(document)
    for reference in references {
      guard let raw = reference.removingPercentEncoding,
        let image = Self.image(raw, in: document)
      else { continue }
      requested[image.file.path, default: []].insert(reference)
    }
  }

  func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url else { return }
    pending.insert(ObjectIdentifier(urlSchemeTask))
    if let resource = page.resource(at: url.path) {
      return respond(to: urlSchemeTask, resource.data, type: resource.type)
    }
    if let text = picture(at: url) {
      Task {
        let data = await Task.detached {
          RenderedPicture.hasZeroSize(text) ? nil : Self.contents(of: text)
        }.value
        guard let data else { return fail(urlSchemeTask) }
        respond(to: urlSchemeTask, data, type: "image/svg+xml")
      }
      return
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

  /// `/picture/<見せた回>/<本文の版>` の本文。
  private func picture(at url: URL) -> TextRope? {
    let path = url.pathComponents
    guard path.count == 4, path[1] == "picture", let number = Int(path[2]),
      let version = Int(path[3])
    else { return nil }
    return picture(number, version)
  }

  /// `/image/<見せた回>?<書かれた行き先>` の画像。読み直しでは、見せた回の後ろに読み直した回数が付く。
  private func image(at url: URL) -> (file: URL, type: String)? {
    let path = url.pathComponents
    guard (3...4).contains(path.count), path[1] == "image", let number = Int(path[2]),
      let reference = url.query(percentEncoded: true), let raw = reference.removingPercentEncoding,
      let document = document(number), let image = Self.image(raw, in: document)
    else { return nil }
    requested[image.file.path, default: []].insert(reference)
    return image
  }

  /// 文書 `document` に書かれた行き先 `raw` の画像と種類（渡せないものは nil）。
  static func image(_ raw: String, in document: URL) -> (file: URL, type: String)? {
    guard let reference = RenderedReference(raw, from: document) else { return nil }
    let file = URL(
      fileURLWithPath: GitWorktreeRoot.normalizedPath(evenIfMissing: reference.file.path))
    guard file.path.hasPrefix(RenderedReference.root(of: document) + "/"),
      let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
      let name = type.preferredMIMEType
    else { return nil }
    return (file, name)
  }

  nonisolated private static func contents(of text: TextRope) -> Data {
    Data(text.substring(NSRange(location: 0, length: text.length)).utf8)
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

extension RenderedImages: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    let references = requested.filter { change.includes($0.key) }.flatMap(\.value)
    if !references.isEmpty { onChange(references) }
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {}

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}
}
