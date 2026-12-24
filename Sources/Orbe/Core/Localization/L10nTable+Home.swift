import Foundation

/// Home の画面の tips の文言分冊。`%@` は、文の中のキーの位置。
extension L10n {
  static let homeTable: [L10nKey: (ja: String, en: String)] = [
    .homeTipLabel: ("Tip", "Tip"),
    .homeTipRareLabel: ("Rare tip", "Rare tip"),
    .homeTipCommandClick: ("⌘クリック", "⌘-click"),

    .homeTipWaitingAgents: (
      "あなたの返事を待っているエージェントは、%@ですぐ見つかります。",
      "Press %@ to find the agents waiting for your reply."
    ),
    .homeTipReopenAgent: (
      "間違えて閉じたエージェントも、%@で会話の続きから戻せます。",
      "Closed an agent by mistake? %@ brings it back with its conversation."
    ),
    .homeTipStartIssue: (
      "Issue に着手するときは、リポジトリのタブで%@を押して選べば、ブランチもエージェントも用意されます。",
      "Starting on an issue? In a repository tab, press %@ and pick it. Orbe sets up the branch and the agent."
    ),
    .homeTipStash: (
      "先に別の指示を送りたくなったら、書きかけの文は%@で取っておけます。",
      "Need to send something else first? %@ stashes your draft for later."
    ),
    .homeTipPeekTerminal: (
      "コードを開いたままでも、%@を押している間はターミナルを確かめられます。",
      "With code open, hold %@ to check the terminal."
    ),
    .homeTipPinWindow: (
      "ブラウザーを見ながら進めるときは、%@で Orbe を最前面に固定できます。",
      "Working alongside a browser? %@ keeps Orbe in front."
    ),
    .homeTipOpenPath: (
      "ターミナルに出たファイルのパスは、%@で開けます。",
      "To open a file path shown in the terminal, %@ it."
    ),
    .homeTipCleanUpWorktrees: (
      "使い終わった worktree がたまったら、リポジトリのタブで%@を押し、「掃除」でまとめて消せます。",
      "Finished worktrees piling up? In a repository tab, press %@ and use Clean up to remove them together."
    ),
    .homeTipPracticeShortcuts: (
      "覚えたいショートカットは、%@の画面で押して練習できます。実行はされません。",
      "Practice shortcuts on the %@ screen. Nothing you press there runs."
    ),
    .homeTipNotificationSound: (
      "作業が終わったときの音は、%@の「通知音」で好きな音声ファイルに替えられます。",
      "To change the sound for finished work, press %@ and choose any audio file under Notification Sound."
    ),
    .homeTipMenuBar: (
      "ほかのアプリを使っている間も、返事待ちと完了はメニューバーで分かります。",
      "While you use other apps, the menu bar shows when an agent needs a reply or finishes."
    ),
    .homeTipResumeOnReopen: (
      "Orbe を終了しても、次に開けばエージェントの会話は続きから始まります。",
      "Quit Orbe anytime. Agent conversations continue where they left off when you reopen it."
    ),

    .homeTipRareGearPointer: (
      "設定の歯車にカーソルを置いて、5 秒待ってみてください。",
      "Rest your pointer on the settings gear and wait five seconds."
    ),
    .homeTipRareGearRoute: (
      "歯車は 100 回に 1 回だけ、違う道を通ります。",
      "One time in a hundred, the gear takes a different route."
    ),
    .homeTipRareSounds: (
      "12 の通知音に、録音はありません。Orbe がその場で作っています。",
      "None of the 12 notification sounds is a recording. Orbe synthesizes each one on the spot."
    ),
    .homeTipRareWorktreeColor: (
      "worktree の色はフォルダー名で決まり、どの Mac でも同じです。",
      "A worktree's color comes from its folder name, so it is the same on every Mac."
    ),
    .homeTipRareAskAgent: (
      "ターミナルで動くエージェントへの指示も、別のエージェントに頼めます。",
      "You can also ask an agent to instruct an agent running in a terminal tab."
    ),
    .homeTipRareOdds: (
      "レア tip は 20 回に 1 回だけ出ます。今がその 1 回です。",
      "A rare tip appears once every 20 tips. This is that one."
    ),
  ]
}
