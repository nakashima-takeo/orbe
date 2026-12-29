import Foundation

extension L10n {
  static let homeTable: [L10nKey: (ja: String, en: String)] = [
    .homeTipLabel: ("Tip", "Tip"),
    .homeTipRareLabel: ("Rare tip", "Rare tip"),
    .homeTipCommandClick: ("⌘クリック", "⌘-click"),

    .homeTipWaitingAgents: (
      "%@を 2 回押すと、どのエージェントが返事を待っているか分かります。",
      "Press %@ twice to see which agents are waiting for your reply."
    ),
    .homeTipReopenAgent: (
      "閉じたエージェントは、%@で会話の続きから再開できます。",
      "%@ reopens a closed agent right where the conversation left off."
    ),
    .homeTipStartIssue: (
      "リポジトリのタブで%@を押すと、Issue を選んで作業を始められます。",
      "In a repository tab, press %@ to pick an issue and start working on it."
    ),
    .homeTipStash: (
      "ハーネスの入力欄では、書きかけの文を%@で取っておけます。",
      "In the Harness input, press %@ to set aside an unfinished message."
    ),
    .homeTipPinWindow: (
      "%@で、Orbe を最前面にピン留めできます。",
      "%@ pins Orbe in front of other windows."
    ),
    .homeTipOpenPath: (
      "ターミナルに表示されたファイルのパスは、%@で開けます。",
      "%@ a file path shown in the terminal to open it."
    ),
    .homeTipCleanUpWorktrees: (
      "リポジトリのタブで%@を押し、「掃除」を選ぶと、不要な worktree をまとめて削除できます。",
      "In a repository tab, press %@ and choose Clean up to delete the worktrees you no longer need."
    ),
    .homeTipPracticeShortcuts: (
      "%@のヘルプでは、ショートカットを押して試せます。実際の操作は行われません。",
      "On the %@ help screen, you can try out shortcuts. Nothing you press there runs."
    ),
    .homeTipNotificationSound: (
      "通知音は、%@の設定で手持ちの音声ファイルに変えられます。",
      "Press %@ to open Settings and use your own audio file as the notification sound."
    ),
    .homeTipMenuBar: (
      "ほかのアプリの使用中も、エージェントの完了と返事待ちがメニューバーに表示されます。",
      "While you use other apps, the menu bar shows when an agent finishes or needs your reply."
    ),
    .homeTipResumeOnReopen: (
      "Orbe を終了しても、次に起動したときにエージェントの会話を続けられます。",
      "Quit Orbe anytime. You can continue your agent conversations the next time you open it."
    ),

    .homeTipRareGearPointer: (
      "設定の歯車に、しばらくカーソルを置いてみてください。",
      "Rest your pointer on the settings gear for a while."
    ),
    .homeTipRareWorktreeColor: (
      "worktree の色は、フォルダー名から決まります。名前が同じなら、どの Mac でも同じ色です。",
      "A worktree's color comes from its folder name. The same name gets the same color on every Mac."
    ),
    .homeTipRareAskAgent: (
      "Orbe で起動したエージェントは、ほかのタブの会話を読んで、続きを指示できます。",
      "An agent launched in Orbe can read the conversation in another tab and tell that agent what to do next."
    ),
  ]
}
