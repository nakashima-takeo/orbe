import AppKit
import OrbeEditorCore

@MainActor
final class DocumentStack {
  let document: EditorDocument
  private let stack: any SurfaceStack
  private var held: Held?

  struct RenderedPlace: Equatable {
    var position: ReadingPosition
    var shift: Double

    func moved(from old: TextRope, to new: TextRope) -> RenderedPlace {
      if position == ReadingPosition(offset: 0), shift <= 0 { return self }
      return RenderedPlace(position: position.moved(from: old, to: new), shift: shift)
    }
  }

  private struct Held {
    var place: RenderedPlace
    var text: TextRope
    var version: Int
    var x: CGFloat
    var lent: Bool
  }

  init(document: EditorDocument, stack: any SurfaceStack) {
    self.document = document
    self.stack = stack
    mount()
  }

  var view: NSView { stack.view }
  var responder: NSView { stack.responder }

  var place: RenderedPlace {
    guard let held else {
      return RenderedPlace(position: document.surface.readingPosition, shift: 0)
    }
    guard held.version != document.version else { return held.place }
    return held.place.moved(from: held.text, to: document.text)
  }

  func holdPlace() {
    guard held == nil else { return }
    hold(place, lent: false)
  }

  func didRead(_ place: RenderedPlace) {
    guard held?.lent != true else { return }
    hold(place, lent: false)
  }

  func lend() -> ReadingPosition {
    precondition(held?.lent != true, "貸している面は貸さない")
    let place = place
    hold(place, lent: true)
    stack.setSections([], layout: StackLayout())
    return place.position
  }

  func giveBack(top: ReadingPosition?) {
    guard let lent = held, lent.lent else { preconditionFailure("貸していない面は返さない") }
    hold(top.map { RenderedPlace(position: $0, shift: 0) } ?? place, lent: false)
    mount()
  }

  func placeHeldPosition() {
    guard let held, !held.lent else { return }
    let place = place
    self.held = nil
    document.surface.scroll(to: place.position)
    stack.scroll(toX: held.x)
  }

  private func hold(_ place: RenderedPlace, lent: Bool) {
    held = Held(
      place: place, text: document.text, version: document.version,
      x: held?.x ?? stack.horizontalPosition, lent: lent)
  }

  private func mount() {
    stack.setSections(
      [StackSection(id: AnyHashable(0), body: .surface(document.surface))], layout: StackLayout())
    stack.keySurface = document.surface
  }
}
