import Foundation

/// ベースの選択（⇧⇥ の巡回・ベースを選ぶ画面の決定）と、入力欄の ↵ の振り分け。選択はインデックスではなく役割で
/// 持つ——選択肢の増減（fetch の着地で前回が現れる等）で、別のベースを指さない。
extension WorktreePaletteModel {
  /// ベースを選ぶ画面の状態。ベースを選ぶ画面が重なっていなければ nil。
  var basePicker: WorktreeBasePickerModel? {
    if case .basePicker(let model)? = subscreen { return model }
    return nil
  }

  /// 今の選択肢。選んだ役割が列に無ければ（未選択・組み直しで消えた）初期規則の役割。
  var selectedBaseChoice: WorktreeBaseChoice? {
    let role = selectedBaseRole ?? WorktreeBaseChoices.initialRole(in: baseChoices)
    return baseChoices.first { $0.role == role }
  }

  /// 今の選択肢の名前（行の「<ベース> から」と ↵ の説明に出す）。ベースが決まらない「ほか…」なら nil。
  var selectedBaseName: String? {
    selectedBaseChoice?.base == nil ? nil : selectedBaseChoice?.name
  }

  /// 選択行が作成・クイック作成の行か（ベースを選べるのはこのときだけ）。
  var isCreateRowSelected: Bool { selectedItem?.isCreate == true }

  /// ⇧⇥。一覧を操作していてベースを選べる行（`showsBaseChoices`）を選んでいる間だけ、ベースを次の選択肢へ巡回する
  /// （末尾から先頭へ回る）。
  func cycleBase() {
    guard !isLocked, activePane == .list, showsBaseChoices, let current = selectedBaseChoice,
      let index = baseChoices.firstIndex(of: current)
    else { return }
    selectedBaseRole = baseChoices[(index + 1) % baseChoices.count].role
  }

  /// 作成・クイック作成の行の「<ベース> から」のクリック。その行を選び、ベースを選ぶ画面を開く。
  func enterBasePicker(forRowAt index: Int) {
    guard !isLocked, items.indices.contains(index), items[index].isCreate else { return }
    select(index)
    enterBasePicker()
  }

  /// ベースを選ぶ画面で名前を決めた。列に入った（同じ名前の選択肢があればそれにまとまった）選択肢を選ぶ。
  func pickBase(_ name: String) {
    pickedBase = name
    selectedBaseRole = baseChoices.first { $0.name == name }?.role
  }

  /// ベースを選ぶ画面の行タップ＝決定。
  func confirmBasePick(at index: Int) {
    guard let picker = basePicker, picker.items.indices.contains(index) else { return }
    picker.selected = index
    confirmBasePick()
  }

  /// 入力欄の ↵（IME 変換確定では発火しない `onSubmit`）。画面ごとの決定へ振り分ける。
  func submit() {
    switch mode {
    case .list: activate()
    case .basePicker: confirmBasePick()
    case .clean, .refresh: break
    }
  }

  /// 作成行を出すかがまだ決まらない（今の入力への git の答え待ちか、提示時の fetch の着地待ち）。
  var isCreateRowUndecided: Bool {
    if case .undecided = queryKind { return true }
    return false
  }

  /// ベースを選ぶ画面へ入る。フォーカス先は一覧と同じ入力欄のまま（中身だけが替わる）。
  func enterBasePicker() {
    enter(.basePicker(WorktreeBasePickerModel(candidates: source.repository?.baseCandidates ?? [])))
  }

  /// ベースを選ぶ画面の esc。選ばずに戻る。
  func exitBasePicker() {
    guard basePicker != nil else { return }
    leaveSubscreen()
  }

  /// ベースを選ぶ画面の ↵。カーソルのブランチをベースに決めて一覧へ戻る。
  func confirmBasePick() {
    guard let name = basePicker?.selectedItem?.name else { return }
    pickBase(name)
    exitBasePicker()
  }
}
