import AppKit

@MainActor
public protocol SurfaceStack: AnyObject {
  var view: NSView { get }
  var responder: NSView { get }
  var delegate: SurfaceStackDelegate? { get set }
  var host: (any TextSurfaceHost)? { get set }

  func setSections(_ sections: [StackSection], layout: StackLayout)
  func updateSections(_ sections: [StackSection], layout: StackLayout)

  var keySurface: (any TextSurface)? { get set }

  var isBodyPrimary: Bool { get }

  func focusBody(of surface: (any TextSurface)?)

  var visibleSections: [AnyHashable] { get }
  var nearbySections: [AnyHashable] { get }

  var anchorSection: AnyHashable? { get }

  func userDidInput()

  func scroll(toSection id: AnyHashable, motion: ScrollMotion)

  var isGliding: Bool { get }

  var horizontalPosition: CGFloat { get }

  var verticalPosition: CGFloat { get }

  func scroll(toX x: CGFloat)

  func adjustScroll(by deltaY: CGFloat)

  func viewY(of row: NumberSelectRow, group: Int, in surface: any TextSurface) -> CGFloat?

  func redrawZone(_ zone: SurfaceZone)

  func buttonFrame(of id: AnyHashable, in zone: SurfaceZone) -> CGRect?

  func close()
}

extension SurfaceStack {
  public func scroll(toSection id: AnyHashable) {
    scroll(toSection: id, motion: .instant)
  }
}

public enum StackOverview: Sendable {
  case thumbs
  case document
}

public struct StackSection {
  public var id: AnyHashable
  public var header: Header?
  public var body: Body

  public init(id: AnyHashable, header: Header? = nil, body: Body) {
    self.id = id
    self.header = header
    self.body = body
  }

  public struct Header {
    public var zone: SurfaceZone
    public var height: CGFloat
    public var shadow: StackHeaderShadow

    public init(zone: SurfaceZone, height: CGFloat, shadow: StackHeaderShadow = .whenStuck) {
      self.zone = zone
      self.height = height
      self.shadow = shadow
    }
  }

  public enum Body {
    case none
    case picture(SurfaceZone)
    case surface(any TextSurface)
    case pair(left: any TextSurface, right: any TextSurface)
    case space(estimatedHeight: CGFloat)
  }
}

public enum StackHeaderShadow: Sendable {
  case whenStuck
  case always
}

public struct StackLayout: Equatable {
  public var leftWidth: CGFloat
  public var rightWidth: CGFloat?
  public var divider: Divider
  public var nearbyScreens: CGFloat

  public init(
    leftWidth: CGFloat = 0, rightWidth: CGFloat? = nil, divider: Divider = Divider(),
    nearbyScreens: CGFloat = 1
  ) {
    self.leftWidth = leftWidth
    self.rightWidth = rightWidth
    self.divider = divider
    self.nearbyScreens = nearbyScreens
  }

  public struct Divider: Equatable {
    public var width: CGFloat
    public var color: NSColor
    public var hitWidth: CGFloat
    public var highlight: DividerHighlight?
    public var style: Style

    public init(
      width: CGFloat = 1, color: NSColor = .separatorColor, hitWidth: CGFloat = 8,
      highlight: DividerHighlight? = nil, style: Style = .line
    ) {
      self.width = width
      self.color = color
      self.hitWidth = hitWidth
      self.highlight = highlight
      self.style = style
    }
  }

  public struct DividerHighlight: Equatable {
    public var color: NSColor
    public var width: CGFloat

    public init(color: NSColor, width: CGFloat) {
      self.color = color
      self.width = width
    }
  }
}

extension StackLayout.Divider {
  public enum Style: Equatable, Sendable {
    case line
    case gutter
  }
}

@MainActor
public protocol SurfaceStackDelegate: AnyObject {
  func stackDidChangeSections(_ stack: any SurfaceStack)
  func stackDidChangeKeySurface(_ stack: any SurfaceStack)
  func stackDidReceiveUserInput(_ stack: any SurfaceStack)
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat)
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack)
  func stackDidEndGlide(_ stack: any SurfaceStack)
  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface)
}

extension SurfaceStackDelegate {
  public func stackDidEndGlide(_ stack: any SurfaceStack) {}
  public func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {}
}
