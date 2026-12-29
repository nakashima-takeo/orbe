import Foundation
import OrbeEditorCore

@testable import Orbe

@MainActor
extension EditorSession {
  func activate(_ document: EditorDocument) { activate(document.url) }
  func pin(_ document: EditorDocument) { pin(document.url) }
  func close(_ document: EditorDocument) { close([document.url]) }

  func show(_ document: EditorDocument) {
    activate(document.url)
    selectScreen(.files)
  }

  var preview: EditorDocument? { previewURL.flatMap(document(at:)) }
}
