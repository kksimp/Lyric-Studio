import AVFoundation
import CoreAudio
import Foundation

/// How late the sound reaches your ears after the app plays it. Bluetooth headphones are often
/// 0.1 to 0.25 s late, wired output a few thousandths. The karaoke highlight and playheads are
/// shifted by this so words light up when you hear them, not when the app plays them.
enum OutputDelay {
    /// Settings key for the manual fine-tune, in milliseconds (positive = words light up later).
    static let manualOffsetKey = "soundDelayOffsetMs"
    /// Range of the manual fine-tune slider, in milliseconds.
    static let manualRangeMs: ClosedRange<Double> = -150...250
    /// The measured delay is never trusted beyond this (seconds).
    static let maxDelay: Double = 0.5

    struct Reading: Equatable {
        /// Real seconds from "played" to "heard".
        var seconds: Double
        var isBluetooth: Bool
    }

    // MARK: Pure arithmetic (tested)

    /// Frames at a sample rate, in seconds. 0 for a missing or bad rate.
    static func seconds(frames: Int, sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate > 0, frames > 0 else { return 0 }
        return Double(frames) / sampleRate
    }

    /// Keeps a delay inside 0...maxDelay (anything odd, such as NaN, counts as 0).
    static func clamp(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(0, seconds), maxDelay)
    }

    /// The delay for the whole path. The device's own count (`deviceFrames` at `sampleRate`) and the
    /// engine's `presentationLatency` describe the same hardware stretch, so the larger one is used,
    /// not both. `pipelineLatency` (effects such as the speed changer) comes on top. `nodeOutputLatency`
    /// is the engine's own total downstream of the player; if it reports more, it wins.
    static func combine(deviceFrames: Int, sampleRate: Double, presentationLatency: Double,
                        pipelineLatency: Double, nodeOutputLatency: Double) -> Double {
        let device = seconds(frames: deviceFrames, sampleRate: sampleRate)
        let present = presentationLatency.isFinite ? max(0, presentationLatency) : 0
        let pipeline = pipelineLatency.isFinite ? max(0, pipelineLatency) : 0
        let node = nodeOutputLatency.isFinite ? max(0, nodeOutputLatency) : 0
        return clamp(max(max(device, present) + pipeline, node))
    }

    /// Where in the song the listener is right now. `current` is the player's song clock, `delay` the
    /// measured delay and `manualOffset` the fine-tune, both in real seconds. Song time runs at `rate`
    /// times real time, so a real delay of d seconds is d * rate seconds of song. Never earlier than
    /// `floor` (where playback last started: nothing before it is still on its way) and never below 0.
    static func heardTime(current: Double, delay: Double, manualOffset: Double, rate: Double, floor: Double) -> Double {
        let manual = manualOffset.isFinite
            ? min(max(manualOffset, manualRangeMs.lowerBound / 1000), manualRangeMs.upperBound / 1000) : 0
        let speed = rate.isFinite && rate > 0 ? rate : 1
        let shift = (clamp(delay) + manual) * speed
        let start = min(floor, current)
        return max(0, max(start, current - shift))
    }

    /// The fine-tune from Settings, in seconds.
    static var manualOffset: Double {
        UserDefaults.standard.double(forKey: manualOffsetKey) / 1000
    }

    // MARK: Measuring

    /// Measures the delay of the default output device, plus the engine's view of it when given.
    static func measure(engine: AVAudioEngine? = nil, player: AVAudioNode? = nil, pipeline: AVAudioNode? = nil) -> Reading {
        let device = defaultOutputDevice()
        var frames = 0
        var rate: Double = 0
        var bluetooth = false
        if let device {
            let output = AudioObjectPropertyScope(kAudioObjectPropertyScopeOutput)
            let global = AudioObjectPropertyScope(kAudioObjectPropertyScopeGlobal)
            frames += Int(uint32(device, AudioObjectPropertySelector(kAudioDevicePropertyLatency), output) ?? 0)
            frames += Int(uint32(device, AudioObjectPropertySelector(kAudioDevicePropertySafetyOffset), output) ?? 0)
            frames += Int(uint32(device, AudioObjectPropertySelector(kAudioDevicePropertyBufferFrameSize), output) ?? 0)
            if let stream = firstOutputStream(device) {
                frames += Int(uint32(stream, AudioObjectPropertySelector(kAudioStreamPropertyLatency), global) ?? 0)
            }
            rate = float64(device, AudioObjectPropertySelector(kAudioDevicePropertyNominalSampleRate), global) ?? 0
            if let transport = uint32(device, AudioObjectPropertySelector(kAudioDevicePropertyTransportType), global) {
                bluetooth = transport == UInt32(kAudioDeviceTransportTypeBluetooth)
                    || transport == UInt32(kAudioDeviceTransportTypeBluetoothLE)
            }
        }
        let presentation: Double = engine?.outputNode.presentationLatency ?? 0
        let extra: Double = pipeline?.latency ?? 0
        _ = player   // the player node has no latency reading of its own on this SDK
        let nodeOut: Double = 0
        let total = combine(deviceFrames: frames, sampleRate: rate, presentationLatency: presentation,
                            pipelineLatency: extra, nodeOutputLatency: nodeOut)
        return Reading(seconds: total, isBluetooth: bluetooth)
    }

    // MARK: CoreAudio helpers

    private static func defaultOutputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: AudioObjectPropertySelector(kAudioHardwarePropertyDefaultOutputDevice),
            mScope: AudioObjectPropertyScope(kAudioObjectPropertyScopeGlobal),
            mElement: AudioObjectPropertyElement(kAudioObjectPropertyElementMain))
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status: OSStatus = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != AudioObjectID(0) else { return nil }
        return device
    }

    private static func firstOutputStream(_ device: AudioObjectID) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: AudioObjectPropertySelector(kAudioDevicePropertyStreams),
            mScope: AudioObjectPropertyScope(kAudioObjectPropertyScopeOutput),
            mElement: AudioObjectPropertyElement(kAudioObjectPropertyElementMain))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return nil }
        var streams = [AudioObjectID](repeating: 0, count: count)
        let status: OSStatus = streams.withUnsafeMutableBufferPointer { buf -> OSStatus in
            guard let base = buf.baseAddress else { return OSStatus(-1) }
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, base)
        }
        guard status == noErr else { return nil }
        return streams.first
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: AudioObjectPropertyElement(kAudioObjectPropertyElementMain))
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status: OSStatus = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func float64(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope) -> Double? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: AudioObjectPropertyElement(kAudioObjectPropertyElementMain))
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status: OSStatus = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? Double(value) : nil
    }
}
