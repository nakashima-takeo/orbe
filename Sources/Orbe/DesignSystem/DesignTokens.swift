import AppKit

enum Theme {

  enum Color {
    static let bgBase = dyn(
      light: OrbePalette.Chrome.backgroundLight,
      dark: OrbePalette.Chrome.backgroundDark)
    static let bgSunken = dynA(light: 0x3a3151, lightA: 0.05, dark: 0xffffff, darkA: 0.03)
    static let bgDeepest = dynA(light: 0x3a3151, lightA: 0.04, dark: 0xffffff, darkA: 0.04)
    static let surface0 = bgSunken
    static let surface1 = dynA(light: 0x6e5aaa, lightA: 0.12, dark: 0xc7b9eb, darkA: 0.08)
    static let surface2 = dynA(light: 0x6e5aaa, lightA: 0.15, dark: 0xc7b9eb, darkA: 0.10)
    static let createDashBorder = dynA(light: 0x6e5aaa, lightA: 0.28, dark: 0xc7b9eb, darkA: 0.18)

    static let textPrimary = dyn(
      light: OrbePalette.Chrome.foregroundLight,
      dark: OrbePalette.Chrome.foregroundDark)
    static let textSecondary = dyn(light: TextHue.secondaryLight, dark: TextHue.secondaryDark)
    static let textSecondaryInverse = dyn(
      light: TextHue.secondaryDark, dark: TextHue.secondaryLight)
    static let textMuted = dyn(light: 0x8d85a3, dark: 0x8b8397)
    static let textTertiary = textMuted
    static let textMutedInactive = dyn(light: 0xa49cb5, dark: 0x6f6880)

    static let accentPrimary = dyn(
      light: OrbePalette.Chrome.accentLight,
      dark: OrbePalette.Chrome.accentDark)
    static let accentFocus = accentPrimary
    static let accentBright = dyn(light: 0x6d43d8, dark: 0xb18aff)
    static let onAccent = dyn(
      light: OrbePalette.Chrome.backgroundLight,
      dark: OrbePalette.Chrome.backgroundDark)

    static let success = dyn(light: OutcomeHue.successLight, dark: OutcomeHue.successDark)
    static let danger = dyn(light: OutcomeHue.dangerLight, dark: OutcomeHue.dangerDark)
    static let conflict = dyn(
      light: OrbePalette.Chrome.yellowLight,
      dark: OrbePalette.Chrome.yellowDark)

    static let stateWorking = dyn(light: StateHue.workingLight, dark: StateHue.workingDark)
    static let stateWaiting = dyn(light: StateHue.waitingLight, dark: StateHue.waitingDark)
    static let stateDone = dyn(light: StateHue.doneLight, dark: StateHue.doneDark)
    static let stateIdle = dyn(light: StateHue.idleLight, dark: StateHue.idleDark)
    static let stateDormant = textMuted

    static let stateWorkingInverse = dyn(light: StateHue.workingDark, dark: StateHue.workingLight)
    static let stateWaitingInverse = dyn(light: StateHue.waitingDark, dark: StateHue.waitingLight)
    static let stateDoneInverse = dyn(light: StateHue.doneDark, dark: StateHue.doneLight)

    static let statusText = dyn(light: 0x4d4368, dark: 0xcdc7e2)
    static let checkStroke = dyn(light: 0xf3f0fa, dark: 0x0a0a0a)
    static let accentCheckStroke = dyn(light: 0xf3f0fa, dark: 0xffffff)

    static let kbKeyText = dyn(light: 0x766e8d, dark: 0xa99fb8)
    static let kbKeyMutedText = dyn(light: 0xa49cb5, dark: 0x6f6880)

    static let tabRowBg = dynA(light: 0x3a3151, lightA: 0.08, dark: 0x000000, darkA: 0.28)
    static let tabSegBg = dynA(light: 0x3a3151, lightA: 0.06, dark: 0xffffff, darkA: 0.10)
    static let tabActiveText = dyn(light: 0xf3f0fa, dark: 0x171420)
    static let tabActiveBgInactive = dynA(
      light: 0x3a3151, lightA: 0.12, dark: 0xffffff, darkA: 0.16)
    static let worktreeBar: [NSColor] = worktreeColors { dyn(light: $0, dark: $1) }
    static let tabGroupBg = dynA(light: 0x3a3151, lightA: 0.02, dark: 0xffffff, darkA: 0.04)
    static let worktreeTint: [NSColor] = worktreeColors {
      dynA(light: $0, lightA: 0.14, dark: $1, darkA: 0.12)
    }
    static let worktreeFrame: [NSColor] = worktreeColors {
      dynA(light: $0, lightA: 0.45, dark: $1, darkA: 0.38)
    }
    static let tabDivider = dynA(light: 0x3a3151, lightA: 0.16, dark: 0xffffff, darkA: 0.14)

    static let selectionFill = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.14,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.14)
    static let hoverFill = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.10,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.10)
    static let smallPillFill = dynA(light: 0x3a3151, lightA: 0.06, dark: 0xffffff, darkA: 0.04)
    static let plainPillFill = dynA(light: 0x3a3151, lightA: 0.08, dark: 0xffffff, darkA: 0.06)
    static let railFill = dynA(light: 0x3a3151, lightA: 0.032, dark: 0x0a080e, darkA: 0.24)

    static let tintWorking = dynA(
      light: StateHue.workingLight, lightA: 0.12, dark: StateHue.workingDark, darkA: 0.12)
    static let tintWaiting = dynA(
      light: StateHue.waitingLight, lightA: 0.12, dark: StateHue.waitingDark, darkA: 0.12)
    static let tintDone = dynA(
      light: StateHue.doneLight, lightA: 0.12, dark: StateHue.doneDark, darkA: 0.12)
    static let tintSuccess = dynA(
      light: OutcomeHue.successLight, lightA: 0.12, dark: OutcomeHue.successDark, darkA: 0.12)
    static let tintRed = dynA(
      light: OutcomeHue.dangerLight, lightA: 0.14, dark: OutcomeHue.dangerDark, darkA: 0.14)
    static let tintConflict = dynA(
      light: OrbePalette.Chrome.yellowLight, lightA: 0.13,
      dark: OrbePalette.Chrome.yellowDark, darkA: 0.14)
    static let conflictBorder = dynA(
      light: OrbePalette.Chrome.yellowLight, lightA: 0.35,
      dark: OrbePalette.Chrome.yellowDark, darkA: 0.40)

    static let scrim = dynA(light: 0x3a3151, lightA: 0.18, dark: 0x0a080e, darkA: 0.35)
    static let scrimStrong = dynA(light: 0x3a3151, lightA: 0.22, dark: 0x0a080e, darkA: 0.40)
    static let scrimHelp = dynA(light: 0x3a3151, lightA: 0.30, dark: 0x0a080e, darkA: 0.55)

    static let surfaceInk = dyn(light: 0x3a3151, dark: 0xffffff)
    static let borderInk = dyn(light: 0x6e5aaa, dark: 0xc7b9eb)
    static let sunkInk = dyn(light: 0x3a3151, dark: 0x0a080e)
    static let inputWash = dynA(light: 0x3a3151, lightA: 0.06, dark: 0x0a080e, darkA: 0.25)
    static let inputBorder = dynA(light: 0x6e5aaa, lightA: 0.16, dark: 0xc7b9eb, darkA: 0.12)
    static let tintAccent = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.12,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.12)

    static let windowPinBorder = dynA(light: 0x6d43d8, lightA: 0.66, dark: 0xb18aff, darkA: 0.68)
    static let windowPinBorderInactive = dynA(
      light: 0x6d43d8, lightA: 0.36, dark: 0xb18aff, darkA: 0.38)
    static let windowPinFlashBorder = dynA(
      light: 0x6d43d8, lightA: 0.92, dark: 0xb18aff, darkA: 0.92)
    static let windowPinAuraRim = dynA(light: 0x6d43d8, lightA: 0.18, dark: 0xb18aff, darkA: 0.22)
    static let windowPinAuraGlow = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.24,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.30)
    static let windowPinAuraGlowInactive = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.13,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.16)

    private static func worktreeColors(_ make: (Int, Int) -> NSColor) -> [NSColor] {
      (0..<WorktreePalette.count).map { make(WorktreePalette.light[$0], WorktreePalette.dark[$0]) }
    }
    private static func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
      NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }
    private static func dyn(light: Int, dark: Int) -> NSColor {
      NSColor(name: nil) { ap in
        ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light)
      }
    }
    private static func dynA(light: Int, lightA: CGFloat, dark: Int, darkA: CGFloat) -> NSColor {
      NSColor(name: nil) { ap in
        ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark, darkA) : rgb(light, lightA)
      }
    }
  }

  enum Typography {
    static let title = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    static let label = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)
    static let labelStrong = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
    static let body = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let code = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let chrome = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let workspaceName = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let codeSmall = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let codeCompact = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    static let bodySmall = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let caption = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    static let captionDigit = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    static let meta = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    static let sectionLabel = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
    static let display = NSFont.systemFont(ofSize: 26, weight: .regular)

    static let paneRow = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
    static let paneSegment = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)

    static let helpTitle = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let helpRow = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let helpSidebarItem = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    static let helpKeyList = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
    static let helpCount = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
    static let helpSection = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
    static let helpCaption = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .regular)
    static let helpKeyFn = NSFont.monospacedSystemFont(ofSize: 7.5, weight: .regular)
    static let helpKeyArrow = NSFont.monospacedSystemFont(ofSize: 6, weight: .regular)

    static let trackingLabel: CGFloat = 1
    static let trackingStatus: CGFloat = 0.3
    static let trackingKey: CGFloat = 1
    static let lineBody: CGFloat = 1.6
    static let lineTerminal: CGFloat = 1.55
  }

  enum Opacity {
    static let dormant: CGFloat = 0.45
    static let disabled: CGFloat = 0.45
    static let pressed: CGFloat = 0.85
  }

  enum Space {
    static let hair: CGFloat = 2
    static let tick: CGFloat = 4
    static let note: CGFloat = 6
    static let step: CGFloat = 8
    static let beat: CGFloat = 12
    static let bar: CGFloat = 16
    static let span: CGFloat = 20
    static let phrase: CGFloat = 24
  }

  enum Radius {
    static let xs: CGFloat = 3
    static let sm: CGFloat = 4
    static let row: CGFloat = 8
    static let md: CGFloat = 10
    static let card: CGFloat = 12
    static let lg: CGFloat = 16
    static let pill: CGFloat = 999
  }

  enum Layout {}

  enum Stroke {
    static let hairline: CGFloat = 1
    static let focusRing: CGFloat = 2
  }

  enum Motion {
    static let instant: Double = 0
    static let quick: Double = 0.12
    static let base: Double = 0.18
    static let slow: Double = 0.24
    static let easing: (p1: CGPoint, p2: CGPoint) = (CGPoint(x: 0.2, y: 0), CGPoint(x: 0, y: 1))

    static let spin: Double = 1.6
    static let float: Double = 2.6
    static let floatOffset: CGFloat = -1
    static let blink: Double = 1.1
    static let eq: Double = 0.5
    static let eqStagger: Double = 0.15
    static let windowPinFlash: Double = 0.58
  }
}

private enum TextHue {
  static let secondaryLight = 0x5f5678
  static let secondaryDark = 0xb8afc4
}

private enum StateHue {
  static let workingLight = 0x1f66c9
  static let workingDark = 0x85adff
  static let waitingLight = 0xb17b00
  static let waitingDark = 0xeec25a
  static let doneLight = 0x279a4d
  static let doneDark = 0x82d894
  static let idleLight = 0x8b82a8
  static let idleDark = 0x8a82b8
}

private enum OutcomeHue {
  static let successLight = 0x1f66c9
  static let successDark = 0x85adff
  static let dangerLight = 0xb4144a
  static let dangerDark = 0xd16969
}
