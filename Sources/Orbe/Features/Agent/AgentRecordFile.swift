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
  ) {
    // JSONSerialization は、入れ子の深い行で DispatchQueue のスレッドのスタックを使い切る。
    let decoder = JSONDecoder()
    var cursor = data.startIndex
    let end = data.endIndex
    while cursor < end {
      let lineEnd = data[cursor..<end].firstIndex(of: 0x0A) ?? end
      let line = data[cursor..<lineEnd]
      cursor = lineEnd < end ? lineEnd + 1 : end
      if let row = try? decoder.decode(type, from: line) { body(row) }
    }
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
