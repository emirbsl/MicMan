import Cocoa
import AVFoundation
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, NSSearchFieldDelegate {
    var window: NSWindow!
    private var dropRoot: DropTargetView!

    // Containers & Responsive Layout Constraints
    private var bodyContainer: NSView!
    private var leftContainer: NSView!
    private var leftToSidebarConstraint: NSLayoutConstraint!
    private var leftToEdgeConstraint: NSLayoutConstraint!

    // Header Controls
    private var sourcePickerButton: PillButton!
    private var recordButton: PillButton!
    private var chooseButton: PillButton!
    private var primaryActionButton: PillButton!
    private var sidebarToggleButton: PillButton!

    // Left Column: Top Audio Player Card
    private var playerCard: SurfaceCardView!
    private var emptyPlayerLabel: NSTextField!
    private var loadedPlayerStack: NSStackView!
    private var fileNameLabel: NSTextField!
    private var statusBadge: PillBadgeView!
    private var progressRow: NSStackView!
    private var progressBar: OrangeProgressBar!
    private var progressLabel: NSTextField!
    private var elapsedLabel: NSTextField!

    // Audio Transport Controls
    private var playButton: CirclePlayButton!
    private var scrubber: WaveformScrubberView!
    private var timeLabel: NSTextField!
    private var rateButton: PillButton!

    // Left Column: Transcript Card Toolbar & Editor
    private var editorCard: SurfaceCardView!
    private var editToggleButton: PillButton!
    private var resumeFollowButton: PillButton!
    private var searchField: NSSearchField!
    private var searchCountLabel: NSTextField!
    private var searchPrevButton: PillButton!
    private var searchNextButton: PillButton!
    private var scrollView: NSScrollView!
    private var textView: SyncedTextView!
    private var placeholderLabel: NSTextField!
    private var footerHintLabel: NSTextField!
    private var copyButton: PillButton!
    private var saveButton: PillButton!

    // Right Column: Recording Library Sidebar
    private var sidebarCard: SurfaceCardView!
    private var sidebarCountLabel: NSTextField!
    private var openLibraryButton: PillButton!
    private var sidebarScrollView: NSScrollView!
    private var sidebarDocView: FlippedStackContainer!
    private var sidebarStack: NSStackView!
    private var sidebarEmptyLabel: NSTextField!
    private var cardViewsByID: [UUID: RecordingCardView] = [:]
    private var isSidebarVisible = true

    // Library & Session State
    private let library = LibraryStore()
    private var items: [RecordingItem] = []
    private var selectedItemID: UUID?
    private var source: URL?
    private var micTrackURL: URL?
    private var sysTrackURL: URL?
    private var document: TranscriptDocument = .empty
    private var control: TaskControl?
    private var startedAt: Date?
    private var elapsedTimer: Timer?
    private var isBusy = false
    private var isQuitting = false
    private var isProgrammaticTextUpdate = false
    private var isNavigateMode = true
    private var isAutoScrollPaused = false
    private var hasTransientErrorBadge = false

    // Event Monitors & Observers
    private var keyMonitor: Any?
    private var liveScrollObserver: NSObjectProtocol?

    // Search State
    private var searchMatches: [NSRange] = []
    private var currentSearchIndex: Int = -1

    // Live Recording State
    private let captureManager = AudioCaptureManager()
    private var captureSource: CaptureSource = .microphone
    private var isRecording = false
    private var isTransitioningRecording = false
    private var recordingStartedAt: Date?
    private var recordingClockTimer: Timer?
    private var latestMicMeter: Float = 0
    private var latestSysMeter: Float = 0
    private var lastMicActiveAt: Date = .distantPast
    private var lastSysActiveAt: Date = .distantPast

    // Audio Player & Waveform State
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var audioDuration: Double = 0
    private var waveformGeneration = 0
    private var isPlaying = false
    private var isScrubbing = false
    private let playbackRates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private var rateIndex = 1

    // Highlight Tracking
    private var highlightedSegmentRange: NSRange?
    private var highlightedWordRange: NSRange?
    private var lastHighlightedSegmentIdx: Int?
    private var lastHighlightedWordIdx: Int?

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        setupMenu()
        setupWindow()
        setupKeyMonitor()
        setupCaptureCallbacks()
        loadInitialLibrary()
        refreshUI()

        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            self?.textView.refreshDocumentSize()
            self?.scrubber.needsDisplay = true
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let liveScrollObserver {
            NotificationCenter.default.removeObserver(liveScrollObserver)
            self.liveScrollObserver = nil
        }
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window.isKeyWindow, !self.isBusy, !self.isRecording, self.player != nil else {
                return event
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty else { return event }

            let responder = self.window.firstResponder
            let editingText = (!self.isNavigateMode && responder === self.textView)
            let editingSearch = (responder === self.searchField || (self.searchField.currentEditor() != nil && responder === self.searchField.currentEditor()))
            guard !editingText && !editingSearch else { return event }

            switch event.keyCode {
            case 123: // Left Arrow -> -5s
                self.skipBackward()
                return nil
            case 124: // Right Arrow -> +5s
                self.skipForward()
                return nil
            case 49: // Space -> Play/Pause
                self.togglePlayPause()
                return nil
            default:
                return event
            }
        }
    }

    private func setupCaptureCallbacks() {
        captureManager.onLevels = { [weak self] micLevel, sysLevel in
            guard let self, self.isRecording else { return }
            self.latestMicMeter = micLevel
            self.latestSysMeter = sysLevel
            if micLevel > 0.085 { self.lastMicActiveAt = Date() }
            if sysLevel > 0.085 { self.lastSysActiveAt = Date() }
            let combined: Float
            switch self.captureSource {
            case .microphone: combined = micLevel
            case .systemAudio: combined = sysLevel
            case .meetingBoth: combined = max(micLevel, sysLevel)
            }
            self.scrubber.appendLiveLevel(combined)
        }
        captureManager.onUnexpectedError = { [weak self] error in
            guard let self, self.isRecording else { return }
            self.stopRecording(autoTranscribe: false)
            self.showCaptureError(error)
        }
    }

    // MARK: - Menu Setup

    private func setupMenu() {
        let menu = NSMenu()

        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Mic Man’den Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        menu.addItem(fileItem)
        let fileMenu = NSMenu(title: "Dosya")
        fileMenu.addItem(withTitle: "Kaydı Başlat / Durdur", action: #selector(toggleRecording), keyEquivalent: "r")
        fileMenu.addItem(withTitle: "Ses Dosyası Seç…", action: #selector(chooseAudio), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Deşifre Et", action: #selector(handlePrimaryAction), keyEquivalent: "\r")
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "TXT Olarak Kaydet…", action: #selector(saveTXT), keyEquivalent: "s")
        fileItem.submenu = fileMenu

        let playItem = NSMenuItem()
        menu.addItem(playItem)
        let playMenu = NSMenu(title: "Oynatma")
        let toggleItem = NSMenuItem(title: "Oynat / Duraklat", action: #selector(togglePlayPause), keyEquivalent: " ")
        toggleItem.keyEquivalentModifierMask = []
        playMenu.addItem(toggleItem)
        let backItem = NSMenuItem(title: "5 Saniye Geri", action: #selector(skipBackward), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        backItem.keyEquivalentModifierMask = []
        playMenu.addItem(backItem)
        let fwdItem = NSMenuItem(title: "5 Saniye İleri", action: #selector(skipForward), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        fwdItem.keyEquivalentModifierMask = []
        playMenu.addItem(fwdItem)
        playItem.submenu = playMenu

        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: "Düzen")
        for (title, action, key) in [
            ("Geri Al", Selector(("undo:")), "z"),
            ("Yinele", Selector(("redo:")), "Z"),
            ("Kes", #selector(NSText.cut(_:)), "x"),
            ("Kopyala", #selector(NSText.copy(_:)), "c"),
            ("Yapıştır", #selector(NSText.paste(_:)), "v"),
            ("Tümünü Seç", #selector(NSText.selectAll(_:)), "a")
        ] {
            editMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Metinde Ara…", action: #selector(focusSearchField), keyEquivalent: "f")
        let copyAllItem = NSMenuItem(title: "Tüm Metni Kopyala", action: #selector(copyAll), keyEquivalent: "C")
        copyAllItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(copyAllItem)
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        menu.addItem(viewItem)
        let viewMenu = NSMenu(title: "Görünüm")
        viewMenu.addItem(withTitle: "Kayıt Panelini Göster / Gizle", action: #selector(toggleSidebar), keyEquivalent: "\\")
        viewItem.submenu = viewMenu

        NSApp.mainMenu = menu
    }

    // MARK: - Window & Layout

    private func setupWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mic Man"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.bgCanvas
        window.minSize = NSSize(width: 880, height: 560)
        window.delegate = self

        dropRoot = DropTargetView(frame: window.contentView!.bounds)
        dropRoot.autoresizingMask = [.width, .height]
        dropRoot.onDropFile = { [weak self] url in
            guard let self, !self.isBusy, !self.isRecording else { return }
            self.importAudioFile(url)
        }
        window.contentView = dropRoot

        // 1. Streamlined Header Bar (direct Auto Layout)
        let headerBar = NSView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        dropRoot.addSubview(headerBar)

        let titleLabel = NSTextField(labelWithString: "Mic Man")
        titleLabel.font = Theme.titleFont
        titleLabel.textColor = Theme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(titleLabel)

        sourcePickerButton = PillButton(
            title: "\(captureSource.shortTitle) ▾",
            symbol: captureSource.symbolName,
            style: .secondary,
            target: self,
            action: #selector(showCaptureSourceMenu)
        )
        sourcePickerButton.horizontalPadding = 11
        sourcePickerButton.toolTip = "Kayıt kaynağını seçin (Mikrofon, Sistem Sesi veya Toplantı)"

        recordButton = PillButton(
            title: "Kayıt",
            symbol: "record.circle",
            style: .secondary,
            target: self,
            action: #selector(toggleRecording)
        )
        recordButton.horizontalPadding = 12
        recordButton.keyEquivalent = "r"
        recordButton.toolTip = "Canlı ses kaydı başlat / durdur (⌘R)"

        chooseButton = PillButton(
            title: "Ses Seç…",
            symbol: "waveform.badge.plus",
            style: .secondary,
            target: self,
            action: #selector(chooseAudio)
        )
        chooseButton.horizontalPadding = 12
        chooseButton.keyEquivalent = "o"

        primaryActionButton = PillButton(
            title: "Deşifre Et",
            symbol: "sparkles",
            style: .primary,
            target: self,
            action: #selector(handlePrimaryAction)
        )
        primaryActionButton.keyEquivalent = "\r"

        sidebarToggleButton = PillButton(
            title: "",
            symbol: "sidebar.right",
            style: .ghost,
            target: self,
            action: #selector(toggleSidebar)
        )
        sidebarToggleButton.horizontalPadding = 8
        sidebarToggleButton.buttonHeight = 32
        sidebarToggleButton.toolTip = "Kayıt panelini göster / gizle (⌘\\)"

        for b in [sourcePickerButton!, recordButton!, chooseButton!, primaryActionButton!, sidebarToggleButton!] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            headerBar.addSubview(b)
        }

        // 2. Two-Column Responsive Body Container
        bodyContainer = NSView()
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        dropRoot.addSubview(bodyContainer)

        leftContainer = NSView()
        leftContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(leftContainer)

        setupPlayerCard(inside: leftContainer)
        setupEditorCard(inside: leftContainer)
        setupFooterRow(inside: leftContainer)
        setupSidebarCard(inside: bodyContainer)

        leftToSidebarConstraint = leftContainer.trailingAnchor.constraint(equalTo: sidebarCard.leadingAnchor, constant: -14)
        leftToEdgeConstraint = leftContainer.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor)
        leftToSidebarConstraint.isActive = true
        leftToEdgeConstraint.isActive = false

        NSLayoutConstraint.activate([
            headerBar.leadingAnchor.constraint(equalTo: dropRoot.leadingAnchor, constant: 24),
            headerBar.trailingAnchor.constraint(equalTo: dropRoot.trailingAnchor, constant: -24),
            headerBar.topAnchor.constraint(equalTo: dropRoot.topAnchor, constant: 38),
            headerBar.heightAnchor.constraint(equalToConstant: 34),

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            sidebarToggleButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            sidebarToggleButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            primaryActionButton.trailingAnchor.constraint(equalTo: sidebarToggleButton.leadingAnchor, constant: -8),
            primaryActionButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            chooseButton.trailingAnchor.constraint(equalTo: primaryActionButton.leadingAnchor, constant: -8),
            chooseButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            recordButton.trailingAnchor.constraint(equalTo: chooseButton.leadingAnchor, constant: -8),
            recordButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            sourcePickerButton.trailingAnchor.constraint(equalTo: recordButton.leadingAnchor, constant: -8),
            sourcePickerButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            bodyContainer.leadingAnchor.constraint(equalTo: dropRoot.leadingAnchor, constant: 24),
            bodyContainer.trailingAnchor.constraint(equalTo: dropRoot.trailingAnchor, constant: -24),
            bodyContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 14),
            bodyContainer.bottomAnchor.constraint(equalTo: dropRoot.bottomAnchor, constant: -18),

            leftContainer.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            leftContainer.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            leftContainer.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

            sidebarCard.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            sidebarCard.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            sidebarCard.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            sidebarCard.widthAnchor.constraint(equalToConstant: 264)
        ])
    }

    private func setupPlayerCard(inside container: NSView) {
        playerCard = SurfaceCardView()
        playerCard.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(playerCard)

        let playerInner = NSStackView()
        playerInner.orientation = .vertical
        playerInner.alignment = .leading
        playerInner.distribution = .fill
        playerInner.spacing = 10
        playerInner.translatesAutoresizingMaskIntoConstraints = false
        playerCard.addSubview(playerInner)

        emptyPlayerLabel = NSTextField(labelWithString: "Ses dosyası sürükleyin, “Ses Seç…”e tıklayın ya da “Kayıt” ile doğrudan ses alın")
        emptyPlayerLabel.font = Theme.metaFont
        emptyPlayerLabel.textColor = Theme.textSecondary
        emptyPlayerLabel.alignment = .center
        emptyPlayerLabel.lineBreakMode = .byTruncatingMiddle
        let clickGesture = NSClickGestureRecognizer(target: self, action: #selector(chooseAudioFromEmptyCard))
        emptyPlayerLabel.addGestureRecognizer(clickGesture)
        playerInner.addArrangedSubview(emptyPlayerLabel)
        emptyPlayerLabel.widthAnchor.constraint(equalTo: playerInner.widthAnchor).isActive = true

        loadedPlayerStack = NSStackView()
        loadedPlayerStack.orientation = .vertical
        loadedPlayerStack.alignment = .leading
        loadedPlayerStack.distribution = .fill
        loadedPlayerStack.spacing = 10
        playerInner.addArrangedSubview(loadedPlayerStack)
        loadedPlayerStack.widthAnchor.constraint(equalTo: playerInner.widthAnchor).isActive = true

        // Meta row (direct Auto Layout so fileNameLabel stretches cleanly)
        let fileMetaRow = NSView()
        fileMetaRow.translatesAutoresizingMaskIntoConstraints = false

        fileNameLabel = NSTextField(labelWithString: "")
        fileNameLabel.font = Theme.cardTitleFont
        fileNameLabel.textColor = Theme.textPrimary
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.translatesAutoresizingMaskIntoConstraints = false
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileMetaRow.addSubview(fileNameLabel)

        statusBadge = PillBadgeView(text: "")
        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.setContentHuggingPriority(.required, for: .horizontal)
        statusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusBadge.isHidden = true
        fileMetaRow.addSubview(statusBadge)

        loadedPlayerStack.addArrangedSubview(fileMetaRow)
        fileMetaRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        progressRow = NSStackView()
        progressRow.orientation = .vertical
        progressRow.alignment = .leading
        progressRow.spacing = 6

        progressBar = OrangeProgressBar()
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressRow.addArrangedSubview(progressBar)
        progressBar.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        progressBar.heightAnchor.constraint(equalToConstant: 4).isActive = true

        let progressTextRow = NSView()
        progressTextRow.translatesAutoresizingMaskIntoConstraints = false

        progressLabel = NSTextField(labelWithString: "Hazırlanıyor…")
        progressLabel.font = Theme.smallMetaFont
        progressLabel.textColor = Theme.textSecondary
        progressLabel.lineBreakMode = .byTruncatingTail
        progressLabel.translatesAutoresizingMaskIntoConstraints = false
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progressTextRow.addSubview(progressLabel)

        elapsedLabel = NSTextField(labelWithString: "00:00")
        elapsedLabel.font = Theme.monoTimeFont
        elapsedLabel.textColor = Theme.activeWordText
        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        progressTextRow.addSubview(elapsedLabel)

        progressRow.addArrangedSubview(progressTextRow)
        progressTextRow.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        loadedPlayerStack.addArrangedSubview(progressRow)
        progressRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        // Transport & Waveform Row (direct Auto Layout so WaveformScrubberView fills 100% available space)
        let transportRow = NSView()
        transportRow.translatesAutoresizingMaskIntoConstraints = false

        playButton = CirclePlayButton(target: self, action: #selector(togglePlayPause))
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.setContentHuggingPriority(.required, for: .horizontal)
        transportRow.addSubview(playButton)

        scrubber = WaveformScrubberView()
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.onScrubChanged = { [weak self] time in
            guard let self else { return }
            self.isScrubbing = true
            self.timeLabel.stringValue = "\(self.formatTime(time)) / \(self.formatTime(self.audioDuration))"
            self.updateHighlight(at: time, autoScroll: false)
        }
        scrubber.onScrubEnded = { [weak self] time in
            guard let self else { return }
            self.isAutoScrollPaused = false
            self.seekPlayer(to: time, autoPlay: false) {
                self.isScrubbing = false
                self.refreshUI()
            }
        }
        transportRow.addSubview(scrubber)

        timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
        timeLabel.font = Theme.monoTimeFont
        timeLabel.textColor = Theme.textSecondary
        timeLabel.alignment = .right
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        transportRow.addSubview(timeLabel)

        rateButton = PillButton(title: "1×", symbol: nil, style: .ghost, target: self, action: #selector(cyclePlaybackRate))
        rateButton.horizontalPadding = 9
        rateButton.buttonHeight = 26
        rateButton.cornerRadius = 7
        rateButton.customFont = Theme.monoTimeFont
        rateButton.toolTip = "Oynatma hızı"
        rateButton.translatesAutoresizingMaskIntoConstraints = false
        rateButton.setContentHuggingPriority(.required, for: .horizontal)
        rateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        transportRow.addSubview(rateButton)

        loadedPlayerStack.addArrangedSubview(transportRow)
        transportRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            playerCard.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            playerCard.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            playerCard.topAnchor.constraint(equalTo: container.topAnchor),

            playerInner.leadingAnchor.constraint(equalTo: playerCard.leadingAnchor, constant: 18),
            playerInner.trailingAnchor.constraint(equalTo: playerCard.trailingAnchor, constant: -18),
            playerInner.topAnchor.constraint(equalTo: playerCard.topAnchor, constant: 14),
            playerInner.bottomAnchor.constraint(equalTo: playerCard.bottomAnchor, constant: -14),

            fileMetaRow.heightAnchor.constraint(equalToConstant: 22),
            fileNameLabel.leadingAnchor.constraint(equalTo: fileMetaRow.leadingAnchor),
            fileNameLabel.centerYAnchor.constraint(equalTo: fileMetaRow.centerYAnchor),
            fileNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBadge.leadingAnchor, constant: -10),
            statusBadge.trailingAnchor.constraint(equalTo: fileMetaRow.trailingAnchor),
            statusBadge.centerYAnchor.constraint(equalTo: fileMetaRow.centerYAnchor),

            progressTextRow.heightAnchor.constraint(equalToConstant: 16),
            progressLabel.leadingAnchor.constraint(equalTo: progressTextRow.leadingAnchor),
            progressLabel.centerYAnchor.constraint(equalTo: progressTextRow.centerYAnchor),
            progressLabel.trailingAnchor.constraint(lessThanOrEqualTo: elapsedLabel.leadingAnchor, constant: -8),
            elapsedLabel.trailingAnchor.constraint(equalTo: progressTextRow.trailingAnchor),
            elapsedLabel.centerYAnchor.constraint(equalTo: progressTextRow.centerYAnchor),

            transportRow.heightAnchor.constraint(equalToConstant: 44),
            playButton.leadingAnchor.constraint(equalTo: transportRow.leadingAnchor),
            playButton.centerYAnchor.constraint(equalTo: transportRow.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 38),
            playButton.heightAnchor.constraint(equalToConstant: 38),

            rateButton.trailingAnchor.constraint(equalTo: transportRow.trailingAnchor),
            rateButton.centerYAnchor.constraint(equalTo: transportRow.centerYAnchor),

            timeLabel.trailingAnchor.constraint(equalTo: rateButton.leadingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: transportRow.centerYAnchor),

            scrubber.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 12),
            scrubber.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -12),
            scrubber.topAnchor.constraint(equalTo: transportRow.topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: transportRow.bottomAnchor)
        ])
    }

    private func setupEditorCard(inside container: NSView) {
        editorCard = SurfaceCardView()
        editorCard.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(editorCard)

        let toolbarView = NSView()
        toolbarView.wantsLayer = true
        toolbarView.layer?.backgroundColor = Theme.bgHeader.cgColor
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(toolbarView)

        let toolbarDivider = NSView()
        toolbarDivider.wantsLayer = true
        toolbarDivider.layer?.backgroundColor = Theme.borderSubtle.cgColor
        toolbarDivider.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(toolbarDivider)

        editToggleButton = PillButton(
            title: "Düzenle",
            symbol: "pencil",
            style: .ghost,
            target: self,
            action: #selector(toggleEditMode)
        )
        editToggleButton.buttonHeight = 26
        editToggleButton.horizontalPadding = 10
        editToggleButton.cornerRadius = 7
        editToggleButton.customFont = Theme.badgeFont
        editToggleButton.toolTip = "Metni düzenle / dinleme moduna dön"
        editToggleButton.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(editToggleButton)

        resumeFollowButton = PillButton(
            title: "Takibe dön",
            symbol: "arrow.uturn.left",
            style: .ghost,
            target: self,
            action: #selector(resumeAutoScroll)
        )
        resumeFollowButton.buttonHeight = 26
        resumeFollowButton.horizontalPadding = 10
        resumeFollowButton.cornerRadius = 7
        resumeFollowButton.customFont = Theme.badgeFont
        resumeFollowButton.isHidden = true
        resumeFollowButton.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(resumeFollowButton)

        searchField = NSSearchField()
        searchField.placeholderString = "Ara… (⌘F)"
        searchField.controlSize = .small
        searchField.font = Theme.smallMetaFont
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchFieldSubmitted)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 190).isActive = true

        searchCountLabel = NSTextField(labelWithString: "")
        searchCountLabel.font = Theme.monoTimeFont
        searchCountLabel.textColor = Theme.textSecondary
        searchCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        searchCountLabel.isHidden = true

        searchPrevButton = PillButton(title: "", symbol: "chevron.up", style: .ghost, target: self, action: #selector(searchPrev))
        searchPrevButton.buttonHeight = 24
        searchPrevButton.horizontalPadding = 6
        searchPrevButton.cornerRadius = 6
        searchPrevButton.isHidden = true

        searchNextButton = PillButton(title: "", symbol: "chevron.down", style: .ghost, target: self, action: #selector(searchNext))
        searchNextButton.buttonHeight = 24
        searchNextButton.horizontalPadding = 6
        searchNextButton.cornerRadius = 6
        searchNextButton.isHidden = true

        let searchGroup = NSStackView(views: [searchField, searchCountLabel, searchPrevButton, searchNextButton])
        searchGroup.orientation = .horizontal
        searchGroup.alignment = .centerY
        searchGroup.spacing = 5
        searchGroup.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(searchGroup)

        let (scroll, tv) = SyncedTextView.makeScrollableEditor()
        scrollView = scroll
        textView = tv
        textView.delegate = self
        textView.isNavigateMode = isNavigateMode
        textView.onSeekClick = { [weak self] charIdx in
            self?.handleSeekClick(at: charIdx)
        }
        textView.wordRangeAtCharacterIndex = { [weak self] charIdx in
            guard let self, self.player != nil, self.document.hasTiming else { return nil }
            return self.document.clickableRange(atUTF16Index: charIdx)
        }
        textView.onUserScroll = { [weak self] in
            self?.markUserScrolled()
        }

        liveScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            self?.markUserScrolled()
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(scrollView)

        placeholderLabel = NSTextField(wrappingLabelWithString: "Deşifre edilen metin burada görünecek.")
        placeholderLabel.font = Theme.bodyFont
        placeholderLabel.textColor = Theme.textMuted
        placeholderLabel.isSelectable = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(placeholderLabel)

        NSLayoutConstraint.activate([
            editorCard.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editorCard.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editorCard.topAnchor.constraint(equalTo: playerCard.bottomAnchor, constant: 12),
            editorCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),

            toolbarView.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            toolbarView.topAnchor.constraint(equalTo: editorCard.topAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 40),

            editToggleButton.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 14),
            editToggleButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            resumeFollowButton.leadingAnchor.constraint(equalTo: editToggleButton.trailingAnchor, constant: 6),
            resumeFollowButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            searchGroup.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -14),
            searchGroup.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            toolbarDivider.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            toolbarDivider.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            toolbarDivider.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            toolbarDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: toolbarDivider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: editorCard.bottomAnchor),

            placeholderLabel.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 28),
            placeholderLabel.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -28),
            placeholderLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 20)
        ])
    }

    private func setupFooterRow(inside container: NSView) {
        let footerBar = NSView()
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(footerBar)

        footerHintLabel = NSTextField(labelWithString: "")
        footerHintLabel.font = Theme.smallMetaFont
        footerHintLabel.textColor = Theme.textSecondary
        footerHintLabel.lineBreakMode = .byTruncatingTail
        footerHintLabel.translatesAutoresizingMaskIntoConstraints = false
        footerHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerBar.addSubview(footerHintLabel)

        copyButton = PillButton(title: "Kopyala", symbol: "doc.on.doc", style: .secondary, target: self, action: #selector(copyAll))
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        footerBar.addSubview(copyButton)

        saveButton = PillButton(title: "TXT Kaydet…", symbol: "square.and.arrow.down", style: .secondary, target: self, action: #selector(saveTXT))
        saveButton.keyEquivalent = "s"
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.setContentHuggingPriority(.required, for: .horizontal)
        footerBar.addSubview(saveButton)

        NSLayoutConstraint.activate([
            footerBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            footerBar.topAnchor.constraint(equalTo: editorCard.bottomAnchor, constant: 10),
            footerBar.heightAnchor.constraint(equalToConstant: 32),

            footerHintLabel.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerHintLabel.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            footerHintLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -10),

            saveButton.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            saveButton.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

            copyButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -8),
            copyButton.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor)
        ])
    }

    private func setupSidebarCard(inside container: NSView) {
        sidebarCard = SurfaceCardView()
        sidebarCard.translatesAutoresizingMaskIntoConstraints = false
        sidebarCard.layer?.masksToBounds = true
        container.addSubview(sidebarCard)

        let sbHeader = NSView()
        sbHeader.wantsLayer = true
        sbHeader.layer?.backgroundColor = Theme.bgHeader.cgColor
        sbHeader.translatesAutoresizingMaskIntoConstraints = false
        sidebarCard.addSubview(sbHeader)

        let sbTitle = NSTextField(labelWithString: "Kayıtlar")
        sbTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        sbTitle.textColor = Theme.textPrimary
        sbTitle.translatesAutoresizingMaskIntoConstraints = false
        sbHeader.addSubview(sbTitle)

        sidebarCountLabel = NSTextField(labelWithString: "0")
        sidebarCountLabel.font = Theme.monoTimeFont
        sidebarCountLabel.textColor = Theme.textMuted
        sidebarCountLabel.translatesAutoresizingMaskIntoConstraints = false
        sbHeader.addSubview(sidebarCountLabel)

        openLibraryButton = PillButton(
            title: "",
            symbol: "folder",
            style: .ghost,
            target: self,
            action: #selector(openLibraryFolder)
        )
        openLibraryButton.buttonHeight = 26
        openLibraryButton.horizontalPadding = 7
        openLibraryButton.cornerRadius = 6
        openLibraryButton.toolTip = "Kayıt kütüphanesini Finder’da aç"
        openLibraryButton.translatesAutoresizingMaskIntoConstraints = false
        sbHeader.addSubview(openLibraryButton)

        let sbDivider = NSView()
        sbDivider.wantsLayer = true
        sbDivider.layer?.backgroundColor = Theme.borderSubtle.cgColor
        sbDivider.translatesAutoresizingMaskIntoConstraints = false
        sidebarCard.addSubview(sbDivider)

        sidebarScrollView = NSScrollView()
        sidebarScrollView.hasVerticalScroller = true
        sidebarScrollView.hasHorizontalScroller = false
        sidebarScrollView.autohidesScrollers = true
        sidebarScrollView.borderType = .noBorder
        sidebarScrollView.drawsBackground = false
        sidebarScrollView.scrollerStyle = .overlay
        sidebarScrollView.translatesAutoresizingMaskIntoConstraints = false

        sidebarDocView = FlippedStackContainer()
        sidebarDocView.translatesAutoresizingMaskIntoConstraints = false

        sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 8
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarDocView.addSubview(sidebarStack)

        sidebarScrollView.documentView = sidebarDocView
        sidebarCard.addSubview(sidebarScrollView)

        sidebarEmptyLabel = NSTextField(labelWithString: "Henüz kayıt yok")
        sidebarEmptyLabel.font = Theme.smallMetaFont
        sidebarEmptyLabel.textColor = Theme.textMuted
        sidebarEmptyLabel.alignment = .center
        sidebarEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebarCard.addSubview(sidebarEmptyLabel)

        NSLayoutConstraint.activate([
            sbHeader.leadingAnchor.constraint(equalTo: sidebarCard.leadingAnchor),
            sbHeader.trailingAnchor.constraint(equalTo: sidebarCard.trailingAnchor),
            sbHeader.topAnchor.constraint(equalTo: sidebarCard.topAnchor),
            sbHeader.heightAnchor.constraint(equalToConstant: 40),

            sbTitle.leadingAnchor.constraint(equalTo: sbHeader.leadingAnchor, constant: 14),
            sbTitle.centerYAnchor.constraint(equalTo: sbHeader.centerYAnchor),

            sidebarCountLabel.leadingAnchor.constraint(equalTo: sbTitle.trailingAnchor, constant: 6),
            sidebarCountLabel.centerYAnchor.constraint(equalTo: sbHeader.centerYAnchor),

            openLibraryButton.trailingAnchor.constraint(equalTo: sbHeader.trailingAnchor, constant: -10),
            openLibraryButton.centerYAnchor.constraint(equalTo: sbHeader.centerYAnchor),

            sbDivider.leadingAnchor.constraint(equalTo: sidebarCard.leadingAnchor),
            sbDivider.trailingAnchor.constraint(equalTo: sidebarCard.trailingAnchor),
            sbDivider.topAnchor.constraint(equalTo: sbHeader.bottomAnchor),
            sbDivider.heightAnchor.constraint(equalToConstant: 1),

            sidebarScrollView.leadingAnchor.constraint(equalTo: sidebarCard.leadingAnchor),
            sidebarScrollView.trailingAnchor.constraint(equalTo: sidebarCard.trailingAnchor),
            sidebarScrollView.topAnchor.constraint(equalTo: sbDivider.bottomAnchor),
            sidebarScrollView.bottomAnchor.constraint(equalTo: sidebarCard.bottomAnchor),

            sidebarDocView.leadingAnchor.constraint(equalTo: sidebarScrollView.contentView.leadingAnchor),
            sidebarDocView.trailingAnchor.constraint(equalTo: sidebarScrollView.contentView.trailingAnchor),
            sidebarDocView.topAnchor.constraint(equalTo: sidebarScrollView.contentView.topAnchor),
            sidebarDocView.widthAnchor.constraint(equalTo: sidebarScrollView.contentView.widthAnchor),

            sidebarStack.leadingAnchor.constraint(equalTo: sidebarDocView.leadingAnchor, constant: 10),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebarDocView.trailingAnchor, constant: -10),
            sidebarStack.topAnchor.constraint(equalTo: sidebarDocView.topAnchor, constant: 10),
            sidebarStack.bottomAnchor.constraint(equalTo: sidebarDocView.bottomAnchor, constant: -10),

            sidebarEmptyLabel.centerXAnchor.constraint(equalTo: sidebarScrollView.centerXAnchor),
            sidebarEmptyLabel.centerYAnchor.constraint(equalTo: sidebarScrollView.centerYAnchor)
        ])
    }

    // MARK: - Library Management

    private func loadInitialLibrary() {
        items = library.loadItems()
        rebuildSidebarCards()
        if let first = items.first {
            selectItem(id: first.id)
        }
        for item in items where item.miniPeaks.isEmpty || item.duration <= 0 {
            extractSidebarMetadataIfNeeded(for: item)
        }
    }

    private func rebuildSidebarCards() {
        for view in sidebarStack.arrangedSubviews {
            sidebarStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        cardViewsByID.removeAll()

        sidebarCountLabel.stringValue = "\(items.count)"
        sidebarEmptyLabel.isHidden = !items.isEmpty

        for item in items {
            let card = RecordingCardView(
                item: item,
                isSelected: item.id == selectedItemID,
                dateText: formatCardDate(item.createdAt),
                durationText: item.duration > 0 ? formatTime(item.duration) : "--:--"
            )
            card.onSelect = { [weak self] id in
                self?.selectItem(id: id)
            }
            card.onRename = { [weak self] id in
                self?.promptRenameItem(id: id)
            }
            card.onRevealInFinder = { [weak self] id in
                self?.revealItemInFinder(id: id)
            }
            card.onDelete = { [weak self] id in
                self?.confirmDeleteItem(id: id)
            }
            sidebarStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true
            cardViewsByID[item.id] = card
        }

        sidebarDocView.layoutSubtreeIfNeeded()
    }

    private func updateSidebarSelectionVisuals() {
        for (id, card) in cardViewsByID {
            card.isSelected = (id == selectedItemID)
        }
    }

    private func refreshCard(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }), let card = cardViewsByID[id] else { return }
        card.updateContent(
            item: item,
            dateText: formatCardDate(item.createdAt),
            durationText: item.duration > 0 ? formatTime(item.duration) : "--:--"
        )
    }

    private func extractSidebarMetadataIfNeeded(for item: RecordingItem) {
        guard let url = library.audioURL(for: item) else { return }
        let itemID = item.id
        let asset = AVURLAsset(url: url)

        Task { @MainActor [weak self] in
            let loaded = (try? await asset.load(.duration)) ?? .zero
            let sec = CMTimeGetSeconds(loaded)
            guard let self else { return }
            if sec.isFinite && sec > 0 {
                self.library.updateMetadata(for: itemID, duration: sec)
                if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                    self.items[idx].duration = sec
                    self.refreshCard(for: itemID)
                }
            }
        }

        WaveformExtractor.extractAsync(from: url, barCount: 56) { [weak self] bars in
            guard let self else { return }
            self.library.updateMetadata(for: itemID, miniPeaks: bars)
            if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                self.items[idx].miniPeaks = bars
                self.refreshCard(for: itemID)
            }
        }
    }

    private func selectItem(id: UUID) {
        guard !isBusy && !isRecording && !isTransitioningRecording else { return }
        guard let item = items.first(where: { $0.id == id }) else { return }

        selectedItemID = id
        updateSidebarSelectionVisuals()
        hasTransientErrorBadge = false

        micTrackURL = library.micTrackURL(for: item)
        sysTrackURL = library.sysTrackURL(for: item)
        document = library.loadDocument(for: item)
        setProgrammaticText(document.text)

        if let audioURL = library.audioURL(for: item) {
            source = audioURL
            fileNameLabel.stringValue = item.title
            fileNameLabel.toolTip = audioURL.path
            loadAudio(url: audioURL, itemID: item.id, cachedDuration: item.duration)
        } else {
            source = nil
            teardownPlayer()
            fileNameLabel.stringValue = item.title
            fileNameLabel.toolTip = nil
        }
        refreshUI()
    }

    private func importAudioFile(_ url: URL) {
        let title = url.deletingPathExtension().lastPathComponent
        do {
            let item = try library.addRecording(
                title: title,
                origin: .imported,
                sourceAudioURL: url,
                moveAudio: false
            )
            items = library.allItems()
            rebuildSidebarCards()
            selectItem(id: item.id)
        } catch {
            showError("Ses dosyası kütüphaneye eklenemedi: \(error.localizedDescription)")
        }
    }

    private func promptRenameItem(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Kaydı Yeniden Adlandır"
        alert.addButton(withTitle: "Kaydet")
        alert.addButton(withTitle: "Vazgeç")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = item.title
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        if alert.runModal() == .alertFirstButtonReturn {
            let newTitle = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newTitle.isEmpty else { return }
            library.renameItem(id, to: newTitle)
            items = library.allItems()
            refreshCard(for: id)
            if selectedItemID == id {
                fileNameLabel.stringValue = newTitle
            }
        }
    }

    private func revealItemInFinder(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if let audio = library.audioURL(for: item) {
            NSWorkspace.shared.activateFileViewerSelecting([audio])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([library.itemFolderURL(for: item)])
        }
    }

    private func confirmDeleteItem(id: UUID) {
        guard !isBusy && !isRecording else { return }
        guard let item = items.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(item.title)” silinsin mi?"
        alert.informativeText = "Ses kaydı ve deşifre metni Mic Man kütüphanesinden kalıcı olarak silinecek."
        alert.addButton(withTitle: "Sil")
        alert.addButton(withTitle: "Vazgeç")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let wasSelected = (selectedItemID == id)
        library.deleteItem(id)
        items = library.allItems()
        if wasSelected {
            selectedItemID = nil
            teardownPlayer()
            source = nil
            micTrackURL = nil
            sysTrackURL = nil
            document = .empty
            setProgrammaticText("")
        }
        rebuildSidebarCards()
        if wasSelected, let next = items.first {
            selectItem(id: next.id)
        } else {
            refreshUI()
        }
    }

    @objc func openLibraryFolder() {
        try? fm.createDirectory(at: library.rootDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(library.rootDir)
    }

    @objc func toggleSidebar() {
        isSidebarVisible.toggle()
        sidebarCard.isHidden = !isSidebarVisible
        leftToSidebarConstraint.isActive = isSidebarVisible
        leftToEdgeConstraint.isActive = !isSidebarVisible
        refreshUI()
        window.contentView?.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.textView.refreshDocumentSize()
            self?.scrubber.needsDisplay = true
        }
    }

    // MARK: - Refresh & Status

    private func refreshUI() {
        let hasSource = source != nil
        let hasText = !textView.string.isEmpty

        sourcePickerButton.isEnabled = !isBusy && !isRecording && !isTransitioningRecording
        chooseButton.isEnabled = !isBusy && !isRecording && !isTransitioningRecording

        textView.isNavigateMode = isNavigateMode
        textView.isEditable = !isBusy && !isRecording && !isNavigateMode
        editToggleButton.isEnabled = !isBusy && !isRecording && hasText
        if isNavigateMode {
            editToggleButton.title = "Düzenle"
            editToggleButton.symbolName = "pencil"
            editToggleButton.style = .ghost
        } else {
            editToggleButton.title = "Bitti"
            editToggleButton.symbolName = "checkmark"
            editToggleButton.style = .primary
        }

        resumeFollowButton.isHidden = !(isPlaying && isAutoScrollPaused && document.hasTiming)

        let queryActive = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        searchCountLabel.isHidden = !queryActive
        searchPrevButton.isHidden = !queryActive
        searchNextButton.isHidden = !queryActive
        let hasMatches = !searchMatches.isEmpty
        searchPrevButton.isEnabled = hasMatches
        searchNextButton.isEnabled = hasMatches

        placeholderLabel.isHidden = hasText

        if isRecording {
            recordButton.title = "Durdur"
            recordButton.symbolName = "stop.circle.fill"
            recordButton.style = .danger
            recordButton.isEnabled = !isTransitioningRecording
        } else {
            recordButton.title = "Kayıt"
            recordButton.symbolName = "record.circle"
            recordButton.style = .secondary
            recordButton.isEnabled = !isBusy && !isTransitioningRecording
        }

        if isBusy {
            primaryActionButton.title = "İptal"
            primaryActionButton.symbolName = "stop.fill"
            primaryActionButton.style = .danger
            primaryActionButton.isEnabled = true
            primaryActionButton.keyEquivalent = ""
        } else if hasSource && hasText {
            primaryActionButton.title = "Yeniden Deşifre"
            primaryActionButton.symbolName = "arrow.clockwise"
            primaryActionButton.style = .secondary
            primaryActionButton.isEnabled = !isRecording && !isTransitioningRecording
            primaryActionButton.keyEquivalent = ""
        } else {
            primaryActionButton.title = "Deşifre Et"
            primaryActionButton.symbolName = "sparkles"
            primaryActionButton.style = .primary
            primaryActionButton.isEnabled = hasSource && !isRecording && !isTransitioningRecording
            primaryActionButton.keyEquivalent = "\r"
        }

        statusBadge.isHidden = !(isRecording || isBusy || isTransitioningRecording || hasTransientErrorBadge)

        let showPlayerCard = hasSource || isRecording
        emptyPlayerLabel.isHidden = showPlayerCard
        loadedPlayerStack.isHidden = !showPlayerCard
        progressRow.isHidden = !isBusy

        let canPlay = hasSource && player != nil && !isBusy && !isRecording
        playButton.isEnabled = canPlay
        playButton.isPlayingState = isPlaying
        scrubber.isEnabled = isRecording || (canPlay && audioDuration > 0)
        rateButton.isEnabled = canPlay

        copyButton.isEnabled = hasText
        saveButton.isEnabled = hasText

        updateFooterHint()
    }

    private func updateFooterHint(temporaryFeedback: String? = nil, isWarning: Bool = false) {
        if let temporaryFeedback {
            footerHintLabel.stringValue = temporaryFeedback
            footerHintLabel.textColor = isWarning ? Theme.activeWordText : Theme.successText
            return
        }
        footerHintLabel.textColor = Theme.textSecondary
        if isRecording {
            footerHintLabel.stringValue = "Kayıt alınıyor (\(captureSource.displayName))"
            return
        }
        let wordCount = textView.string.split(whereSeparator: \.isWhitespace).count
        if wordCount == 0 {
            footerHintLabel.stringValue = ""
        } else {
            let formatted = NumberFormatter.localizedString(from: NSNumber(value: wordCount), number: .decimal)
            footerHintLabel.stringValue = "\(formatted) kelime"
        }
    }

    private func setBadge(_ text: String, tone: BadgeTone, isError: Bool = false) {
        hasTransientErrorBadge = isError
        statusBadge.text = text
        switch tone {
        case .neutral:
            statusBadge.textColor = Theme.textSecondary
            statusBadge.fillColor = Theme.bgPillMuted
            statusBadge.strokeColor = Theme.borderSubtle
        case .orange:
            statusBadge.textColor = Theme.activeWordText
            statusBadge.fillColor = Theme.accentOrangeSoft
            statusBadge.strokeColor = Theme.borderFocus
        case .success:
            statusBadge.textColor = Theme.successText
            statusBadge.fillColor = Theme.successBg
            statusBadge.strokeColor = Theme.successBorder
        case .danger:
            statusBadge.textColor = Theme.dangerText
            statusBadge.fillColor = Theme.dangerBg
            statusBadge.strokeColor = Theme.dangerBorder
        }
    }

    private enum BadgeTone {
        case neutral, orange, success, danger
    }

    // MARK: - Window Resize, Mode & Scroll Follow

    func windowDidResize(_ notification: Notification) {
        textView.refreshDocumentSize()
        scrubber.needsDisplay = true
    }

    func verifyResponsiveLayout() -> Bool {
        setupWindow()
        let samplePeaks = (0..<180).map { i -> Float in Float(0.2 + 0.7 * abs(sin(Double(i) * 0.25))) }
        let sampleItem = RecordingItem(
            id: UUID(),
            title: "Çok Uzun Bir Toplantı Kaydı Başlığı Testi • 29 Kas",
            createdAt: Date(),
            duration: 1908,
            origin: .meetingBoth,
            audioFileName: "ses.m4a",
            micTrackFileName: nil,
            sysTrackFileName: nil,
            wordCount: 1174,
            miniPeaks: samplePeaks
        )
        items = [sampleItem]
        selectedItemID = sampleItem.id
        rebuildSidebarCards()
        fileNameLabel.stringValue = sampleItem.title
        audioDuration = 1908
        scrubber.duration = 1908
        scrubber.peaks = samplePeaks
        refreshUI()

        for size in [NSSize(width: 880, height: 560), NSSize(width: 1160, height: 740), NSSize(width: 1440, height: 860)] {
            window.setContentSize(size)
            dropRoot.layoutSubtreeIfNeeded()

            let gap = sidebarCard.frame.minX - leftContainer.frame.maxX
            let rightGap = bodyContainer.bounds.maxX - sidebarCard.frame.maxX
            guard abs(gap - 14) < 1.5, abs(rightGap) < 1.5 else {
                fputs("Layout gap mismatch at \(size): gap=\(gap), rightGap=\(rightGap)\n", stderr)
                return false
            }
            guard scrubber.frame.width > 240 else {
                fputs("Scrubber too narrow at \(size): \(scrubber.frame.width)\n", stderr)
                return false
            }
            if let card = cardViewsByID[sampleItem.id] {
                let cardW = card.frame.width
                let sbW = sidebarCard.frame.width
                guard cardW > 200 && cardW <= sbW - 18 else {
                    fputs("Card width mismatch at \(size): cardW=\(cardW), sbW=\(sbW)\n", stderr)
                    return false
                }
            }
        }

        toggleSidebar()
        dropRoot.layoutSubtreeIfNeeded()
        let fullWidthDiff = abs(leftContainer.frame.maxX - bodyContainer.bounds.maxX)
        guard sidebarCard.isHidden, fullWidthDiff < 1.5 else {
            fputs("Collapsed sidebar leftContainer did not expand: diff=\(fullWidthDiff)\n", stderr)
            return false
        }
        return true
    }

    @objc private func toggleEditMode() {
        isNavigateMode.toggle()
        refreshUI()
        if !isNavigateMode {
            window.makeFirstResponder(textView)
        }
    }

    private func markUserScrolled() {
        guard isPlaying, !isAutoScrollPaused else { return }
        isAutoScrollPaused = true
        resumeFollowButton.isHidden = !document.hasTiming
    }

    @objc private func resumeAutoScroll() {
        isAutoScrollPaused = false
        resumeFollowButton.isHidden = true
        lastHighlightedSegmentIdx = nil
        lastHighlightedWordIdx = nil
        updateHighlight(at: currentPlaybackTime, autoScroll: true)
    }

    // MARK: - Search

    @objc func focusSearchField() {
        window.makeFirstResponder(searchField)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        performSearch(jumpToFirst: false)
    }

    @objc private func searchFieldSubmitted() {
        if searchMatches.isEmpty {
            performSearch(jumpToFirst: true)
        } else {
            jumpToSearchMatch(delta: 1)
        }
    }

    @objc private func searchPrev() {
        jumpToSearchMatch(delta: -1)
    }

    @objc private func searchNext() {
        jumpToSearchMatch(delta: 1)
    }

    private func clearSearchHighlights() {
        guard let layoutManager = textView.layoutManager else {
            searchMatches = []
            currentSearchIndex = -1
            return
        }
        let len = (textView.string as NSString).length
        for r in searchMatches {
            let safe = NSIntersectionRange(r, NSRange(location: 0, length: len))
            if safe.length > 0 {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: safe)
            }
        }
        searchMatches = []
        currentSearchIndex = -1
        searchCountLabel.stringValue = ""
    }

    private func performSearch(jumpToFirst: Bool) {
        clearSearchHighlights()
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let layoutManager = textView.layoutManager else {
            refreshUI()
            return
        }

        let nsText = textView.string as NSString
        var matches: [NSRange] = []
        var searchRange = NSRange(location: 0, length: nsText.length)
        let locale = Locale(identifier: "tr_TR")

        while searchRange.location < nsText.length {
            let found = nsText.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchRange,
                locale: locale
            )
            if found.location == NSNotFound || found.length == 0 { break }
            matches.append(found)
            let nextLoc = found.location + found.length
            searchRange = NSRange(location: nextLoc, length: nsText.length - nextLoc)
        }

        searchMatches = matches
        for r in matches {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.searchMatchBg, forCharacterRange: r)
        }

        if !matches.isEmpty {
            currentSearchIndex = 0
            focusCurrentSearchMatch(scroll: jumpToFirst || matches.count > 0)
        } else {
            searchCountLabel.stringValue = "0/0"
        }
        refreshUI()
    }

    private func jumpToSearchMatch(delta: Int) {
        guard !searchMatches.isEmpty else { return }
        currentSearchIndex = (currentSearchIndex + delta + searchMatches.count) % searchMatches.count
        focusCurrentSearchMatch(scroll: true)
    }

    private func focusCurrentSearchMatch(scroll: Bool) {
        guard currentSearchIndex >= 0, currentSearchIndex < searchMatches.count,
              let layoutManager = textView.layoutManager else { return }
        let len = (textView.string as NSString).length
        for (i, r) in searchMatches.enumerated() {
            let safe = NSIntersectionRange(r, NSRange(location: 0, length: len))
            if safe.length > 0 {
                let bg = (i == currentSearchIndex) ? Theme.activeWordBg : Theme.searchMatchBg
                layoutManager.addTemporaryAttribute(.backgroundColor, value: bg, forCharacterRange: safe)
            }
        }
        searchCountLabel.stringValue = "\(currentSearchIndex + 1)/\(searchMatches.count)"
        if scroll {
            scrollRangeComfortablyIfNeeded(searchMatches[currentSearchIndex], layoutManager: layoutManager)
        }
    }

    // MARK: - Persistence & Styling

    private func persistCurrentDocument() {
        guard let selectedItemID else { return }
        var docToSave = document
        docToSave.text = textView.string
        library.saveDocument(docToSave, for: selectedItemID)
        items = library.allItems()
        refreshCard(for: selectedItemID)
    }

    private func setProgrammaticText(_ text: String) {
        clearHighlights()
        clearSearchHighlights()
        textView.clearHoverHighlight()
        isProgrammaticTextUpdate = true
        textView.string = text
        applyBaseTextStyling()
        isProgrammaticTextUpdate = false
        if !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performSearch(jumpToFirst: false)
        }
    }

    private func applyBaseTextStyling() {
        guard let storage = textView.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        if full.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 6.5
            paragraph.paragraphSpacing = 6
            storage.beginEditing()
            storage.addAttributes([
                .font: Theme.bodyFont,
                .foregroundColor: Theme.textPrimary,
                .paragraphStyle: paragraph
            ], range: full)

            let nsStr = textView.string as NSString
            for seg in document.segments {
                guard let headerRange = seg.headerNSRange else { continue }
                let safe = NSIntersectionRange(headerRange, full)
                guard safe.length > 0 else { continue }
                let headerText = nsStr.substring(with: safe)
                if let bracketEnd = headerText.firstIndex(of: "]") {
                    let tsLen = headerText.distance(from: headerText.startIndex, to: bracketEnd) + 1
                    let tsRange = NSRange(location: safe.location, length: min(safe.length, tsLen))
                    storage.addAttributes([
                        .font: Theme.monoTimeFont,
                        .foregroundColor: Theme.timestampText
                    ], range: tsRange)
                    if safe.length > tsLen {
                        let speakerRange = NSRange(location: safe.location + tsLen, length: safe.length - tsLen)
                        let speakerColor = (seg.speaker == "Ben") ? Theme.speakerSelf : Theme.speakerOther
                        storage.addAttributes([
                            .font: Theme.speakerHeaderFont,
                            .foregroundColor: speakerColor
                        ], range: speakerRange)
                    }
                } else {
                    storage.addAttributes([
                        .font: Theme.speakerHeaderFont,
                        .foregroundColor: Theme.timestampText
                    ], range: safe)
                }
            }
            storage.endEditing()
        }
        textView.refreshDocumentSize()
    }

    // MARK: - Live Recording

    @objc func showCaptureSourceMenu() {
        guard !isBusy && !isRecording && !isTransitioningRecording else { return }
        let menu = NSMenu()
        for src in CaptureSource.allCases {
            let item = NSMenuItem(title: src.displayName, action: #selector(selectCaptureSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = src.rawValue
            item.state = (src == captureSource) ? .on : .off
            if let img = NSImage(systemSymbolName: src.symbolName, accessibilityDescription: src.displayName) {
                item.image = img
            }
            menu.addItem(item)
        }
        let pt = NSPoint(x: 0, y: sourcePickerButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: pt, in: sourcePickerButton)
    }

    @objc private func selectCaptureSource(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = CaptureSource(rawValue: raw) else { return }
        captureSource = selected
        sourcePickerButton.title = "\(selected.shortTitle) ▾"
        sourcePickerButton.symbolName = selected.symbolName
    }

    @objc func toggleRecording() {
        if isTransitioningRecording { return }
        if isRecording {
            stopRecording(autoTranscribe: true)
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        guard !isBusy && !isRecording else { return }
        teardownPlayer()
        hasTransientErrorBadge = false
        isTransitioningRecording = true
        latestMicMeter = 0
        latestSysMeter = 0
        lastMicActiveAt = .distantPast
        lastSysActiveAt = .distantPast
        refreshUI()

        captureManager.start(source: captureSource) { [weak self] result in
            guard let self else { return }
            self.isTransitioningRecording = false
            switch result {
            case .success:
                self.isRecording = true
                self.recordingStartedAt = Date()
                self.fileNameLabel.stringValue = "Canlı Kayıt • \(self.captureSource.displayName)"
                self.fileNameLabel.toolTip = nil
                self.updateRecordingBadge()
                self.scrubber.isRecordingMode = true
                self.scrubber.resetLiveLevels()
                self.timeLabel.stringValue = "00:00"
                self.recordingClockTimer?.invalidate()
                self.recordingClockTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    guard let self, let started = self.recordingStartedAt else { return }
                    let sec = Int(Date().timeIntervalSince(started))
                    self.timeLabel.stringValue = self.formatDurationClock(sec)
                    self.updateRecordingBadge()
                }
                self.refreshUI()
            case .failure(let error):
                self.isRecording = false
                self.scrubber.isRecordingMode = false
                if let selectedID = self.selectedItemID {
                    self.selectItem(id: selectedID)
                } else {
                    self.refreshUI()
                }
                self.showCaptureError(error)
            }
        }
    }

    private func updateRecordingBadge() {
        if captureSource == .meetingBoth {
            let now = Date()
            let micMark = now.timeIntervalSince(lastMicActiveAt) < 0.75 ? "✓" : "·"
            let sysMark = now.timeIntervalSince(lastSysActiveAt) < 0.75 ? "✓" : "·"
            setBadge("● KAYIT • Mik \(micMark)  Sistem \(sysMark)", tone: .danger)
        } else {
            setBadge("● KAYIT", tone: .danger)
        }
    }

    private func stopRecording(autoTranscribe: Bool) {
        guard isRecording && !isTransitioningRecording else { return }
        isTransitioningRecording = true
        recordingClockTimer?.invalidate()
        recordingClockTimer = nil
        setBadge("Hazırlanıyor…", tone: .orange)
        refreshUI()

        captureManager.stop { [weak self] result in
            guard let self else { return }
            self.isTransitioningRecording = false
            self.isRecording = false
            self.scrubber.isRecordingMode = false

            switch result {
            case .success(let captureResult):
                let origin: RecordingOrigin
                switch captureResult.source {
                case .microphone: origin = .microphone
                case .systemAudio: origin = .systemAudio
                case .meetingBoth: origin = .meetingBoth
                }
                let title = LibraryStore.formattedTitle(for: origin)
                do {
                    let saved = try self.library.addRecording(
                        title: title,
                        origin: origin,
                        sourceAudioURL: captureResult.playbackURL,
                        moveAudio: true,
                        micTrackURL: captureResult.micTrackURL,
                        sysTrackURL: captureResult.sysTrackURL
                    )
                    self.items = self.library.allItems()
                    self.rebuildSidebarCards()
                    self.selectItem(id: saved.id)

                    if autoTranscribe {
                        self.startTranscription(skipOverwritePrompt: true)
                    }

                    if captureResult.source == .meetingBoth && !captureResult.systemAudioDetected {
                        let alert = NSAlert()
                        alert.alertStyle = .informational
                        alert.messageText = "Sistem Sesi Algılanamadı"
                        alert.informativeText = "Bu kayıtta yalnızca mikrofon sesi yakalandı. Karşı taraf konuşmadıysa bu normaldir; karşı taraf konuştuğu halde sesi gelmediyse Sistem Ayarları > Gizlilik ve Güvenlik > Ekran ve Sistem Sesi Kaydı > \"Yalnızca Sistem Sesi Kaydı\" bölümünden Mic Man iznini açıp uygulamayı yeniden başlatın."
                        alert.addButton(withTitle: "Sistem Ayarlarını Aç")
                        alert.addButton(withTitle: "Tamam")
                        alert.beginSheetModal(for: self.window) { response in
                            if response == .alertFirstButtonReturn,
                               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                } catch {
                    self.setBadge("Hata", tone: .danger, isError: true)
                    self.refreshUI()
                    self.showError("Kayıt kütüphaneye kaydedilemedi: \(error.localizedDescription)")
                }

            case .failure(let error):
                if let selectedID = self.selectedItemID {
                    self.selectItem(id: selectedID)
                }
                self.setBadge("Hata", tone: .danger, isError: true)
                self.refreshUI()
                self.showCaptureError(error)
            }
        }
    }

    private func showCaptureError(_ error: Error) {
        if let capErr = error as? CaptureError, let kind = capErr.permissionKind {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = kind == .microphone ? "Mikrofon İzni Gerekli" : "Sistem Sesi Kaydı İzni Gerekli"
            alert.informativeText = capErr.localizedDescription
            alert.addButton(withTitle: "Sistem Ayarlarını Aç")
            alert.addButton(withTitle: "Kapat")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    let urlString = kind == .microphone
                        ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                        : "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                    if let url = URL(string: urlString) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            return
        }
        showError(error.localizedDescription)
    }

    // MARK: - Audio Player & Waveform

    private func loadAudio(url: URL, itemID: UUID?, cachedDuration: Double) {
        teardownPlayer()

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer
        self.isPlaying = false
        self.isAutoScrollPaused = false
        self.audioDuration = max(0, cachedDuration)
        self.scrubber.duration = self.audioDuration
        self.scrubber.currentTime = 0
        self.scrubber.peaks = []
        self.timeLabel.stringValue = cachedDuration > 0 ? "00:00 / \(formatTime(cachedDuration))" : "00:00 / 00:00"

        Task { @MainActor [weak self] in
            let loadedDuration = (try? await asset.load(.duration)) ?? .zero
            let sec = CMTimeGetSeconds(loadedDuration)
            guard let self else { return }
            if sec.isFinite && sec > 0 {
                if let itemID {
                    self.library.updateMetadata(for: itemID, duration: sec)
                    if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[idx].duration = sec
                        self.refreshCard(for: itemID)
                    }
                }
                if self.player === avPlayer {
                    self.audioDuration = sec
                    self.scrubber.duration = sec
                    self.timeLabel.stringValue = "00:00 / \(self.formatTime(sec))"
                    self.refreshUI()
                }
            }
        }

        waveformGeneration += 1
        let gen = waveformGeneration
        WaveformExtractor.extractAsync(from: url, barCount: 180) { [weak self] bars in
            guard let self else { return }
            if let itemID {
                let mini = Self.downsampleBars(bars, to: 56)
                self.library.updateMetadata(for: itemID, miniPeaks: mini)
                if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                    self.items[idx].miniPeaks = mini
                    self.refreshCard(for: itemID)
                }
            }
            if self.waveformGeneration == gen && self.player === avPlayer {
                self.scrubber.peaks = bars
            }
        }

        let interval = CMTime(seconds: 0.04, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            guard let self else { return }
            let sec = CMTimeGetSeconds(cmTime)
            guard sec.isFinite else { return }
            if !self.isScrubbing {
                self.scrubber.currentTime = sec
                self.timeLabel.stringValue = "\(self.formatTime(sec)) / \(self.formatTime(self.audioDuration))"
            }
            self.updateHighlight(at: sec, autoScroll: self.isPlaying && !self.isAutoScrollPaused)
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isPlaying = false
            self.isAutoScrollPaused = false
            self.playButton.isPlayingState = false
            self.scrubber.currentTime = self.audioDuration
            self.timeLabel.stringValue = "\(self.formatTime(self.audioDuration)) / \(self.formatTime(self.audioDuration))"
            self.clearHighlights()
            self.refreshUI()
        }
    }

    private static func downsampleBars(_ bars: [Float], to count: Int) -> [Float] {
        guard !bars.isEmpty, bars.count > count else { return bars }
        return (0..<count).map { i in
            let start = (i * bars.count) / count
            let end = max(start + 1, ((i + 1) * bars.count) / count)
            var peak: Float = 0
            for j in start..<end where bars[j] > peak { peak = bars[j] }
            return peak
        }
    }

    private func teardownPlayer() {
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
        isAutoScrollPaused = false
        audioDuration = 0
        clearHighlights()
    }

    private func seekPlayer(to seconds: Double, autoPlay: Bool, completion: (() -> Void)? = nil) {
        guard let player else { completion?(); return }
        let clamped = max(0, min(audioDuration > 0 ? audioDuration : seconds, seconds))
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { completion?(); return }
                self.scrubber.currentTime = clamped
                self.timeLabel.stringValue = "\(self.formatTime(clamped)) / \(self.formatTime(self.audioDuration))"
                self.updateHighlight(at: clamped, autoScroll: false)
                if autoPlay && !self.isPlaying {
                    self.startPlayback()
                }
                completion?()
            }
        }
    }

    private var currentPlaybackTime: Double {
        guard let player else { return 0 }
        let t = CMTimeGetSeconds(player.currentTime())
        return t.isFinite ? max(0, t) : 0
    }

    // MARK: - Live Orange Highlight Engine

    private func clearHighlights() {
        guard let layoutManager = textView.layoutManager else {
            highlightedSegmentRange = nil
            highlightedWordRange = nil
            lastHighlightedSegmentIdx = nil
            lastHighlightedWordIdx = nil
            return
        }
        let totalLen = (textView.string as NSString).length

        if let segRange = highlightedSegmentRange {
            let safe = NSIntersectionRange(segRange, NSRange(location: 0, length: totalLen))
            if safe.length > 0 {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: safe)
            }
        }
        if let wordRange = highlightedWordRange {
            let safe = NSIntersectionRange(wordRange, NSRange(location: 0, length: totalLen))
            if safe.length > 0 {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: safe)
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: safe)
                layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: safe)
                layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: safe)
            }
        }

        highlightedSegmentRange = nil
        highlightedWordRange = nil
        lastHighlightedSegmentIdx = nil
        lastHighlightedWordIdx = nil
    }

    private func updateHighlight(at time: Double, autoScroll: Bool) {
        guard document.hasTiming, let layoutManager = textView.layoutManager else {
            if highlightedWordRange != nil || highlightedSegmentRange != nil {
                clearHighlights()
            }
            return
        }

        let (segIdx, wordIdx) = document.activeIndices(at: time)
        if segIdx == lastHighlightedSegmentIdx && wordIdx == lastHighlightedWordIdx {
            return
        }

        clearHighlights()
        lastHighlightedSegmentIdx = segIdx
        lastHighlightedWordIdx = wordIdx

        let totalLen = (textView.string as NSString).length
        let fullBounds = NSRange(location: 0, length: totalLen)

        if let segIdx, segIdx < document.segments.count {
            let safeSeg = NSIntersectionRange(document.segments[segIdx].nsRange, fullBounds)
            if safeSeg.length > 0 {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.activeSegmentBg, forCharacterRange: safeSeg)
                highlightedSegmentRange = safeSeg
            }
        }

        if let wordIdx, wordIdx < document.words.count {
            let safeWord = NSIntersectionRange(document.words[wordIdx].nsRange, fullBounds)
            if safeWord.length > 0 {
                layoutManager.addTemporaryAttributes([
                    .backgroundColor: Theme.activeWordBg,
                    .foregroundColor: Theme.activeWordText,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: Theme.accentOrange
                ], forCharacterRange: safeWord)
                highlightedWordRange = safeWord

                if autoScroll {
                    scrollRangeComfortablyIfNeeded(safeWord, layoutManager: layoutManager)
                }
            }
        }
    }

    private func scrollRangeComfortablyIfNeeded(_ charRange: NSRange, layoutManager: NSLayoutManager) {
        guard let container = textView.textContainer else { return }
        let totalLen = (textView.string as NSString).length
        let safe = NSIntersectionRange(charRange, NSRange(location: 0, length: totalLen))
        guard safe.length > 0 else { return }

        layoutManager.ensureLayout(for: container)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: safe, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        let origin = textView.textContainerOrigin
        rect.origin.x += origin.x
        rect.origin.y += origin.y

        let visible = scrollView.documentVisibleRect
        let margin: CGFloat = 52
        if rect.minY >= visible.minY + margin && rect.maxY <= visible.maxY - margin {
            return
        }

        let maxY = max(0, textView.bounds.height - visible.height)
        let targetY = max(0, min(maxY, rect.midY - visible.height * 0.40))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func handleSeekClick(at charIndex: Int) {
        guard !isBusy, !isRecording, player != nil, document.hasTiming else { return }
        guard let targetTime = document.seekTime(atUTF16Index: charIndex) else { return }
        isAutoScrollPaused = false
        seekPlayer(to: targetTime, autoPlay: true) { [weak self] in
            self?.refreshUI()
        }
    }

    // MARK: - NSTextViewDelegate

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !isProgrammaticTextUpdate, let replacementString else { return true }
        if document.hasTiming {
            document.applyTextEdit(in: affectedCharRange, replacementLength: (replacementString as NSString).length)
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard !isProgrammaticTextUpdate else { return }
        document.text = textView.string
        textView.refreshDocumentSize()
        let current = currentPlaybackTime
        lastHighlightedSegmentIdx = nil
        lastHighlightedWordIdx = nil
        if isPlaying || current > 0 {
            updateHighlight(at: current, autoScroll: false)
        }
        persistCurrentDocument()
        refreshUI()
    }

    // MARK: - Actions

    @objc private func chooseAudioFromEmptyCard() {
        guard !isBusy && !isRecording else { return }
        chooseAudio()
    }

    @objc func chooseAudio() {
        guard !isBusy && !isRecording else { return }
        let panel = NSOpenPanel()
        panel.title = "Ses kaydını seçin"
        panel.prompt = "Seç"
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "m4a")!, UTType.mp3, UTType.wav]
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url {
                self?.importAudioFile(url)
            }
        }
    }

    @objc func handlePrimaryAction() {
        if isBusy {
            cancelTranscription()
        } else {
            startTranscription(skipOverwritePrompt: false)
        }
    }

    private func startTranscription(skipOverwritePrompt: Bool) {
        guard !isBusy, !isRecording, let source else { return }
        if !skipOverwritePrompt && !textView.string.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Yeniden deşifre edilsin mi?"
            alert.informativeText = "Bu kaydın mevcut metni yeniden oluşturulacak ve üzerine yazılacak."
            alert.addButton(withTitle: "Yeniden Deşifre")
            alert.addButton(withTitle: "Vazgeç")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        player?.pause()
        isPlaying = false
        isAutoScrollPaused = false
        hasTransientErrorBadge = false
        document = .empty
        setProgrammaticText("")
        textView.undoManager?.removeAllActions()
        persistCurrentDocument()

        isBusy = true
        startedAt = Date()
        let task = TaskControl()
        control = task
        let targetItemID = selectedItemID
        let mic = micTrackURL
        let sys = sysTrackURL

        setBadge("İşleniyor", tone: .orange)
        progressBar.isIndeterminate = true
        progressBar.progress = 0
        progressLabel.stringValue = "Ses hazırlanıyor…"
        elapsedLabel.stringValue = "00:00"
        refreshUI()

        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let startedAt = self.startedAt else { return }
            let sec = Int(Date().timeIntervalSince(startedAt))
            self.elapsedLabel.stringValue = self.formatDurationClock(sec)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result {
                try transcribeDualTrack(micURL: mic, sysURL: sys, fallbackURL: source, control: task) { message, fraction, partialDoc in
                    DispatchQueue.main.async {
                        self.progressLabel.stringValue = message
                        if fraction == 0 && partialDoc == nil {
                            self.progressBar.isIndeterminate = true
                        } else {
                            self.progressBar.isIndeterminate = false
                            self.progressBar.progress = fraction
                        }
                        if let partialDoc {
                            if let targetItemID {
                                self.library.saveDocument(partialDoc, for: targetItemID)
                                self.items = self.library.allItems()
                                self.refreshCard(for: targetItemID)
                            }
                            if self.selectedItemID == targetItemID {
                                self.document = partialDoc
                                self.setProgrammaticText(partialDoc.text)
                                self.refreshUI()
                            }
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                self.elapsedTimer?.invalidate()
                self.elapsedTimer = nil
                self.progressBar.isIndeterminate = false
                self.isBusy = false
                self.control = nil

                switch outcome {
                case .success(let finalDoc):
                    if let targetItemID {
                        self.library.saveDocument(finalDoc, for: targetItemID)
                        self.items = self.library.allItems()
                        self.refreshCard(for: targetItemID)
                    }
                    if self.selectedItemID == targetItemID {
                        self.document = finalDoc
                        self.setProgrammaticText(finalDoc.text)
                    }
                    self.progressBar.progress = 1
                    self.hasTransientErrorBadge = false
                case .failure(let error):
                    if !task.isCancelled {
                        self.setBadge("Hata", tone: .danger, isError: true)
                        if !self.isQuitting {
                            self.showError(error.localizedDescription)
                        }
                    }
                }

                self.refreshUI()
                if self.isQuitting {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
    }

    private func cancelTranscription() {
        primaryActionButton.isEnabled = false
        progressLabel.stringValue = "İptal ediliyor…"
        control?.cancel()
    }

    @objc func togglePlayPause() {
        guard !isBusy, !isRecording, let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            playButton.isPlayingState = false
            refreshUI()
        } else {
            let current = currentPlaybackTime
            if audioDuration > 0 && current >= audioDuration - 0.12 {
                isAutoScrollPaused = false
                seekPlayer(to: 0, autoPlay: true) { [weak self] in
                    self?.refreshUI()
                }
            } else {
                startPlayback()
                refreshUI()
            }
        }
    }

    private func startPlayback() {
        guard let player else { return }
        isPlaying = true
        playButton.isPlayingState = true
        player.playImmediately(atRate: playbackRates[rateIndex])
        updateHighlight(at: currentPlaybackTime, autoScroll: !isAutoScrollPaused)
    }

    @objc func skipBackward() {
        guard !isBusy, !isRecording, player != nil else { return }
        seekPlayer(to: max(0, currentPlaybackTime - 5), autoPlay: false)
    }

    @objc func skipForward() {
        guard !isBusy, !isRecording, player != nil else { return }
        seekPlayer(to: min(audioDuration, currentPlaybackTime + 5), autoPlay: false)
    }

    @objc func cyclePlaybackRate() {
        rateIndex = (rateIndex + 1) % playbackRates.count
        let rate = playbackRates[rateIndex]
        let label = rate == floor(rate) ? "\(Int(rate))×" : String(format: "%g×", rate)
        rateButton.title = label
        if isPlaying {
            player?.rate = rate
        }
    }

    @objc func copyAll() {
        guard !textView.string.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
        updateFooterHint(temporaryFeedback: "Panoya kopyalandı ✓")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.updateFooterHint()
        }
    }

    @objc func saveTXT() {
        let panel = NSSavePanel()
        panel.title = "Metni UTF-8 TXT olarak kaydet"
        panel.prompt = "Kaydet"
        panel.allowedContentTypes = [UTType(filenameExtension: "txt")!]
        panel.allowsOtherFileTypes = false
        let baseName = items.first(where: { $0.id == selectedItemID })?.title ?? "MicMan-metin"
        panel.nameFieldStringValue = baseName + ".txt"

        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if let original = self.source,
               url.resolvingSymlinksInPath().standardizedFileURL == original.resolvingSymlinksInPath().standardizedFileURL {
                self.showError("Orijinal ses dosyasının üzerine metin kaydedilemez. Farklı bir TXT adı seçin.")
                return
            }
            do {
                try self.textView.string.write(to: url, atomically: true, encoding: .utf8)
                self.updateFooterHint(temporaryFeedback: "Kaydedildi: \(url.lastPathComponent)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    self?.updateFooterHint()
                }
            } catch {
                self.showError("Metin kaydedilemedi. Hedef klasörün yazılabilir olduğundan emin olun.")
            }
        }
    }

    // MARK: - Helpers & Termination

    private func formatCardDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "tr_TR")
        df.dateFormat = "d MMM"
        return df.string(from: date)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total / 60) % 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private func formatDurationClock(_ totalSeconds: Int) -> String {
        let h = totalSeconds / 3600
        let m = (totalSeconds / 60) % 60
        let s = totalSeconds % 60
        return h > 0 ? String(format: "%02d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private func showError(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "İşlem tamamlanamadı"
        alert.informativeText = text
        alert.addButton(withTitle: "Tamam")
        alert.beginSheetModal(for: window)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isRecording {
            recordingClockTimer?.invalidate()
            recordingClockTimer = nil
            captureManager.cancelAndDiscard()
        }
        if isBusy {
            isQuitting = true
            control?.cancel()
            return .terminateLater
        }
        persistCurrentDocument()
        return .terminateNow
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        if isBusy || isRecording { return false }
        importAudioFile(URL(fileURLWithPath: filename))
        return true
    }
}
