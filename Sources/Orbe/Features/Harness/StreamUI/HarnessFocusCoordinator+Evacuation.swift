import AppKit
import SwiftUI

final class HarnessFocusRegionAnchorView: NSView {
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct HarnessFocusRegionAnchor: NSViewRepresentable {
  let region: HarnessFocusCoordinator.ContentRegion
  let focusCoordinator: HarnessFocusCoordinator

  func makeCoordinator() -> Coordinator {
    Coordinator(region: region, focusCoordinator: focusCoordinator)
  }

  func makeNSView(context: Context) -> HarnessFocusRegionAnchorView {
    let view = HarnessFocusRegionAnchorView(frame: .zero)
    focusCoordinator.registerRegionAnchor(view, for: region)
    return view
  }

  func updateNSView(_ nsView: HarnessFocusRegionAnchorView, context: Context) {
    if context.coordinator.region != region
      || context.coordinator.focusCoordinator !== focusCoordinator
    {
      context.coordinator.focusCoordinator?.unregisterRegionAnchor(
        nsView, for: context.coordinator.region)
      context.coordinator.region = region
      context.coordinator.focusCoordinator = focusCoordinator
      focusCoordinator.registerRegionAnchor(nsView, for: region)
    }
  }

  static func dismantleNSView(
    _ nsView: HarnessFocusRegionAnchorView,
    coordinator: Coordinator
  ) {
    coordinator.focusCoordinator?.unregisterRegionAnchor(nsView, for: coordinator.region)
  }

  final class Coordinator {
    var region: HarnessFocusCoordinator.ContentRegion
    weak var focusCoordinator: HarnessFocusCoordinator?

    init(
      region: HarnessFocusCoordinator.ContentRegion,
      focusCoordinator: HarnessFocusCoordinator
    ) {
      self.region = region
      self.focusCoordinator = focusCoordinator
    }
  }
}

extension HarnessFocusCoordinator {
  func otherResponderRegion(
    _ responder: NSResponder?,
    in hostView: HarnessTabHostView
  ) -> ContentRegion? {
    guard classifyResponder(responder, in: hostView) == .other,
      let view = responder as? NSView,
      view.window === hostView.window
    else { return nil }
    if streamFocusScope(of: view, in: hostView) != nil { return .stream }
    let geometryView = focusGeometryView(for: view, in: hostView)
    for region in ContentRegion.allCases {
      if let anchor = anchorView(for: region), geometryView.isDescendant(of: anchor) {
        return region
      }
    }
    if let scroll = outermostEnclosingScrollView(for: geometryView, in: hostView) {
      let frame = scroll.convert(scroll.bounds, to: hostView)
      if let region = region(
        overlapping: frame, in: hostView, minimumArea: frame.width * frame.height * 0.5)
      {
        return region
      }
    }
    let clipped = geometryView.bounds.intersection(geometryView.visibleRect)
    let sampleBounds = clipped.isEmpty ? geometryView.bounds : clipped
    return region(overlapping: geometryView.convert(sampleBounds, to: hostView), in: hostView)
  }

  private func region(
    overlapping rect: NSRect, in hostView: HarnessTabHostView, minimumArea: CGFloat = 0
  ) -> ContentRegion? {
    guard !rect.isEmpty else { return nil }
    var bestRegion: ContentRegion?
    var bestArea = minimumArea
    for region in ContentRegion.allCases {
      guard let anchor = anchorView(for: region),
        anchor.window === hostView.window,
        !anchor.isHiddenOrHasHiddenAncestor
      else { continue }
      let anchorRect = anchor.convert(anchor.bounds, to: hostView)
      guard !anchorRect.isEmpty else { continue }
      let intersection = anchorRect.intersection(rect)
      guard !intersection.isNull, !intersection.isEmpty else { continue }
      let area = intersection.width * intersection.height
      if area > bestArea {
        bestArea = area
        bestRegion = region
      }
    }
    return bestRegion
  }

  func handleDockPromptDismissed(in hostView: HarnessTabHostView?, canCompose: Bool) {
    clearPendingAutoDockLanding()
    let wasInDock =
      preferredRegion == .inquiryDock || activeFocus == .dock || activeFocus == .dockOther
    if wasInDock {
      preferComposer()
    }
    guard canCompose, let hostView, hostView.ownsKeyRouting, let window = hostView.window else {
      return
    }
    let kind = classifyResponder(window.firstResponder, in: hostView)
    let needsEvacuation: Bool
    switch kind {
    case .dock, .dockOther:
      needsEvacuation = true
    case .other:
      needsEvacuation = shouldEvacuateOtherResponder(
        window.firstResponder, in: hostView, for: .dock)
    case .host:
      needsEvacuation = true
    case .composer, .search:
      needsEvacuation = false
    }
    guard needsEvacuation else { return }
    if let composer = composerTextView, composer.window != nil {
      evacuateResponder(to: prepareComposerForFocus(composer), fallback: hostView, in: window)
    } else {
      markPendingComposerFocus()
      evacuateResponder(to: hostView, fallback: hostView, in: window)
    }
  }

  func evacuateComposerToHostOnInquiryArrival(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) == .composer
    else { return }
    composerTextView?.confirmComposition()
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  func evacuateComposerForInquiryCollapse(
    movingToOther: Bool,
    in hostView: HarnessTabHostView?
  ) {
    preferInquiryDock(otherInput: movingToOther)
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) == .composer
    else { return }
    composerTextView?.confirmComposition()
    let primary: NSResponder? =
      movingToOther
      ? (dockOtherTextView?.window != nil ? dockOtherTextView : nil)
      : (dockFocusView?.window != nil ? dockFocusView : nil)
    let fallbackDock: NSResponder? = dockFocusView?.window != nil ? dockFocusView : nil
    evacuateResponder(to: primary ?? fallbackDock ?? hostView, fallback: hostView, in: window)
  }

  func handleInquirySubtreeChanged(in hostView: HarnessTabHostView?) {
    let isDockSubtreeFocus: Bool
    if let hostView, hostView.ownsKeyRouting, let window = hostView.window {
      let kind = classifyResponder(window.firstResponder, in: hostView)
      isDockSubtreeFocus =
        kind == .dockOther
        || shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .dock)
    } else {
      isDockSubtreeFocus = false
    }
    guard activeFocus == .dockOther || isDockSubtreeFocus else {
      clearOtherInputPreference()
      return
    }
    preferInquiryDock(otherInput: false)
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    let target: NSResponder = (dockFocusView?.window != nil ? dockFocusView : nil) ?? hostView
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  func evacuateOtherInStream(
    removing removal: HarnessStreamFocusRemoval,
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    hasDockPrompt: Bool,
    showsComposerInput: Bool
  ) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateStreamResponder(window.firstResponder, removing: removal, in: hostView)
    else { return }
    let target = composeFocusTargetOrHost(
      in: hostView, canCompose: canCompose, hasDockPrompt: hasDockPrompt,
      showsComposerInput: showsComposerInput)
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  func evacuateOtherInDock(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .dock) else {
      return
    }
    preferInquiryDock(otherInput: false)
    let target: NSResponder = (dockFocusView?.window != nil ? dockFocusView : nil) ?? hostView
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  func evacuateOtherInBanner(
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    hasDockPrompt: Bool,
    showsComposerInput: Bool
  ) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .banner) else {
      return
    }
    let target = composeFocusTargetOrHost(
      in: hostView, canCompose: canCompose, hasDockPrompt: hasDockPrompt,
      showsComposerInput: showsComposerInput)
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  func evacuateOtherInStatePanel(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .statePanel)
    else { return }
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  func evacuateToHostIfNeeded(in hostView: HarnessTabHostView?) {
    clearPendingComposerFocus()
    clearPendingAutoDockLanding()
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) != .search
    else { return }
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  private func shouldEvacuateStreamResponder(
    _ responder: NSResponder?,
    removing removal: HarnessStreamFocusRemoval,
    in hostView: HarnessTabHostView
  ) -> Bool {
    guard !removal.isEmpty, classifyResponder(responder, in: hostView) == .other else {
      return false
    }
    if let scope = streamFocusScope(of: responder, in: hostView) {
      return removal.removes(scope)
    }
    return shouldEvacuateOtherResponder(responder, in: hostView, for: .stream)
  }

  private func shouldEvacuateOtherResponder(
    _ responder: NSResponder?,
    in hostView: HarnessTabHostView,
    for targetRegion: ContentRegion
  ) -> Bool {
    guard classifyResponder(responder, in: hostView) == .other else { return false }
    if let resolved = otherResponderRegion(responder, in: hostView) {
      return resolved == targetRegion
    }
    return true
  }

  private func composeFocusTargetOrHost(
    in hostView: HarnessTabHostView,
    canCompose: Bool,
    hasDockPrompt: Bool,
    showsComposerInput: Bool
  ) -> NSResponder {
    if canCompose, showsComposerInput, let composer = composerTextView, composer.window != nil {
      return prepareComposerForFocus(composer)
    }
    if hasDockPrompt, !(canCompose && showsComposerInput) || preferredRegion == .inquiryDock,
      let dock = dockFocusView, dock.window != nil
    {
      preferInquiryDock(otherInput: false)
      return dock
    }
    return hostView
  }

  func evacuateResponder(
    to target: NSResponder,
    fallback hostView: HarnessTabHostView,
    in window: NSWindow
  ) {
    if window.firstResponder !== target, !window.makeFirstResponder(target), target !== hostView {
      _ = window.makeFirstResponder(hostView)
    }
    sync(firstResponder: window.firstResponder)
  }
}
