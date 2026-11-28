import Cocoa
import AVFoundation

let args = CommandLine.arguments

if args.count == 4 && args[1] == "--prepare" {
    do {
        try prepareAudio(URL(fileURLWithPath: args[2]), URL(fileURLWithPath: args[3]))
        exit(0)
    } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
    }
}

if args.count == 3 && args[1] == "--waveform-test" {
    do {
        let bars = try WaveformExtractor.extract(from: URL(fileURLWithPath: args[2]), barCount: 160)
        let minBar = bars.min() ?? 0
        let maxBar = bars.max() ?? 0
        print("Waveform bars: \(bars.count), min: \(String(format: "%.3f", minBar)), max: \(String(format: "%.3f", maxBar))")
        print("Sample: \(bars.prefix(12).map { String(format: "%.2f", $0) }.joined(separator: ", "))")
        exit(0)
    } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
    }
}

if args.count == 2 && args[1] == "--tap-test" {
    if #available(macOS 14.2, *) {
        print(CoreAudioSystemTap.probeAvailability())
    } else {
        print("CoreAudio Process Tap requires macOS 14.2+")
    }
    exit(0)
}

if args.count == 2 && args[1] == "--scroll-test" {
    let (scroll, textView) = SyncedTextView.makeScrollableEditor()
    scroll.frame = NSRect(x: 0, y: 0, width: 820, height: 340)
    scroll.layoutSubtreeIfNeeded()
    let sample = (1...320).map { "[\(String(format: "%02d:%02d", $0 / 12, ($0 * 5) % 60))] Karşı Taraf\nBu bir uzun toplantı deşifresi kaydırma testi satırıdır numara \($0)." }.joined(separator: "\n\n")
    textView.string = sample
    textView.refreshDocumentSize()
    let docHeight = textView.frame.height
    let clipHeight = scroll.contentView.bounds.height
    print("Scroll test -> docHeight: \(Int(docHeight)), clipHeight: \(Int(clipHeight))")
    guard docHeight > 4000, docHeight > clipHeight * 8 else {
        fputs("Scroll test failed: document height did not expand beyond viewport.\n", stderr)
        exit(1)
    }
    print("SCROLL TEST PASSED")
    exit(0)
}

if args.count == 2 && args[1] == "--layout-test" {
    _ = NSApplication.shared
    let d = AppDelegate()
    guard d.verifyResponsiveLayout() else { exit(1) }
    print("LAYOUT TEST PASSED")
    exit(0)
}

if args.count == 2 && args[1] == "--library-test" {
    let tmpDir = fm.temporaryDirectory.appendingPathComponent("MicManLibTest-" + UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: tmpDir) }
    do {
        let store = LibraryStore(rootDir: tmpDir)
        let dummyAudio = tmpDir.appendingPathComponent("sample.m4a")
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try Data("test-audio".utf8).write(to: dummyAudio)
        let doc = TranscriptDocument(text: "Merhaba Mic Man testi", segments: [], words: [])
        let item = try store.addRecording(
            title: "Test Kaydı",
            origin: .microphone,
            sourceAudioURL: dummyAudio,
            moveAudio: false,
            duration: 12.5,
            miniPeaks: [0.2, 0.8, 0.4],
            document: doc
        )
        store.renameItem(item.id, to: "Güncellenen Kayıt")
        let reloaded = LibraryStore(rootDir: tmpDir).loadItems()
        guard reloaded.count == 1, reloaded[0].title == "Güncellenen Kayıt", reloaded[0].wordCount == 4 else {
            fputs("Library test failed: unexpected reloaded item\n", stderr)
            exit(1)
        }
        let loadedDoc = store.loadDocument(for: reloaded[0])
        guard loadedDoc.text == "Merhaba Mic Man testi" else {
            fputs("Library test failed: document mismatch\n", stderr)
            exit(1)
        }
        store.deleteItem(item.id)
        guard store.allItems().isEmpty else {
            fputs("Library test failed: item not deleted\n", stderr)
            exit(1)
        }
        print("LIBRARY TEST PASSED")
        exit(0)
    } catch {
        fputs("Library test error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if args.count == 3 && args[1] == "--meeting-test" {
    let sampleURL = URL(fileURLWithPath: args[2])
    let tmpDir = fm.temporaryDirectory.appendingPathComponent("MicManMeetingTest-" + UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: tmpDir) }
    do {
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let asset = AVURLAsset(url: sampleURL)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            fputs("Meeting test failed: sample audio has no audio track\n", stderr)
            exit(1)
        }
        let totalSec = CMTimeGetSeconds(asset.duration)
        guard totalSec.isFinite && totalSec >= 10.5 else {
            fputs("Meeting test failed: sample audio too short (\(totalSec)s)\n", stderr)
            exit(1)
        }

        func exportSlice(comp: AVMutableComposition, to outURL: URL) throws {
            guard let exp = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
                throw LocalError("Export session creation failed")
            }
            exp.outputURL = outURL
            exp.outputFileType = .m4a
            let sem = DispatchSemaphore(value: 0)
            exp.exportAsynchronously { sem.signal() }
            sem.wait()
            if exp.status != .completed {
                throw exp.error ?? LocalError("Export failed")
            }
        }

        // ben.m4a: 0..5.0s
        let benURL = tmpDir.appendingPathComponent("ben.m4a")
        let benComp = AVMutableComposition()
        let benTrack = benComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try benTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: CMTime(seconds: 5.0, preferredTimescale: 600)),
            of: track,
            at: .zero
        )
        try exportSlice(comp: benComp, to: benURL)

        // karsi.m4a: 5.5s silence + 5.0..11.0s audio (simulates other party speaking after user)
        let karsiURL = tmpDir.appendingPathComponent("karsi.m4a")
        let karsiComp = AVMutableComposition()
        let karsiTrack = karsiComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        karsiTrack.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 5.5, preferredTimescale: 600)))
        try karsiTrack.insertTimeRange(
            CMTimeRange(start: CMTime(seconds: 5.0, preferredTimescale: 600), duration: CMTime(seconds: 6.0, preferredTimescale: 600)),
            of: track,
            at: CMTime(seconds: 5.5, preferredTimescale: 600)
        )
        try exportSlice(comp: karsiComp, to: karsiURL)

        let mixedURL = tmpDir.appendingPathComponent("mixed.m4a")
        var mixResult: Result<URL, Error>?
        AudioCaptureManager.mixAudioTracks(micURL: benURL, sysURL: karsiURL, outputURL: mixedURL) { res in
            mixResult = res
        }
        while mixResult == nil {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        let finalMixed = try mixResult!.get()
        let mixedDuration = CMTimeGetSeconds(AVURLAsset(url: finalMixed).duration)
        print("Mixed track duration: \(String(format: "%.2f", mixedDuration))s")
        guard fm.fileExists(atPath: finalMixed.path), mixedDuration >= 10.0 else {
            fputs("Meeting test failed: invalid mixed track\n", stderr)
            exit(1)
        }

        let doc = try transcribeDualTrack(micURL: benURL, sysURL: karsiURL, fallbackURL: finalMixed, control: TaskControl()) { msg, _, _ in
            print(msg)
        }
        let hasBen = doc.segments.contains { $0.speaker == "Ben" }
        let hasKarsi = doc.segments.contains { $0.speaker == "Karşı Taraf" }
        print("Speakers detected -> Ben: \(hasBen), Karşı Taraf: \(hasKarsi), segments: \(doc.segments.count)")
        print(doc.text)
        guard hasBen && hasKarsi else {
            fputs("Meeting test failed: expected both Ben and Karşı Taraf speakers\n", stderr)
            exit(1)
        }
        print("MEETING TEST PASSED")
        exit(0)
    } catch {
        fputs("Meeting test error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if args.count == 4 && args[1] == "--transcribe-test" {
    do {
        let doc = try transcribe(URL(fileURLWithPath: args[2]), control: TaskControl()) { label, _, _ in
            print(label)
        }
        try doc.text.write(toFile: args[3], atomically: true, encoding: .utf8)
        let jsonData = try JSONEncoder().encode(doc)
        try jsonData.write(to: URL(fileURLWithPath: args[3] + ".json"), options: .atomic)
        print(doc.text)
        exit(0)
    } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
