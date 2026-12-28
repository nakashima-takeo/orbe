enum TabTerminalsFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any TabTerminals)?

  static func make() -> any TabTerminals { makeOverride?() ?? SurfaceTerminals() }
}
