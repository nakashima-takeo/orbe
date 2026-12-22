import AppKit
import GhosttyKit

/// `GHOSTTY_ACTION_MOUSE_SHAPE` のポインタ形状を公開 AppKit の `NSCursor` へ写像する純関数。
enum TerminalMouseCursor {
  static func cursor(for shape: ghostty_action_mouse_shape_e) -> NSCursor {
    switch shape {
    case GHOSTTY_MOUSE_SHAPE_DEFAULT: .arrow
    case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: .contextualMenu
    case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
    case GHOSTTY_MOUSE_SHAPE_CELL, GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
    case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
    case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: .iBeamCursorForVerticalLayout
    case GHOSTTY_MOUSE_SHAPE_ALIAS: .dragLink
    case GHOSTTY_MOUSE_SHAPE_COPY: .dragCopy
    case GHOSTTY_MOUSE_SHAPE_NO_DROP, GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed
    case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
    case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
    case GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .columnResize
    case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .rowResize
    case GHOSTTY_MOUSE_SHAPE_N_RESIZE: .frameResize(position: .top, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_E_RESIZE: .frameResize(position: .right, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_S_RESIZE: .frameResize(position: .bottom, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_W_RESIZE: .frameResize(position: .left, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_NE_RESIZE: .frameResize(position: .topRight, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_NW_RESIZE: .frameResize(position: .topLeft, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_SE_RESIZE: .frameResize(position: .bottomRight, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_SW_RESIZE: .frameResize(position: .bottomLeft, directions: .outward)
    case GHOSTTY_MOUSE_SHAPE_EW_RESIZE: .frameResize(position: .left, directions: .all)
    case GHOSTTY_MOUSE_SHAPE_NS_RESIZE: .frameResize(position: .top, directions: .all)
    case GHOSTTY_MOUSE_SHAPE_NESW_RESIZE: .frameResize(position: .topRight, directions: .all)
    case GHOSTTY_MOUSE_SHAPE_NWSE_RESIZE: .frameResize(position: .topLeft, directions: .all)
    case GHOSTTY_MOUSE_SHAPE_ZOOM_IN: .zoomIn
    case GHOSTTY_MOUSE_SHAPE_ZOOM_OUT: .zoomOut
    default: .arrow
    }
  }
}
