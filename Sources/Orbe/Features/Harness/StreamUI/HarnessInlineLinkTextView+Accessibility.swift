import AppKit

private struct LinkDescriptor {
  let payload: HarnessInlineLinkPayload
  var characterRange: NSRange
  var rawText: String
  var hasNonControlGlyph: Bool

  var title: String {
    rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? payload.target.previewURL : rawText
  }
}

@MainActor
final class HarnessLinkAccessibilityElement: NSAccessibilityElement {
  private weak var owner: HarnessInlineLinkTextView?
  let payload: HarnessInlineLinkPayload
  private(set) var title: String
  private(set) var characterRange: NSRange

  fileprivate init(owner: HarnessInlineLinkTextView, descriptor: LinkDescriptor) {
    self.owner = owner
    payload = descriptor.payload
    title = descriptor.title
    characterRange = descriptor.characterRange
    super.init()
  }

  fileprivate func matches(_ descriptor: LinkDescriptor) -> Bool {
    payload == descriptor.payload && title == descriptor.title
  }

  fileprivate func update(characterRange: NSRange) {
    self.characterRange = characterRange
  }

  fileprivate func invalidate() {
    owner = nil
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .link }
  override func accessibilitySubrole() -> NSAccessibility.Subrole? { .textLink }
  override func accessibilityRoleDescription() -> String? {
    NSAccessibility.Role.link.description(with: .textLink)
  }
  override func accessibilityTitle() -> String? { title }
  override func accessibilityURL() -> URL? { payload.target.accessibilityURL }
  override func accessibilityParent() -> Any? { owner }
  override func isAccessibilityEnabled() -> Bool {
    owner?.canPerformAccessibilityPress(for: self) ?? false
  }

  override func accessibilityFrame() -> NSRect {
    owner?.accessibilityFrame(for: self) ?? .zero
  }

  override func accessibilityHitTest(_ point: NSPoint) -> Any? {
    owner?.accessibilityHitLink(atScreenPoint: point) === self ? self : nil
  }

  override func accessibilityPerformPress() -> Bool {
    owner?.performAccessibilityPress(for: self) ?? false
  }
}

extension HarnessInlineLinkTextView {
  override func accessibilityChildren() -> [Any]? {
    let children = super.accessibilityChildren()
    let links = resolvedLinkAccessibilityElements()
    guard !links.isEmpty else { return children }
    return (children ?? []) + links
  }

  override func accessibilityHitTest(_ point: NSPoint) -> Any? {
    guard hasLinks else { return super.accessibilityHitTest(point) }
    return accessibilityHitLink(atScreenPoint: point) ?? NSAccessibility.unignoredAncestor(of: self)
  }

  fileprivate func accessibilityHitLink(atScreenPoint point: NSPoint)
    -> HarnessLinkAccessibilityElement?
  {
    guard hasLinks, let window, !isHiddenOrHasHiddenAncestor else { return nil }
    let localPoint = convert(window.convertPoint(fromScreen: point), from: nil)
    let visibleBounds = bounds.intersection(visibleRect)
    guard !visibleBounds.isNull, !visibleBounds.isEmpty, visibleBounds.contains(localPoint),
      let hit = linkHit(at: localPoint)
    else { return nil }
    return resolvedLinkAccessibilityElements().first { $0.payload.id == hit.id }
  }

  private func isCurrentAccessibilityElement(_ element: HarnessLinkAccessibilityElement) -> Bool {
    linkAccessibilityElements?.contains { $0 === element } == true
  }

  fileprivate func accessibilityFrame(for element: HarnessLinkAccessibilityElement) -> NSRect {
    guard hasLinks, window != nil, !isHiddenOrHasHiddenAncestor, let container = textContainer,
      isCurrentAccessibilityElement(element),
      let rect = harnessLayoutManager.boundingRectForLink(
        id: element.payload.id, inCharacterRange: element.characterRange, in: container,
        origin: textContainerOrigin)
    else { return .zero }
    return NSAccessibility.screenRect(fromView: self, rect: rect)
  }

  fileprivate func canPerformAccessibilityPress(
    for element: HarnessLinkAccessibilityElement
  ) -> Bool {
    guard hasLinks, let window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
      linkHoverController?.allowsAccessibilityPress() != false,
      isCurrentAccessibilityElement(element)
    else { return false }
    switch element.payload.target {
    case .web: return true
    case .file: return fileLinks != nil
    }
  }

  fileprivate func performAccessibilityPress(for element: HarnessLinkAccessibilityElement) -> Bool {
    guard canPerformAccessibilityPress(for: element) else { return false }
    cancelPendingLinkInteraction()
    linkHoverController?.cancelPendingPress()
    linkHoverController?.clearAll()
    return openLink(element.payload.target)
  }

  private func extractLinkDescriptors() -> [LinkDescriptor] {
    guard let storage = textStorage else { return [] }
    let text = storage.string as NSString
    var descriptors: [LinkDescriptor] = []
    var indices: [Int: Int] = [:]
    storage.enumerateAttribute(
      .harnessLinkInstance, in: NSRange(location: 0, length: storage.length), options: []
    ) { value, range, _ in
      guard let payload = value as? HarnessInlineLinkPayload else { return }
      let part = text.substring(with: range)
      let hasNonControlGlyph = self.harnessLayoutManager.containsNonControlGlyph(in: range)
      if let index = indices[payload.id] {
        descriptors[index].characterRange = NSUnionRange(descriptors[index].characterRange, range)
        descriptors[index].rawText += part
        if hasNonControlGlyph { descriptors[index].hasNonControlGlyph = true }
      } else {
        indices[payload.id] = descriptors.count
        descriptors.append(
          LinkDescriptor(
            payload: payload, characterRange: range, rawText: part,
            hasNonControlGlyph: hasNonControlGlyph))
      }
    }
    return descriptors.filter(\.hasNonControlGlyph)
  }

  private func resolvedLinkAccessibilityElements() -> [HarnessLinkAccessibilityElement] {
    hasServedAccessibility = true
    guard hasLinks else { return [] }
    if let linkAccessibilityElements { return linkAccessibilityElements }
    let elements = extractLinkDescriptors().map {
      HarnessLinkAccessibilityElement(owner: self, descriptor: $0)
    }
    linkAccessibilityElements = elements
    return elements
  }

  func invalidateLinkAccessibilityElements() {
    for element in linkAccessibilityElements ?? [] {
      element.invalidate()
    }
    linkAccessibilityElements = nil
  }

  func syncLinkAccessibilityAfterContentChange(hadLinks: Bool) {
    guard hasServedAccessibility else { return }
    var changed: [HarnessLinkAccessibilityElement] = []
    if !hasLinks {
      let hadElements = linkAccessibilityElements?.isEmpty == false
      invalidateLinkAccessibilityElements()
      guard hadElements else { return }
    } else if hadLinks {
      guard let elements = linkAccessibilityElements else { return }
      let descriptors = extractLinkDescriptors()
      let unchanged = elements.elementsEqual(descriptors) {
        $0.matches($1) && $0.characterRange == $1.characterRange
      }
      guard !unchanged else { return }
      var previous = Dictionary(uniqueKeysWithValues: elements.map { ($0.payload.id, $0) })
      linkAccessibilityElements = descriptors.map { descriptor in
        if let element = previous[descriptor.payload.id], element.matches(descriptor) {
          previous.removeValue(forKey: descriptor.payload.id)
          if element.characterRange != descriptor.characterRange {
            element.update(characterRange: descriptor.characterRange)
            changed.append(element)
          }
          return element
        }
        let element = HarnessLinkAccessibilityElement(owner: self, descriptor: descriptor)
        changed.append(element)
        return element
      }
      for element in previous.values {
        element.invalidate()
      }
    }
    if window != nil {
      let targets: [Any] = changed.isEmpty ? [self] : changed
      NSAccessibility.post(
        element: self, notification: .layoutChanged, userInfo: [.uiElements: targets])
    }
  }
}
