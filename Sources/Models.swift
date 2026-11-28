import Foundation

/// A single word with audio timing and UTF-16 offset in the transcript text.
struct TimedWord: Codable, Equatable {
    let text: String
    let start: Double
    let end: Double
    var location: Int
    var length: Int

    var nsRange: NSRange {
        NSRange(location: location, length: length)
    }
}

/// A sentence/segment spanning one or more words with optional speaker/timestamp header metadata.
struct TimedSegment: Codable, Equatable {
    let start: Double
    let end: Double
    var location: Int
    var length: Int
    let wordStartIndex: Int
    let wordCount: Int
    var speaker: String?
    var headerLocation: Int?
    var headerLength: Int?

    var nsRange: NSRange {
        NSRange(location: location, length: length)
    }

    var headerNSRange: NSRange? {
        guard let headerLocation, let headerLength, headerLength > 0 else { return nil }
        return NSRange(location: headerLocation, length: headerLength)
    }
}

/// Complete transcript state with word and segment ranges synchronized to audio time.
struct TranscriptDocument: Codable, Equatable {
    var text: String
    var segments: [TimedSegment]
    var words: [TimedWord]

    static let empty = TranscriptDocument(text: "", segments: [], words: [])

    var hasTiming: Bool {
        !words.isEmpty && !segments.isEmpty
    }

    /// Shifts and adjusts word, segment, and header UTF-16 ranges when the user edits text directly.
    mutating func applyTextEdit(in editedRange: NSRange, replacementLength: Int) {
        let editStart = editedRange.location
        let editEnd = editedRange.location + editedRange.length
        let delta = replacementLength - editedRange.length

        func adjust(location: Int, length: Int) -> (Int, Int) {
            let itemStart = location
            let itemEnd = location + length
            if itemEnd <= editStart {
                return (location, length)
            }
            if itemStart >= editEnd {
                return (max(0, location + delta), length)
            }
            if editStart <= itemStart {
                if editEnd >= itemEnd {
                    return (editStart, 0)
                } else {
                    let newStart = editStart + replacementLength
                    return (newStart, max(0, itemEnd - editEnd))
                }
            } else {
                if editEnd <= itemEnd {
                    return (itemStart, max(0, length + delta))
                } else {
                    return (itemStart, max(0, editStart - itemStart))
                }
            }
        }

        for i in words.indices {
            let (loc, len) = adjust(location: words[i].location, length: words[i].length)
            words[i].location = loc
            words[i].length = len
        }
        for i in segments.indices {
            let (loc, len) = adjust(location: segments[i].location, length: segments[i].length)
            segments[i].location = loc
            segments[i].length = len
            if let hLoc = segments[i].headerLocation, let hLen = segments[i].headerLength {
                let (newHLoc, newHLen) = adjust(location: hLoc, length: hLen)
                segments[i].headerLocation = newHLoc
                segments[i].headerLength = newHLen
            }
        }
    }

    /// Finds the active segment and word indices for a given playback time in seconds.
    func activeIndices(at time: Double) -> (segmentIndex: Int?, wordIndex: Int?) {
        guard !segments.isEmpty, !words.isEmpty else { return (nil, nil) }

        var chosenSegIdx: Int?
        for (idx, seg) in segments.enumerated() where seg.length > 0 {
            if time >= seg.start && time <= seg.end {
                chosenSegIdx = idx
                break
            }
        }

        if chosenSegIdx == nil {
            var bestDistance = Double.greatestFiniteMagnitude
            for (idx, seg) in segments.enumerated() where seg.length > 0 {
                if time >= seg.start - 0.06 && time <= seg.end + 0.10 {
                    let dist = time < seg.start ? (seg.start - time) : (time - seg.end)
                    if dist < bestDistance {
                        bestDistance = dist
                        chosenSegIdx = idx
                    }
                }
            }
        }

        guard let segIdx = chosenSegIdx else {
            return (nil, nil)
        }

        let seg = segments[segIdx]
        let startIdx = max(0, seg.wordStartIndex)
        let endIdx = min(words.count, seg.wordStartIndex + seg.wordCount)
        guard startIdx < endIdx else { return (segIdx, nil) }

        for wIdx in startIdx..<endIdx where words[wIdx].length > 0 {
            let w = words[wIdx]
            if time >= w.start && time <= w.end {
                return (segIdx, wIdx)
            }
        }

        var latestStarted: Int?
        for wIdx in startIdx..<endIdx where words[wIdx].length > 0 {
            let w = words[wIdx]
            if w.start <= time && (time - w.end) <= 0.65 {
                latestStarted = wIdx
            }
        }
        if let latestStarted {
            return (segIdx, latestStarted)
        }

        if let firstValid = (startIdx..<endIdx).first(where: { words[$0].length > 0 }),
           time >= words[firstValid].start - 0.08 && time <= words[firstValid].end {
            return (segIdx, firstValid)
        }

        return (segIdx, nil)
    }

    /// Returns the TimedWord at or immediately adjacent to a UTF-16 character index.
    func word(atUTF16Index index: Int) -> TimedWord? {
        for w in words where w.length > 0 {
            if index >= w.location && index < w.location + w.length {
                return w
            }
        }
        for w in words where w.length > 0 {
            if index >= max(0, w.location - 1) && index <= w.location + w.length + 1 {
                return w
            }
        }
        return nil
    }

    /// Returns the seek timestamp (seconds) for any clicked word, segment, or `[mm:ss] Speaker` header.
    func seekTime(atUTF16Index index: Int) -> Double? {
        if let w = word(atUTF16Index: index) {
            return w.start
        }
        for seg in segments {
            if let hRange = seg.headerNSRange,
               index >= hRange.location && index <= hRange.location + hRange.length {
                return seg.start
            }
            if seg.length > 0 && index >= seg.location && index <= seg.location + seg.length {
                return seg.start
            }
        }
        return nil
    }

    /// Returns the highlightable UTF-16 range under the cursor for hover feedback.
    func clickableRange(atUTF16Index index: Int) -> NSRange? {
        for w in words where w.length > 0 {
            if index >= w.location && index < w.location + w.length {
                return w.nsRange
            }
        }
        for seg in segments {
            if let hRange = seg.headerNSRange,
               index >= hRange.location && index < hRange.location + hRange.length {
                return hRange
            }
        }
        return nil
    }
}

/// Persisted session metadata so audio path, dual tracks, and timed transcript survive restarts.
struct SavedSession: Codable {
    let audioPath: String?
    let micTrackPath: String?
    let sysTrackPath: String?
    let document: TranscriptDocument

    init(audioPath: String?, micTrackPath: String? = nil, sysTrackPath: String? = nil, document: TranscriptDocument) {
        self.audioPath = audioPath
        self.micTrackPath = micTrackPath
        self.sysTrackPath = sysTrackPath
        self.document = document
    }
}
