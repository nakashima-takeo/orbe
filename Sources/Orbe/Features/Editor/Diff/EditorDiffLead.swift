import OrbeEditorCore

@MainActor
protocol EditorDiffLead: SurfaceZone {
  var redraw: () -> Void { get set }
  var coversTop: Bool { get }
  var rulesFirstHeader: Bool { get }
  func setWatching(_ on: Bool)
}

extension EditorDiffLead {
  var coversTop: Bool { false }
  var rulesFirstHeader: Bool { false }
  func setWatching(_ on: Bool) {}
}
