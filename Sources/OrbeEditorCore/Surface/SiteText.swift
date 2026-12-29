@MainActor
public protocol SiteText: AnyObject {
  func apply(_ edits: [TextEdit])
  var content: SurfaceContent? { get }
}
