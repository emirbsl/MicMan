import Cocoa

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
