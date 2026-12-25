import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension OrbeTestCase {
  @MainActor
  func engine(
    _ document: EditorDocument, file: StaticString = #filePath, line: UInt = #line
  ) throws -> MetalTextSurface {
    try XCTUnwrap(document.surface as? MetalTextSurface, file: file, line: line)
  }
}

extension TextSurface {
  @MainActor
  var placeView: NSView {
    guard let place = (self as? MetalTextSurface)?.place else {
      preconditionFailure("面は並びに載っているエンジンの面")
    }
    return place.view
  }
}

extension MetalTextSurface {
  var placed: SurfacePlace {
    guard let place else { preconditionFailure("面は並びに載っている") }
    return place
  }
}
