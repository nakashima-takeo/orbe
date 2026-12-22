import AppKit

/// ドラッグの偽物。落とす位置（窓の座標）・板・送り手・送り手が許す操作をテストが決めて、受け手の口を直に呼ぶ。
@MainActor
public final class FakeDraggingInfo: NSObject, @preconcurrency NSDraggingInfo {
  public var draggingLocation: NSPoint
  public let draggingPasteboard: NSPasteboard
  public let draggingSource: Any?
  public let draggingSourceOperationMask: NSDragOperation
  public var draggingFormation = NSDraggingFormation.default
  public var animatesToDestination = false
  public var numberOfValidItemsForDrop = 1

  public init(
    at location: NSPoint, pasteboard: NSPasteboard, source: Any? = nil,
    operations: NSDragOperation = [.copy, .move]
  ) {
    draggingLocation = location
    draggingPasteboard = pasteboard
    draggingSource = source
    draggingSourceOperationMask = operations
  }

  public var draggingDestinationWindow: NSWindow? { nil }
  public var draggedImageLocation: NSPoint { draggingLocation }
  public var draggedImage: NSImage? { nil }
  public var draggingSequenceNumber: Int { 1 }
  public var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  public func slideDraggedImage(to screenPoint: NSPoint) {}
  public func resetSpringLoading() {}
  public func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
    classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
