import Foundation
import AVFoundation

/// Extracts normalized perceptual amplitude bars from an audio file via AVAssetReader.
enum WaveformExtractor {
    static func extract(from url: URL, barCount: Int = 180) throws -> [Float] {
        let count = max(16, barCount)
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            return Array(repeating: 0.14, count: count)
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 8000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return Array(repeating: 0.14, count: count)
        }
        reader.add(output)
        guard reader.startReading() else {
            return Array(repeating: 0.14, count: count)
        }

        // Accumulate peak amplitude per ~50 ms window (400 samples at 8 kHz) to keep memory minimal.
        let windowSize = 400
        var finePeaks: [Float] = []
        finePeaks.reserveCapacity(1024)
        var currentMax: Int32 = 0
        var samplesInWindow = 0

        while let sample = output.copyNextSampleBuffer() {
            autoreleasepool {
                guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
                let byteLen = CMBlockBufferGetDataLength(block)
                guard byteLen >= 2 else { return }
                var data = Data(count: byteLen)
                let copyStatus = data.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteLen, destination: $0.baseAddress!)
                }
                guard copyStatus == kCMBlockBufferNoErr else { return }

                data.withUnsafeBytes { raw in
                    let samples = raw.bindMemory(to: Int16.self)
                    for s in samples {
                        let mag = s == Int16.min ? Int32(32768) : abs(Int32(s))
                        if mag > currentMax { currentMax = mag }
                        samplesInWindow += 1
                        if samplesInWindow >= windowSize {
                            finePeaks.append(Float(currentMax) / 32768.0)
                            currentMax = 0
                            samplesInWindow = 0
                        }
                    }
                }
            }
        }

        if samplesInWindow > 0 {
            finePeaks.append(Float(currentMax) / 32768.0)
        }

        guard !finePeaks.isEmpty else {
            return Array(repeating: 0.12, count: count)
        }

        // Downsample or interpolate into exact target barCount.
        var bars = [Float](repeating: 0, count: count)
        if finePeaks.count >= count {
            for i in 0..<count {
                let start = (i * finePeaks.count) / count
                let end = max(start + 1, ((i + 1) * finePeaks.count) / count)
                var maxVal: Float = 0
                var sumSq: Float = 0
                for j in start..<end {
                    let v = finePeaks[j]
                    if v > maxVal { maxVal = v }
                    sumSq += v * v
                }
                let rms = sqrt(sumSq / Float(end - start))
                bars[i] = 0.65 * maxVal + 0.35 * rms
            }
        } else {
            let maxIdx = Float(finePeaks.count - 1)
            for i in 0..<count {
                let pos = (Float(i) / Float(max(1, count - 1))) * maxIdx
                let lo = Int(floor(pos))
                let hi = min(finePeaks.count - 1, lo + 1)
                let frac = pos - Float(lo)
                bars[i] = finePeaks[lo] * (1 - frac) + finePeaks[hi] * frac
            }
        }

        // Normalize against 98th percentile peak with perceptual gamma so speech dynamics pop cleanly.
        let sorted = bars.sorted()
        let p98Idx = min(sorted.count - 1, Int(Double(sorted.count) * 0.98))
        let reference = max(0.015, sorted[p98Idx])

        return bars.map { v in
            let norm = min(1.0, max(0.0, v / reference))
            let curved = pow(norm, 0.65)
            return min(1.0, max(0.06, curved))
        }
    }

    static func extractAsync(from url: URL, barCount: Int = 180, completion: @escaping ([Float]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let bars = (try? extract(from: url, barCount: barCount)) ?? Array(repeating: 0.14, count: barCount)
            DispatchQueue.main.async {
                completion(bars)
            }
        }
    }
}
