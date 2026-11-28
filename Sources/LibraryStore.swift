import Foundation

enum RecordingOrigin: String, Codable {
    case microphone
    case systemAudio
    case meetingBoth
    case imported

    var symbolName: String {
        switch self {
        case .microphone: return "mic.fill"
        case .systemAudio: return "speaker.wave.2.fill"
        case .meetingBoth: return "person.2.wave.2.fill"
        case .imported: return "waveform"
        }
    }

    var defaultLabel: String {
        switch self {
        case .microphone: return "Mikrofon Kaydı"
        case .systemAudio: return "Sistem Kaydı"
        case .meetingBoth: return "Toplantı Kaydı"
        case .imported: return "Ses Kaydı"
        }
    }
}

struct RecordingItem: Codable, Equatable {
    let id: UUID
    var title: String
    let createdAt: Date
    var duration: Double
    let origin: RecordingOrigin
    var audioFileName: String
    var micTrackFileName: String?
    var sysTrackFileName: String?
    var wordCount: Int
    var miniPeaks: [Float]
}

/// Manages local persistent storage of audio files, dual speaker tracks, mini waveforms, and transcripts.
final class LibraryStore {
    let rootDir: URL
    private let indexURL: URL
    private var items: [RecordingItem] = []

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(rootDir: URL? = nil) {
        if let rootDir {
            self.rootDir = rootDir
        } else {
            self.rootDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("MicMan/Kutuphane", isDirectory: true)
        }
        self.indexURL = self.rootDir.appendingPathComponent("index.json")
    }

    func loadItems() -> [RecordingItem] {
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: indexURL.path),
           let data = try? Data(contentsOf: indexURL),
           let decoded = try? decoder.decode([RecordingItem].self, from: data) {
            items = decoded.sorted { $0.createdAt > $1.createdAt }
            return items
        }

        migrateLegacySessionIfNeeded()
        items.sort { $0.createdAt > $1.createdAt }
        return items
    }

    func allItems() -> [RecordingItem] {
        items
    }

    func item(withID id: UUID) -> RecordingItem? {
        items.first { $0.id == id }
    }

    func itemFolderURL(for item: RecordingItem) -> URL {
        rootDir.appendingPathComponent(item.id.uuidString, isDirectory: true)
    }

    func audioURL(for item: RecordingItem) -> URL? {
        guard !item.audioFileName.isEmpty else { return nil }
        let url = itemFolderURL(for: item).appendingPathComponent(item.audioFileName)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    func micTrackURL(for item: RecordingItem) -> URL? {
        guard let name = item.micTrackFileName, !name.isEmpty else { return nil }
        let url = itemFolderURL(for: item).appendingPathComponent(name)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    func sysTrackURL(for item: RecordingItem) -> URL? {
        guard let name = item.sysTrackFileName, !name.isEmpty else { return nil }
        let url = itemFolderURL(for: item).appendingPathComponent(name)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    func loadDocument(for item: RecordingItem) -> TranscriptDocument {
        let folder = itemFolderURL(for: item)
        let jsonURL = folder.appendingPathComponent("transkript.json")
        if let data = try? Data(contentsOf: jsonURL),
           let doc = try? JSONDecoder().decode(TranscriptDocument.self, from: data) {
            return doc
        }
        let txtURL = folder.appendingPathComponent("transkript.txt")
        if let text = try? String(contentsOf: txtURL, encoding: .utf8), !text.isEmpty {
            return TranscriptDocument(text: text, segments: [], words: [])
        }
        return .empty
    }

    func saveDocument(_ doc: TranscriptDocument, for itemID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let folder = itemFolderURL(for: items[idx])
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let jsonURL = folder.appendingPathComponent("transkript.json")
        let txtURL = folder.appendingPathComponent("transkript.txt")
        if let data = try? JSONEncoder().encode(doc) {
            try? data.write(to: jsonURL, options: .atomic)
        }
        try? doc.text.write(to: txtURL, atomically: true, encoding: .utf8)

        items[idx].wordCount = doc.text.split(whereSeparator: \.isWhitespace).count
        saveIndex()
    }

    func updateMetadata(for itemID: UUID, duration: Double? = nil, miniPeaks: [Float]? = nil) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        var changed = false
        if let duration, duration.isFinite && duration > 0 && abs(items[idx].duration - duration) > 0.1 {
            items[idx].duration = duration
            changed = true
        }
        if let miniPeaks, !miniPeaks.isEmpty && items[idx].miniPeaks != miniPeaks {
            items[idx].miniPeaks = miniPeaks
            changed = true
        }
        if changed {
            saveIndex()
        }
    }

    @discardableResult
    func addRecording(
        title: String,
        origin: RecordingOrigin,
        sourceAudioURL: URL?,
        moveAudio: Bool,
        micTrackURL: URL? = nil,
        sysTrackURL: URL? = nil,
        createdAt: Date = Date(),
        duration: Double = 0,
        miniPeaks: [Float] = [],
        document: TranscriptDocument = .empty
    ) throws -> RecordingItem {
        try fm.createDirectory(at: rootDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID()
        let folder = rootDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var audioName = ""
        if let sourceAudioURL, fm.fileExists(atPath: sourceAudioURL.path) {
            let ext = sourceAudioURL.pathExtension.isEmpty ? "m4a" : sourceAudioURL.pathExtension.lowercased()
            audioName = "ses.\(ext)"
            let dest = folder.appendingPathComponent(audioName)
            try? fm.removeItem(at: dest)
            if moveAudio {
                try fm.moveItem(at: sourceAudioURL, to: dest)
            } else {
                try fm.copyItem(at: sourceAudioURL, to: dest)
            }
        }

        var micName: String?
        if let micTrackURL, fm.fileExists(atPath: micTrackURL.path) {
            let name = "ben.\(micTrackURL.pathExtension.isEmpty ? "m4a" : micTrackURL.pathExtension.lowercased())"
            let dest = folder.appendingPathComponent(name)
            try? fm.removeItem(at: dest)
            if moveAudio {
                try? fm.moveItem(at: micTrackURL, to: dest)
            } else {
                try? fm.copyItem(at: micTrackURL, to: dest)
            }
            if fm.fileExists(atPath: dest.path) { micName = name }
        }

        var sysName: String?
        if let sysTrackURL, fm.fileExists(atPath: sysTrackURL.path) {
            let name = "karsi.\(sysTrackURL.pathExtension.isEmpty ? "m4a" : sysTrackURL.pathExtension.lowercased())"
            let dest = folder.appendingPathComponent(name)
            try? fm.removeItem(at: dest)
            if moveAudio {
                try? fm.moveItem(at: sysTrackURL, to: dest)
            } else {
                try? fm.copyItem(at: sysTrackURL, to: dest)
            }
            if fm.fileExists(atPath: dest.path) { sysName = name }
        }

        let item = RecordingItem(
            id: id,
            title: title,
            createdAt: createdAt,
            duration: duration,
            origin: origin,
            audioFileName: audioName,
            micTrackFileName: micName,
            sysTrackFileName: sysName,
            wordCount: document.text.split(whereSeparator: \.isWhitespace).count,
            miniPeaks: miniPeaks
        )
        items.insert(item, at: 0)
        items.sort { $0.createdAt > $1.createdAt }
        saveDocument(document, for: id)
        saveIndex()
        return item
    }

    func renameItem(_ id: UUID, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].title = trimmed
        saveIndex()
    }

    func deleteItem(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let folder = itemFolderURL(for: items[idx])
        items.remove(at: idx)
        try? fm.removeItem(at: folder)
        saveIndex()
    }

    static func formattedTitle(for origin: RecordingOrigin, date: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "tr_TR")
        df.dateFormat = "d MMM HH:mm"
        return "\(origin.defaultLabel) • \(df.string(from: date))"
    }

    // MARK: - Private

    private func saveIndex() {
        do {
            try fm.createDirectory(at: rootDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(items)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            // Keep running cleanly if disk write fails transiently
        }
    }

    private func migrateLegacySessionIfNeeded() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let candidates = [
            appSupport.appendingPathComponent("MicMan/son-oturum.json"),
            appSupport.appendingPathComponent("TurkceDesifre/son-oturum.json")
        ]

        for sessionURL in candidates where fm.fileExists(atPath: sessionURL.path) {
            guard let data = try? Data(contentsOf: sessionURL),
                  let legacy = try? JSONDecoder().decode(SavedSession.self, from: data) else { continue }

            let audioURL = legacy.audioPath.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            let micURL = legacy.micTrackPath.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            let sysURL = legacy.sysTrackPath.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }

            guard audioURL != nil || !legacy.document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            let fileName = audioURL?.deletingPathExtension().lastPathComponent ?? "Önceki Kayıt"
            let origin: RecordingOrigin
            if fileName.hasPrefix("Toplanti-") {
                origin = .meetingBoth
            } else if fileName.hasPrefix("Mikrofon-") {
                origin = .microphone
            } else if fileName.hasPrefix("Sistem-") {
                origin = .systemAudio
            } else {
                origin = .imported
            }

            let createdAt = (try? audioURL?.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]))
                .flatMap { $0.creationDate ?? $0.contentModificationDate } ?? Date()

            let title = origin == .imported ? fileName : Self.formattedTitle(for: origin, date: createdAt)
            _ = try? addRecording(
                title: title,
                origin: origin,
                sourceAudioURL: audioURL,
                moveAudio: false,
                micTrackURL: micURL,
                sysTrackURL: sysURL,
                createdAt: createdAt,
                duration: 0,
                miniPeaks: [],
                document: legacy.document
            )
            return
        }
    }
}
