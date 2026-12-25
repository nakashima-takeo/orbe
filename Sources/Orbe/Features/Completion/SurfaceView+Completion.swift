import AppKit
import GhosttyKit

extension SurfaceView {
  func completionUpdate(buffer: String, cursor: Int) {
    guard markedText.length == 0 else {
      completionEnd()
      return
    }
    if let suppressed = completionSuppressed {
      if suppressed.buffer == buffer && suppressed.cursor == cursor {
        completionEnd()
        return
      }
      completionSuppressed = nil
    }
    let cwd = currentPwd ?? initialCwd
    completionRequestSeq &+= 1
    let seq = completionRequestSeq

    completionDebounce?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      CompletionEngine.shared.suggestions(buffer: buffer, cursor: cursor, cwd: cwd) { result in
        guard seq == self.completionRequestSeq else { return }
        self.completionAppliedSeq = seq
        let choices = result.choices
        guard !choices.isEmpty else {
          self.completionEnd()
          return
        }
        let chars = Array(buffer.unicodeScalars)
        let cur = max(0, min(cursor, chars.count))
        let start = max(0, cur - result.replaceLength)
        let tokenText = String(String.UnicodeScalarView(chars[start..<cur]))
        if Self.isRedundantSoleChoice(choices, tokenText: tokenText) {
          self.completionEnd()
          return
        }
        let controller: CompletionController
        if let existing = self.completion {
          controller = existing
        } else {
          controller = CompletionController(
            translucency: self.chromeTranslucency ?? ChromeTranslucency())
          self.addSubview(controller)
          self.completion = controller
        }
        self.clearHoveredLink()
        controller.update(
          buffer: buffer, result: result, replaceStart: start, replaceEnd: cur)
        self.positionCompletion(controller)
      }
    }
    completionDebounce = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
  }

  func completionAccept(advance: Bool) -> (buffer: String, cursor: Int)? {
    guard completionAppliedSeq == completionRequestSeq else { return nil }
    guard let controller = completion, let choice = controller.current else { return nil }
    let appendSpace = advance ? (choice.insertValue == nil) : false
    let result = Self.applyChoice(
      buffer: controller.buffer, replaceStart: controller.replaceStart,
      replaceEnd: controller.replaceEnd,
      insert: Self.insertText(choice.insertValue ?? choice.value, advance: advance),
      appendSpace: appendSpace)
    completionEnd()
    if !advance {
      completionSuppressed = result
    }
    CompletionLearning.shared.record(
      scopes: controller.scopes,
      candidate: choice.value, type: choice.type, now: Date().timeIntervalSince1970)
    return result
  }

  static func insertText(_ raw: String, advance: Bool) -> String {
    guard !advance, raw.count > 1, raw.hasSuffix("/") else { return raw }
    return String(raw.dropLast())
  }

  static func isRedundantSoleChoice(_ choices: [CompletionChoice], tokenText: String) -> Bool {
    guard choices.count == 1 else { return false }
    let choice = choices[0]
    return insertText(choice.insertValue ?? choice.value, advance: false) == tokenText
  }

  static func applyChoice(
    buffer: String, replaceStart: Int, replaceEnd: Int, insert: String, appendSpace: Bool
  ) -> (buffer: String, cursor: Int) {
    let chars = Array(buffer.unicodeScalars)
    let start = max(0, min(replaceStart, chars.count))
    let end = max(start, min(replaceEnd, chars.count))
    let head = String(String.UnicodeScalarView(chars[0..<start]))
    let tail = String(String.UnicodeScalarView(chars[end..<chars.count]))
    let needsSpace = appendSpace && tail.first != " "
    let suffix = needsSpace ? " " : ""
    return (
      head + insert + suffix + tail,
      start + insert.unicodeScalars.count + suffix.unicodeScalars.count
    )
  }

  func completionEnd() {
    completionDebounce?.cancel()
    completionDebounce = nil
    completionRequestSeq &+= 1
    completionSuppressed = nil
    completion?.removeFromSuperview()
    completion = nil
    completionCard?.removeFromSuperview()
    completionCard = nil
  }

  func completionHandleKey(_ event: NSEvent) -> Bool {
    guard completion != nil, markedText.length == 0 else { return false }
    let flags = event.modifierFlags
    let cmd = flags.contains(.command)
    switch event.keyCode {
    case 126:
      if cmd {
        guard flags.isDisjoint(with: [.shift, .option, .control]) else { return false }
        completion?.jumpSelection(-1)
      } else {
        completion?.moveSelection(-1)
      }
      refreshCompletionCard()
      return true
    case 125:
      if cmd {
        guard flags.isDisjoint(with: [.shift, .option, .control]) else { return false }
        completion?.jumpSelection(1)
      } else {
        completion?.moveSelection(1)
      }
      refreshCompletionCard()
      return true
    case 53: completionEnd(); return true
    default: return false
    }
  }

  private func refreshCompletionCard() {
    guard let controller = completion else { return }
    positionCompletionCard(controller)
  }

  private func positionCompletion(_ controller: CompletionController) {
    guard let surface = surfacePtr else { return }
    var x = 0.0
    var y = 0.0
    var w = 0.0
    var h = 0.0
    ghostty_surface_ime_point(surface, &x, &y, &w, &h)
    let size = controller.preferredSize

    let cursorBottom = bounds.height - y - h
    var originY = cursorBottom - size.height
    if originY < 0 { originY = bounds.height - y }
    originY = min(originY, bounds.height - size.height)
    var originX = x
    if originX + size.width > bounds.width { originX = max(0, bounds.width - size.width) }
    controller.frame = NSRect(x: originX, y: originY, width: size.width, height: size.height)
    positionCompletionCard(controller)
  }

  private func positionCompletionCard(_ controller: CompletionController) {
    let mainFrame = controller.frame
    guard let detail = controller.selectedDetail else {
      completionCard?.removeFromSuperview()
      completionCard = nil
      return
    }
    let rootView = CompletionSideCard(
      name: detail.name, kind: detail.kind, description: detail.description,
      translucency: chromeTranslucency ?? ChromeTranslucency())
    let card: SurfaceFrontView<CompletionSideCard>
    if let existing = completionCard {
      card = existing
      card.rootView = rootView
    } else {
      card = SurfaceFrontView(rootView: rootView)
      addSubview(card)
      completionCard = card
    }
    let size = card.preferredSize
    let gap = Theme.Space.step

    var originX = mainFrame.maxX + gap
    if originX + size.width > bounds.width {
      originX = mainFrame.minX - gap - size.width
    }
    originX = max(0, min(originX, bounds.width - size.width))
    var originY = mainFrame.maxY - size.height
    originY = max(0, min(originY, bounds.height - size.height))
    card.frame = NSRect(x: originX, y: originY, width: size.width, height: size.height)
  }
}
