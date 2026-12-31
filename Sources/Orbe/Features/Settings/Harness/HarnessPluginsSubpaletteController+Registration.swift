import SwiftUI

struct HarnessPluginRegistrationState {
  struct Operation {
    let row: HarnessPluginRows.RegistrationRowKind
    let progress: HarnessPluginProgress
    let cancel: () -> Void
    let leave: () -> Void
  }

  struct Selection {
    let fetch: HarnessPluginFetch
    let choices: [HarnessMarketplaceChoice]
    var names: Set<String> = []

    init(_ fetch: HarnessPluginFetch, choices: [HarnessMarketplaceChoice]) {
      self.fetch = fetch
      self.choices =
        choices.filter { $0.obstacle == nil } + choices.filter { $0.obstacle != nil }
    }
  }

  var text = ""
  var autoUpdate = false
  var operation: Operation?
  var selection: Selection?
}

extension HarnessPluginsSubpaletteController {
  var selectedRegistrationRow: HarnessPluginRows.RegistrationRowKind? {
    registrationRows.indices.contains(host.selectedIndex)
      ? registrationRows[host.selectedIndex] : nil
  }

  var selectedSelectionRow: HarnessPluginRows.SelectionRowKind? {
    selectionRows.indices.contains(host.selectedIndex) ? selectionRows[host.selectedIndex] : nil
  }

  func renderRegistration(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    renderRegistrationChrome(into: palette, isFilter: false)
    palette.placeholder = l10n.string(.settingsHarnessPluginRegisterPlaceholder)
    palette.headerPills = []
    palette.hint = l10n.string(
      registration.operation == nil
        ? .settingsHarnessPluginRegisterHint : .settingsHarnessPluginRegisterHintBusy)
    let built = HarnessPluginRows.buildRegistration(
      registration, isAvailable: context.pluginCoordinator.canChangeRegistrations,
      errorMessage: errorMessage, l10n: l10n)
    registrationRows = built.kinds
    palette.rows = built.items
    return takeSelection(kinds: built.kinds, items: built.items) { pending in
      if case .registration(let kind) = pending { return kind }
      return nil
    }
  }

  func renderSelection(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    renderRegistrationChrome(into: palette, isFilter: true)
    palette.placeholder = l10n.string(.settingsHarnessPluginsPlaceholder)
    palette.headerPills = [
      PaletteModel.HeaderPill(
        label: registration.selection?.fetch.location.remote.displayName ?? "")
    ]
    palette.hint = l10n.string(
      registration.operation == nil
        ? .settingsHarnessPluginSelectionHint : .settingsHarnessPluginSelectionHintBusy)
    let built = HarnessPluginRows.buildSelection(registration, query: palette.query, l10n: l10n)
    selectionRows = built.kinds
    palette.rows = built.items
    return takeSelection(kinds: built.kinds, items: built.items) { pending in
      switch pending {
      case .selection(let kind): kind
      case .firstSelectableItem:
        zip(built.kinds, built.items).first { $0.0 != .register && $0.1.enabled }?.0
      default: nil
      }
    }
  }

  private func renderRegistrationChrome(into palette: PaletteModel, isFilter: Bool) {
    lastRenderedDetail = nil
    palette.fieldVisible = true
    palette.fieldIsFilter = isFilter
    palette.breadcrumb = host.localization.string(.settingsHarnessPluginRegisterBreadcrumb)
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
  }

  func openRegistration() {
    guard context.pluginCoordinator.canChangeRegistrations else { return }
    registration = HarnessPluginRegistrationState()
    show(.registration, selecting: .registration(.remote))
  }

  func leaveRegistration() {
    if let operation = registration.operation {
      operation.leave()
    } else if let selection = registration.selection {
      context.pluginCoordinator.discard(selection.fetch)
    }
    registration.operation = nil
    registration.selection = nil
  }

  func returnFromRegistration() {
    let returnsToInput = page == .selection && registration.operation == nil
    leaveRegistration()
    if returnsToInput {
      show(.registration, selecting: .registration(.remote))
    } else {
      show(.list, selecting: .list(.register))
    }
  }

  func activateRegistrationRow() {
    guard let row = selectedRegistrationRow, host.isRowEnabled(at: host.selectedIndex) else {
      return
    }
    if cancelOperation() { return }
    switch row {
    case .remote:
      registerRemote()
    case .autoUpdate:
      registration.autoUpdate.toggle()
      pendingSelection = .registration(.autoUpdate)
      host.requestRebuild(refocus: false)
    case .localFolder:
      registerLocalFolder()
    case .errorBanner:
      break
    }
  }

  func activateSelectionRow() {
    guard let row = selectedSelectionRow, host.isRowEnabled(at: host.selectedIndex) else { return }
    if cancelOperation() { return }
    switch row {
    case .register:
      guard let selection = registration.selection else { return }
      register(
        selection.fetch,
        plugins: selection.choices.map(\.name).filter(selection.names.contains))
    case .item(let name):
      registration.selection?.names.formSymmetricDifference([name])
      pendingSelection = .selection(.item(name))
      host.requestRebuild(refocus: false)
    case .empty, .omitted:
      break
    }
  }

  private func cancelOperation() -> Bool {
    guard let operation = registration.operation else { return false }
    operation.progress.isCancelling = true
    operation.cancel()
    return true
  }

  private func registerRemote() {
    guard let input = HarnessPluginRemoteInput(registration.text) else {
      returnToInput(with: HarnessPluginError.unsupportedURL, selecting: .remote)
      return
    }
    let coordinator = context.pluginCoordinator
    let progress = HarnessPluginProgress()
    follow(
      coordinator.fetch(input, mode: .attended, progress: progress), on: .remote, progress
    ) { controller, result in
      if case .success(let fetch) = result, controller == nil || progress.isCancelling {
        coordinator.discard(fetch)
        controller?.returnToInput(with: HarnessPluginError.cancelled, selecting: .remote)
        return
      }
      controller?.receive(result)
    }
  }

  private func receive(_ result: Result<HarnessPluginFetch, Error>) {
    switch result {
    case .failure(let error):
      returnToInput(with: error, selecting: .remote)
    case .success(let fetch):
      guard let choices = context.pluginCoordinator.selectionRequired(for: fetch) else {
        register(fetch, plugins: [])
        return
      }
      registration.selection = .init(fetch, choices: choices)
      show(.selection)
    }
  }

  private func register(_ fetch: HarnessPluginFetch, plugins: [String]) {
    let coordinator = context.pluginCoordinator
    let progress = HarnessPluginProgress()
    let continuesAfterLeaving = page == .selection
    let registering = coordinator.register(
      fetch, plugins: plugins, autoUpdate: registration.autoUpdate,
      mode: continuesAfterLeaving ? .detached : .attended, progress: progress)
    follow(
      registering, on: .remote, progress,
      leave: continuesAfterLeaving
        ? { coordinator.keepFailures(of: registering, from: fetch) } : nil
    ) { controller, result in
      controller?.finishRegistration(result, on: .remote)
    }
  }

  private func registerLocalFolder() {
    guard let folder = context.choosePluginFolder() else { return }
    let progress = HarnessPluginProgress()
    progress.enter(.verifying)
    follow(
      context.pluginCoordinator.registerLocal(folder.path), on: .localFolder, progress
    ) { controller, result in
      controller?.finishRegistration(
        result.map { HarnessPluginRegistrationReport(registered: [$0]) }, on: .localFolder)
    }
  }

  private func follow<Value: Sendable>(
    _ task: Task<Value, Error>, on row: HarnessPluginRows.RegistrationRowKind,
    _ progress: HarnessPluginProgress, leave: (() -> Void)? = nil,
    finish: @escaping @MainActor (HarnessPluginsSubpaletteController?, Result<Value, Error>) -> Void
  ) {
    errorMessage = nil
    registration.operation = .init(
      row: row, progress: progress, cancel: { task.cancel() }, leave: leave ?? { task.cancel() })
    pendingSelection = page == .selection ? .selection(.register) : .registration(row)
    host.requestRebuild(refocus: false)
    Task { @MainActor [weak self] in
      let result = await task.result
      guard let self, self.registration.operation?.progress === progress else {
        finish(nil, result)
        return
      }
      self.registration.operation = nil
      finish(self, result)
    }
  }

  private func finishRegistration(
    _ result: Result<HarnessPluginRegistrationReport, Error>,
    on row: HarnessPluginRows.RegistrationRowKind
  ) {
    let report: HarnessPluginRegistrationReport
    switch result {
    case .failure(let error): return returnToInput(with: error, selecting: row)
    case .success(let finished): report = finished
    }
    let message = failureMessage(report.failed)
    registration.selection = nil
    if let first = report.registered.first {
      show(.list, selecting: .list(.plugin(first.id)), error: message)
    } else {
      show(.registration, selecting: .registration(row), error: message)
    }
  }

  func showUnseenRegistrationFailures() {
    let unseen = failureMessage(context.pluginCoordinator.takeUnseenRegistrationFailures())
    guard let unseen else { return }
    errorMessage = [errorMessage, unseen].compactMap(\.self).joined(separator: "\n")
  }

  private func failureMessage(
    _ failures: [HarnessPluginRegistrationReport.Failure]
  ) -> String? {
    guard !failures.isEmpty else { return nil }
    return failures.map {
      "\(HarnessPluginRows.safeName($0.name)): \($0.error.message(host.localization.language))"
    }.joined(separator: "\n")
  }

  private func returnToInput(
    with error: Error, selecting row: HarnessPluginRows.RegistrationRowKind
  ) {
    let error = HarnessPluginError.normalized(error)
    registration.selection = nil
    show(
      .registration, selecting: .registration(row),
      error: error == .cancelled ? nil : error.message(host.localization.language))
  }
}
