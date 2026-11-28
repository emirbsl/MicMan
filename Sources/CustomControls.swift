import Cocoa

/// Rounded midnight-navy card container with a subtle 1pt hairline border.
final class SurfaceCardView: NSView {
    var fillColor: NSColor = Theme.bgSurface { didSet { layer?.backgroundColor = fillColor.cgColor } }
    var strokeColor: NSColor = Theme.borderSubtle { didSet { layer?.borderColor = strokeColor.cgColor } }
    var radius: CGFloat = 14 { didSet { layer?.cornerRadius = radius } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        layer?.backgroundColor = fillColor.cgColor
        layer?.borderColor = strokeColor.cgColor
    }
}

/// Compact pill badge (e.g., "Yerel • Çevrimdışı" or status tag).
final class PillBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    var textColor: NSColor = Theme.textSecondary { didSet { label.textColor = textColor } }
    var fillColor: NSColor = Theme.bgPillMuted { didSet { layer?.backgroundColor = fillColor.cgColor } }
    var strokeColor: NSColor = Theme.borderSubtle { didSet { layer?.borderColor = strokeColor.cgColor } }

    init(text: String = "") {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        layer?.backgroundColor = fillColor.cgColor
        layer?.borderColor = strokeColor.cgColor

        label.stringValue = text
        label.font = Theme.badgeFont
        label.textColor = textColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Custom pill button supporting Primary Orange, Secondary Navy, Danger, and Ghost styles.
final class PillButton: NSButton {
    enum Style {
        case primary
        case secondary
        case danger
        case ghost
    }

    var style: Style = .secondary { didSet { needsDisplay = true } }
    var horizontalPadding: CGFloat = 14 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var buttonHeight: CGFloat = 32 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var cornerRadius: CGFloat = 9 { didSet { needsDisplay = true } }
    var symbolName: String? {
        didSet {
            updateSymbolImage()
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var customFont: NSFont = Theme.buttonFont { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    private var isHovered = false
    private var tracking: NSTrackingArea?
    private var symbolImage: NSImage?

    convenience init(title: String, symbol: String? = nil, style: Style, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.style = style
        self.symbolName = symbol
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        updateSymbolImage()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateSymbolImage() {
        guard let symbolName else { symbolImage = nil; return }
        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config)
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        needsDisplay = true
        super.mouseDown(with: event)
        needsDisplay = true
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override var intrinsicContentSize: NSSize {
        let titleSize = title.isEmpty ? .zero : (title as NSString).size(withAttributes: [.font: customFont])
        let iconWidth: CGFloat = symbolImage != nil ? 15 : 0
        let gap: CGFloat = (symbolImage != nil && !title.isEmpty) ? 6 : 0
        let w = ceil(horizontalPadding * 2 + iconWidth + gap + titleSize.width)
        return NSSize(width: max(w, buttonHeight), height: buttonHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let pressed = cell?.isHighlighted == true
        let bg: NSColor
        let border: NSColor
        let fg: NSColor

        switch style {
        case .primary:
            bg = pressed ? Theme.accentOrangePressed : (isHovered ? Theme.accentOrangeHover : Theme.accentOrange)
            border = bg
            fg = NSColor.white
        case .secondary:
            bg = pressed ? Theme.bgSurfaceHover : (isHovered ? Theme.bgSurfaceHover : Theme.bgSurfaceElevated)
            border = isHovered ? Theme.borderControl : Theme.borderSubtle
            fg = Theme.textPrimary
        case .danger:
            bg = pressed ? Theme.dangerBgHover : (isHovered ? Theme.dangerBgHover : Theme.dangerBg)
            border = Theme.dangerBorder
            fg = Theme.dangerText
        case .ghost:
            bg = pressed ? Theme.bgSurfaceHover : (isHovered ? Theme.bgSurfaceElevated : NSColor.clear)
            border = isHovered ? Theme.borderSubtle : NSColor.clear
            fg = isHovered ? Theme.textPrimary : Theme.textSecondary
        }

        let alpha: CGFloat = isEnabled ? 1.0 : 0.40
        bg.withAlphaComponent(bg.alphaComponent * alpha).setFill()
        path.fill()

        if border.alphaComponent > 0 {
            border.withAlphaComponent(border.alphaComponent * alpha).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let tintedFg = fg.withAlphaComponent(fg.alphaComponent * alpha)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: customFont,
            .foregroundColor: tintedFg
        ]
        let titleSize = title.isEmpty ? .zero : (title as NSString).size(withAttributes: attrs)
        let iconSize: CGSize = symbolImage?.size ?? .zero
        let gap: CGFloat = (symbolImage != nil && !title.isEmpty) ? 6 : 0
        let totalWidth = iconSize.width + gap + titleSize.width
        var x = round((bounds.width - totalWidth) / 2)

        if let symbolImage {
            let tinted = NSImage(size: symbolImage.size, flipped: false) { drawRect in
                symbolImage.draw(in: drawRect)
                tintedFg.set()
                drawRect.fill(using: .sourceAtop)
                return true
            }
            let iy = round((bounds.height - iconSize.height) / 2)
            tinted.draw(in: NSRect(x: x, y: iy, width: iconSize.width, height: iconSize.height))
            x += iconSize.width + gap
        }

        if !title.isEmpty {
            let ty = round((bounds.height - titleSize.height) / 2) - 0.5
            (title as NSString).draw(at: NSPoint(x: x, y: ty), withAttributes: attrs)
        }
    }
}

/// 38pt circular orange Play/Pause transport button.
final class CirclePlayButton: NSButton {
    var isPlayingState: Bool = false {
        didSet { needsDisplay = true }
    }

    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 38) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        let pressed = cell?.isHighlighted == true
        let fill: NSColor
        if !isEnabled {
            fill = Theme.bgSurfaceElevated
        } else if pressed {
            fill = Theme.accentOrangePressed
        } else if isHovered {
            fill = Theme.accentOrangeHover
        } else {
            fill = Theme.accentOrange
        }
        fill.setFill()
        circle.fill()

        let symbolName = isPlayingState ? "pause.fill" : "play.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .bold)
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: isPlayingState ? "Duraklat" : "Oynat")?.withSymbolConfiguration(config) {
            let fg = isEnabled ? NSColor.white : Theme.textMuted
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                fg.set()
                r.fill(using: .sourceAtop)
                return true
            }
            let offsetX: CGFloat = isPlayingState ? 0 : 1.0
            let pt = NSPoint(
                x: round((bounds.width - img.size.width) / 2) + offsetX,
                y: round((bounds.height - img.size.height) / 2)
            )
            tinted.draw(at: pt, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
    }
}

/// Interactive waveform scrubber showing played bars in orange and unplayed bars in slate navy,
/// plus rolling live orange amplitude bars during recording.
final class WaveformScrubberView: NSControl {
    var duration: Double = 0 { didSet { needsDisplay = true } }
    var currentTime: Double = 0 { didSet { needsDisplay = true } }
    var peaks: [Float] = [] { didSet { needsDisplay = true } }
    var isRecordingMode: Bool = false { didSet { needsDisplay = true } }

    var onScrubChanged: ((Double) -> Void)?
    var onScrubEnded: ((Double) -> Void)?

    private var liveLevels: [Float] = []
    private let maxLiveSamples = 180
    private var isDragging = false
    private var hoverX: CGFloat?
    private var tracking: NSTrackingArea?

    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 44) }

    func resetLiveLevels() {
        liveLevels.removeAll(keepingCapacity: true)
        needsDisplay = true
    }

    func appendLiveLevel(_ level: Float) {
        let clamped = max(0.06, min(1.0, level))
        liveLevels.append(clamped)
        if liveLevels.count > maxLiveSamples {
            liveLevels.removeFirst(liveLevels.count - maxLiveSamples)
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        hoverX = convert(event.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverX = nil
        needsDisplay = true
    }

    override func resetCursorRects() {
        if !isRecordingMode && isEnabled && duration > 0 {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private func timeForEvent(_ event: NSEvent) -> Double {
        guard duration > 0 else { return 0 }
        let pt = convert(event.locationInWindow, from: nil)
        let pad: CGFloat = 6
        let usable = max(1, bounds.width - pad * 2)
        let ratio = max(0, min(1, (pt.x - pad) / usable))
        return Double(ratio) * duration
    }

    override func mouseDown(with event: NSEvent) {
        guard !isRecordingMode, isEnabled, duration > 0 else { return }
        isDragging = true
        let t = timeForEvent(event)
        currentTime = t
        onScrubChanged?(t)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, !isRecordingMode, isEnabled, duration > 0 else { return }
        let t = timeForEvent(event)
        currentTime = t
        hoverX = convert(event.locationInWindow, from: nil).x
        onScrubChanged?(t)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        let t = timeForEvent(event)
        currentTime = t
        onScrubEnded?(t)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pad: CGFloat = 6
        let usableW = max(12, bounds.width - pad * 2)
        let barW: CGFloat = 2.6
        let gap: CGFloat = 2.0
        let step = barW + gap
        let slotCount = max(12, Int(floor((usableW + gap) / step)))
        let totalSpan = CGFloat(slotCount) * barW + CGFloat(slotCount - 1) * gap
        let x0 = pad + max(0, (usableW - totalSpan) / 2)
        let maxBarH = max(10, bounds.height - 8)
        let minBarH: CGFloat = 4
        let midY = bounds.midY

        if isRecordingMode {
            let visibleCount = min(slotCount, liveLevels.count)
            let startOffset = slotCount - visibleCount
            for slot in 0..<slotCount {
                let x = x0 + CGFloat(slot) * step
                let amplitude: CGFloat
                let color: NSColor
                if slot < startOffset {
                    amplitude = 0.08
                    color = Theme.waveformUnplayed.withAlphaComponent(0.55)
                } else {
                    let level = liveLevels[liveLevels.count - visibleCount + (slot - startOffset)]
                    amplitude = CGFloat(level)
                    let recency = CGFloat(slot - startOffset) / CGFloat(max(1, visibleCount - 1))
                    color = recency > 0.88
                        ? Theme.activeWordText
                        : Theme.accentOrange.withAlphaComponent(0.45 + 0.55 * recency)
                }
                let h = max(minBarH, maxBarH * amplitude)
                let rect = NSRect(x: x, y: midY - h / 2, width: barW, height: h)
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: barW / 2, yRadius: barW / 2).fill()
            }
            return
        }

        let ratio: CGFloat = duration > 0 ? CGFloat(max(0, min(1, currentTime / duration))) : 0
        let playheadX = x0 + totalSpan * ratio

        for slot in 0..<slotCount {
            let x = x0 + CGFloat(slot) * step
            let barCenterX = x + barW / 2
            let amplitude: CGFloat
            if peaks.isEmpty {
                amplitude = 0.14
            } else {
                let start = (slot * peaks.count) / slotCount
                let end = max(start + 1, ((slot + 1) * peaks.count) / slotCount)
                var bucketPeak: Float = 0
                for j in start..<min(peaks.count, end) where peaks[j] > bucketPeak {
                    bucketPeak = peaks[j]
                }
                amplitude = CGFloat(max(0.06, min(1.0, bucketPeak)))
            }

            let h = max(minBarH, maxBarH * amplitude)
            let rect = NSRect(x: x, y: midY - h / 2, width: barW, height: h)

            let color: NSColor
            if duration <= 0 {
                color = Theme.waveformUnplayed.withAlphaComponent(0.6)
            } else if barCenterX <= playheadX {
                let nearHead = (playheadX - barCenterX) < 10
                color = nearHead ? Theme.activeWordText : Theme.accentOrange
            } else if let hoverX, isEnabled, barCenterX <= hoverX {
                color = Theme.waveformHover
            } else {
                color = Theme.waveformUnplayed
            }

            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: barW / 2, yRadius: barW / 2).fill()
        }

        if duration > 0 && isEnabled {
            let headW: CGFloat = isDragging ? 2.5 : 2.0
            let headRect = NSRect(x: playheadX - headW / 2, y: 2, width: headW, height: bounds.height - 4)
            Theme.activeWordText.setFill()
            NSBezierPath(roundedRect: headRect, xRadius: headW / 2, yRadius: headW / 2).fill()
        }
    }
}

/// Slim 4pt orange progress bar supporting determinate and indeterminate animation.
final class OrangeProgressBar: NSView {
    var progress: Double = 0 {
        didSet { needsDisplay = true }
    }
    var isIndeterminate: Bool = false {
        didSet { updateAnimation() }
    }

    private var phase: CGFloat = 0
    private var animTimer: Timer?

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 4) }

    private func updateAnimation() {
        animTimer?.invalidate()
        animTimer = nil
        if isIndeterminate {
            animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.phase += 0.025
                if self.phase > 1.35 { self.phase = -0.35 }
                self.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    deinit { animTimer?.invalidate() }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        Theme.borderSubtle.setFill()
        track.fill()

        if isIndeterminate {
            let segWidth = max(48, bounds.width * 0.28)
            let x = phase * bounds.width
            let segRect = NSRect(x: x, y: 0, width: segWidth, height: bounds.height).intersection(bounds)
            if !segRect.isEmpty {
                Theme.accentOrange.setFill()
                NSBezierPath(roundedRect: segRect, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
            }
        } else {
            let clamped = CGFloat(max(0, min(1, progress)))
            if clamped > 0 {
                let fillRect = NSRect(x: 0, y: 0, width: bounds.width * clamped, height: bounds.height)
                Theme.accentOrange.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
            }
        }
    }
}

/// Root container supporting drag-and-drop for M4A, MP3, and WAV files.
final class DropTargetView: NSView {
    var onDropFile: ((URL) -> Void)?
    private var isDragActive = false {
        didSet { needsDisplay = true }
    }

    private let allowedExtensions: Set<String> = ["m4a", "mp3", "wav"]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.bgCanvas.cgColor
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func validAudioURL(from info: NSDraggingInfo) -> URL? {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        return urls.first { allowedExtensions.contains($0.pathExtension.lowercased()) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if validAudioURL(from: sender) != nil {
            isDragActive = true
            return .copy
        }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragActive = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragActive = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragActive = false
        guard let url = validAudioURL(from: sender) else { return false }
        onDropFile?(url)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.bgCanvas.setFill()
        dirtyRect.fill()

        if isDragActive {
            let inset = bounds.insetBy(dx: 10, dy: 10)
            let path = NSBezierPath(roundedRect: inset, xRadius: 16, yRadius: 16)
            path.lineWidth = 2
            path.setLineDash([7, 5], count: 2, phase: 0)
            Theme.accentOrangeSoft.setFill()
            path.fill()
            Theme.borderFocus.setStroke()
            path.stroke()
        }
    }
}

/// Explicit TextKit 1 NSTextView supporting full vertical scrolling, hover highlight, and click-to-seek.
final class SyncedTextView: NSTextView {
    var isNavigateMode: Bool = true {
        didSet {
            if !isNavigateMode { clearHoverHighlight() }
            window?.invalidateCursorRects(for: self)
        }
    }
    var onSeekClick: ((Int) -> Void)?
    var wordRangeAtCharacterIndex: ((Int) -> NSRange?)?
    var onUserScroll: (() -> Void)?

    private var hoveredRange: NSRange?
    private var hoverTrackingArea: NSTrackingArea?

    static func makeScrollableEditor() -> (NSScrollView, SyncedTextView) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        storage.addLayoutManager(layoutManager)

        let container = NSTextContainer(size: NSSize(width: 800, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        layoutManager.addTextContainer(container)

        let textView = SyncedTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 400), textContainer: container)
        textView.isRichText = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = Theme.textPrimary
        textView.font = Theme.bodyFont
        textView.insertionPointColor = Theme.accentOrange
        textView.selectedTextAttributes = [
            .backgroundColor: Theme.selectionBg,
            .foregroundColor: Theme.textPrimary
        ]
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.allowsUndo = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6.5
        paragraph.paragraphSpacing = 6
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: Theme.bodyFont,
            .foregroundColor: Theme.textPrimary,
            .paragraphStyle: paragraph
        ]

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView

        return (scroll, textView)
    }

    func refreshDocumentSize() {
        guard let layoutManager, let textContainer else { return }
        let savedOrigin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        let contentWidth = enclosingScrollView?.contentSize.width ?? bounds.width
        if contentWidth > 40 {
            if abs(frame.width - contentWidth) > 0.5 {
                setFrameSize(NSSize(width: contentWidth, height: frame.height))
            }
            textContainer.containerSize = NSSize(width: contentWidth - textContainerInset.width * 2, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let minH = enclosingScrollView?.contentSize.height ?? 200
        let targetH = max(minH, ceil(used.height + textContainerInset.height * 2 + 24))
        let targetW = max(contentWidth, bounds.width)
        if abs(frame.width - targetW) > 0.5 || abs(frame.height - targetH) > 0.5 {
            setFrameSize(NSSize(width: targetW, height: targetH))
        }
        if let scroll = enclosingScrollView {
            let maxY = max(0, targetH - scroll.contentSize.height)
            let clampedY = max(0, min(maxY, savedOrigin.y))
            if abs(scroll.contentView.bounds.origin.y - clampedY) > 0.5 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        super.scrollWheel(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isNavigateMode else {
            clearHoverHighlight()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let charIdx = characterIndexForInsertion(at: pt)
        if let range = wordRangeAtCharacterIndex?(charIdx) {
            if hoveredRange != range {
                clearHoverHighlight()
                if let layoutManager {
                    let len = (string as NSString).length
                    let safe = NSIntersectionRange(range, NSRange(location: 0, length: len))
                    if safe.length > 0 {
                        layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.hoverWordBg, forCharacterRange: safe)
                        hoveredRange = safe
                    }
                }
            }
            NSCursor.pointingHand.set()
        } else {
            clearHoverHighlight()
            NSCursor.iBeam.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHoverHighlight()
    }

    func clearHoverHighlight() {
        guard let hoveredRange, let layoutManager else {
            self.hoveredRange = nil
            return
        }
        let len = (string as NSString).length
        let safe = NSIntersectionRange(hoveredRange, NSRange(location: 0, length: len))
        if safe.length > 0 {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: safe)
        }
        self.hoveredRange = nil
    }

    override func mouseDown(with event: NSEvent) {
        let downPoint = convert(event.locationInWindow, from: nil)
        let cmdPressed = event.modifierFlags.contains(.command)
        super.mouseDown(with: event)

        let upPoint = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? downPoint
        let distance = hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y)
        if distance < 5, selectedRange().length == 0, (isNavigateMode || cmdPressed) {
            let rawIdx = characterIndexForInsertion(at: downPoint)
            let len = (string as NSString).length
            let charIdx = max(0, min(len, rawIdx))
            onSeekClick?(charIdx)
        }
    }
}

/// Flipped container so vertical stacks inside NSScrollView anchor cleanly at the top.
final class FlippedStackContainer: NSView {
    override var isFlipped: Bool { true }
}

/// Compact static waveform preview drawn inside each sidebar recording card.
final class MiniWaveformView: NSView {
    var peaks: [Float] = [] { didSet { needsDisplay = true } }
    var isSelected: Bool = false { didSet { needsDisplay = true } }
    var isHovered: Bool = false { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }

    override func draw(_ dirtyRect: NSRect) {
        let usableW = max(12, bounds.width)
        let barW: CGFloat = 1.8
        let gap: CGFloat = 1.6
        let step = barW + gap
        let slotCount = max(14, Int(floor((usableW + gap) / step)))
        let totalSpan = CGFloat(slotCount) * barW + CGFloat(slotCount - 1) * gap
        let x0 = max(0, (usableW - totalSpan) / 2)
        let maxBarH = max(6, bounds.height - 2)
        let minBarH: CGFloat = 2.5
        let midY = bounds.midY

        for slot in 0..<slotCount {
            let x = x0 + CGFloat(slot) * step
            let amp: CGFloat
            if peaks.isEmpty {
                amp = 0.18
            } else {
                let start = (slot * peaks.count) / slotCount
                let end = max(start + 1, ((slot + 1) * peaks.count) / slotCount)
                var bucketPeak: Float = 0
                for j in start..<min(peaks.count, end) where peaks[j] > bucketPeak {
                    bucketPeak = peaks[j]
                }
                amp = CGFloat(max(0.08, min(1.0, bucketPeak)))
            }
            let h = max(minBarH, maxBarH * amp)
            let rect = NSRect(x: x, y: midY - h / 2, width: barW, height: h)

            let color: NSColor
            if peaks.isEmpty {
                color = Theme.waveformUnplayed.withAlphaComponent(0.55)
            } else if isSelected {
                color = (amp > 0.72) ? Theme.activeWordText : Theme.accentOrange
            } else if isHovered {
                color = Theme.waveformHover
            } else {
                color = Theme.waveformUnplayed
            }
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
    }
}

/// Sidebar recording item card: title on top, mini waveform in the middle, date/words + duration at the bottom.
final class RecordingCardView: NSView {
    let itemID: UUID
    var isSelected: Bool = false { didSet { updateAppearance() } }

    var onSelect: ((UUID) -> Void)?
    var onRename: ((UUID) -> Void)?
    var onRevealInFinder: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private let accentStrip = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let originIcon = NSImageView()
    private let miniWaveform = MiniWaveformView()
    private let metaLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")

    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(item: RecordingItem, isSelected: Bool, dateText: String, durationText: String) {
        self.itemID = item.id
        self.isSelected = isSelected
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        accentStrip.wantsLayer = true
        accentStrip.layer?.cornerRadius = 1.5
        accentStrip.layer?.backgroundColor = Theme.accentOrange.cgColor
        accentStrip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accentStrip)

        titleLabel.stringValue = item.title
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        let iconCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        originIcon.image = NSImage(systemSymbolName: item.origin.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(iconCfg)
        originIcon.contentTintColor = Theme.textSecondary
        originIcon.translatesAutoresizingMaskIntoConstraints = false
        originIcon.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(originIcon)

        miniWaveform.peaks = item.miniPeaks
        miniWaveform.translatesAutoresizingMaskIntoConstraints = false
        addSubview(miniWaveform)

        let wordText = item.wordCount > 0 ? " • \(item.wordCount) klm" : ""
        metaLabel.stringValue = dateText + wordText
        metaLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        metaLabel.textColor = Theme.textMuted
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(metaLabel)

        durationLabel.stringValue = durationText
        durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(durationLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 78),

            accentStrip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            accentStrip.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            accentStrip.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            accentStrip.widthAnchor.constraint(equalToConstant: 3),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: originIcon.leadingAnchor, constant: -6),

            originIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            originIcon.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            originIcon.widthAnchor.constraint(equalToConstant: 13),
            originIcon.heightAnchor.constraint(equalToConstant: 13),

            miniWaveform.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            miniWaveform.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            miniWaveform.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            miniWaveform.heightAnchor.constraint(equalToConstant: 20),

            metaLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            metaLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            durationLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateContent(item: RecordingItem, dateText: String, durationText: String) {
        titleLabel.stringValue = item.title
        miniWaveform.peaks = item.miniPeaks
        let wordText = item.wordCount > 0 ? " • \(item.wordCount) klm" : ""
        metaLabel.stringValue = dateText + wordText
        durationLabel.stringValue = durationText
    }

    private func updateAppearance() {
        accentStrip.isHidden = !isSelected
        miniWaveform.isSelected = isSelected
        miniWaveform.isHovered = isHovered
        durationLabel.textColor = isSelected ? Theme.activeWordText : Theme.textSecondary
        originIcon.contentTintColor = isSelected ? Theme.accentOrange : Theme.textSecondary

        if isSelected {
            layer?.backgroundColor = NSColor(srgbRed: 0.086, green: 0.153, blue: 0.259, alpha: 1).cgColor
            layer?.borderColor = Theme.borderFocus.cgColor
        } else if isHovered {
            layer?.backgroundColor = Theme.bgSurfaceElevated.cgColor
            layer?.borderColor = Theme.borderControl.cgColor
        } else {
            layer?.backgroundColor = Theme.bgHeader.cgColor
            layer?.borderColor = Theme.borderSubtle.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        if event.type == .leftMouseDown {
            onSelect?(itemID)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let renameItem = NSMenuItem(title: "Yeniden Adlandır…", action: #selector(triggerRename), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        let finderItem = NSMenuItem(title: "Finder’da Göster", action: #selector(triggerReveal), keyEquivalent: "")
        finderItem.target = self
        menu.addItem(finderItem)

        menu.addItem(NSMenuItem.separator())

        let deleteItem = NSMenuItem(title: "Kaydı Sil", action: #selector(triggerDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func triggerRename() { onRename?(itemID) }
    @objc private func triggerReveal() { onRevealInFinder?(itemID) }
    @objc private func triggerDelete() { onDelete?(itemID) }
}
