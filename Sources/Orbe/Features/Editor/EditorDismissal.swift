enum EditorDismissal {
  case escape
  case toggle
  case owner
  case itemGone
  case outsidePress
  case focusLeft
  case faceHidden
  case otherOpened

  var returnsFocus: Bool {
    switch self {
    case .escape, .toggle, .owner, .itemGone, .outsidePress: true
    case .focusLeft, .faceHidden, .otherOpened: false
    }
  }
}
