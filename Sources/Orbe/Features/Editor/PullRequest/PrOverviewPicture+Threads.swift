import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

extension PrOverviewPicture {
  static func threads(
    _ threads: PrOverviewValue.Threads, hovered: PrOverviewControl?, width: CGFloat,
    language: Language
  ) -> Section {
    let l10n = LocalizationStore(language: language)
    let title = sectionTitle(
      l10n.string(.editorPrUnresolvedThreads), count: threads.unresolved.count,
      note: threads.resolved > 0 ? l10n.format(.editorPrResolvedThreads, threads.resolved) : nil,
      top: 0, width: width)
    var elements = title.elements
    var y = title.bottom
    if !threads.unresolved.isEmpty { y += Size.editorPrTodoTop }
    for (index, thread) in threads.unresolved.enumerated() {
      if index > 0 { y += Size.editorPrTodoGap }
      let row = ThreadRow(
        thread: thread, now: threads.now, width: width, hovered: hovered, l10n: l10n)
      elements += row.elements(top: y)
      y += Size.editorPrTodoRow
    }
    return Section(layer: ZoneLayer(elements: elements), height: y)
  }
}

@MainActor
private struct ThreadRow {
  let thread: PullRequestState.UnresolvedThread
  let now: Date
  let width: CGFloat
  let hovered: PrOverviewControl?
  let l10n: LocalizationStore

  private var right: CGFloat { width - Size.editorPrTodoPadX }
  private var show: String { l10n.string(.editorPrShowThread) }
  private var showWidth: CGFloat { Strip.buttonWidth(show, trailing: false) }
  private var bodyLeft: CGFloat {
    Size.editorPrTodoPadX + Size.editorPrTodoAvatar + Size.editorPrTodoRowGap
      + Size.editorPrTodoBodyLeading
  }
  private var bodyRight: CGFloat {
    right - showWidth - Size.editorPrTodoRowGap - Size.editorPrTodoBodyTrailing
  }

  func elements(top: CGFloat) -> [ZoneElement] {
    let height = Size.editorPrTodoRow
    var elements: [ZoneElement] = [
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: top, width: width, height: height),
          radius: .init(Size.editorPrTodoRadius),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorPrStatusGround)))
    ]
    var avatar = Strip(top: top, height: height, right: right, x: Size.editorPrTodoPadX)
    avatar.avatar(thread.author, side: Size.editorPrTodoAvatar, font: Fonts.editorPrTodoAvatar)
    let textTop =
      top
      + (height - Size.editorPrTodoTextLine - Size.editorPrTodoLineGap
        - Size.editorPrTodoPlaceLine) / 2
    var button = Strip(top: top, height: height, right: right, x: max(bodyLeft, right - showWidth))
    button.button(
      .show(thread.thread), show, trailing: nil, filled: true, lit: hovered == .show(thread.thread))
    elements += avatar.elements + firstLine(top: textTop)
    elements += place(top: textTop + Size.editorPrTodoTextLine + Size.editorPrTodoLineGap)
    return elements + button.elements
  }

  private func firstLine(top: CGFloat) -> [ZoneElement] {
    var strip = Strip(top: top, height: Size.editorPrTodoTextLine, right: bodyRight, x: bodyLeft)
    let ink = thread.isPlaceable ? Ink.textPrimary : Ink.editorMuted
    if let author = thread.author {
      strip.text(author, Fonts.editorPrTodoAuthor, ink)
      strip.gap(Size.editorPrTodoAuthorGap)
    }
    strip.text(thread.firstLine, Fonts.editorPrTodoText, ink)
    return strip.elements
  }

  private func place(top: CGFloat) -> [ZoneElement] {
    var strip = Strip(top: top, height: Size.editorPrTodoPlaceLine, right: bodyRight, x: bodyLeft)
    let font = Fonts.editorPrTodoPlace
    let placeable = thread.isPlaceable
    let control = PrOverviewControl.place(thread.thread)
    if let rect = strip.text(
      PrPanelText.place(thread.path, thread.lines), font,
      placeable ? Ink.accentBright : Ink.editorMuted), placeable
    {
      if hovered == control {
        let baseline = PrCommentStyle.baseline(top: rect.minY, height: rect.height, font: font)
        strip.elements.append(
          .box(
            ZoneBox(
              frame: CGRect(
                x: rect.minX, y: baseline + Size.editorPrTodoUnderlineOffset, width: rect.width,
                height: Theme.Stroke.hairline),
              fill: Ink.accentBright)))
      }
      strip.elements.append(.button(ZoneButton(id: control, frame: rect)))
    }
    strip.text(
      " · " + ElapsedText.ago(thread.createdAt, now: now, language: l10n.language), font,
      Ink.editorMuted)
    return strip.elements
  }
}
