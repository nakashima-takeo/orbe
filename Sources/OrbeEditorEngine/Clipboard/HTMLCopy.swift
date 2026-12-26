import Foundation
import OrbeEditorCore

enum HTMLCopy {
  struct Style {
    var text: String
    var background: String
    var roles: [SyntaxRole: String]
    var fontFamily: String
    var fontSize: CGFloat
    var lineHeight: CGFloat
  }

  static let limit = 65_536

  static func html(_ text: TextRope, _ range: NSRange, roles: RoleRuns, style: Style) -> String? {
    guard range.length > 0, range.length < limit else { return nil }
    guard !roles.roles(in: range).isEmpty else { return nil }
    let size = Self.number(style.fontSize)
    var html =
      "<div style=\"color: \(style.text);background-color: \(style.background);"
      + "font-family: \(escape(style.fontFamily));font-weight: normal;"
      + "font-size: \(size)px;line-height: \(Self.number(style.lineHeight))px;white-space: pre;\">"
    var cursor = roles.cursor(from: range.location)
    let rows = text.rows(of: range)
    for row in rows {
      let content = text.contentRange(ofRow: row)
      let start = max(content.location, range.location)
      let end = min(NSMaxRange(content), NSMaxRange(range))
      guard start < end else {
        html += "<br>"
        continue
      }
      html += "<div>"
      var runStart = start
      var runRole = cursor.role(at: start)
      for offset in (start + 1)..<(end + 1) {
        let role = offset < end ? cursor.role(at: offset) : nil
        guard offset == end || role != runRole else { continue }
        let color = runRole.flatMap { style.roles[$0] } ?? style.text
        let piece = text.substring(NSRange(location: runStart, length: offset - runStart))
        html += "<span style=\"color: \(color);\">\(escape(piece))</span>"
        runStart = offset
        runRole = role
      }
      html += "</div>"
    }
    return html + "</div>"
  }

  private static func escape(_ string: String) -> String {
    var out = ""
    out.reserveCapacity(string.utf8.count)
    for scalar in string.unicodeScalars {
      switch scalar {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"": out += "&quot;"
      case "'": out += "&#39;"
      default: out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func number(_ value: CGFloat) -> String {
    value.rounded() == value ? String(Int(value)) : String(format: "%.1f", Double(value))
  }
}
