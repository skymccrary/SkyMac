import AudioToolbox
import CoreAudio
import Foundation
import OSLog

/// Software volume attenuation using a Core Audio process tap (macOS 14.2+).
/// Captures all other processes' output with `.mutedWhenTapped`, applies a smooth
/// perceptual gain curve in a real-time IOProc, and writes to the real output device.
/// Because `.mutedWhenTapped` only silences the original stream while our IOProc is running,
/// any failure or teardown automatically leaves audio playing unmodified.
final class SoftwareVolumeTap {
    enum State: Equatable {
        case stopped
        case running
        case failed(String)
    }

    /// Lock-free state shared with the real-time audio IOProc.
    private final class RTState {
        var targetGain: Float = 1.0
        var currentGain: Float = 1.0
        var rampPerSample: Float = 0.004
    }

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "tap")
    private let rt = RTState()

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private(set) var state: State = .stopped
    private(set) var targetDeviceUID: String?

    deinit {
        stop()
    }

    /// Sets volume (0.0...1.0) using a cubic perceptual curve. Safe to call from any thread.
    func setVolume(level: Double, muted: Bool) {
        let clamped = max(0.0, min(1.0, level))
        let gain: Float
        if muted || clamped <= 0.0001 {
            gain = 0.0
        } else {
            gain = Float(clamped * clamped * clamped)
        }
        rt.targetGain = gain
    }

    func start(targetDevice: AudioOutputDevice, level: Double, muted: Bool) -> State {
        stop()
        setVolume(level: level, muted: muted)
        rt.currentGain = rt.targetGain
        let sampleRate = max(8000.0, targetDevice.sampleRate)
        rt.rampPerSample = Float(1.0 / (sampleRate * 0.005)) // ~5ms smooth ramp

        guard #available(macOS 14.2, *) else {
            state = .failed("Requires macOS 14.2 or later")
            return state
        }

        var excluded: [AudioObjectID] = []
        if let own = AudioDeviceHelper.ownProcessObjectID() {
            excluded.append(own)
        }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        desc.name = "SkyMac Volume Tap"
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            let msg = "System Audio Recording unavailable (error \(tapStatus))"
            log.error("AudioHardwareCreateProcessTap failed: \(tapStatus)")
            state = .failed(msg)
            return state
        }
        tapID = newTapID

        guard let tapUID = AudioDeviceHelper.stringProperty(tapID, selector: kAudioTapPropertyUID) else {
            log.error("Failed to read kAudioTapPropertyUID")
            stop()
            state = .failed("Could not read tap UID")
            return state
        }

        let aggUID = AudioDeviceHelper.aggregateUIDPrefix + UUID().uuidString
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SkyMac Volume Aggregate",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: targetDevice.uid,
            kAudioAggregateDeviceClockDeviceKey: targetDevice.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: targetDevice.uid,
                    kAudioSubDeviceDriftCompensationKey: false,
                ]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var newAggID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard aggStatus == noErr, newAggID != kAudioObjectUnknown else {
            log.error("AudioHardwareCreateAggregateDevice failed: \(aggStatus)")
            stop()
            state = .failed("Could not create aggregate device (\(aggStatus))")
            return state
        }
        aggregateID = newAggID

        let rtRef = Unmanaged.passUnretained(rt).toOpaque()
        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(
            aggregateID,
            { _, _, inInputData, _, outOutputData, _, inClientData -> OSStatus in
                guard let inClientData else { return noErr }
                let rt = Unmanaged<RTState>.fromOpaque(inClientData).takeUnretainedValue()
                let target = rt.targetGain
                var gain = rt.currentGain
                let step = rt.rampPerSample

                let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                let outList = UnsafeMutableAudioBufferListPointer(outOutputData)

                if outList.isEmpty { return noErr }

                // Zero outputs first if input is missing.
                if inList.isEmpty {
                    for i in 0..<outList.count {
                        if let dst = outList[i].mData {
                            memset(dst, 0, Int(outList[i].mDataByteSize))
                        }
                    }
                    rt.currentGain = target
                    return noErr
                }

                if inList.count == 1 && outList.count == 1 {
                    // Interleaved Float32
                    let inBuf = inList[0]
                    let outBuf = outList[0]
                    let inCh = max(1, Int(inBuf.mNumberChannels))
                    let outCh = max(1, Int(outBuf.mNumberChannels))
                    let inFrames = Int(inBuf.mDataByteSize) / (MemoryLayout<Float>.size * inCh)
                    let outFrames = Int(outBuf.mDataByteSize) / (MemoryLayout<Float>.size * outCh)
                    let frames = min(inFrames, outFrames)
                    if let srcRaw = inBuf.mData, let dstRaw = outBuf.mData {
                        let src = srcRaw.assumingMemoryBound(to: Float.self)
                        let dst = dstRaw.assumingMemoryBound(to: Float.self)
                        let copyCh = min(inCh, outCh)
                        for f in 0..<frames {
                            if gain < target {
                                gain = min(target, gain + step)
                            } else if gain > target {
                                gain = max(target, gain - step)
                            }
                            let inBase = f * inCh
                            let outBase = f * outCh
                            for c in 0..<copyCh {
                                dst[outBase + c] = src[inBase + c] * gain
                            }
                            for c in copyCh..<outCh {
                                dst[outBase + c] = 0
                            }
                        }
                    }
                } else {
                    // Non-interleaved (one buffer per channel)
                    let copyBufs = min(inList.count, outList.count)
                    var lastGain = gain
                    for b in 0..<copyBufs {
                        var chGain = gain
                        let inBuf = inList[b]
                        let outBuf = outList[b]
                        let samples = min(Int(inBuf.mDataByteSize), Int(outBuf.mDataByteSize)) / MemoryLayout<Float>.size
                        if let srcRaw = inBuf.mData, let dstRaw = outBuf.mData {
                            let src = srcRaw.assumingMemoryBound(to: Float.self)
                            let dst = dstRaw.assumingMemoryBound(to: Float.self)
                            for s in 0..<samples {
                                if chGain < target {
                                    chGain = min(target, chGain + step)
                                } else if chGain > target {
                                    chGain = max(target, chGain - step)
                                }
                                dst[s] = src[s] * chGain
                            }
                        }
                        lastGain = chGain
                    }
                    gain = lastGain
                    for b in copyBufs..<outList.count {
                        if let dst = outList[b].mData {
                            memset(dst, 0, Int(outList[b].mDataByteSize))
                        }
                    }
                }

                rt.currentGain = gain
                return noErr
            },
            rtRef,
            &procID
        )

        guard procStatus == noErr, let procID else {
            log.error("AudioDeviceCreateIOProcID failed: \(procStatus)")
            stop()
            state = .failed("Could not create audio IOProc (\(procStatus))")
            return state
        }
        ioProcID = procID

        let startStatus = AudioDeviceStart(aggregateID, procID)
        guard startStatus == noErr else {
            log.error("AudioDeviceStart failed: \(startStatus)")
            stop()
            state = .failed("Could not start audio tap (\(startStatus))")
            return state
        }

        targetDeviceUID = targetDevice.uid
        state = .running
        log.info("Software volume tap running on '\(targetDevice.name, privacy: .public)' (\(Int(sampleRate)) Hz)")
        return state
    }

    func stop() {
        if let procID = ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            ioProcID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioDeviceID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        targetDeviceUID = nil
        state = .stopped
    }
}
