import Foundation
import TreeSitter
import os

final class SyntaxTree {
  let raw: OpaquePointer

  fileprivate init(_ raw: OpaquePointer) {
    self.raw = raw
  }

  deinit {
    ts_tree_delete(raw)
  }

  var root: TSNode { ts_tree_root_node(raw) }

  var hasError: Bool { ts_node_has_error(root) }

  func edit(_ edit: TSInputEdit) {
    var edit = edit
    ts_tree_edit(raw, &edit)
  }

  func prepareToExtend(to ranges: [TSRange]) {
    var count: UInt32 = 0
    guard let old = ts_tree_included_ranges(raw, &count) else { return }
    defer { free(old) }
    guard count > 0, let last = ranges.last, last.end_byte > old[Int(count) - 1].end_byte else {
      return
    }
    let end = old[Int(count) - 1]
    edit(
      TSInputEdit(
        start_byte: end.end_byte, old_end_byte: end.end_byte, new_end_byte: end.end_byte,
        start_point: end.end_point, old_end_point: end.end_point, new_end_point: end.end_point))
  }

  func changedRanges(to new: SyntaxTree) -> [Range<Int>] {
    var count: UInt32 = 0
    guard let ranges = ts_tree_get_changed_ranges(raw, new.raw, &count) else { return [] }
    defer { free(ranges) }
    return UnsafeBufferPointer(start: ranges, count: Int(count)).map {
      Int($0.start_byte)..<Int($0.end_byte)
    }
  }
}

final class SyntaxCancellation: Sendable {
  private let cancelled = OSAllocatedUnfairLock(initialState: false)

  func cancel() {
    cancelled.withLock { $0 = true }
  }

  var isCancelled: Bool { cancelled.withLock { $0 } }
}

final class SyntaxParser {
  enum Outcome {
    case parsed(SyntaxTree)
    case rejected
    case cancelled
  }

  private let raw: OpaquePointer
  private let reader = TextReader()
  let cancellation: SyntaxCancellation

  init(cancellation: SyntaxCancellation) {
    raw = ts_parser_new()
    self.cancellation = cancellation
  }

  deinit {
    ts_parser_delete(raw)
  }

  func parse(
    _ language: LanguagePointer, ranges: [TSRange], old: SyntaxTree?, text: TextRope, origin: Int
  ) -> Outcome {
    guard !cancellation.isCancelled else { return .cancelled }
    ts_parser_set_language(raw, language.raw)
    let accepted = ranges.withUnsafeBufferPointer {
      ts_parser_set_included_ranges(raw, $0.baseAddress, UInt32($0.count))
    }
    guard accepted else { return .rejected }
    reader.text = text
    reader.origin = origin
    defer { reader.text = TextRope() }
    let input = TSInput(
      payload: Unmanaged.passUnretained(reader).toOpaque(), read: readText,
      encoding: TSInputEncodingUTF16LE, decode: nil)
    let options = TSParseOptions(
      payload: Unmanaged.passUnretained(cancellation).toOpaque(), progress_callback: isCancelled)
    let tree = withExtendedLifetime((reader, cancellation)) {
      ts_parser_parse_with_options(raw, old?.raw, input, options)
    }
    guard let tree else { return .cancelled }
    return .parsed(SyntaxTree(tree))
  }
}

private final class TextReader {
  var text = TextRope()
  var origin = 0
  let buffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: TextRope.chunkCapacity)

  deinit {
    buffer.deallocate()
  }
}

private let readText:
  @convention(c) (UnsafeMutableRawPointer?, UInt32, TSPoint, UnsafeMutablePointer<UInt32>?) ->
    UnsafePointer<CChar>? = { payload, byte, _, count in
      let reader = Unmanaged<TextReader>.fromOpaque(payload!).takeUnretainedValue()
      let units = reader.text.copyChunk(at: reader.origin + Int(byte / 2), into: reader.buffer)
      count!.pointee = UInt32(units * 2)
      return UnsafeRawPointer(reader.buffer.baseAddress!).assumingMemoryBound(to: CChar.self)
    }

private let isCancelled: @convention(c) (UnsafeMutablePointer<TSParseState>?) -> Bool = { state in
  Unmanaged<SyntaxCancellation>.fromOpaque(state!.pointee.payload!).takeUnretainedValue()
    .isCancelled
}
