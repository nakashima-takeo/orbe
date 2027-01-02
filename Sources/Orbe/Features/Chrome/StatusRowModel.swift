import SwiftUI

struct LocationPart: Equatable {
  enum Tone: Equatable {
    case dim, text, accent
  }
  let text: String
  let tone: Tone

  static func dim(_ text: String) -> LocationPart { LocationPart(text: text, tone: .dim) }
  static func text(_ text: String) -> LocationPart { LocationPart(text: text, tone: .text) }
  static func accent(_ text: String) -> LocationPart { LocationPart(text: text, tone: .accent) }
}

enum TrafficLights: Equatable {
  case absent
  case over(centerY: CGFloat)

  var isOverChrome: Bool {
    if case .over = self { return true }
    return false
  }
}

@Observable final class StatusRowModel {
  var workspace = ""
  var mac: String?
  var home: String?
  var strip = TabStrip()
  var selection: Selection = .empty
  var location: [LocationPart] = []
  var rollup: [(state: String, count: Int)] = []
  let buildId: String?

  var onSelect: (Int) -> Void = { _ in }
  var onSelectHome: () -> Void = {}
  var onCloseTab: (Int) -> Void = { _ in }
  var onOpenTabAddMenu: () -> Void = {}
  var onOpenWorktreePalette: () -> Void = {}
  var onAttentionTap: () -> Void = {}
  var onOpenSettings: () -> Void = {}
  var onReorder: (_ from: Int, _ to: Int) -> Void = { _, _ in }
  var onReorderSegment: (_ from: Int, _ to: Int) -> Void = { _, _ in }
  var onResetAgentState: (_ tabId: Int) -> Void = { _ in }
  var onCancelInstruction: (_ id: UUID, _ tabId: Int) -> Void = { _, _ in }

  var editingIndex: Int?
  var editingText: String = ""
  var editingPlaceholder: String = ""
  var editFocusToken: Int = 0
  var onCommitRename: (String) -> Void = { _ in }
  var onCancelRename: () -> Void = {}

  var trafficLights: TrafficLights = .over(centerY: Chrome.headerHeight / 2)

  init() { buildId = Self.verificationBuildID() }

  struct Arrival: Equatable {
    let tabId: Int
    var progress: CGFloat = 0
  }
  var arrival: Arrival?

  enum Selection: Equatable {
    case empty
    case home
    case tab(Int)
  }

  struct Snapshot {
    let workspace: String
    var mac: String?
    let home: String?
    let strip: TabStrip
    let selection: Selection
    let location: WorkspaceTab.Location?
    let rollup: [(state: String, count: Int)]
  }

  func update(_ s: Snapshot) {
    workspace = s.workspace
    mac = s.mac
    home = s.home
    strip = s.strip
    selection = s.selection
    location = s.location.map(Self.parts(of:)) ?? []
    rollup = s.rollup
  }

  static func parts(of location: WorkspaceTab.Location) -> [LocationPart] {
    let short = { (path: String) in (path as NSString).abbreviatingWithTildeInPath }
    switch location {
    case .cwd(let path): return [.dim(short(path))]
    case .root(let root): return [.dim(short(root))]
    case .file(let root, let relative): return [.dim(short(root) + "/"), .text(relative)]
    case .absolute(let path): return [.text(short(path))]
    case .pullRequest(let number, let root):
      return [.accent("PR #\(number)"), .dim(" · " + short(root))]
    }
  }

  private static func verificationBuildID() -> String? {
    guard StateDir.isIsolated,
      let id = Bundle.main.object(forInfoDictionaryKey: "OrbeBuildID") as? String,
      !id.isEmpty
    else { return nil }
    return id
  }
}
