import OrbeTerminalCore
import OrbeTerminalWire

// 端末のキューの中だけで使う。
struct TerminalViewers {
  private(set) var all: [TerminalViewer] = []
  private var controller: TerminalViewer?

  var main: TerminalViewer? { all.first { $0.role == .main } }
  var isAnyVisible: Bool { all.contains(where: \.isVisible) }
  var needsOutput: Bool { all.contains(where: \.receivesOutput) }

  subscript(receiver: any TerminalReceiver) -> TerminalViewer? {
    all.first { $0.receiver === receiver }
  }

  mutating func add(_ viewer: TerminalViewer) {
    all.append(viewer)
    takeVacantControl(viewer)
  }

  mutating func remove(_ viewer: TerminalViewer) {
    all.removeAll { $0 === viewer }
    if isInControl(viewer) { controller = nil }
  }

  func isInControl(_ viewer: TerminalViewer) -> Bool { controller === viewer }

  mutating func takeControl(_ viewer: TerminalViewer) { controller = viewer }

  mutating func takeVacantControl(_ viewer: TerminalViewer) {
    if controller == nil, viewer.role == .main { controller = viewer }
  }

  func sendGrids(_ size: TerminalSize) {
    for viewer in all {
      viewer.tell(
        TerminalGrid(
          columns: size.columns, rows: size.rows, isInControl: isInControl(viewer),
          controller: controller?.role.name))
    }
  }

  func send(_ output: [UInt8]) {
    for viewer in all where viewer.receivesOutput { viewer.receiver.receive(.output(output)) }
  }

  func send(_ event: HostedTerminal.Event) {
    for viewer in all { viewer.receiver.receive(.event(event)) }
  }
}
