import AVFoundation
import Foundation
import OrbeSound

enum SoundFileImporter {
  enum ImportError: Error, Equatable {
    case unreadable
    case silent
    case storageFailed
  }

  private static let storageSampleRate = 48000.0

  static func importFile(at url: URL) -> Result<CustomSoundSource, ImportError> {
    guard
      let decoded = AudioFileDecoder.monoSamples(
        of: url, sampleRate: storageSampleRate, maxSeconds: SoundImport.maxDuration)
    else { return .failure(.unreadable) }
    guard
      let processed = try? SoundImport.process(decoded, sampleRate: storageSampleRate)
    else { return .failure(.silent) }
    guard let file = write(processed.samples) else { return .failure(.storageFailed) }
    return .success(
      CustomSoundSource(
        file: file, name: displayName(for: url, fallback: file), duration: processed.duration))
  }

  private static func displayName(for url: URL, fallback file: String) -> String {
    let raw = url.lastPathComponent
    if SettingDomain.isNonEmptySingleLine(raw) { return raw }
    let sanitized = TextSanitizer.sanitizeTitle(raw)
    return SettingDomain.isNonEmptySingleLine(sanitized) ? sanitized : file
  }

  private static func write(_ samples: [Float]) -> String? {
    let name = CustomSoundStore.newFileName()
    guard !samples.isEmpty, let destination = CustomSoundStore.url(for: name),
      let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: storageSampleRate, channels: 1,
        interleaved: false),
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
      let channel = buffer.floatChannelData
    else { return nil }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress else { return }
      channel[0].update(from: base, count: source.count)
    }
    guard
      let file = try? AVAudioFile(
        forWriting: destination, settings: format.settings, commonFormat: .pcmFormatFloat32,
        interleaved: false),
      (try? file.write(from: buffer)) != nil
    else {
      try? FileManager.default.removeItem(at: destination)
      return nil
    }
    return name
  }
}
