import Foundation
import AVFoundation
import os

/// Lightweight, zero-dependency, real-time safe polyphonic electric-piano synth
/// powered by native `AVAudioEngine` + `AVAudioSourceNode` for instant Tutorial playback preview.
public final class PracticeAudioSynth: @unchecked Sendable {

    private struct Voice {
        var active: Bool = false
        var note: UInt8 = 0
        var phase: Double = 0.0
        var phaseIncrement: Double = 0.0
        var velocityGain: Double = 0.0
        var envelope: Double = 0.0
        var releasing: Bool = false
        var ageSamples: Double = 0.0
    }

    private struct SynthState: @unchecked Sendable {
        static let maxVoices = 24
        var voices: [Voice] = Array(repeating: Voice(), count: maxVoices)
        var sampleRate: Double = 44100.0
        var enabled: Bool = true
        var masterVolume: Double = 0.28
    }

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let stateLock = OSAllocatedUnfairLock(initialState: SynthState())
    private var isStarted: Bool = false

    public init() {}

    deinit {
        stopEngine()
    }

    public var isEnabled: Bool {
        get { stateLock.withLock { $0.enabled } }
        set {
            stateLock.withLock { state in
                state.enabled = newValue
                if !newValue {
                    for i in 0..<state.voices.count {
                        state.voices[i].releasing = true
                    }
                }
            }
        }
    }

    public func startIfNeeded() {
        guard !isStarted else { return }

        let mainMixer = engine.mainMixerNode
        let outFormat = mainMixer.outputFormat(forBus: 0)
        let sampleRate = outFormat.sampleRate > 0 ? outFormat.sampleRate : 44100.0
        let renderFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

        stateLock.withLock { $0.sampleRate = sampleRate }

        let lock = self.stateLock
        let node = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            guard frames > 0 else { return noErr }

            lock.withLock { state in
                let sr = state.sampleRate
                let attackStep = 1.0 / max(1.0, sr * 0.006)
                let decayMul = exp(-1.0 / max(1.0, sr * 1.45))
                let releaseMul = exp(-1.0 / max(1.0, sr * 0.14))
                let master = state.enabled ? state.masterVolume : 0.0

                let leftPtr = abl[0].mData?.assumingMemoryBound(to: Float.self)
                let rightPtr = abl.count > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil

                for f in 0..<frames {
                    var mix: Double = 0.0

                    for i in 0..<state.voices.count {
                        guard state.voices[i].active else { continue }

                        var v = state.voices[i]
                        let p = v.phase
                        v.phase += v.phaseIncrement
                        if v.phase >= 2.0 * .pi {
                            v.phase -= 2.0 * .pi
                        }

                        // Warm piano-like additive timbre (fundamental + decaying 2nd & 3rd harmonics)
                        let brightness = exp(-v.ageSamples / (sr * 0.35))
                        let sample = sin(p)
                            + (0.34 * brightness) * sin(2.0 * p)
                            + (0.14 * brightness * brightness) * sin(3.0 * p)

                        if v.releasing {
                            v.envelope *= releaseMul
                            if v.envelope < 0.0004 {
                                v.active = false
                                v.envelope = 0.0
                            }
                        } else {
                            if v.ageSamples < sr * 0.006 {
                                v.envelope = min(1.0, v.envelope + attackStep)
                            } else {
                                v.envelope *= decayMul
                            }
                        }
                        v.ageSamples += 1.0
                        state.voices[i] = v

                        mix += sample * v.envelope * v.velocityGain
                    }

                    // Soft saturation limiter so chords never clip
                    let scaled = Float(tanh(mix * master))
                    leftPtr?[f] = scaled
                    rightPtr?[f] = scaled
                }
            }
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: mainMixer, format: renderFormat)
        self.sourceNode = node

        do {
            try engine.start()
            isStarted = true
        } catch {
            // Audio device unavailable; silently skip audio preview while keeping MIDI/HID running
            isStarted = false
        }
    }

    public func stopEngine() {
        guard isStarted else { return }
        engine.stop()
        if let node = sourceNode {
            engine.detach(node)
            sourceNode = nil
        }
        isStarted = false
    }

    public func noteOn(note: UInt8, velocity: UInt8) {
        guard isEnabled else { return }
        startIfNeeded()
        guard isStarted else { return }

        let freq = 440.0 * pow(2.0, (Double(note) - 69.0) / 12.0)
        let velGain = max(0.12, Double(velocity) / 127.0)

        stateLock.withLock { state in
            let inc = (2.0 * .pi * freq) / state.sampleRate

            // Reuse existing slot for same note, an inactive slot, or steal the quietest voice
            var targetIdx = state.voices.firstIndex(where: { $0.active && $0.note == note })
                ?? state.voices.firstIndex(where: { !$0.active })
            if targetIdx == nil {
                targetIdx = state.voices.indices.min(by: { state.voices[$0].envelope < state.voices[$1].envelope }) ?? 0
            }

            if let idx = targetIdx {
                state.voices[idx] = Voice(
                    active: true,
                    note: note,
                    phase: 0.0,
                    phaseIncrement: inc,
                    velocityGain: velGain,
                    envelope: 0.0,
                    releasing: false,
                    ageSamples: 0.0
                )
            }
        }
    }

    public func noteOff(note: UInt8) {
        stateLock.withLock { state in
            for i in 0..<state.voices.count where state.voices[i].active && state.voices[i].note == note {
                state.voices[i].releasing = true
            }
        }
    }

    public func allNotesOff() {
        stateLock.withLock { state in
            for i in 0..<state.voices.count where state.voices[i].active {
                state.voices[i].releasing = true
            }
        }
    }
}
