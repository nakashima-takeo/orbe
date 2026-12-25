import Foundation
import OrbeSound

enum Scratch {
  static let entries: [(name: String, program: SoundProgram)] = [
    demoSignal, demoBloom, demoAfterglow,
  ]

  private static let demoSignal: (name: String, program: SoundProgram) = (
    "demo-signal",
    SoundProgram(
      components: [
        .tone(
          ToneSpec(
            frequency: 880, detuneCents: -7, start: 0, duration: 0.10, waveform: .sawtooth,
            gain: 0.09, lowpass: 3800)),
        .tone(
          ToneSpec(
            frequency: 880, detuneCents: 7, start: 0, duration: 0.10, waveform: .sawtooth,
            gain: 0.09, lowpass: 3800)),
        .tone(
          ToneSpec(
            frequency: 1318.5, detuneCents: -6, start: 0.12, duration: 0.22, waveform: .sawtooth,
            gain: 0.10, lowpass: 4200)),
        .tone(
          ToneSpec(
            frequency: 1318.5, detuneCents: 6, start: 0.12, duration: 0.22, waveform: .sawtooth,
            gain: 0.10, lowpass: 4200)),
      ],
      effects: [.delay(time: 0.17, feedback: 0.45, damping: 3200, mix: 0.5)],
      duration: 1.5, trimDB: 4.7)
  )

  private static let demoBloom: (name: String, program: SoundProgram) = (
    "demo-bloom",
    SoundProgram(
      components: [261.63, 392.0, 659.25].enumerated().map { voice, frequency in
        .tone(
          ToneSpec(
            frequency: frequency, detuneCents: Double(voice - 1) * 5, start: 0, duration: 0.85,
            waveform: .sawtooth, gain: 0.05,
            envelope: .adsr(attack: 0.05, decay: 0.35, sustain: 0.45, release: 0.45),
            lowpass: 1800))
      }, trimDB: 1.9)
  )

  private static let demoAfterglow: (name: String, program: SoundProgram) = (
    "demo-afterglow",
    SoundProgram(
      components: [
        .fm(
          FMSpec(
            frequency: 660, start: 0, duration: 1.5, ratio: 1.4,
            index: .sweep(from: 6, to: 0.05, endFraction: 0.35), gain: 0.11,
            gainLFO: LFO(rate: 5.5, depth: 0.35))),
        .tone(
          ToneSpec(
            frequency: 330, start: 0.02, duration: 1.2, gain: 0.05,
            envelope: .percussive(attack: 0.03))),
      ],
      effects: [.delay(time: 0.28, feedback: 0.35, damping: 2400, mix: 0.3)],
      duration: 2.1, trimDB: 0.6)
  )
}
