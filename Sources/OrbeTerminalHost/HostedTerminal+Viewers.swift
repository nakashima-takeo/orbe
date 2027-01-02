import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

extension HostedTerminal {
  private static let additionalScreenLimit = 1024 * 1024

  func attach(_ receiver: any TerminalReceiver, as role: TerminalViewer.Role = .main) {
    queue.async { [self] in
      if role == .main, let replaced = viewers.main {
        replaced.receiver.receive(.replaced)
        remove(replaced)
      }
      viewers.add(TerminalViewer(receiver, as: role, size: screen.size))
      viewers.sendGrids(screen.size)
      // 画面側は、状態が届いた時点で、残っていた報告をすべて受け取ったとみなす。
      if role == .main { send(reports.deliver()) }
      receiver.receive(.state(state))
      if let exit { receiver.receive(.event(.exited(exit))) }
    }
  }

  func detach(_ receiver: any TerminalReceiver) {
    performForViewer(receiver) { [self] in detach($0) }
  }

  func leave(_ receiver: any TerminalReceiver) {
    performForViewer(receiver) { [self] in
      guard $0.role == .main else { return }
      $0.awaitsScreenShown = false
      detach($0)
    }
  }

  func takeControl(for receiver: any TerminalReceiver) {
    performForViewer(receiver) { [self] in
      $0.willWriteTypedInput()
      viewers.takeControl($0)
      viewers.sendGrids(screen.size)
    }
  }

  func gridReceived(by receiver: any TerminalReceiver) {
    performForViewer(receiver) { $0.gridReceived() }
  }

  func discardInput(of owner: String, in group: DispatchGroup) {
    queue.async(group: group) { [self] in
      let inputs = process.unwrittenSources + viewers.all.compactMap(\.input)
      for input in inputs where input.owner == owner && !input.isDiscarded {
        process.discard(input)
      }
    }
  }

  func sendState(to receiver: any TerminalReceiver) {
    performForViewer(receiver) { [self] in $0.receiver.receive(.state(state)) }
  }

  func sendScreen(
    as encoding: ScreenEncoding, historyRows: Int? = nil, size: TerminalSize?,
    to receiver: any TerminalReceiver
  ) {
    performForViewer(receiver) { [self] viewer in
      guard let size else {
        viewer.requestLatestScreen(as: encoding)
        return sendRequestedScreen(to: viewer)
      }
      accept(size, from: viewer)
      let isFitted = (size.columns, size.rows) == (screen.size.columns, screen.size.rows)
      guard viewers.isInControl(viewer) || isFitted else { return viewer.sendGridRequiringFit() }
      viewer.requestScreen(as: encoding, historyRows: historyRows)
      sendRequestedScreen(to: viewer)
    }
  }

  func screenShown(by receiver: any TerminalReceiver) {
    performForMain(receiver) { [self] in viewers.main?.screenShown() }
  }

  // 端末を新しい接続に引き継いだ後に、前の接続から遅れて届いた操作を捨てる。sender が無いのは、端末ホスト自身の操作。
  func perform(
    for sender: (any TerminalReceiver)?,
    _ operation: @escaping @Sendable (TerminalViewer?) -> Void
  ) {
    queue.async { [self] in
      guard let sender else { return operation(nil) }
      if let viewer = viewers[sender] { operation(viewer) }
    }
  }

  private func performForViewer(
    _ sender: any TerminalReceiver, _ operation: @escaping @Sendable (TerminalViewer) -> Void
  ) {
    queue.async { [self] in
      if let viewer = viewers[sender] { operation(viewer) }
    }
  }

  func performForMain(
    _ sender: (any TerminalReceiver)?, _ operation: @escaping @Sendable () -> Void
  ) {
    queue.async { [self] in
      if sender == nil || sender === viewers.main?.receiver { operation() }
    }
  }

  func accept(_ size: TerminalSize, from viewer: TerminalViewer?) {
    guard let viewer else {
      changeSize(size)
      return viewers.sendGrids(screen.size)
    }
    viewer.cell = CellSize(size)
    viewers.takeVacantControl(viewer)
    if viewers.isInControl(viewer) {
      changeSize(size)
      viewer.fitted(to: screen.size)
    }
    viewers.sendGrids(screen.size)
  }

  func sendRequestedScreens() {
    for viewer in viewers.all { sendRequestedScreen(to: viewer) }
  }

  func resendScreens(except sender: TerminalViewer? = nil) {
    for viewer in viewers.all where viewer.receivesOutput && viewer !== sender {
      resendScreen(to: viewer)
    }
  }

  // 代替画面の間に送った画面には、元の画面の中身が入っていない。
  func sendMissingPrimaryScreens() {
    let lacking = viewers.all.filter(\.lacksPrimaryScreen)
    guard !lacking.isEmpty, !screen.isAlternate else { return }
    lacking.forEach(resendScreen)
  }

  private func resendScreen(to viewer: TerminalViewer) {
    viewer.requestLatestScreen(as: viewer.encoding)
    sendRequestedScreen(to: viewer)
  }

  private func sendRequestedScreen(to viewer: TerminalViewer) {
    guard let request = viewer.request else { return }
    var copy = copy(request, for: viewer.role)
    if copy == nil, exit != nil {
      cancelUnfinishedSequence()
      copy = self.copy(request, for: viewer.role)
    }
    guard let copy else { return }
    var state = state
    state.historyRows = copy.historyRows
    viewer.send(copy.bytes, state, isAlternate: screen.isAlternate)
    relayOutput()
  }

  private func copy(
    _ request: TerminalViewer.ScreenRequest, for role: TerminalViewer.Role
  ) -> TerminalScreen.Copy? {
    switch role {
    case .main: screen.copy(as: request.encoding, historyRows: request.historyRows)
    case .additional:
      screen.vtCopy(historyRows: request.historyRows, upTo: Self.additionalScreenLimit)
    }
  }

  private func cancelUnfinishedSequence() {
    let cancel: [UInt8] = [0x18]
    cancel.withUnsafeBytes(screen.process)
  }

  private func detach(_ viewer: TerminalViewer) {
    remove(viewer)
    viewers.sendGrids(screen.size)
  }

  private func remove(_ viewer: TerminalViewer) {
    viewers.remove(viewer)
    if let input = viewer.input { process.finish(input) }
    if viewer.role == .main { reports.forgetDelivery() }
    if viewer.awaitsScreenShown { discardContent() }
    changeVisibility(viewers.isAnyVisible)
    relayOutput()
  }

  // 映し終える前に相手がいなくなったら、画面の中身が原因で落ちたとみなす。残すと、つなぎ直すたびに落ちる。
  private func discardContent() {
    guard process.isRunning,
      let screen = screen.withoutContent(
        shownTitle: state.title, workingDirectory: state.workingDirectory)
    else { return }
    screen.onEvent = self.screen.onEvent
    self.screen = screen
    checkPrompt()
    resendScreens()
  }

  private func relayOutput() {
    guard viewers.needsOutput else { return screen.onOutput = nil }
    guard screen.onOutput == nil else { return }
    screen.onOutput = { [unowned self] in viewers.send(Array($0)) }
  }
}
