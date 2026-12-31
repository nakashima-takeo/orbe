import Foundation

// 断りが無ければ、`store` を変え終えてから出す。画面を持つ側は、溜めずにその場で反映する。
enum SessionChange {
  case tab(TabEvent, WorkspaceTab)
  // まだ `store` に入っていない。
  case tabCreated(WorkspaceTab)
  case selectionChanged(isRepeat: Bool)
  case activeWorkspaceChanged
  // 前面の選択はそのままで、画面の部品が増減しうる。`awakened` は、起こしたタブ。
  case layoutChanged(awakened: WorkspaceTab?)
  case unselectedTabClosed
  case tabsReordered
  // 画面の部品は増減せず、表示だけが変わる。
  case chromeChanged
  // タブの所属も、`into` の文書の一覧も、まだ変わっていない。
  case groupsMerging(from: TabGroup, into: TabGroup)
  case groupRekeyed(TabGroup)
  case tabMoved(WorkspaceTab, from: TabGroup, reordered: Bool)
  // 古い端末は、まだ閉じていない。
  case terminalsReplaced([WorkspaceTab])
  // `tab_closed` は、まだ出していない。
  case tabsClosed([WorkspaceTab])
  case workspaceRemoved(UUID)
  case workspaceListChanged(resetsToActive: Bool)
  case settingApplied(SettingChange, SettingsScope, Workspace)
  // 会話と下書きは、まだ変わっていない。変換中の文字と編集中の Stash の項目を、ここで保存先へ渡す。
  case draftsFlushing([WorkspaceTab])
  // 会話の下書きは、まだ保存していない。入力欄のいまの文を、変わっていなくても、ここで保存先へ渡す。
  case homeAdvanced(WorkspaceTab, sending: HarnessHumanInput?)
  case harnessReconciled
  case tabsListed
  case terminalsReopened
  // 未読の一覧を更新したか、見逃したジョブの知らせが変わった。
  case attentionUpdated
  // ジョブの状態・きっかけ・登録のどれかが変わった可能性がある。
  case jobsChanged
  case closedAgentRecordsChanged
}
