import AppKit

enum DropAction: Equatable {
  case open([URL])
  case insertPaths([URL], at: Int)
  case insert(String, at: Int, moving: NSRange?)
}

struct DropPlan: Equatable {
  var operation: NSDragOperation = []
  var indicator: Int?
  var action: DropAction?
}

struct DropSituation {
  var offset: Int?
  var files: [URL]?
  var string: String?
  var dragged: NSRange?
  var copying = false
  var shift = false
  var opensFiles = true
  var inserts = true
}

enum DropRules {
  static func plan(_ drop: DropSituation) -> DropPlan {
    guard let offset = drop.offset else { return DropPlan() }
    if let files = drop.files {
      guard drop.opensFiles else { return DropPlan() }
      guard drop.shift else { return DropPlan(operation: .copy, action: .open(files)) }
      guard drop.inserts else { return DropPlan() }
      return DropPlan(operation: .copy, indicator: offset, action: .insertPaths(files, at: offset))
    }
    guard drop.inserts, let string = drop.string else { return DropPlan() }
    guard let dragged = drop.dragged else {
      return DropPlan(
        operation: .copy, indicator: offset, action: .insert(string, at: offset, moving: nil))
    }
    let copying = drop.copying
    let edge = offset == dragged.location || offset == NSMaxRange(dragged)
    let inside = offset >= dragged.location && offset <= NSMaxRange(dragged)
    guard !inside || (copying && edge) else { return DropPlan() }
    return DropPlan(
      operation: copying ? .copy : .move, indicator: offset,
      action: .insert(string, at: offset, moving: copying ? nil : dragged))
  }
}
