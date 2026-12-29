import OrbeEditorCore
import UniformTypeIdentifiers
import WebKit

@MainActor
final class RenderedImages: NSObject, WKURLSchemeHandler {
  private let page: RenderedPage
  var document: (_ number: Int) -> URL? = { _ in nil }
  var picture: (_ number: Int, _ version: Int) -> TextRope? = { _, _ in nil }
  var onChange: (_ references: [String]) -> Void = { _ in }
  private var files: RootFiles?
  private var requested: [String: Set<String>] = [:]
  private var pending: Set<ObjectIdentifier> = []

  init(page: RenderedPage) {
    self.page = page
  }

  func follow(_ document: URL?) {
    requested = [:]
    files?.removeObserver(self)
    files = document.map { RootFiles.shared(for: RenderedReference.root(of: $0)) }
    files?.addObserver(self)
  }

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

  private func picture(at url: URL) -> TextRope? {
    let path = url.pathComponents
    guard path.count == 4, path[1] == "picture", let number = Int(path[2]),
      let version = Int(path[3])
    else { return nil }
    return picture(number, version)
  }

  private func image(at url: URL) -> (file: URL, type: String)? {
    let path = url.pathComponents
    guard (3...4).contains(path.count), path[1] == "image", let number = Int(path[2]),
      let reference = url.query(percentEncoded: true), let raw = reference.removingPercentEncoding,
      let document = document(number), let image = Self.image(raw, in: document)
    else { return nil }
    requested[image.file.path, default: []].insert(reference)
    return image
  }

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
