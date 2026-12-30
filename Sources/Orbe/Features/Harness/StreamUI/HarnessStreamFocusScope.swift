import AppKit
import SwiftUI

struct HarnessStreamFocusScope: Equatable {
  enum LogPart: Hashable {
    case body(Int)
    case path(Int)
  }

  let itemId: String
  var expandedIds: [String] = []
  var logPart: LogPart?

  func enteringExpansion(_ id: String) -> Self {
    Self(itemId: itemId, expandedIds: expandedIds + [id])
  }
}

enum HarnessStreamFocusRemoval: Equatable {
  case none
  case entireStream
  case allExpanded
  case targets(
    itemIds: Set<String>, expandedIds: Set<String>,
    logParts: [String: Set<HarnessStreamFocusScope.LogPart>] = [:])

  static func expanded(_ id: String) -> Self {
    .targets(itemIds: [], expandedIds: [id])
  }

  var isEmpty: Bool {
    switch self {
    case .none: true
    case .entireStream, .allExpanded: false
    case .targets(let itemIds, let expandedIds, let logParts):
      itemIds.isEmpty && expandedIds.isEmpty && logParts.isEmpty
    }
  }

  func removes(_ scope: HarnessStreamFocusScope) -> Bool {
    switch self {
    case .none: return false
    case .entireStream: return true
    case .allExpanded: return !scope.expandedIds.isEmpty
    case .targets(let itemIds, let expandedIds, let logParts):
      if itemIds.contains(scope.itemId) || !expandedIds.isDisjoint(with: scope.expandedIds) {
        return true
      }
      guard let id = scope.expandedIds.last, let part = scope.logPart else { return false }
      return logParts[id]?.contains(part) == true
    }
  }
}

private struct HarnessStreamFocusScopeKey: EnvironmentKey {
  static let defaultValue: HarnessStreamFocusScope? = nil
}

extension EnvironmentValues {
  var harnessStreamFocusScope: HarnessStreamFocusScope? {
    get { self[HarnessStreamFocusScopeKey.self] }
    set { self[HarnessStreamFocusScopeKey.self] = newValue }
  }
}

extension View {
  func harnessStreamFocusScope(_ scope: HarnessStreamFocusScope) -> some View {
    environment(\.harnessStreamFocusScope, scope)
  }

  func harnessExpandedFocusScope(_ id: String) -> some View {
    transformEnvironment(\.harnessStreamFocusScope) { scope in
      scope = scope?.enteringExpansion(id)
    }
  }

  func harnessLogFocusPart(_ part: HarnessStreamFocusScope.LogPart) -> some View {
    transformEnvironment(\.harnessStreamFocusScope) { scope in
      scope?.logPart = part
    }
  }

  func harnessStreamFocusAnchor() -> some View {
    modifier(HarnessStreamFocusAnchorModifier())
  }
}

private struct HarnessStreamFocusAnchorModifier: ViewModifier {
  @Environment(\.harnessStreamFocusScope) private var scope

  func body(content: Content) -> some View {
    content.background {
      if let scope {
        HarnessStreamFocusScopeAnchor(scope: scope)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }
}

private struct HarnessStreamFocusScopeAnchor: NSViewRepresentable {
  let scope: HarnessStreamFocusScope

  func makeNSView(context: Context) -> HarnessStreamFocusScopeAnchorView {
    HarnessStreamFocusScopeAnchorView(scope: scope)
  }

  func updateNSView(_ nsView: HarnessStreamFocusScopeAnchorView, context: Context) {
    nsView.scope = scope
  }
}

final class HarnessStreamFocusScopeAnchorView: NSView {
  var scope: HarnessStreamFocusScope

  init(scope: HarnessStreamFocusScope) {
    self.scope = scope
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension HarnessFocusCoordinator {
  func streamFocusScope(
    of responder: NSResponder?, in hostView: HarnessTabHostView
  ) -> HarnessStreamFocusScope? {
    guard classifyResponder(responder, in: hostView) == .other,
      let view = responder as? NSView, view.window === hostView.window,
      view.isDescendant(of: hostView)
    else { return nil }
    if let textView = view as? HarnessSelectableTextView {
      return textView.streamFocusScope
    }
    let geometryView = focusGeometryView(for: view, in: hostView)
    guard let document = outermostEnclosingScrollView(for: geometryView, in: hostView)?.documentView
    else { return nil }
    return anchorStreamFocusScope(for: geometryView, in: document)
  }

  func focusGeometryView(for view: NSView, in hostView: HarnessTabHostView) -> NSView {
    if let editor = view as? NSTextView, editor.isFieldEditor,
      let field = editor.delegate as? NSView, field.window === hostView.window,
      field.isDescendant(of: hostView)
    {
      return field
    }
    return view
  }

  func outermostEnclosingScrollView(
    for view: NSView, in hostView: HarnessTabHostView
  ) -> NSScrollView? {
    var ancestor: NSView? = view
    var outermost: NSScrollView?
    while let current = ancestor, current !== hostView {
      if let scroll = current as? NSScrollView { outermost = scroll }
      ancestor = current.superview
    }
    return ancestor === hostView ? outermost : nil
  }

  private func anchorStreamFocusScope(
    for view: NSView, in document: NSView
  ) -> HarnessStreamFocusScope? {
    guard !document.isHiddenOrHasHiddenAncestor else { return nil }
    let responderRect = view.convert(view.bounds, to: document)
    var bestArea = responderRect.width * responderRect.height * 0.5
    var bestScope: HarnessStreamFocusScope?
    var pending = [document]
    while let candidate = pending.popLast() {
      guard !candidate.isHidden else { continue }
      guard let anchor = candidate as? HarnessStreamFocusScopeAnchorView else {
        pending.append(contentsOf: candidate.subviews)
        continue
      }
      if view.isDescendant(of: anchor) { return anchor.scope }
      guard !responderRect.isEmpty else { continue }
      let anchorRect = anchor.convert(anchor.bounds, to: document)
      let intersection = anchorRect.intersection(responderRect)
      guard !intersection.isNull, !intersection.isEmpty else { continue }
      let area = intersection.width * intersection.height
      if area > bestArea {
        bestArea = area
        bestScope = anchor.scope
      }
    }
    return bestScope
  }
}
