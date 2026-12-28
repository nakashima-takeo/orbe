import AppKit
import OrbeEditorCore

@MainActor
public func makeMetalTextSurface(
  style: TextSurfaceStyle, omittedLabel: @escaping @Sendable (Int) -> String
) -> (any TextSurface)? {
  guard RenderThread.device != nil else { return nil }
  return MetalTextSurface(style: style, omittedLabel: omittedLabel)
}

@MainActor
public func makeMetalSurfaceStack(
  style: TextSurfaceStyle, overview: StackOverview, pasteboard: NSPasteboard = .general
) -> (any SurfaceStack)? {
  guard RenderThread.device != nil else { return nil }
  return MetalSurfaceStack(style: style, overview: overview, pasteboard: pasteboard)
}

@MainActor
public func transactMetalTextSurfaces(_ body: () -> Void, then: (() -> Void)? = nil) {
  SurfaceTransactions.perform(body, then: then)
}

public func prepareMetalTextEngine() {
  DispatchQueue.global(qos: .userInitiated).async {
    guard RenderThread.device != nil else { return }
    _ = RenderThread.shared
  }
}
