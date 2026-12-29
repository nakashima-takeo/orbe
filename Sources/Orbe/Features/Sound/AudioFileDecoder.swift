import AVFoundation
import Foundation
import OrbeSound

enum AudioFileDecoder {
  private static let readBlockFrames: AVAudioFrameCount = 16384

  private static let outputBlockFrames: AVAudioFrameCount = 16384

  static func monoSamples(of url: URL, sampleRate: Double, maxSeconds: Double) -> [Float]? {
    guard sampleRate > 0, let file = try? AVAudioFile(forReading: url), file.length > 0,
      let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: file.processingFormat, to: target)
    else { return nil }

    let source = file.processingFormat
    let limit = AVAudioFrameCount(min(Double(file.length), (maxSeconds + 1) * source.sampleRate))
    guard limit >= 1,
      let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: readBlockFrames)
    else { return nil }

    var samples: [Float] = []
    samples.reserveCapacity(Int(Double(limit) * sampleRate / source.sampleRate) + 1)
    var fed: AVAudioFrameCount = 0

    while true {
      guard let chunk = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outputBlockFrames) else {
        return nil
      }
      var error: NSError?
      let status = converter.convert(to: chunk, error: &error) { _, inputStatus in
        let remaining = limit - fed
        guard remaining > 0,
          (try? file.read(into: input, frameCount: min(remaining, input.frameCapacity))) != nil,
          input.frameLength > 0
        else {
          inputStatus.pointee = .endOfStream
          return nil
        }
        fed += input.frameLength
        inputStatus.pointee = .haveData
        return input
      }
      if let channel = chunk.floatChannelData, chunk.frameLength > 0 {
        samples.append(
          contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(chunk.frameLength)))
      }
      switch status {
      case .haveData where chunk.frameLength > 0: continue
      case .error: return nil
      default: break
      }
      break
    }
    return samples.isEmpty ? nil : samples
  }
}
