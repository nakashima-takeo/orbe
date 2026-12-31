import AppKit
import XCTest

@MainActor
extension OrbeTestCase {
  struct AXNode {
    let raw: NSObject

    var role: NSAccessibility.Role? {
      if let role = readValue(forKey: "accessibilityRole") as? NSAccessibility.Role {
        return role
      }
      return (readValue(forKey: "accessibilityRole") as? String).map(NSAccessibility.Role.init)
    }

    var label: String? { readValue(forKey: "accessibilityLabel") as? String }
    var title: String? { readValue(forKey: "accessibilityTitle") as? String }
    var isEnabled: Bool? { readValue(forKey: "isAccessibilityEnabled") as? Bool }
    var help: String? { readValue(forKey: "accessibilityHelp") as? String }
    var stringValue: String? { readValue(forKey: "accessibilityValue") as? String }
    var frame: NSRect { (readValue(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    var children: [Any] { (readValue(forKey: "accessibilityChildren") as? [Any]) ?? [] }
    var childrenInNavigationOrder: [Any] {
      (readValue(forKey: "accessibilityChildrenInNavigationOrder") as? [Any]) ?? children
    }

    func performPress() -> Bool {
      (raw as AnyObject).accessibilityPerformPress?() == true
    }

    private func readValue(forKey key: String) -> Any? {
      guard raw.responds(to: NSSelectorFromString(key)) else { return nil }
      return raw.value(forKey: key)
    }
  }

  func enableSwiftUIAccessibility() {
    let selector = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
    guard NSApp.responds(to: selector) else { return }
    let previous = (NSApp.value(forKey: "accessibilityEnhancedUserInterface") as? Bool) ?? false
    guard !previous else { return }
    NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    addTeardownBlock {
      MainActor.assumeIsolated {
        NSApp.setValue(previous, forKey: "accessibilityEnhancedUserInterface")
      }
    }
  }

  func accessibilityNodes(in window: NSWindow, includingSubviews: Bool = true) throws -> [AXNode] {
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var result: [AXNode] = []
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      let node = AXNode(raw: current)
      result.append(node)
      for child in node.children {
        if let object = child as? NSObject {
          queue.append(object)
        }
      }
      if includingSubviews, let view = current as? NSView {
        for subview in view.subviews {
          queue.append(subview)
        }
      }
    }
    return result
  }

  func findButton(titled title: String, in nodes: [AXNode]) -> AXNode? {
    nodes.first { $0.role == .button && ($0.label == title || $0.title == title) }
  }

  func accessibilityStaticTexts(in window: NSWindow) throws -> [String] {
    try accessibilityNodes(in: window).compactMap { node in
      guard node.role == .staticText, !(node.raw is NSTextView) else { return nil }
      if let value = node.stringValue, !value.isEmpty { return value }
      if let title = node.title, !title.isEmpty { return title }
      return nil
    }
  }

  func accessibilityReadableTexts(in window: NSWindow) throws -> [String] {
    try accessibilityNodes(in: window).compactMap { node in
      if let textView = node.raw as? NSTextView {
        guard !textView.isEditable, !textView.string.isEmpty else { return nil }
        return textView.string
      }
      guard node.role == .staticText else { return nil }
      if let value = node.stringValue, !value.isEmpty { return value }
      if let title = node.title, !title.isEmpty { return title }
      return nil
    }
  }
}
