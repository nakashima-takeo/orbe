import AppKit
import OrbeEditorCore

@MainActor
final class PrOverviewZone: EditorDiffLead {
  let panel: PrPanel
  let state: PullRequestState
  let language: () -> Language
  var redraw: () -> Void = {}
  private(set) var hovered: PrOverviewControl?
  private let bodies = PrCommentBodies()
  private var now = Date()
  private var timer: Timer?
  private var watching = false
  private var tracking = 0
  private var head: Cached<HeadKey>?
  private var status: Cached<StatusKey>?
  private var threads: Cached<ThreadsKey>?
  private var links: [Int: URL] = [:]
  private var lastDescription: PrCommentBody?
  private var emptyDescriptionBody: String?

  private static let tick: TimeInterval = 60

  var coversTop: Bool { true }
  var rulesFirstHeader: Bool { true }

  var isDescriptionSettled: Bool {
    guard let body = state.content?.body, panel.isDescriptionOpen else { return true }
    guard !isDescriptionEmpty(body) else { return true }
    return lastDescription?.matches(body, nil) == true && !bodies.isTypesetting
  }

  init(panel: PrPanel, state: PullRequestState, language: @escaping () -> Language) {
    self.panel = panel
    self.state = state
    self.language = language
    bodies.done = { [weak self] in self?.bodiesDidFinish() }
  }

  deinit {
    timer?.invalidate()
  }

  func setWatching(_ on: Bool) {
    watching = on
    tracking += 1
    timer?.invalidate()
    timer = nil
    guard on else { return }
    let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        self.advance()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    advance()
  }

  func picture(width: CGFloat) -> ZonePicture {
    let contentWidth = PrOverviewPicture.contentWidth(width)
    let descriptionSection = width > 0 ? resolveDescription(width: contentWidth) : noDescription()
    tracking += 1
    let generation = tracking
    let value: PrOverviewValue? =
      if watching {
        withObservationTracking {
          derive()
        } onChange: { [weak self] in
          DispatchQueue.main.async {
            guard let self, self.watching, self.tracking == generation else { return }
            self.redraw()
          }
        }
      } else {
        derive()
      }
    guard let value else { return ZonePicture(height: 0) }
    let language = value.language
    let head = cached(
      &head,
      HeadKey(
        head: value.head, hovered: hovered == .description ? hovered : nil, width: contentWidth,
        language: language)
    ) {
      PrOverviewPicture.head(
        value.head, hovered: $0.hovered, width: contentWidth, language: language)
    }
    let statusHovered: PrOverviewControl? =
      switch hovered {
      case .checks, .log, .checkLog, .moreChecks: hovered
      default: nil
      }
    let status = cached(
      &status,
      StatusKey(
        status: value.status, hovered: statusHovered, width: contentWidth, language: language)
    ) {
      PrOverviewPicture.status(
        value.status, hovered: $0.hovered, width: contentWidth, language: language)
    }
    var threads: PrOverviewPicture.Section?
    if let value = value.threads {
      let threadHovered: PrOverviewControl? =
        switch hovered {
        case .place, .show: hovered
        default: nil
        }
      threads = cached(
        &self.threads,
        ThreadsKey(threads: value, hovered: threadHovered, width: contentWidth, language: language)
      ) {
        PrOverviewPicture.threads(
          value, hovered: $0.hovered, width: contentWidth, language: language)
      }
    }
    return PrOverviewPicture.compose(
      head: head, description: descriptionSection, status: status, threads: threads)
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      if let control = id.base as? PrOverviewControl { hover(control) }
    case .exited(let id):
      if hovered == id.base as? PrOverviewControl { hover(nil) }
    case .pressed(let id):
      if case .link(_, let index)? = id.base as? PrCommentControl, let url = links[index] {
        panel.onOpenURL(url)
      } else if let control = id.base as? PrOverviewControl {
        press(control)
      }
    }
  }

  private func derive() -> PrOverviewValue? {
    guard let content = state.content else { return nil }
    let body = content.body
    let isEmpty = isDescriptionEmpty(body)
    let placements = state.review == nil ? nil : state.placements
    return PrOverviewValue(
      head: PrOverviewValue.Head(
        number: content.number, title: content.title, author: content.author,
        commitCount: content.commitCount, additions: content.additions,
        deletions: content.deletions, isDraft: content.isDraft, headRef: content.headRefName,
        baseRef: content.baseRefName, drift: panel.pullRequest.drift,
        descriptionOpen: isEmpty ? nil : panel.isDescriptionOpen),
      status: PrOverviewValue.Status(
        results: state.results, failed: state.resultsFailure != nil,
        checksOpen: panel.isChecksOpen),
      threads: placements.map {
        PrOverviewValue.Threads(
          unresolved: $0.unresolvedThreads, resolved: $0.resolvedThreadCount, now: now)
      },
      language: language())
  }

  private func isDescriptionEmpty(_ body: String) -> Bool {
    body.allSatisfy(\.isWhitespace) || emptyDescriptionBody == body
  }

  private func resolveDescription(width: CGFloat) -> PrOverviewPicture.Section? {
    guard let body = state.content?.body else { return noDescription() }
    if let empty = emptyDescriptionBody, empty != body { emptyDescriptionBody = nil }
    if isDescriptionEmpty(body) {
      if panel.isDescriptionOpen { panel.isDescriptionOpen = false }
      return noDescription()
    }
    guard panel.isDescriptionOpen else { return noDescription() }
    if let composed = bodies.bodies(
      [(PrOverviewPicture.descriptionID, body)], suggestion: nil, width: width)[
        PrOverviewPicture.descriptionID]
    {
      if composed.isEmpty {
        emptyDescriptionBody = body
        panel.isDescriptionOpen = false
        return noDescription()
      }
      lastDescription = composed
    }
    guard let shown = lastDescription else { return noDescription() }
    links = shown.links
    return PrOverviewPicture.Section(layer: shown.layer, height: shown.height)
  }

  private func noDescription() -> PrOverviewPicture.Section? {
    lastDescription = nil
    links = [:]
    return nil
  }

  private func bodiesDidFinish() {
    guard watching else { return }
    redraw()
  }

  private func press(_ control: PrOverviewControl) {
    switch control {
    case .description: panel.isDescriptionOpen.toggle()
    case .checks: panel.isChecksOpen.toggle()
    case .log(let url), .checkLog(_, let url): panel.onOpenURL(url)
    case .moreChecks:
      if let url = state.content.flatMap({ URL(string: $0.url + "/checks") }) {
        panel.onOpenURL(url)
      }
    case .place(let id), .show(let id):
      guard state.review != nil,
        let thread = state.placements.unresolvedThreads.first(where: { $0.thread == id })
      else { return }
      panel.showThread(thread)
    }
  }

  private func hover(_ control: PrOverviewControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  private func advance() {
    now = Date()
    redraw()
  }

  private func cached<Key: Equatable>(
    _ cache: inout Cached<Key>?, _ key: Key, _ make: (Key) -> PrOverviewPicture.Section
  ) -> PrOverviewPicture.Section {
    if let cache, cache.key == key { return cache.section }
    let section = make(key)
    cache = Cached(key: key, section: section)
    return section
  }

  private struct Cached<Key: Equatable> {
    let key: Key
    let section: PrOverviewPicture.Section
  }

  private struct HeadKey: Equatable {
    let head: PrOverviewValue.Head
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }

  private struct StatusKey: Equatable {
    let status: PrOverviewValue.Status
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }

  private struct ThreadsKey: Equatable {
    let threads: PrOverviewValue.Threads
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }
}
