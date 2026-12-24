import Foundation

/// Home の下端に出す tips の 1 本。
enum HomeTip: CaseIterable {
  case waitingAgents, reopenAgent, startIssue, stash, peekTerminal, pinWindow, openPath
  case cleanUpWorktrees, practiceShortcuts, notificationSound, menuBar, resumeOnReopen
  case rareGearPointer, rareGearRoute, rareSounds, rareWorktreeColor, rareAskAgent, rareOdds

  /// 文の中に枠付きで出すキー。
  enum Key {
    /// 割り当てのあるコマンド。表記はヘルプの一覧から引く。
    case action(ChromeAction)
    /// 割り当ての表に無い押し方。
    case literal(String)
    case localized(L10nKey)
  }

  var isRare: Bool {
    switch self {
    case .rareGearPointer, .rareGearRoute, .rareSounds, .rareWorktreeColor, .rareAskAgent,
      .rareOdds:
      true
    default: false
    }
  }

  var text: L10nKey {
    switch self {
    case .waitingAgents: .homeTipWaitingAgents
    case .reopenAgent: .homeTipReopenAgent
    case .startIssue: .homeTipStartIssue
    case .stash: .homeTipStash
    case .peekTerminal: .homeTipPeekTerminal
    case .pinWindow: .homeTipPinWindow
    case .openPath: .homeTipOpenPath
    case .cleanUpWorktrees: .homeTipCleanUpWorktrees
    case .practiceShortcuts: .homeTipPracticeShortcuts
    case .notificationSound: .homeTipNotificationSound
    case .menuBar: .homeTipMenuBar
    case .resumeOnReopen: .homeTipResumeOnReopen
    case .rareGearPointer: .homeTipRareGearPointer
    case .rareGearRoute: .homeTipRareGearRoute
    case .rareSounds: .homeTipRareSounds
    case .rareWorktreeColor: .homeTipRareWorktreeColor
    case .rareAskAgent: .homeTipRareAskAgent
    case .rareOdds: .homeTipRareOdds
    }
  }

  /// `text` の `%@` に入るキー。`%@` の無い文では nil。
  var key: Key? {
    switch self {
    case .waitingAgents: .literal("⌘⌘")
    case .reopenAgent: .action(.showClosedAgentsPalette)
    case .startIssue, .cleanUpWorktrees: .action(.showWorktreePalette)
    case .stash: .literal("⌃S")
    case .peekTerminal: .literal("⌥")
    case .pinWindow: .action(.toggleWindowPin)
    case .openPath: .localized(.homeTipCommandClick)
    case .practiceShortcuts: .action(.toggleHelp)
    case .notificationSound: .action(.showSettings)
    case .menuBar, .resumeOnReopen, .rareGearPointer, .rareGearRoute, .rareSounds,
      .rareWorktreeColor, .rareAskAgent, .rareOdds:
      nil
    }
  }
}

/// tips の順番。Home の固定のタブは送るたびに替わるので、画面ごとではなくアプリで 1 つ持つ。
/// 20 回を 1 組とし、組の中の無作為な 1 回だけレアを出す。操作の tips もレアも、一巡するまで同じものを出さず、巡の境目でも同じものを続けて出さない。
final class HomeTipRotation {
  static let groupSize = 20

  private var operations = Deck(all: HomeTip.allCases.filter { !$0.isRare })
  private var rares = Deck(all: HomeTip.allCases.filter(\.isRare))
  private var position = 0
  private var rarePosition = 0
  private var generator: any RandomNumberGenerator

  init(generator: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
    self.generator = generator
  }

  func next() -> HomeTip {
    if position == 0 { rarePosition = Int.random(in: 0..<Self.groupSize, using: &generator) }
    defer { position = (position + 1) % Self.groupSize }
    return position == rarePosition
      ? rares.draw(using: &generator) : operations.draw(using: &generator)
  }

  /// 一巡するまで重ならない無作為な順。
  private struct Deck {
    let all: [HomeTip]
    private var rest: [HomeTip] = []
    private var last: HomeTip?

    init(all: [HomeTip]) { self.all = all }

    mutating func draw(using generator: inout some RandomNumberGenerator) -> HomeTip {
      if rest.isEmpty {
        rest = all.shuffled(using: &generator)
        if rest.last == last { rest.swapAt(0, rest.count - 1) }
      }
      let tip = rest.removeLast()
      last = tip
      return tip
    }
  }
}
