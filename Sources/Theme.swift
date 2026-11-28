import Cocoa

/// Centralized Deep Midnight Navy & Warm Orange color and typography tokens.
enum Theme {
    private static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    // Backgrounds & Surfaces (Deep Midnight Navy)
    static let bgCanvas = hex(0x0A1220)
    static let bgHeader = hex(0x0D1729)
    static let bgSurface = hex(0x111D30)
    static let bgSurfaceElevated = hex(0x172740)
    static let bgSurfaceHover = hex(0x1E3252)
    static let bgPillMuted = hex(0x132238)

    // Borders & Waveform
    static let borderSubtle = hex(0x1E3250)
    static let borderControl = hex(0x273F63)
    static let borderFocus = hex(0xF97316, alpha: 0.65)
    static let waveformUnplayed = hex(0x243B5E)
    static let waveformHover = hex(0x37588A)

    // Typography
    static let textPrimary = hex(0xEDF2FA)
    static let textSecondary = hex(0x8BA2C2)
    static let textMuted = hex(0x5A7191)

    // Speaker & Timestamp Styling
    static let speakerSelf = hex(0x60A5FA)
    static let speakerOther = hex(0xFB923C)
    static let timestampText = hex(0x6E87AA)

    // Orange Accents
    static let accentOrange = hex(0xF97316)
    static let accentOrangeHover = hex(0xFB8532)
    static let accentOrangePressed = hex(0xDF620D)
    static let accentOrangeSoft = hex(0xF97316, alpha: 0.16)

    // Live Transcript Sync Highlights & Search
    static let activeWordText = hex(0xFFA94D)
    static let activeWordBg = hex(0xF97316, alpha: 0.28)
    static let activeSegmentBg = hex(0xF97316, alpha: 0.10)
    static let hoverWordBg = hex(0xF97316, alpha: 0.14)
    static let searchMatchBg = hex(0x38BDF8, alpha: 0.28)
    static let selectionBg = hex(0xF97316, alpha: 0.30)

    // Status Colors
    static let dangerText = hex(0xFCA5A5)
    static let dangerBg = hex(0xEF4444, alpha: 0.16)
    static let dangerBgHover = hex(0xEF4444, alpha: 0.26)
    static let dangerBorder = hex(0xEF4444, alpha: 0.42)
    static let successText = hex(0x6EE7B7)
    static let successBg = hex(0x10B981, alpha: 0.15)
    static let successBorder = hex(0x10B981, alpha: 0.35)

    // Fonts
    static let titleFont = NSFont.systemFont(ofSize: 19, weight: .bold)
    static let badgeFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let cardTitleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: 16.0, weight: .regular)
    static let speakerHeaderFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let metaFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let smallMetaFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    static let monoTimeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    static let buttonFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
}
