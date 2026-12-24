/// 番号の列の差分（Myers）。編集の数ごとに届いた位置を覚え、1 回の前進と 1 回の後戻りで、一致する並びを求める。覚える量は
/// 編集の数の 2 乗で増えるので、短い列か、変更の少ない列に使う（行差分は `LineDiff`）。
struct SequenceDiff {
  /// 両側で続けて一致する並び。
  struct Run {
    let old: Int
    let new: Int
    let count: Int
  }

  /// 編集の数（消えた番号と増えた番号の数の和）の上限。
  static let maximumEdits = 1_000

  /// 対角線ごとの、届いた最も遠い位置（`maximumEdits + 1` 番目が対角線 0）。
  private var reach = [Int32](repeating: 0, count: 2 * maximumEdits + 3)
  /// 編集の数ごとの、届いた位置（d のときは、対角線 −d から d まで 1 つおきに d + 1 個。d の昇順）。
  private var trace: [Int32] = []

  /// 一致する並び（昇順。間に挟まる番号が、消えた番号と増えた番号）。位置は元の列の添字で返す。編集の数が `limit`
  /// （`maximumEdits` 以下）を越えれば nil。
  mutating func runs(
    _ old: ArraySlice<Int32>, _ new: ArraySlice<Int32>, limit: Int = maximumEdits
  ) -> [Run]? {
    let shorter = min(old.count, new.count)
    guard max(old.count, new.count) - shorter <= limit else { return nil }
    var prefix = 0
    while prefix < shorter, old[old.startIndex + prefix] == new[new.startIndex + prefix] {
      prefix += 1
    }
    var suffix = 0
    while suffix < shorter - prefix,
      old[old.endIndex - 1 - suffix] == new[new.endIndex - 1 - suffix]
    {
      suffix += 1
    }
    let (oldStart, newStart) = (old.startIndex + prefix, new.startIndex + prefix)
    let (oldEnd, newEnd) = (old.endIndex - suffix, new.endIndex - suffix)
    var runs = prefix > 0 ? [Run(old: old.startIndex, new: new.startIndex, count: prefix)] : []
    if prefix + suffix < shorter {
      guard let middle = middleRuns(old[oldStart..<oldEnd], new[newStart..<newEnd], limit: limit)
      else { return nil }
      runs += middle
    }
    if suffix > 0 { runs.append(Run(old: oldEnd, new: newEnd, count: suffix)) }
    return runs
  }

  /// 両側とも空でない残りの、一致する並び。
  private mutating func middleRuns(
    _ old: ArraySlice<Int32>, _ new: ArraySlice<Int32>, limit: Int
  ) -> [Run]? {
    guard let edits = Self.advance(old, new, limit: limit, reach: &reach, trace: &trace)
    else { return nil }
    var runs: [Run] = []
    var (x, y) = (old.count, new.count)
    for d in stride(from: edits, through: 0, by: -1) {
      let k = x - y
      var start = 0
      var previous = (x: 0, y: 0)
      if d > 0 {
        let isAddition =
          k == -d || (k != d && reached(k - 1, after: d - 1) < reached(k + 1, after: d - 1))
        let diagonal = isAddition ? k + 1 : k - 1
        previous.x = reached(diagonal, after: d - 1)
        previous.y = previous.x - diagonal
        start = isAddition ? previous.x : previous.x + 1
      }
      if x > start {
        runs.append(
          Run(old: old.startIndex + start, new: new.startIndex + start - k, count: x - start))
      }
      (x, y) = previous
    }
    return runs.reversed()
  }

  /// 編集の数が `edits` のときに、対角線 `diagonal` で届いた最も遠い位置。
  private func reached(_ diagonal: Int, after edits: Int) -> Int {
    Int(trace[edits * (edits + 1) / 2 + (diagonal + edits) / 2])
  }

  /// 編集の数を 1 ずつ増やしながら両方の列の終わりまで進め、届いたときの編集の数を返す。`limit` までに届かなければ nil。
  private static func advance(
    _ old: ArraySlice<Int32>, _ new: ArraySlice<Int32>, limit: Int, reach: inout [Int32],
    trace: inout [Int32]
  ) -> Int? {
    let bound = min(limit, old.count + new.count)
    let center = maximumEdits + 1
    reach[center + 1] = 0
    trace.removeAll(keepingCapacity: true)
    return old.withUnsafeBufferPointer { old in
      new.withUnsafeBufferPointer { new in
        reach.withUnsafeMutableBufferPointer { reach in
          for d in 0...bound {
            for k in stride(from: center - d, through: center + d, by: 2) {
              let (below, above) = (reach[k - 1], reach[k + 1])
              let isAddition = k == center - d || (k != center + d && below < above)
              var x = Int(isAddition ? above : below + 1)
              var y = x - (k - center)
              while x < old.count, y < new.count, old[x] == new[y] {
                x += 1
                y += 1
              }
              reach[k] = Int32(x)
              trace.append(Int32(x))
              if x >= old.count, y >= new.count { return d }
            }
          }
          return nil
        }
      }
    }
  }
}
