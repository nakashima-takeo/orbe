import AppKit
import OrbeEditorCore
import WebKit

@MainActor
struct RenderedPage {
  static let scheme = "orbe-rendered"
  static let url = URL(string: "\(scheme)://rendered/")!
  static let world = WKContentWorld.world(name: "orbe-rendered")

  let script: String
  private let resources: [String: (data: Data, type: String)]

  init?(root: URL?) {
    guard let directory = root?.appendingPathComponent("rendered-view", isDirectory: true) else {
      return nil
    }
    func read(_ name: String) -> String? {
      try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }
    let scripts = [
      "rebuild.js", "remote.js", "view.js", "position.js", "find.js", "picture.js",
    ].map(read)
    guard let html = read("index.html"), let css = read("rendered.css"),
      !scripts.contains(nil)
    else { return nil }
    script = scripts.compactMap { $0 }.joined(separator: "\n")
    resources = [
      "/": (Data(html.utf8), "text/html; charset=utf-8"),
      "/rendered.css": (Data(css.utf8), "text/css; charset=utf-8"),
      "/theme.css": (Data(Self.theme.utf8), "text/css; charset=utf-8"),
    ]
  }

  func resource(at path: String) -> (data: Data, type: String)? { resources[path] }

  static let rules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^\(scheme)://rendered/$", "resource-type": ["document"]},
      "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^\(scheme)://rendered/[a-z]+[.]css$",
                  "resource-type": ["style-sheet"]},
      "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^\(scheme)://rendered/picture/", "resource-type": ["image"]},
      "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^\(scheme)://rendered/image/", "resource-type": ["image"]},
      "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^https://", "resource-type": ["image"]},
      "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^https://"}, "action": {"type": "block-cookies"}}]
    """

  static func compiledRules() async throws -> WKContentRuleList {
    guard
      let directory = StateDir.base()?
        .appendingPathComponent("rendered-rules", isDirectory: true)
    else { throw CocoaError(.fileNoSuchFile) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard
      let list = try await WKContentRuleListStore(url: directory)?.compileContentRuleList(
        forIdentifier: scheme, encodedContentRuleList: rules)
    else { throw CocoaError(.fileWriteUnknown) }
    return list
  }

  private static var theme: String {
    """
    :root { \(metrics) \(colors(.aqua)) }
    @media (prefers-color-scheme: dark) { :root { \(colors(.darkAqua)) } }
    """
  }

  private static var metrics: String {
    """
    --measure: \(Theme.Layout.editorRenderedMeasure)px; \
    --body-size: \(Theme.Typography.editorRenderedBody.pointSize)px; \
    --body-leading: \(Theme.Typography.editorRenderedBodyLineHeight); \
    --code-size: \(Theme.Typography.editorCode.pointSize)px; \
    --code-leading: \(Theme.Typography.editorLineHeight)px; \
    --picture-pad: \(Theme.Layout.editorRenderedPicturePad)px; \
    --check: \(Theme.Layout.editorRenderedCheck)px; \
    --message-title-size: \(Theme.Typography.editorEmptyTitle.pointSize)px; \
    --message-lead-size: \(Theme.Typography.editorEmptyText.pointSize)px;
    """
  }

  private static func colors(_ name: NSAppearance.Name) -> String {
    let colors: [(String, NSColor)] =
      [
        ("ground", Theme.Color.bgBase),
        ("text", Theme.Color.editorText),
        ("strong", Theme.Color.textPrimary),
        ("secondary", Theme.Color.textSecondary),
        ("muted", Theme.Color.editorMuted),
        ("link", Theme.Color.accentBright),
        ("line", Theme.Color.surface1),
        ("sunk", Theme.Color.bgSunken),
        ("accent", Theme.Color.accentPrimary),
        ("on-accent", Theme.Color.accentCheckStroke),
        ("selection", Theme.Color.editorSelection),
        ("find", Theme.Color.editorFindMatch),
        ("find-current", Theme.Color.editorFindMatchCurrent),
        ("check-dark", Theme.Color.editorRenderedCheckDark),
        ("check-light", Theme.Color.editorRenderedCheckLight),
      ]
      + SyntaxRole.allCases.map {
        ("role-\($0.rawValue)", Theme.Color.syntaxRoleColors[$0] ?? Theme.Color.editorText)
      }
    return colors.map { "--\($0): \(css($1, name));" }.joined(separator: " ")
  }

  private static func css(_ color: NSColor, _ name: NSAppearance.Name) -> String {
    var resolved = color
    NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
      resolved = color.usingColorSpace(.sRGB) ?? color
    }
    let parts = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent]
    let channels = parts.map { String(format: "%.4f", $0) }.joined(separator: " ")
    return "color(srgb \(channels) / \(String(format: "%.4f", resolved.alphaComponent)))"
  }
}
