import Foundation
import AVFoundation
import CoreAudio
import ScreenCaptureKit
import CoreMedia
import Darwin

enum CaptureSource: String, CaseIterable {
    case microphone
    case systemAudio
    case meetingBoth

    var shortTitle: String {
        switch self {
        case .microphone: return "Mikrofon"
        case .systemAudio: return "Sistem"
        case .meetingBoth: return "Toplantı"
        }
    }

    var displayName: String {
        switch self {
        case .microphone: return "Mikrofon"
        case .systemAudio: return "Sistem Sesi"
        case .meetingBoth: return "Toplantı (Mikrofon + Sistem)"
        }
    }

    var symbolName: String {
        switch self {
        case .microphone: return "mic.fill"
        case .systemAudio: return "speaker.wave.2.fill"
        case .meetingBoth: return "person.2.wave.2.fill"
        }
    }
}

enum CapturePermissionKind {
    case microphone
    case screenRecording
}

struct CaptureError: LocalizedError {
    let message: String
    let permissionKind: CapturePermissionKind?
    var errorDescription: String? { message }

    init(_ message: String, permissionKind: CapturePermissionKind? = nil) {
        self.message = message
        self.permissionKind = permissionKind
    }
}

struct CaptureResult {
    let playbackURL: URL
    let micTrackURL: URL?
    let sysTrackURL: URL?
    let systemAudioDetected: Bool
    let source: CaptureSource
}

// MARK: - CoreAudio Process Tap (macOS 14.2+)

/// Captures all system output audio including FaceTime / VoiceProcessing calls via CoreAudio Process Tap.
@available(macOS 14.2, *)
final class CoreAudioSystemTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var audioFile: AVAudioFile?
    private var tapFormat: AVAudioFormat?
    private var tapASBD = AudioStreamBasicDescription()

    private let ioQueue = DispatchQueue(label: "local.aemir.MicMan.coreAudioTap")
    private let levelLock = NSLock()
    private var _latestLevel: Float = 0.06
    private var _peakLevel: Float = 0.0
    private var _writtenFrames: Int64 = 0
    private var isStopping = false

    var latestLevel: Float {
        levelLock.lock(); defer { levelLock.unlock() }; return _latestLevel
    }
    var peakLevel: Float {
        levelLock.lock(); defer { levelLock.unlock() }; return _peakLevel
    }
    var writtenFrames: Int64 {
        levelLock.lock(); defer { levelLock.unlock() }; return _writtenFrames
    }

    static func currentProcessObjectIDsToExclude() -> [AudioObjectID] {
        var pid = getpid()
        var objID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafePointer(to: &pid) { pidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                UInt32(MemoryLayout<pid_t>.size),
                pidPtr,
                &size,
                &objID
            )
        }
        if status == noErr && objID != kAudioObjectUnknown {
            return [objID]
        }
        return []
    }

    static func defaultSystemOutputDeviceUID() -> String? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var devSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &devAddr,
            0,
            nil,
            &devSize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }

        var uidRef: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let uidStatus = AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &uidRef)
        guard uidStatus == noErr, let cfUID = uidRef?.takeRetainedValue() else { return nil }
        return cfUID as String
    }

    private static func createTapAndAggregate() throws -> (AudioObjectID, AudioObjectID, AudioStreamBasicDescription) {
        let excluded = currentProcessObjectIDsToExclude()
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        desc.name = "MicManSystemTap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            throw CaptureError(
                "Sistem sesi yakalama izni alınamadı (CoreAudio kodu: \(tapStatus)). Sistem Ayarları > Gizlilik ve Güvenlik > Ekran ve Sistem Sesi Kaydı bölümünden \"Yalnızca Sistem Sesi Kaydı\" iznini kontrol edin.",
                permissionKind: .screenRecording
            )
        }

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let fmtStatus = AudioObjectGetPropertyData(newTapID, &fmtAddr, 0, nil, &asbdSize, &asbd)
        guard fmtStatus == noErr, asbd.mSampleRate > 0 else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw CaptureError("Sistem sesi formatı okunamadı (kod: \(fmtStatus)).")
        }

        let tapUIDString = desc.uuid.uuidString
        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapUIDString,
            kAudioSubTapDriftCompensationKey: true
        ]

        let aggUID1 = "local.aemir.MicMan.tapagg.\(UUID().uuidString)"
        let dictTapOnly: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MicManSystemTapDevice",
            kAudioAggregateDeviceUIDKey: aggUID1,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [tapEntry]
        ]

        var aggID = AudioObjectID(kAudioObjectUnknown)
        var aggStatus = AudioHardwareCreateAggregateDevice(dictTapOnly as CFDictionary, &aggID)

        if aggStatus != noErr || aggID == kAudioObjectUnknown {
            if let outUID = defaultSystemOutputDeviceUID() {
                let aggUID2 = "local.aemir.MicMan.tapagg2.\(UUID().uuidString)"
                let dictWithOut: [String: Any] = [
                    kAudioAggregateDeviceNameKey: "MicManSystemTapDevice",
                    kAudioAggregateDeviceUIDKey: aggUID2,
                    kAudioAggregateDeviceMainSubDeviceKey: outUID,
                    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceTapAutoStartKey: true,
                    kAudioAggregateDeviceTapListKey: [tapEntry]
                ]
                aggStatus = AudioHardwareCreateAggregateDevice(dictWithOut as CFDictionary, &aggID)
                if aggStatus == noErr, aggID != kAudioObjectUnknown {
                    var actualRate: Float64 = 0
                    var rateSize = UInt32(MemoryLayout<Float64>.size)
                    var rateAddr = AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyNominalSampleRate,
                        mScope: kAudioObjectPropertyScopeGlobal,
                        mElement: kAudioObjectPropertyElementMain
                    )
                    if AudioObjectGetPropertyData(aggID, &rateAddr, 0, nil, &rateSize, &actualRate) == noErr,
                       actualRate > 0,
                       abs(actualRate - asbd.mSampleRate) > 1.0 {
                        asbd.mSampleRate = actualRate
                    }
                }
            }
        }

        guard aggStatus == noErr, aggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw CaptureError(
                "Sanal ses yakalama aygıtı oluşturulamadı (kod: \(aggStatus)). Sistem Sesi Kaydı iznini kontrol edin.",
                permissionKind: .screenRecording
            )
        }

        return (newTapID, aggID, asbd)
    }

    static func probeAvailability() -> String {
        do {
            let (tapID, aggID, asbd) = try createTapAndAggregate()
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            return "CoreAudio Process Tap READY (sampleRate: \(Int(asbd.mSampleRate)) Hz, channels: \(asbd.mChannelsPerFrame), bytesPerFrame: \(asbd.mBytesPerFrame))"
        } catch {
            return "CoreAudio Process Tap PROBE FAILED: \(error.localizedDescription)"
        }
    }

    func start(outputWAVURL: URL) throws {
        try? fm.removeItem(at: outputWAVURL)
        isStopping = false
        levelLock.lock()
        _latestLevel = 0.06
        _peakLevel = 0.0
        _writtenFrames = 0
        levelLock.unlock()

        let (newTapID, newAggID, asbd) = try Self.createTapAndAggregate()
        self.tapID = newTapID
        self.aggregateDeviceID = newAggID
        self.tapASBD = asbd

        var mutableASBD = asbd
        guard let fmt = AVAudioFormat(streamDescription: &mutableASBD) else {
            cleanupCoreAudio()
            throw CaptureError("Sistem ses formatı AVAudioFormat'a dönüştürülemedi.")
        }
        self.tapFormat = fmt

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: fmt.sampleRate,
            AVNumberOfChannelsKey: fmt.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        self.audioFile = try AVAudioFile(
            forWriting: outputWAVURL,
            settings: wavSettings,
            commonFormat: fmt.commonFormat,
            interleaved: fmt.isInterleaved
        )

        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            guard let self, !self.isStopping, let file = self.audioFile, let fmt = self.tapFormat else { return }
            let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = srcList.first, first.mDataByteSize > 0 else { return }

            let bytesPerFrame = max(1, Int(self.tapASBD.mBytesPerFrame))
            let frameCount = AVAudioFrameCount(Int(first.mDataByteSize) / bytesPerFrame)
            guard frameCount > 0, let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frameCount) else { return }
            pcm.frameLength = frameCount

            let dstList = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
            let count = min(srcList.count, dstList.count)
            for idx in 0..<count {
                if let src = srcList[idx].mData, let dst = dstList[idx].mData {
                    let bytes = min(Int(srcList[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
                    memcpy(dst, src, bytes)
                    dstList[idx].mDataByteSize = UInt32(bytes)
                }
            }

            try? file.write(from: pcm)

            let rms = Self.measureBufferRMS(first, format: fmt)
            let meter = min(1.0, max(0.06, pow(rms * 5.0, 0.65)))
            self.levelLock.lock()
            self._writtenFrames += Int64(frameCount)
            self._latestLevel = meter
            if rms > self._peakLevel { self._peakLevel = rms }
            self.levelLock.unlock()
        }

        guard procStatus == noErr, let procID = newProcID else {
            cleanupCoreAudio()
            throw CaptureError("Ses dinleme bloğu başlatılamadı (kod: \(procStatus)).")
        }
        self.ioProcID = procID

        let startStatus = AudioDeviceStart(newAggID, procID)
        guard startStatus == noErr else {
            cleanupCoreAudio()
            throw CaptureError("Sistem sesi aygıtı başlatılamadı (kod: \(startStatus)).", permissionKind: .screenRecording)
        }
    }

    func stop(completion: @escaping (_ wroteFrames: Bool, _ peak: Float) -> Void) {
        isStopping = true
        cleanupCoreAudio()
        ioQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(false, 0) }
                return
            }
            self.audioFile = nil
            let wrote = self.writtenFrames > 0
            let peak = self.peakLevel
            DispatchQueue.main.async {
                completion(wrote, peak)
            }
        }
    }

    private func cleanupCoreAudio() {
        if aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
                self.ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private static func measureBufferRMS(_ buf: AudioBuffer, format: AVAudioFormat) -> Float {
        guard let ptr = buf.mData, buf.mDataByteSize >= 4 else { return 0 }
        if format.commonFormat == .pcmFormatFloat32 {
            let total = Int(buf.mDataByteSize) / MemoryLayout<Float32>.size
            let count = min(total, 2048)
            guard count > 0 else { return 0 }
            let floats = ptr.assumingMemoryBound(to: Float32.self)
            var sumSq: Float = 0
            for i in 0..<count {
                let f = floats[i]
                if f.isFinite { sumSq += f * f }
            }
            return sqrt(sumSq / Float(count))
        } else if format.commonFormat == .pcmFormatInt16 {
            let total = Int(buf.mDataByteSize) / MemoryLayout<Int16>.size
            let count = min(total, 2048)
            guard count > 0 else { return 0 }
            let ints = ptr.assumingMemoryBound(to: Int16.self)
            var sumSq: Float = 0
            for i in 0..<count {
                let f = Float(ints[i]) / 32768.0
                sumSq += f * f
            }
            return sqrt(sumSq / Float(count))
        }
        return 0
    }
}

// MARK: - AudioCaptureManager

/// Manages live recording from Microphone, System Audio (CoreAudio Process Tap / ScreenCaptureKit fallback), or both.
final class AudioCaptureManager: NSObject, SCStreamOutput, SCStreamDelegate {
    var onLevels: ((Float, Float) -> Void)?
    var onUnexpectedError: ((Error) -> Void)?

    private var activeSource: CaptureSource = .microphone
    private var finalOutputURL: URL?

    // Microphone
    private var micURL: URL?
    private var micRecorder: AVAudioRecorder?

    // System Audio (CoreAudio Tap primary on macOS 14.2+)
    private var sysRawWAVURL: URL?
    private var sysM4AURL: URL?
    private var tapCaptureAny: Any? // CoreAudioSystemTap

    // System Audio Fallback (ScreenCaptureKit for macOS 13)
    private var scStream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var audioInput: AVAssetWriterInput?
    private let writerQueue = DispatchQueue(label: "local.aemir.MicMan.audioWriter")
    private var writerStarted = false
    private var isStoppingWriter = false
    private var appendedBufferCount = 0
    private var latestSCLevel: Float = 0.06
    private var scPeakLevel: Float = 0

    // Metering
    private var meterTimer: Timer?
    private var isStopping = false

    private let recordingsDir: URL = {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MicMan/Kayitlar", isDirectory: true)
    }()

    func start(source: CaptureSource, completion: @escaping (Result<Void, Error>) -> Void) {
        cleanupInternalState()
        isStopping = false
        activeSource = source

        do {
            try fm.createDirectory(at: recordingsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            completion(.failure(CaptureError("Kayıt klasörü oluşturulamadı: \(error.localizedDescription)")))
            return
        }

        let stamp = Self.timestampString()
        switch source {
        case .microphone:
            finalOutputURL = recordingsDir.appendingPathComponent("Mikrofon-\(stamp).m4a")
            micURL = finalOutputURL
            ensureMicPermission { [weak self] granted in
                guard let self else { return }
                guard granted else {
                    completion(.failure(CaptureError(
                        "Mikrofon kaydı için macOS Mikrofon izni gerekiyor.",
                        permissionKind: .microphone
                    )))
                    return
                }
                do {
                    try self.startMicRecorder(at: self.micURL!)
                    self.startMeterTimer()
                    completion(.success(()))
                } catch {
                    self.cleanupInternalState()
                    completion(.failure(CaptureError("Mikrofon başlatılamadı: \(error.localizedDescription)")))
                }
            }

        case .systemAudio:
            finalOutputURL = recordingsDir.appendingPathComponent("Sistem-\(stamp).m4a")
            sysM4AURL = finalOutputURL
            sysRawWAVURL = recordingsDir.appendingPathComponent(".tmp-sys-\(stamp).wav")
            startSystemAudio { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.startMeterTimer()
                    completion(.success(()))
                case .failure(let error):
                    self.cleanupInternalState()
                    completion(.failure(error))
                }
            }

        case .meetingBoth:
            finalOutputURL = recordingsDir.appendingPathComponent("Toplanti-\(stamp).m4a")
            micURL = recordingsDir.appendingPathComponent("Toplanti-\(stamp)-ben.m4a")
            sysM4AURL = recordingsDir.appendingPathComponent("Toplanti-\(stamp)-karsi.m4a")
            sysRawWAVURL = recordingsDir.appendingPathComponent(".tmp-sys-\(stamp).wav")

            ensureMicPermission { [weak self] granted in
                guard let self else { return }
                guard granted else {
                    self.cleanupInternalState()
                    completion(.failure(CaptureError(
                        "Toplantı kaydı için macOS Mikrofon izni gerekiyor.",
                        permissionKind: .microphone
                    )))
                    return
                }
                do {
                    try self.startMicRecorder(at: self.micURL!)
                } catch {
                    self.cleanupInternalState()
                    completion(.failure(CaptureError("Mikrofon başlatılamadı: \(error.localizedDescription)")))
                    return
                }

                self.startSystemAudio { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        self.startMeterTimer()
                        completion(.success(()))
                    case .failure(let error):
                        self.cleanupInternalState()
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    func stop(completion: @escaping (Result<CaptureResult, Error>) -> Void) {
        isStopping = true
        meterTimer?.invalidate()
        meterTimer = nil

        if let recorder = micRecorder {
            recorder.stop()
            micRecorder = nil
        }

        if #available(macOS 14.2, *), let tap = tapCaptureAny as? CoreAudioSystemTap {
            tapCaptureAny = nil
            tap.stop { [weak self] wroteFrames, peak in
                guard let self else { return }
                if wroteFrames, let rawWAV = self.sysRawWAVURL, let sysM4A = self.sysM4AURL {
                    Self.exportWAVToM4A(wavURL: rawWAV, m4aURL: sysM4A) { ok in
                        try? fm.removeItem(at: rawWAV)
                        self.finalizeOutputs(systemWritten: ok, systemPeak: peak, completion: completion)
                    }
                } else {
                    if let rawWAV = self.sysRawWAVURL { try? fm.removeItem(at: rawWAV) }
                    self.finalizeOutputs(systemWritten: false, systemPeak: 0, completion: completion)
                }
            }
            return
        }

        guard let stream = scStream else {
            finalizeOutputs(systemWritten: false, systemPeak: 0, completion: completion)
            return
        }

        scStream = nil
        stream.stopCapture { [weak self] _ in
            guard let self else { return }
            self.finishSCWriter { wrote, peak in
                self.finalizeOutputs(systemWritten: wrote, systemPeak: peak, completion: completion)
            }
        }
    }

    func cancelAndDiscard() {
        isStopping = true
        meterTimer?.invalidate()
        meterTimer = nil
        micRecorder?.stop()
        micRecorder = nil

        if #available(macOS 14.2, *), let tap = tapCaptureAny as? CoreAudioSystemTap {
            tapCaptureAny = nil
            tap.stop { [weak self] _, _ in
                self?.removeAllCurrentFiles()
            }
            return
        }

        if let stream = scStream {
            scStream = nil
            stream.stopCapture { [weak self] _ in
                self?.finishSCWriter { _, _ in
                    self?.removeAllCurrentFiles()
                }
            }
        } else {
            removeAllCurrentFiles()
        }
    }

    // MARK: - Mic & System Starters

    private func ensureMicPermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    private func startMicRecorder(at url: URL) throws {
        try? fm.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else {
            throw CaptureError("Ses kaydı başlatılamadı.")
        }
        micRecorder = recorder
    }

    private func startSystemAudio(completion: @escaping (Result<Void, Error>) -> Void) {
        if #available(macOS 14.2, *) {
            guard let wavURL = sysRawWAVURL else {
                completion(.failure(CaptureError("Sistem sesi geçici dosya yolu oluşturulamadı.")))
                return
            }
            let tap = CoreAudioSystemTap()
            do {
                try tap.start(outputWAVURL: wavURL)
                self.tapCaptureAny = tap
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
            return
        }

        // Fallback for macOS 13.x via ScreenCaptureKit
        guard let m4aURL = sysM4AURL else {
            completion(.failure(CaptureError("Sistem sesi dosya yolu oluşturulamadı.")))
            return
        }
        startScreenCaptureKitFallback(to: m4aURL, completion: completion)
    }

    // MARK: - ScreenCaptureKit Fallback (macOS 13)

    private func startScreenCaptureKitFallback(to url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        try? fm.removeItem(at: url)
        writerQueue.sync {
            writerStarted = false
            isStoppingWriter = false
            appendedBufferCount = 0
            latestSCLevel = 0.06
            scPeakLevel = 0
        }

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if error != nil {
                    completion(.failure(CaptureError(
                        "Sistem sesi yakalanamadı. Sistem Ayarları > Gizlilik ve Güvenlik > Ekran ve Sistem Sesi Kaydı iznini kontrol edin.",
                        permissionKind: .screenRecording
                    )))
                    return
                }
                guard let display = content?.displays.first else {
                    completion(.failure(CaptureError("Sistem sesi için aktif ekran bulunamadı.")))
                    return
                }
                do {
                    let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 48000,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 128000
                    ])
                    input.expectsMediaDataInRealTime = true
                    guard writer.canAdd(input) else {
                        completion(.failure(CaptureError("Sistem sesi yazıcısı yapılandırılamadı.")))
                        return
                    }
                    writer.add(input)
                    self.assetWriter = writer
                    self.audioInput = input

                    let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.capturesAudio = true
                    config.excludesCurrentProcessAudio = true
                    config.sampleRate = 48000
                    config.channelCount = 2
                    config.width = 2
                    config.height = 2
                    config.minimumFrameInterval = CMTime(value: 1, timescale: 2)

                    let stream = SCStream(filter: filter, configuration: config, delegate: self)
                    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.writerQueue)
                    self.scStream = stream

                    stream.startCapture { startError in
                        DispatchQueue.main.async {
                            if let startError {
                                completion(.failure(CaptureError(
                                    "Sistem sesi akışı başlatılamadı: \(startError.localizedDescription)",
                                    permissionKind: .screenRecording
                                )))
                            } else {
                                completion(.success(()))
                            }
                        }
                    }
                } catch {
                    completion(.failure(CaptureError("Sistem sesi kaydı hazırlanamadı: \(error.localizedDescription)")))
                }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        guard !isStoppingWriter, let writer = assetWriter, let input = audioInput else { return }

        let rms = Self.measureSCRMS(sampleBuffer)
        if rms > scPeakLevel { scPeakLevel = rms }
        latestSCLevel = min(1.0, max(0.06, pow(rms * 3.2, 0.72)))

        if !writerStarted {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { return }
            if writer.startWriting() {
                writer.startSession(atSourceTime: pts)
                writerStarted = true
            } else {
                return
            }
        }

        if writer.status == .writing && input.isReadyForMoreMediaData {
            if input.append(sampleBuffer) {
                appendedBufferCount += 1
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.onUnexpectedError?(error)
        }
    }

    private func finishSCWriter(completion: @escaping (_ wrote: Bool, _ peak: Float) -> Void) {
        writerQueue.async { [weak self] in
            guard let self else { DispatchQueue.main.async { completion(false, 0) }; return }
            self.isStoppingWriter = true
            guard let writer = self.assetWriter else {
                DispatchQueue.main.async { completion(false, 0) }
                return
            }
            let wrote = self.writerStarted && self.appendedBufferCount > 0
            let peak = self.scPeakLevel
            if wrote && writer.status == .writing {
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    self.assetWriter = nil
                    self.audioInput = nil
                    DispatchQueue.main.async { completion(true, peak) }
                }
            } else {
                writer.cancelWriting()
                if let sysM4AURL = self.sysM4AURL { try? fm.removeItem(at: sysM4AURL) }
                self.assetWriter = nil
                self.audioInput = nil
                DispatchQueue.main.async { completion(false, 0) }
            }
        }
    }

    // MARK: - Finalize & Mix

    private func finalizeOutputs(systemWritten: Bool, systemPeak: Float, completion: @escaping (Result<CaptureResult, Error>) -> Void) {
        guard let finalURL = finalOutputURL else {
            completion(.failure(CaptureError("Kayıt hedefi bulunamadı.")))
            return
        }
        let sysDetected = systemWritten && systemPeak > 0.0012

        switch activeSource {
        case .microphone:
            guard let micURL, fm.fileExists(atPath: micURL.path) else {
                completion(.failure(CaptureError("Mikrofon kaydı kaydedilemedi.")))
                return
            }
            completion(.success(CaptureResult(
                playbackURL: micURL,
                micTrackURL: nil,
                sysTrackURL: nil,
                systemAudioDetected: false,
                source: .microphone
            )))

        case .systemAudio:
            guard let sysM4AURL, systemWritten, fm.fileExists(atPath: sysM4AURL.path) else {
                completion(.failure(CaptureError("Kayıt süresince sistem sesi algılanamadı. Ses çalan bir uygulama açıkken ve Sistem Sesi Kaydı izni verilmişken tekrar deneyin.", permissionKind: .screenRecording)))
                return
            }
            completion(.success(CaptureResult(
                playbackURL: sysM4AURL,
                micTrackURL: nil,
                sysTrackURL: nil,
                systemAudioDetected: sysDetected,
                source: .systemAudio
            )))

        case .meetingBoth:
            let hasMic = micURL.map { fm.fileExists(atPath: $0.path) } ?? false
            let hasSys = systemWritten && (sysM4AURL.map { fm.fileExists(atPath: $0.path) } ?? false)

            if hasMic && hasSys, let micURL, let sysM4AURL {
                Self.mixAudioTracks(micURL: micURL, sysURL: sysM4AURL, outputURL: finalURL) { result in
                    switch result {
                    case .success(let mixedURL):
                        completion(.success(CaptureResult(
                            playbackURL: mixedURL,
                            micTrackURL: micURL,
                            sysTrackURL: sysDetected ? sysM4AURL : nil,
                            systemAudioDetected: sysDetected,
                            source: .meetingBoth
                        )))
                    case .failure(let err):
                        completion(.failure(err))
                    }
                }
            } else if hasMic, let micURL {
                try? fm.removeItem(at: finalURL)
                do {
                    try fm.copyItem(at: micURL, to: finalURL)
                    completion(.success(CaptureResult(
                        playbackURL: finalURL,
                        micTrackURL: micURL,
                        sysTrackURL: nil,
                        systemAudioDetected: false,
                        source: .meetingBoth
                    )))
                } catch {
                    completion(.failure(CaptureError("Kayıt kopyalanamadı: \(error.localizedDescription)")))
                }
            } else if hasSys, let sysM4AURL {
                try? fm.removeItem(at: finalURL)
                do {
                    try fm.copyItem(at: sysM4AURL, to: finalURL)
                    completion(.success(CaptureResult(
                        playbackURL: finalURL,
                        micTrackURL: nil,
                        sysTrackURL: sysM4AURL,
                        systemAudioDetected: sysDetected,
                        source: .meetingBoth
                    )))
                } catch {
                    completion(.failure(CaptureError("Sistem kaydı kopyalanamadı: \(error.localizedDescription)")))
                }
            } else {
                removeAllCurrentFiles()
                completion(.failure(CaptureError("Mikrofon veya sistem sesi kaydedilemedi.")))
            }
        }
    }

    private static func exportWAVToM4A(wavURL: URL, m4aURL: URL, completion: @escaping (Bool) -> Void) {
        try? fm.removeItem(at: m4aURL)
        let asset = AVURLAsset(url: wavURL)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            completion(false)
            return
        }
        exporter.outputURL = m4aURL
        exporter.outputFileType = .m4a
        exporter.exportAsynchronously {
            DispatchQueue.main.async {
                completion(exporter.status == .completed && fm.fileExists(atPath: m4aURL.path))
            }
        }
    }

    static func mixAudioTracks(micURL: URL, sysURL: URL, outputURL: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        try? fm.removeItem(at: outputURL)
        let composition = AVMutableComposition()
        let micAsset = AVURLAsset(url: micURL)
        let sysAsset = AVURLAsset(url: sysURL)

        var addedCount = 0
        if let micTrack = micAsset.tracks(withMediaType: .audio).first,
           let compMic = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let range = CMTimeRange(start: .zero, duration: micAsset.duration)
            try? compMic.insertTimeRange(range, of: micTrack, at: .zero)
            addedCount += 1
        }
        if let sysTrack = sysAsset.tracks(withMediaType: .audio).first,
           let compSys = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let range = CMTimeRange(start: .zero, duration: sysAsset.duration)
            try? compSys.insertTimeRange(range, of: sysTrack, at: .zero)
            addedCount += 1
        }

        guard addedCount > 0,
              let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            completion(.failure(CaptureError("Toplantı ses kanalları birleştirilemedi.")))
            return
        }

        exporter.outputURL = outputURL
        exporter.outputFileType = .m4a
        exporter.exportAsynchronously {
            DispatchQueue.main.async {
                if exporter.status == .completed {
                    completion(.success(outputURL))
                } else {
                    completion(.failure(CaptureError("Toplantı sesleri birleştirilemedi: \(exporter.error?.localizedDescription ?? "bilinmeyen hata")")))
                }
            }
        }
    }

    // MARK: - Live Metering

    private func startMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            var micLevel: Float = 0.06
            if let recorder = self.micRecorder, recorder.isRecording {
                recorder.updateMeters()
                let db = recorder.averagePower(forChannel: 0)
                let clamped = max(-55.0, min(0.0, db))
                let norm = (clamped + 55.0) / 55.0
                micLevel = max(0.06, pow(norm, 1.35))
            }

            let sysLevel: Float
            if #available(macOS 14.2, *), let tap = self.tapCaptureAny as? CoreAudioSystemTap {
                sysLevel = tap.latestLevel
            } else {
                sysLevel = self.writerQueue.sync { self.latestSCLevel }
            }

            self.onLevels?(micLevel, sysLevel)
        }
    }

    private static func measureSCRMS(_ sampleBuffer: CMSampleBuffer) -> Float {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return 0 }
        let totalBytes = CMBlockBufferGetDataLength(block)
        guard totalBytes >= 4 else { return 0 }

        let bytesToRead = min(totalBytes, 4096)
        var data = Data(count: bytesToRead)
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytesToRead, destination: $0.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return 0 }

        let asbd = CMSampleBufferGetFormatDescription(sampleBuffer).flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
        }
        let isFloat = (asbd?.mFormatFlags ?? kAudioFormatFlagIsFloat) & kAudioFormatFlagIsFloat != 0
        let bits = asbd?.mBitsPerChannel ?? 32

        var sumSq: Float = 0
        var count = 0
        data.withUnsafeBytes { raw in
            if isFloat && bits == 32 {
                let floats = raw.bindMemory(to: Float32.self)
                for f in floats where f.isFinite {
                    sumSq += f * f
                    count += 1
                }
            } else if bits == 16 {
                let ints = raw.bindMemory(to: Int16.self)
                for s in ints {
                    let f = Float(s) / 32768.0
                    sumSq += f * f
                    count += 1
                }
            }
        }
        guard count > 0 else { return 0 }
        return sqrt(sumSq / Float(count))
    }

    private func cleanupInternalState() {
        meterTimer?.invalidate()
        meterTimer = nil
        micRecorder?.stop()
        micRecorder = nil
        tapCaptureAny = nil
        scStream = nil
        assetWriter = nil
        audioInput = nil
        micURL = nil
        sysM4AURL = nil
        sysRawWAVURL = nil
        finalOutputURL = nil
    }

    private func removeAllCurrentFiles() {
        if let micURL { try? fm.removeItem(at: micURL) }
        if let sysM4AURL { try? fm.removeItem(at: sysM4AURL) }
        if let sysRawWAVURL { try? fm.removeItem(at: sysRawWAVURL) }
        if let finalOutputURL { try? fm.removeItem(at: finalOutputURL) }
        cleanupInternalState()
    }

    private static func timestampString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
