import Foundation
import AVFoundation
import Darwin

struct LocalError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

let fm = FileManager.default

/// Reads the original audio read-only via AVFoundation and writes bounded 5-minute 16 kHz mono PCM WAV chunks
/// with a 2-second overlap. Dead-silent chunks are skipped while preserving exact slot indices in filenames.
func prepareAudio(_ source: URL, _ directory: URL) throws {
    let asset = AVURLAsset(url: source)
    guard let track = asset.tracks(withMediaType: .audio).first else {
        throw LocalError("Bu dosyada okunabilir ses bulunamadı. Dosyanın M4A, MP3 veya WAV olduğundan emin olun.")
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ])
    guard reader.canAdd(output) else { throw LocalError("Ses biçimi çözülemedi.") }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? LocalError("Ses dosyası açılamadı.") }

    let limit = 16000 * 2 * 300
    let overlap = 16000 * 2 * 2
    var pending = Data(), slotIndex = 0, writtenCount = 0, totalBytes = 0, emitted = false

    func maxPeak(_ pcm: Data) -> Int32 {
        var peak: Int32 = 0
        pcm.withUnsafeBytes { raw in
            let ints = raw.bindMemory(to: Int16.self)
            var idx = 0
            while idx < ints.count {
                let s = ints[idx]
                let v = s == Int16.min ? Int32(32768) : abs(Int32(s))
                if v > peak { peak = v }
                idx += 4
            }
        }
        return peak
    }

    func writeChunk(_ pcm: Data, index: Int) throws {
        var wav = Data()
        func ascii(_ s: String) { wav.append(s.data(using: .ascii)!) }
        func number<T: FixedWidthInteger>(_ n: T) {
            var v = n.littleEndian
            withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) }
        }
        ascii("RIFF"); number(UInt32(36 + pcm.count)); ascii("WAVEfmt ")
        number(UInt32(16)); number(UInt16(1)); number(UInt16(1)); number(UInt32(16000))
        number(UInt32(32000)); number(UInt16(2)); number(UInt16(16)); ascii("data"); number(UInt32(pcm.count))
        wav.append(pcm)
        try wav.write(to: directory.appendingPathComponent(String(format: "%05d.wav", index)), options: .atomic)
        writtenCount += 1
    }

    while let sample = output.copyNextSampleBuffer() {
        try autoreleasepool {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw LocalError("Ses verisi okunamadı.") }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            let result = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            guard result == kCMBlockBufferNoErr else { throw LocalError("Ses verisi dönüştürülemedi.") }
            totalBytes += data.count
            pending.append(data)
            while pending.count >= limit {
                let slice = Data(pending.prefix(limit))
                if maxPeak(slice) >= 120 {
                    try writeChunk(slice, index: slotIndex)
                }
                slotIndex += 1
                pending = Data(pending.dropFirst(limit - overlap))
                emitted = true
            }
        }
    }
    guard reader.status == .completed else { throw reader.error ?? LocalError("Ses dosyası eksik veya hasarlı.") }
    if !pending.isEmpty && (!emitted || pending.count > overlap) {
        if maxPeak(pending) >= 120 || writtenCount == 0 {
            try writeChunk(pending, index: slotIndex)
        }
    }
    guard writtenCount > 0, totalBytes > 0 else { throw LocalError("Ses dosyasında konuşma verisi bulunamadı.") }
}

/// Manages subprocess execution and clean cancellation for transcription jobs.
final class TaskControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }

    func check() throws {
        if isCancelled {
            throw LocalError("İşlem iptal edildi. Tamamlanan bölümler metin alanında bırakıldı.")
        }
    }

    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        if let p, p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
    }

    func run(_ executable: URL, _ args: [String], log: URL, environment: [String: String]? = nil) throws -> Int32 {
        try check()
        fm.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }

        let p = Process()
        p.executableURL = executable
        p.arguments = args
        p.standardOutput = handle
        p.standardError = handle
        p.standardInput = FileHandle.nullDevice
        if let environment { p.environment = environment }

        lock.lock()
        if cancelled { lock.unlock(); try check() }
        do {
            try p.run()
            process = p
            lock.unlock()
        } catch {
            lock.unlock()
            throw error
        }

        p.waitUntilExit()
        lock.lock(); process = nil; lock.unlock()
        try check()
        return p.terminationStatus
    }
}

// MARK: - Whisper JSON Parsing, Anti-Hallucination & Speaker Merge

private struct WhisperJSON: Decodable {
    let transcription: [WhisperSegment]
}

private struct WhisperSegment: Decodable {
    let offsets: WhisperOffsets
    let text: String
    let tokens: [WhisperToken]?
}

private struct WhisperOffsets: Decodable {
    let from: Int
    let to: Int
}

private struct WhisperToken: Decodable {
    let text: String
    let offsets: WhisperOffsets?
}

struct RawWord {
    var text: String
    var start: Double
    var end: Double
}

struct RawSegment {
    var words: [RawWord]
    var start: Double
    var end: Double
    var speaker: String?
}

private func stripInternalTags(_ input: String) -> String {
    var out = input
    if out.contains("[_") {
        out = out.replacingOccurrences(of: #"\[_[^\]]*\]"#, with: "", options: .regularExpression)
    }
    return out
}

private func normalizeTurkishKey(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "tr_TR"))
        .filter { $0.isLetter || $0.isNumber }
}

private func parseChunkSegments(from jsonURL: URL, chunkOffsetSec: Double, speaker: String?) throws -> [RawSegment] {
    let data = try Data(contentsOf: jsonURL)
    let decoded = try JSONDecoder().decode(WhisperJSON.self, from: data)
    var rawSegments: [RawSegment] = []

    for seg in decoded.transcription {
        let segStart = max(0, Double(seg.offsets.from) / 1000.0 + chunkOffsetSec)
        let segEnd = max(segStart, Double(seg.offsets.to) / 1000.0 + chunkOffsetSec)

        var words: [RawWord] = []

        if let tokens = seg.tokens, !tokens.isEmpty {
            var currentText = ""
            var currentStart = segStart
            var currentEnd = segStart
            var hasTiming = false

            func flushWord() {
                let cleaned = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    words.append(RawWord(text: cleaned, start: currentStart, end: max(currentStart, currentEnd)))
                }
                currentText = ""
                hasTiming = false
            }

            for tok in tokens {
                let cleanedTok = stripInternalTags(tok.text)
                if cleanedTok.isEmpty { continue }

                let startsWithSpace = cleanedTok.first?.isWhitespace == true
                let content = cleanedTok.trimmingCharacters(in: .whitespacesAndNewlines)
                if content.isEmpty {
                    flushWord()
                    continue
                }

                let tStart: Double? = tok.offsets.map { Double($0.from) / 1000.0 + chunkOffsetSec }
                let tEnd: Double? = tok.offsets.map { Double($0.to) / 1000.0 + chunkOffsetSec }

                if startsWithSpace && !currentText.isEmpty {
                    flushWord()
                }

                if currentText.isEmpty {
                    currentText = content
                    if let tStart, let tEnd {
                        currentStart = max(segStart, min(segEnd, tStart))
                        currentEnd = max(currentStart, min(segEnd, tEnd))
                        hasTiming = true
                    } else {
                        currentStart = segStart
                        currentEnd = segStart
                        hasTiming = false
                    }
                } else {
                    currentText += content
                    if let tEnd {
                        currentEnd = max(currentStart, min(segEnd, tEnd))
                        if !hasTiming, let tStart {
                            currentStart = max(segStart, min(segEnd, tStart))
                            hasTiming = true
                        }
                    }
                }
            }
            flushWord()
        }

        let hasDistinctTokenTiming = words.contains { $0.end - $0.start > 0.01 }
            && (words.count <= 1 || (words.last!.start - words.first!.start) > 0.01)

        if words.isEmpty || !hasDistinctTokenTiming {
            let cleanSegText = stripInternalTags(seg.text).trimmingCharacters(in: .whitespacesAndNewlines)
            let splitWords = cleanSegText.split(whereSeparator: \.isWhitespace).map(String.init)
            if splitWords.isEmpty { continue }
            let totalChars = max(1, splitWords.reduce(0) { $0 + max(1, $1.count) })
            let span = max(0.05 * Double(splitWords.count), segEnd - segStart)
            var cursorTime = segStart
            words = splitWords.map { w in
                let weight = Double(max(1, w.count)) / Double(totalChars)
                let wStart = cursorTime
                let wEnd = min(segEnd > segStart ? segEnd : segStart + span, wStart + span * weight)
                cursorTime = wEnd
                return RawWord(text: w, start: wStart, end: max(wStart + 0.04, wEnd))
            }
        } else {
            for i in words.indices {
                var s = max(segStart, min(segEnd, words[i].start))
                if i > 0 {
                    s = max(s, words[i - 1].start)
                }
                let e = min(segEnd, max(s + 0.06, words[i].end))
                words[i].start = s
                words[i].end = max(s, e)
            }
        }

        if !words.isEmpty {
            rawSegments.append(RawSegment(words: words, start: segStart, end: max(segEnd, words.last!.end), speaker: speaker))
        }
    }

    return cleanHallucinations(rawSegments)
}

/// Drops common Whisper silence hallucinations and collapses consecutive identical repeat loops.
private func cleanHallucinations(_ segments: [RawSegment]) -> [RawSegment] {
    let knownArtifacts: Set<String> = [
        "aboneolmayıunutmayın",
        "aboneolmayiunutmayin",
        "izlediğiniziçinteşekkürler",
        "izlediginizicintesekkurler",
        "dinlediğiniziçinteşekkürler",
        "altyazımk",
        "altyazimk",
        "kapıtıklamasesi",
        "kapitiklamasesi"
    ]

    var filtered: [RawSegment] = []
    for seg in segments {
        let joined = seg.words.map { $0.text }.joined(separator: " ")
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && seg.words.count <= 5 {
            continue
        }
        let normWhole = normalizeTurkishKey(joined)
        if normWhole.isEmpty || knownArtifacts.contains(normWhole) {
            continue
        }
        filtered.append(seg)
    }

    // Collapse runs of >= 3 consecutive identical short phrases (e.g. "anlayabiliyor mu?" x 19)
    var result: [RawSegment] = []
    var idx = 0
    while idx < filtered.count {
        let seg = filtered[idx]
        let key = seg.words.map { normalizeTurkishKey($0.text) }.joined(separator: " ")
        var runEnd = idx + 1
        while runEnd < filtered.count {
            let nextKey = filtered[runEnd].words.map { normalizeTurkishKey($0.text) }.joined(separator: " ")
            if nextKey == key {
                runEnd += 1
            } else {
                break
            }
        }
        let runLength = runEnd - idx
        if runLength >= 3 && seg.words.count <= 6 {
            result.append(seg) // keep only 1 instance of the loop
        } else {
            for k in idx..<runEnd {
                result.append(filtered[k])
            }
        }
        idx = runEnd
    }
    return result
}

private func mergeChunkSegments(_ existingChunks: [[RawSegment]], newChunk: [RawSegment]) -> [[RawSegment]] {
    let previousWords = existingChunks.flatMap { $0 }.flatMap { $0.words }.map { $0.text }
    let incomingWords = newChunk.flatMap { $0.words }.map { $0.text }

    var skip = 0
    let maximum = min(40, min(previousWords.count, incomingWords.count))
    if maximum > 0 {
        let prevKeys = previousWords.suffix(maximum).map(normalizeTurkishKey)
        let nextKeys = incomingWords.prefix(maximum).map(normalizeTurkishKey)
        for n in (1...maximum).reversed() {
            if Array(prevKeys.suffix(n)) == Array(nextKeys.prefix(n)) {
                skip = n
                break
            }
        }
    }

    var remainingToSkip = skip
    var trimmedChunk: [RawSegment] = []
    for seg in newChunk {
        if remainingToSkip >= seg.words.count {
            remainingToSkip -= seg.words.count
            continue
        } else if remainingToSkip > 0 {
            let kept = Array(seg.words.dropFirst(remainingToSkip))
            remainingToSkip = 0
            if let first = kept.first, let last = kept.last {
                trimmedChunk.append(RawSegment(words: kept, start: first.start, end: max(seg.end, last.end), speaker: seg.speaker))
            }
        } else {
            trimmedChunk.append(seg)
        }
    }

    var updated = existingChunks
    if !trimmedChunk.isEmpty {
        updated.append(trimmedChunk)
    }
    return updated
}

/// Drops acoustic echo bleed when both microphone and system audio capture the exact same phrase simultaneously.
private func removeEchoBleed(micSegments: [RawSegment], sysSegments: [RawSegment]) -> [RawSegment] {
    var keepMic = [Bool](repeating: true, count: micSegments.count)
    var keepSys = [Bool](repeating: true, count: sysSegments.count)

    func keySet(_ seg: RawSegment) -> Set<String> {
        Set(seg.words.map { normalizeTurkishKey($0.text) }.filter { $0.count >= 2 })
    }

    for (mi, m) in micSegments.enumerated() where m.words.count >= 3 {
        let mKeys = keySet(m)
        guard mKeys.count >= 3 else { continue }
        for (si, s) in sysSegments.enumerated() where keepSys[si] && s.words.count >= 3 {
            if abs(m.start - s.start) > 2.2 && (m.end < s.start - 1.5 || s.end < m.start - 1.5) {
                continue
            }
            let sKeys = keySet(s)
            guard sKeys.count >= 3 else { continue }
            let overlap = mKeys.intersection(sKeys).count
            let minSize = min(mKeys.count, sKeys.count)
            if Double(overlap) / Double(minSize) >= 0.65 {
                if m.words.count <= s.words.count {
                    keepMic[mi] = false
                } else {
                    keepSys[si] = false
                }
            }
        }
    }

    var combined: [RawSegment] = []
    for (i, m) in micSegments.enumerated() where keepMic[i] { combined.append(m) }
    for (i, s) in sysSegments.enumerated() where keepSys[i] { combined.append(s) }
    return combined.sorted { lhs, rhs in
        if abs(lhs.start - rhs.start) > 0.05 { return lhs.start < rhs.start }
        return lhs.end < rhs.end
    }
}

private func formatHeaderTimestamp(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let h = total / 3600
    let m = (total / 60) % 60
    let s = total % 60
    return h > 0 ? String(format: "[%d:%02d:%02d]", h, m, s) : String(format: "[%02d:%02d]", m, s)
}

private func buildDocument(from rawSegments: [RawSegment]) -> TranscriptDocument {
    var fullText = ""
    var utf16Cursor = 0
    var timedSegments: [TimedSegment] = []
    var timedWords: [TimedWord] = []

    func appendPiece(_ piece: String) {
        fullText.append(piece)
        utf16Cursor += (piece as NSString).length
    }

    var lastSpeaker: String? = nil
    var lastEnd: Double = -100
    var lastHeaderTime: Double = -100
    let hasSpeakers = rawSegments.contains { $0.speaker != nil }

    for (idx, seg) in rawSegments.enumerated() {
        if seg.words.isEmpty { continue }

        let needHeader: Bool
        if hasSpeakers {
            let speakerChanged = seg.speaker != lastSpeaker
            let longGap = (seg.start - lastEnd) >= 12.0
            needHeader = (idx == 0) || speakerChanged || longGap
        } else {
            let pauseGap = (seg.start - lastEnd) >= 3.2
            let periodic = (seg.start - lastHeaderTime) >= 45.0
            needHeader = (idx == 0) || pauseGap || periodic
        }

        var headerLoc: Int?
        var headerLen: Int?

        if needHeader {
            if !fullText.isEmpty {
                appendPiece("\n\n")
            }
            let ts = formatHeaderTimestamp(seg.start)
            let headerText = seg.speaker.map { "\(ts) \($0)" } ?? ts
            let hStart = utf16Cursor
            appendPiece(headerText)
            headerLoc = hStart
            headerLen = utf16Cursor - hStart
            appendPiece("\n")
            lastHeaderTime = seg.start
        } else if !fullText.isEmpty {
            appendPiece("\n")
        }

        let segLocation = utf16Cursor
        let wordStartIndex = timedWords.count

        for (wIdx, word) in seg.words.enumerated() {
            if wIdx > 0 {
                appendPiece(" ")
            }
            let wordLocation = utf16Cursor
            appendPiece(word.text)
            let wordLength = utf16Cursor - wordLocation
            timedWords.append(TimedWord(
                text: word.text,
                start: word.start,
                end: word.end,
                location: wordLocation,
                length: wordLength
            ))
        }

        let segLength = utf16Cursor - segLocation
        timedSegments.append(TimedSegment(
            start: seg.start,
            end: seg.end,
            location: segLocation,
            length: segLength,
            wordStartIndex: wordStartIndex,
            wordCount: seg.words.count,
            speaker: seg.speaker,
            headerLocation: headerLoc,
            headerLength: headerLen
        ))

        lastSpeaker = seg.speaker
        lastEnd = max(lastEnd, seg.end)
    }

    return TranscriptDocument(text: fullText, segments: timedSegments, words: timedWords)
}

// MARK: - Transcription Entry Points

private func runWhisperPipeline(
    source: URL,
    speaker: String?,
    progressStart: Double,
    progressEnd: Double,
    control: TaskControl,
    update: @escaping (String, Double, [RawSegment]?) -> Void
) throws -> [RawSegment] {
    guard let resources = Bundle.main.resourceURL, let executable = Bundle.main.executableURL else {
        throw LocalError("Uygulama paketi açılamadı.")
    }
    let model = resources.appendingPathComponent("ggml-small-q5_1.bin")
    let cli = resources.appendingPathComponent("whisper-cli")
    guard fm.fileExists(atPath: model.path), fm.isExecutableFile(atPath: cli.path) else {
        throw LocalError("Yerel model veya ses motoru eksik. Uygulama paketini yeniden kurun.")
    }

    let temp = fm.temporaryDirectory.appendingPathComponent("TurkceDesifre-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: temp) }

    let log = temp.appendingPathComponent("islem.log")
    let prefixLabel = speaker.map { "\($0) hazırlanıyor…" } ?? "Ses hazırlanıyor…"
    update(prefixLabel, progressStart, nil)
    let preparation = try control.run(executable, ["--prepare", source.path, temp.path], log: log)
    guard preparation == 0 else {
        let reason = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        throw LocalError("Ses dosyası okunamadı. Dosya hasarlı, korumalı veya desteklenmeyen bir biçimde olabilir.\n" + String(reason.suffix(700)))
    }

    let chunks = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "wav" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var chunkSegments: [[RawSegment]] = []
    let span = progressEnd - progressStart

    for (index, chunk) in chunks.enumerated() {
        try control.check()
        let slotIdx = Int(chunk.deletingPathExtension().lastPathComponent) ?? index
        let who = speaker.map { "\($0) • " } ?? ""
        let label = chunks.count > 1
            ? "\(who)Türkçe metne dönüştürülüyor — bölüm \(index + 1)/\(chunks.count)"
            : "\(who)Türkçe metne dönüştürülüyor…"
        let fracStart = progressStart + span * (Double(index) / Double(max(1, chunks.count)))
        update(label, fracStart, nil)

        let prefix = temp.appendingPathComponent("sonuc")
        let arguments = [
            "-m", model.path,
            "-f", chunk.path,
            "-l", "tr",
            "-t", "4",
            "-mc", "64",
            "-nth", "0.65",
            "-et", "2.2",
            "-ojf",
            "-of", prefix.path,
            "-np", "-pp"
        ]
        var env = ProcessInfo.processInfo.environment
        env["GGML_METAL_PATH_RESOURCES"] = resources.path

        var status = try control.run(cli, arguments, log: log, environment: env)
        if status != 0 {
            update("GPU kullanılamadı; işlemciyle yeniden deneniyor…", fracStart, nil)
            status = try control.run(cli, arguments + ["-ng"], log: log, environment: env)
        }
        guard status == 0 else {
            throw LocalError("Konuşma tanıma tamamlanamadı. Yeterli boş disk alanı olduğundan emin olun ve diğer ağır uygulamaları kapatıp yeniden deneyin.")
        }

        let jsonURL = prefix.appendingPathExtension("json")
        guard fm.fileExists(atPath: jsonURL.path) else {
            throw LocalError("Ses motoru zaman damgalı metin üretemedi. Başka bir kayıtla yeniden deneyin.")
        }

        let parsed = try parseChunkSegments(from: jsonURL, chunkOffsetSec: Double(slotIdx) * 298.0, speaker: speaker)
        chunkSegments = mergeChunkSegments(chunkSegments, newChunk: parsed)
        let fracDone = progressStart + span * (Double(index + 1) / Double(max(1, chunks.count)))
        update(label, fracDone, chunkSegments.flatMap { $0 })

        try? fm.removeItem(at: chunk)
        try? fm.removeItem(at: jsonURL)
    }

    try control.check()
    return chunkSegments.flatMap { $0 }
}

/// Transcribes a single audio file and formats it with timestamp headers.
func transcribe(_ source: URL, control: TaskControl, update: @escaping (String, Double, TranscriptDocument?) -> Void) throws -> TranscriptDocument {
    let rawSegments = try runWhisperPipeline(
        source: source,
        speaker: nil,
        progressStart: 0.0,
        progressEnd: 1.0,
        control: control
    ) { msg, frac, partial in
        let doc = partial.map { buildDocument(from: $0) }
        update(msg, frac, doc)
    }
    let finalDoc = buildDocument(from: rawSegments)
    guard !finalDoc.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw LocalError("Bu kayıtta anlaşılabilir konuşma bulunamadı.")
    }
    return finalDoc
}

/// Transcribes dual meeting tracks (`Ben` = microphone, `Karşı Taraf` = system audio) and merges them chronologically.
func transcribeDualTrack(
    micURL: URL?,
    sysURL: URL?,
    fallbackURL: URL,
    control: TaskControl,
    update: @escaping (String, Double, TranscriptDocument?) -> Void
) throws -> TranscriptDocument {
    let hasMic = micURL.map { fm.fileExists(atPath: $0.path) } ?? false
    let hasSys = sysURL.map { fm.fileExists(atPath: $0.path) } ?? false

    if hasMic && hasSys, let micURL, let sysURL {
        var micSegments: [RawSegment] = []
        do {
            micSegments = try runWhisperPipeline(
                source: micURL,
                speaker: "Ben",
                progressStart: 0.0,
                progressEnd: 0.5,
                control: control
            ) { msg, frac, partial in
                let doc = partial.map { buildDocument(from: $0) }
                update(msg, frac, doc)
            }
        } catch let err as LocalError where err.message.contains("anlaşılabilir konuşma") || err.message.contains("konuşma verisi") {
            micSegments = []
        }

        try control.check()

        var sysSegments: [RawSegment] = []
        do {
            sysSegments = try runWhisperPipeline(
                source: sysURL,
                speaker: "Karşı Taraf",
                progressStart: 0.5,
                progressEnd: 1.0,
                control: control
            ) { msg, frac, partialSys in
                if let partialSys {
                    let merged = removeEchoBleed(micSegments: micSegments, sysSegments: partialSys)
                    update(msg, frac, buildDocument(from: merged))
                } else {
                    update(msg, frac, nil)
                }
            }
        } catch let err as LocalError where err.message.contains("anlaşılabilir konuşma") || err.message.contains("konuşma verisi") {
            sysSegments = []
        }

        try control.check()
        let merged = removeEchoBleed(micSegments: micSegments, sysSegments: sysSegments)
        let finalDoc = buildDocument(from: merged)
        guard !finalDoc.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalError("Bu kayıtta anlaşılabilir konuşma bulunamadı.")
        }
        return finalDoc
    }

    if hasMic, let micURL {
        let segs = try runWhisperPipeline(
            source: micURL,
            speaker: "Ben",
            progressStart: 0.0,
            progressEnd: 1.0,
            control: control
        ) { msg, frac, partial in
            update(msg, frac, partial.map { buildDocument(from: $0) })
        }
        let doc = buildDocument(from: segs)
        guard !doc.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalError("Bu kayıtta anlaşılabilir konuşma bulunamadı.")
        }
        return doc
    }

    return try transcribe(fallbackURL, control: control, update: update)
}
