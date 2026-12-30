import AppKit
import GhosttyKit

extension SurfaceView {
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    !isBehindStatus
      && sender.draggingPasteboard.canReadObject(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      ? .copy : []
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard !isBehindStatus,
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return false }

    window?.makeFirstResponder(self)

    let text = urls.map { Self.escapeShellPath($0.path) }.joined(separator: " ")
    insertText(text, replacementRange: NSRange(location: 0, length: 0))
    return true
  }

  static func escapeShellPath(_ path: String) -> String {
    let escapeScalars: Set<Unicode.Scalar> = [
      "\\", " ", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", "!", "#", "$", "&", ";",
      "|", "*", "?",
    ]
    var result = String.UnicodeScalarView()
    for scalar in path.unicodeScalars where scalar.properties.generalCategory != .control {
      if escapeScalars.contains(scalar) { result.append("\\") }
      result.append(scalar)
    }
    return String(result)
  }
}
