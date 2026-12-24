import AppKit
import OrbeEditorCore
import WebKit

/// 整形表示の殻のページ——同梱の資源（`rendered-view/`）・配色・読み込みの規則。中身の差し替えは、文書のスクリプトが触れない
/// 領域（`world`）で動く Orbe のスクリプトが行う。
@MainActor
struct RenderedPage {
  static let scheme = "orbe-rendered"
  static let url = URL(string: "\(scheme)://rendered/")!
  static let world = WKContentWorld.world(name: "orbe-rendered")

  /// Orbe のスクリプト（読み込む順）。
  let script: String
  private let resources: [String: (data: Data, type: String)]

  /// 同梱物の根 `root` から読む。資源が 1 つでも無ければ nil。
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

  // MARK: - 読み込みの規則

  /// すべての読み込みを止め、殻のページとその CSS・文書の絵・手元の画像・`https` の画像だけを、それぞれの種別に限って通す。
  /// `https` の要求には Cookie を付けない。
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

  /// コンパイルした読み込みの規則。WebKit がコンパイルの結果をファイルに書くので、置き場を state ディレクトリに作る。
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

  // MARK: - 配色と寸法

  /// 配色と寸法の CSS の変数（明暗の両方）。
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
