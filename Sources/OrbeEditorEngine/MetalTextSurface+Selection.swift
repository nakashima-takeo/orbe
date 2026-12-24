import Foundation
import OrbeEditorCore

/// 本文の場の選択（契約）。
extension MetalTextSurface {
  var selectedRange: NSRange {
    get { editor.state.cursors.primary.selection }
    set {
      transact {
        setPrimary(.body)
        editor.setSelection(newValue)
      }
    }
  }

  var caretLocation: Int { editor.state.cursors.primary.position }

  var cursorSelections: [NSRange] { editor.state.cursors.selections }

  func selectAllOccurrences() {
    transact {
      setPrimary(.body)
      editor.perform(.selectAllOccurrences)
    }
  }

  var searchContinuation: SearchQuestion? { editor.state.continuation }
}
