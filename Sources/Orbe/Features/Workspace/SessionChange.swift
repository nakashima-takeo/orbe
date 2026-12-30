import Foundation

// `store` を変え終えてから出す。画面を持つ側は、溜めずにその場で反映する。
enum SessionChange {
  case tab(TabEvent, WorkspaceTab)
  // まだ `store` に入っていない。
  case tabCreated(WorkspaceTab)
  case selectionChanged(isRepeat: Bool)
  case activeWorkspaceChanged
  // 選択はそのままで、タブが足されたか、`awakened` のタブが起きた。
  case layoutChanged(awakened: WorkspaceTab?)
  case unselectedTabClosed
  case tabsReordered
  case chromeChanged
  // `from` のタブの所属は、まだ変わっていない。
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
  case tabsListed
  case terminalsReopened
  // 未読の一覧か、見逃したジョブの知らせが変わった。
  case attentionUpdated
}
