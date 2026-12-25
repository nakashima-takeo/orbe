import Foundation

public struct SearchMatch: Equatable, Sendable {
  public var line: Int
  public var column: NSRange
  public var preview: SearchPreview
  public var lineText: String?

  public static let maxLineText = 4_096

  public init(line: Int, column: NSRange, preview: SearchPreview, lineText: String?) {
    self.line = line
    self.column = column
    self.preview = preview
    self.lineText = lineText
  }

  func agrees(with text: TextRope, at range: NSRange) -> Bool {
    let searched = preview.match.utf16
    guard searched.count <= range.length, NSMaxRange(range) <= text.length else { return false }
    return text.substring(NSRange(location: range.location, length: searched.count)).utf16
      .elementsEqual(searched)
  }
}

public struct SearchFileMatches: Equatable, Sendable {
  public let path: String
  public let pathKey: FileNameOrder.PathKey
  public private(set) var matches: [SearchMatch]
  public private(set) var document: DocumentSpan?

  public struct DocumentSpan: Equatable, Sendable {
    public var ranges: [NSRange]
    public var version: Int

    public init(ranges: [NSRange], version: Int) {
      self.ranges = ranges
      self.version = version
    }
  }

  public init(path: String, matches: [SearchMatch], document: DocumentSpan? = nil) {
    self.path = path
    pathKey = FileNameOrder.PathKey(path)
    self.matches = matches
    self.document = document
  }

  public var count: Int { matches.count }

  func moved(to path: String) -> SearchFileMatches {
    SearchFileMatches(path: path, matches: matches, document: document)
  }

  public mutating func track(_ batches: [EditSweep], version: Int) {
    guard var document else { return }
    var ranges = document.ranges
    var kept = matches
    for batch in batches {
      var nextRanges: [NSRange] = []
      var nextKept: [SearchMatch] = []
      for (moved, match) in zip(batch.trackEach(ranges), kept) {
        guard let moved else { continue }
        nextRanges.append(moved)
        nextKept.append(match)
      }
      ranges = nextRanges
      kept = nextKept
    }
    document.ranges = ranges
    document.version = version
    matches = kept
    self.document = document
  }

  public mutating func attach(to text: TextRope, version: Int) -> Bool {
    var ranges: [NSRange] = []
    var kept: [SearchMatch] = []
    for match in matches where match.line < text.lineCount {
      let start = text.lineStart(match.line)
      let range = NSRange(
        location: start + match.column.location, length: match.column.length)
      guard NSMaxRange(range) <= text.lineEnd(match.line), match.agrees(with: text, at: range)
      else { continue }
      ranges.append(range)
      kept.append(match)
    }
    let dropped = kept.count < matches.count
    matches = kept
    document = DocumentSpan(ranges: ranges, version: version)
    return dropped
  }

  public mutating func dropDisagreeing(with text: TextRope) -> Bool {
    guard var document else { return false }
    var ranges: [NSRange] = []
    var kept: [SearchMatch] = []
    for (range, match) in zip(document.ranges, matches) where match.agrees(with: text, at: range) {
      ranges.append(range)
      kept.append(match)
    }
    guard kept.count < matches.count else { return false }
    document.ranges = ranges
    matches = kept
    self.document = document
    return true
  }

  fileprivate mutating func truncate(to count: Int) {
    matches = Array(matches.prefix(count))
    if let ranges = document?.ranges { document?.ranges = Array(ranges.prefix(count)) }
  }
}

public struct ProjectSearchResults: Equatable, Sendable {
  public static let limit = 20_000

  public private(set) var files: [SearchFileMatches] = []
  public private(set) var total = 0
  public private(set) var isLimited = false

  public init() {}

  public var isEmpty: Bool { files.isEmpty }

  public func index(of path: String) -> Int? {
    let index = Self.position(of: FileNameOrder.PathKey(path), in: files, from: 0)
    return index < files.count && files[index].path == path ? index : nil
  }

  public subscript(path: String) -> SearchFileMatches? {
    index(of: path).map { files[$0] }
  }

  public mutating func set(_ file: SearchFileMatches) {
    var file = file
    let index = Self.position(of: file.pathKey, in: files, from: 0)
    let replaces = index < files.count && files[index].path == file.path
    if replaces { total -= files[index].count }
    if admit(&file) {
      if replaces { files[index] = file } else { files.insert(file, at: index) }
    } else if replaces {
      files.remove(at: index)
    }
  }

  public mutating func set(sorted batch: [SearchFileMatches]) {
    guard !batch.isEmpty else { return }
    var merged: [SearchFileMatches] = []
    merged.reserveCapacity(files.count + batch.count)
    var next = 0
    for var file in batch {
      let position = Self.position(of: file.pathKey, in: files, from: next)
      merged.append(contentsOf: files[next..<position])
      next = position
      if next < files.count, files[next].path == file.path {
        total -= files[next].count
        next += 1
      }
      guard admit(&file) else { continue }
      merged.append(file)
    }
    merged.append(contentsOf: files[next...])
    files = merged
  }

  public mutating func move(
    to destination: (String) -> String?, unless isExcluded: (String) -> Bool
  ) {
    var moved: [SearchFileMatches] = []
    var kept: [SearchFileMatches] = []
    for file in files {
      guard let path = destination(file.path) else {
        kept.append(file)
        continue
      }
      total -= file.count
      if !isExcluded(path) { moved.append(file.moved(to: path)) }
    }
    files = kept
    set(
      sorted: moved.sorted {
        FileNameOrder.comparePaths($0.pathKey, $1.pathKey) == .orderedAscending
      })
  }

  private mutating func admit(_ file: inout SearchFileMatches) -> Bool {
    guard file.count > 0 else { return false }
    let room = Self.limit - total
    if file.count > room {
      isLimited = true
      guard room > 0 else { return false }
      file.truncate(to: room)
    }
    total += file.count
    if total >= Self.limit { isLimited = true }
    return true
  }

  public mutating func track(_ path: String, _ batches: [EditSweep], version: Int) {
    guard let index = index(of: path) else { return }
    total -= files[index].count
    files[index].track(batches, version: version)
    total += files[index].count
    if files[index].count == 0 { files.remove(at: index) }
  }

  @discardableResult
  public mutating func attach(_ path: String, to text: TextRope, version: Int) -> Bool {
    update(path) { $0.attach(to: text, version: version) }
  }

  public mutating func dropDisagreeing(_ path: String, with text: TextRope) -> Bool {
    update(path) { $0.dropDisagreeing(with: text) }
  }

  private mutating func update(_ path: String, _ change: (inout SearchFileMatches) -> Bool) -> Bool
  {
    guard let index = index(of: path) else { return false }
    total -= files[index].count
    let changed = change(&files[index])
    total += files[index].count
    if files[index].count == 0 { files.remove(at: index) }
    return changed
  }

  public static func position(
    of key: FileNameOrder.PathKey, in files: [SearchFileMatches], from start: Int
  ) -> Int {
    var low = start
    var high = files.count
    while low < high {
      let mid = (low + high) / 2
      if FileNameOrder.comparePaths(files[mid].pathKey, key) == .orderedAscending {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low
  }
}
