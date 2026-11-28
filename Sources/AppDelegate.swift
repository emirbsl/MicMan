import Cocoa
import AVFoundation
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, NSSearchFieldDelegate {
    var window: NSWindow!
    private var dropRoot: DropTargetView!

    // Header Controls
    private var sourcePickerButton: PillButton!
    private var recordButton: PillButton!
    private var chooseButton: PillButton!
    private var primaryActionButton: PillButton!

    // Top Audio Player Card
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

    // Transcript Card Toolbar & Editor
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

    // State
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

    // Persistence
    private let appSupportRoot = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private var supportDir: URL { appSupportRoot.appendingPathComponent("MicMan", isDirectory: true) }
    private var legacySupportDir: URL { appSupportRoot.appendingPathComponent("TurkceDesifre", isDirectory: true) }
    private var draftTextURL: URL { supportDir.appendingPathComponent("son-metin.txt") }
    private var sessionJSONURL: URL { supportDir.appendingPathComponent("son-oturum.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        setupMenu()
        setupWindow()
        setupKeyMonitor()
        setupCaptureCallbacks()
        restoreSession()
        refreshUI()

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            self?.textView.refreshDocumentSize()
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

        NSApp.mainMenu = menu
    }

    // MARK: - Window & Layout

    private func setupWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 710),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mic Man"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.bgCanvas
        window.minSize = NSSize(width: 740, height: 540)
        window.delegate = self

        dropRoot = DropTargetView(frame: window.contentView!.bounds)
        dropRoot.autoresizingMask = [.width, .height]
        dropRoot.onDropFile = { [weak self] url in
            guard let self, !self.isBusy, !self.isRecording else { return }
            self.setSource(url, clearDualTracks: true)
        }
        window.contentView = dropRoot

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        dropRoot.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: dropRoot.leadingAnchor, constant: 24),
            rootStack.trailingAnchor.constraint(equalTo: dropRoot.trailingAnchor, constant: -24),
            rootStack.topAnchor.constraint(equalTo: dropRoot.topAnchor, constant: 38),
            rootStack.bottomAnchor.constraint(equalTo: dropRoot.bottomAnchor, constant: -18)
        ])

        // 1. Streamlined Header Bar
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let titleLabel = NSTextField(labelWithString: "Mic Man")
        titleLabel.font = Theme.titleFont
        titleLabel.textColor = Theme.textPrimary

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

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

        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(headerSpacer)
        headerRow.addArrangedSubview(sourcePickerButton)
        headerRow.addArrangedSubview(recordButton)
        headerRow.addArrangedSubview(chooseButton)
        headerRow.addArrangedSubview(primaryActionButton)
        rootStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 2. Top Audio Player Card
        playerCard = SurfaceCardView()
        playerCard.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(playerCard)
        playerCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let playerInner = NSStackView()
        playerInner.orientation = .vertical
        playerInner.alignment = .leading
        playerInner.spacing = 10
        playerInner.translatesAutoresizingMaskIntoConstraints = false
        playerCard.addSubview(playerInner)

        NSLayoutConstraint.activate([
            playerInner.leadingAnchor.constraint(equalTo: playerCard.leadingAnchor, constant: 18),
            playerInner.trailingAnchor.constraint(equalTo: playerCard.trailingAnchor, constant: -18),
            playerInner.topAnchor.constraint(equalTo: playerCard.topAnchor, constant: 14),
            playerInner.bottomAnchor.constraint(equalTo: playerCard.bottomAnchor, constant: -14)
        ])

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
        loadedPlayerStack.spacing = 10
        playerInner.addArrangedSubview(loadedPlayerStack)
        loadedPlayerStack.widthAnchor.constraint(equalTo: loadedPlayerStack.superview!.widthAnchor).isActive = true

        // Top Meta Row: File Name + Contextual Status Badge (hidden when idle)
        let fileMetaRow = NSStackView()
        fileMetaRow.orientation = .horizontal
        fileMetaRow.alignment = .centerY
        fileMetaRow.spacing = 10

        fileNameLabel = NSTextField(labelWithString: "")
        fileNameLabel.font = Theme.cardTitleFont
        fileNameLabel.textColor = Theme.textPrimary
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let metaSpacer = NSView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        statusBadge = PillBadgeView(text: "")
        statusBadge.setContentHuggingPriority(.required, for: .horizontal)
        statusBadge.isHidden = true

        fileMetaRow.addArrangedSubview(fileNameLabel)
        fileMetaRow.addArrangedSubview(metaSpacer)
        fileMetaRow.addArrangedSubview(statusBadge)
        loadedPlayerStack.addArrangedSubview(fileMetaRow)
        fileMetaRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        // Progress Row (visible only while transcribing)
        progressRow = NSStackView()
        progressRow.orientation = .vertical
        progressRow.alignment = .leading
        progressRow.spacing = 6

        progressBar = OrangeProgressBar()
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressRow.addArrangedSubview(progressBar)
        progressBar.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        progressBar.heightAnchor.constraint(equalToConstant: 4).isActive = true

        let progressTextRow = NSStackView()
        progressTextRow.orientation = .horizontal
        progressTextRow.alignment = .centerY
        progressTextRow.spacing = 8

        progressLabel = NSTextField(labelWithString: "Hazırlanıyor…")
        progressLabel.font = Theme.smallMetaFont
        progressLabel.textColor = Theme.textSecondary
        progressLabel.lineBreakMode = .byTruncatingTail
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let progSpacer = NSView()
        progSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        elapsedLabel = NSTextField(labelWithString: "00:00")
        elapsedLabel.font = Theme.monoTimeFont
        elapsedLabel.textColor = Theme.activeWordText
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)

        progressTextRow.addArrangedSubview(progressLabel)
        progressTextRow.addArrangedSubview(progSpacer)
        progressTextRow.addArrangedSubview(elapsedLabel)
        progressRow.addArrangedSubview(progressTextRow)
        progressTextRow.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true

        loadedPlayerStack.addArrangedSubview(progressRow)
        progressRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        // Audio Transport & Waveform Row (no -5s/+5s clutter; use Left/Right arrows)
        let transportRow = NSStackView()
        transportRow.orientation = .horizontal
        transportRow.alignment = .centerY
        transportRow.spacing = 12

        playButton = CirclePlayButton(target: self, action: #selector(togglePlayPause))

        scrubber = WaveformScrubberView()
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
        scrubber.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
        timeLabel.font = Theme.monoTimeFont
        timeLabel.textColor = Theme.textSecondary
        timeLabel.alignment = .right
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)

        rateButton = PillButton(title: "1×", symbol: nil, style: .ghost, target: self, action: #selector(cyclePlaybackRate))
        rateButton.horizontalPadding = 9
        rateButton.buttonHeight = 26
        rateButton.cornerRadius = 7
        rateButton.customFont = Theme.monoTimeFont
        rateButton.toolTip = "Oynatma hızı"

        transportRow.addArrangedSubview(playButton)
        transportRow.addArrangedSubview(scrubber)
        transportRow.addArrangedSubview(timeLabel)
        transportRow.addArrangedSubview(rateButton)
        loadedPlayerStack.addArrangedSubview(transportRow)
        transportRow.widthAnchor.constraint(equalTo: loadedPlayerStack.widthAnchor).isActive = true

        // 3. Transcript Editor Card (Toolbar + Scrollable TextView)
        editorCard = SurfaceCardView()
        editorCard.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(editorCard)
        editorCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        editorCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true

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

        searchField = NSSearchField()
        searchField.placeholderString = "Ara… (⌘F)"
        searchField.controlSize = .small
        searchField.font = Theme.smallMetaFont
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchFieldSubmitted)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 185).isActive = true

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

        let tbSpacer = NSView()
        tbSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toolbarStack = NSStackView(views: [
            editToggleButton, resumeFollowButton, tbSpacer,
            searchField, searchCountLabel, searchPrevButton, searchNextButton
        ])
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 6
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(toolbarStack)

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
            toolbarView.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            toolbarView.topAnchor.constraint(equalTo: editorCard.topAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 40),

            toolbarStack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 14),
            toolbarStack.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -14),
            toolbarStack.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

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

        // 4. Minimal Bottom Footer Row
        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 10

        footerHintLabel = NSTextField(labelWithString: "")
        footerHintLabel.font = Theme.smallMetaFont
        footerHintLabel.textColor = Theme.textSecondary
        footerHintLabel.lineBreakMode = .byTruncatingTail
        footerHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        copyButton = PillButton(title: "Kopyala", symbol: "doc.on.doc", style: .secondary, target: self, action: #selector(copyAll))
        saveButton = PillButton(title: "TXT Kaydet…", symbol: "square.and.arrow.down", style: .secondary, target: self, action: #selector(saveTXT))
        saveButton.keyEquivalent = "s"

        footerRow.addArrangedSubview(footerHintLabel)
        footerRow.addArrangedSubview(footerSpacer)
        footerRow.addArrangedSubview(copyButton)
        footerRow.addArrangedSubview(saveButton)
        rootStack.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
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

    // MARK: - Persistence

    private func persist() {
        do {
            try fm.createDirectory(at: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try textView.string.write(to: draftTextURL, atomically: true, encoding: .utf8)
            var docToSave = document
            docToSave.text = textView.string
            let session = SavedSession(
                audioPath: source?.path,
                micTrackPath: micTrackURL?.path,
                sysTrackPath: sysTrackURL?.path,
                document: docToSave
            )
            let data = try JSONEncoder().encode(session)
            try data.write(to: sessionJSONURL, options: .atomic)
        } catch {
            footerHintLabel.stringValue = "Otomatik saklama başarısız; metni TXT olarak kaydedin."
        }
    }

    private func restoreSession() {
        let candidateSessionURL = fm.fileExists(atPath: sessionJSONURL.path)
            ? sessionJSONURL
            : legacySupportDir.appendingPathComponent("son-oturum.json")

        if let data = try? Data(contentsOf: candidateSessionURL),
           let session = try? JSONDecoder().decode(SavedSession.self, from: data) {
            micTrackURL = session.micTrackPath.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            sysTrackURL = session.sysTrackPath.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            document = session.document
            setProgrammaticText(session.document.text)
            if let path = session.audioPath, fm.fileExists(atPath: path) {
                setSource(URL(fileURLWithPath: path), resetTranscriptTiming: false, clearDualTracks: false)
            }
            return
        }

        let candidateDraftURL = fm.fileExists(atPath: draftTextURL.path)
            ? draftTextURL
            : legacySupportDir.appendingPathComponent("son-metin.txt")
        if let text = try? String(contentsOf: candidateDraftURL, encoding: .utf8), !text.isEmpty {
            document = TranscriptDocument(text: text, segments: [], words: [])
            setProgrammaticText(text)
        }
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
        if !textView.string.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Yeni bir kayda başlansın mı?"
            alert.informativeText = "Kayıt tamamlandığında metin alanındaki mevcut içerik yeni deşifre ile değiştirilecek. Saklamak istiyorsanız önce TXT olarak kaydedin."
            alert.addButton(withTitle: "Kayda başla")
            alert.addButton(withTitle: "Vazgeç")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        teardownPlayer()
        hasTransientErrorBadge = false
        isTransitioningRecording = true
        latestMicMeter = 0
        latestSysMeter = 0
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
                if let url = self.source, fm.fileExists(atPath: url.path) {
                    self.loadAudio(url: url)
                }
                self.refreshUI()
                self.showCaptureError(error)
            }
        }
    }

    private func updateRecordingBadge() {
        if captureSource == .meetingBoth {
            let micMark = latestMicMeter > 0.09 ? "✓" : "·"
            let sysMark = latestSysMeter > 0.09 ? "✓" : "·"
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
                self.micTrackURL = captureResult.micTrackURL
                self.sysTrackURL = captureResult.sysTrackURL
                self.setSource(captureResult.playbackURL, resetTranscriptTiming: true, clearDualTracks: false)

                if captureResult.source == .meetingBoth && !captureResult.systemAudioDetected {
                    self.updateFooterHint(
                        temporaryFeedback: "Sistem sesi algılanamadı; yalnızca mikrofon deşifre ediliyor. Sistem Sesi Kaydı iznini kontrol edin.",
                        isWarning: true
                    )
                }

                if autoTranscribe {
                    self.startTranscription(skipOverwritePrompt: true)
                }
            case .failure(let error):
                if let url = self.source, fm.fileExists(atPath: url.path) {
                    self.loadAudio(url: url)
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

    private func setSource(_ url: URL, resetTranscriptTiming: Bool = true, clearDualTracks: Bool = true) {
        source = url
        fileNameLabel.stringValue = url.lastPathComponent
        fileNameLabel.toolTip = url.path
        hasTransientErrorBadge = false

        if clearDualTracks {
            micTrackURL = nil
            sysTrackURL = nil
        }

        if resetTranscriptTiming && !document.words.isEmpty && document.text != textView.string {
            document.words = []
            document.segments = []
        }

        loadAudio(url: url)
        persist()
        refreshUI()
    }

    private func loadAudio(url: URL) {
        teardownPlayer()

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer
        self.isPlaying = false
        self.isAutoScrollPaused = false
        self.audioDuration = 0
        self.scrubber.duration = 0
        self.scrubber.currentTime = 0
        self.scrubber.peaks = []
        self.timeLabel.stringValue = "00:00 / 00:00"

        Task { @MainActor [weak self] in
            let loadedDuration = (try? await asset.load(.duration)) ?? .zero
            let sec = CMTimeGetSeconds(loadedDuration)
            guard let self, self.player === avPlayer else { return }
            if sec.isFinite && sec > 0 {
                self.audioDuration = sec
                self.scrubber.duration = sec
                self.timeLabel.stringValue = "00:00 / \(self.formatTime(sec))"
                self.refreshUI()
            }
        }

        waveformGeneration += 1
        let gen = waveformGeneration
        WaveformExtractor.extractAsync(from: url, barCount: 180) { [weak self] bars in
            guard let self, self.waveformGeneration == gen, self.player === avPlayer else { return }
            self.scrubber.peaks = bars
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
        persist()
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
                self?.setSource(url, clearDualTracks: true)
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
            alert.messageText = "Yeni bir metne başlansın mı?"
            alert.informativeText = "Metin alanındaki içerik yeni kayıtla değiştirilecek. Saklamak istiyorsanız önce TXT olarak kaydedin."
            alert.addButton(withTitle: "Yeni metne başla")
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
        persist()

        isBusy = true
        startedAt = Date()
        let task = TaskControl()
        control = task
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
                            self.document = partialDoc
                            self.setProgrammaticText(partialDoc.text)
                            self.persist()
                            self.refreshUI()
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
                    self.document = finalDoc
                    self.setProgrammaticText(finalDoc.text)
                    self.persist()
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
        panel.nameFieldStringValue = (source?.deletingPathExtension().lastPathComponent ?? "MicMan-metin") + ".txt"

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

    // MARK: - Helpers & App Lifecycle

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
        persist()
        return .terminateNow
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        if isBusy || isRecording { return false }
        setSource(URL(fileURLWithPath: filename), clearDualTracks: true)
        return true
    }
}
