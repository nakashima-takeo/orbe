import Darwin
import Foundation

enum AgentRecordFile {
  struct Stamp: Equatable {
    let dev: dev_t
    let ino: ino_t
    let size: off_t
    let mtimeSec: Int
    let mtimeNsec: Int

    init(_ st: stat) {
      dev = st.st_dev
      ino = st.st_ino
      size = st.st_size
      mtimeSec = st.st_mtimespec.tv_sec
      mtimeNsec = st.st_mtimespec.tv_nsec
    }
  }

  enum Status {
    case file(Stamp)
    case missing
    case unavailable
  }

  enum Contents<Value> {
    case loaded(Stamp, Value)
    case missing
    case unavailable

    func map<T>(_ transform: (Value) -> T) -> Contents<T> {
      switch self {
      case .loaded(let stamp, let value): .loaded(stamp, transform(value))
      case .missing: .missing
      case .unavailable: .unavailable
      }
    }
  }

  static func status(at path: String) -> Status {
    var st = stat()
    guard stat(path, &st) == 0 else { return isMissing(errno) ? .missing : .unavailable }
    return isRegular(st) ? .file(Stamp(st)) : .unavailable
  }

  static func read(at path: String, maxBytes: Int) -> Contents<Data> {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return isMissing(errno) ? .missing : .unavailable }
    defer { close(fd) }

    guard let stamp = stamp(of: fd), stamp.size <= off_t(maxBytes) else { return .unavailable }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Int(stamp.size))
    var buffer = [UInt8](repeating: 0, count: min(max(Int(stamp.size), 4096), 64 * 1024))
    while true {
      let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if n > 0 {
        if bytes.count + n > maxBytes { return .unavailable }
        bytes.append(contentsOf: buffer[0..<n])
      } else if n == 0 {
        return .loaded(stamp, Data(bytes))
      } else if errno != EINTR {
        return .unavailable
      }
    }
  }

  static func readHead(at path: String, maxBytes: Int) -> Contents<Data> {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return isMissing(errno) ? .missing : .unavailable }
    defer { close(fd) }

    guard let stamp = stamp(of: fd),
      let head = preadExact(fd: fd, offset: 0, length: min(Int(stamp.size), maxBytes))
    else { return .unavailable }
    return .loaded(stamp, head)
  }

  static func readFirstLine(at path: String) -> Data? {
    guard let file = fopen(path, "re") else { return nil }
    defer { fclose(file) }
    var line: UnsafeMutablePointer<CChar>?
    defer { free(line) }
    var capacity = 0
    let length = getline(&line, &capacity, file)
    guard length > 0, let line else { return nil }
    return Data(bytes: line, count: length)
  }

  static func scanLines(
    at path: String, containing marker: [UInt8], _ body: (Data) -> Void
  ) -> Contents<Void> {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return isMissing(errno) ? .missing : .unavailable }
    defer { close(fd) }

    guard let stamp = stamp(of: fd) else { return .unavailable }
    var pending: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 1024 * 1024)
    while true {
      let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if n < 0, errno == EINTR { continue }
      guard n >= 0 else { return .unavailable }
      if n == 0 {
        forEachLine(in: pending[...], containing: marker, body)
        return .loaded(stamp, ())
      }
      let unscanned = pending.count
      pending.append(contentsOf: chunk[..<n])
      guard let lastBreak = pending[unscanned...].lastIndex(of: 0x0A) else { continue }
      forEachLine(in: pending[...lastBreak], containing: marker, body)
      pending.removeSubrange(...lastBreak)
    }
  }

  private static func forEachLine(
    in bytes: ArraySlice<UInt8>, containing marker: [UInt8], _ body: (Data) -> Void
  ) {
    var rest = bytes
    while let hit = firstIndex(of: marker, in: rest) {
      let start = rest[..<hit].lastIndex(of: 0x0A).map { $0 + 1 } ?? rest.startIndex
      let end = rest[hit...].firstIndex(of: 0x0A) ?? rest.endIndex
      body(Data(rest[start..<end]))
      rest = rest[end...]
    }
  }

  static func firstIndex(of marker: [UInt8], in bytes: ArraySlice<UInt8>) -> Int? {
    bytes.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress,
        let hit = memmem(base, buffer.count, marker, marker.count)
      else { return nil }
      return bytes.startIndex + base.distance(to: UnsafeRawPointer(hit))
    }
  }

  static func stamp(of fd: Int32) -> Stamp? {
    var st = stat()
    guard fstat(fd, &st) == 0, isRegular(st) else { return nil }
    return Stamp(st)
  }

  static func preadExact(fd: Int32, offset: off_t, length: Int) -> Data? {
    var buffer = [UInt8](repeating: 0, count: length)
    var total = 0
    while total < length {
      let n = buffer.withUnsafeMutableBytes {
        Darwin.pread(fd, $0.baseAddress?.advanced(by: total), length - total, offset + off_t(total))
      }
      if n > 0 {
        total += n
      } else if n == 0 {
        return nil
      } else if errno != EINTR {
        return nil
      }
    }
    return Data(buffer)
  }

  static func decodeLines<Row: Decodable>(
    of data: Data, as type: Row.Type, _ body: (Row) -> Void
  ) -> [UInt8] {
    // JSONSerialization は、入れ子の深い行で DispatchQueue のスレッドのスタックを使い切る。
    let decoder = JSONDecoder()
    var unreadableLines: [UInt8] = []
    var cursor = data.startIndex
    let end = data.endIndex
    while cursor < end {
      let lineEnd = data[cursor..<end].firstIndex(of: 0x0A) ?? end
      let line = data[cursor..<lineEnd]
      cursor = lineEnd < end ? lineEnd + 1 : end
      if line.isEmpty { continue }
      if let row = try? decoder.decode(type, from: line) {
        body(row)
      } else {
        unreadableLines += line
        unreadableLines.append(0x0A)
      }
    }
    return unreadableLines
  }

  static func isMissing(_ code: Int32) -> Bool { code == ENOENT || code == ENOTDIR }

  private static func isRegular(_ st: stat) -> Bool {
    (st.st_mode & S_IFMT) == S_IFREG && st.st_size >= 0
  }
}

struct AgentRecordFileCache<Value> {
  private var cached: (stamp: AgentRecordFile.Stamp, value: Value)?

  mutating func value(
    at path: String, load: (String) -> AgentRecordFile.Contents<Value>
  ) -> AgentRecordLookup<Value> {
    switch AgentRecordFile.status(at: path) {
    case .missing: return forget(.absent)
    case .unavailable: return forget(.unavailable)
    case .file(let stamp):
      if let cached, cached.stamp == stamp { return .found(cached.value) }
    }
    switch load(path) {
    case .missing: return forget(.absent)
    case .unavailable: return forget(.unavailable)
    case .loaded(let stamp, let value):
      cached = (stamp, value)
      return .found(value)
    }
  }

  private mutating func forget(_ result: AgentRecordLookup<Value>) -> AgentRecordLookup<Value> {
    cached = nil
    return result
  }
}
