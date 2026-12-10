import CoreAudio
import QuartzCore
import Foundation
import os

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663

/// Hybrid volume control: CoreAudio writes make audio follow instantly, and at
/// most one ⇧⌥ media key is in flight so the system HUD keeps cycling at the
/// current level without queueing hundreds of key events.
final class VolumeHybrid {
    static let step = 1.0 / 64.0
    private static let triggerDelta = 0.5 * step

    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.volume", qos: .userInteractive)
    private let device: AudioDeviceID
    private var addr: AudioObjectPropertyAddress
    private var listenerInstalled = false

    private var latestT: Double
    private(set) var currentTarget: Double
    private var inFlight = false
    private var lastPreset = -1.0
    private var lastWrite = -1.0
    private var lastShown: Double
    private var timeout: DispatchWorkItem?
    private var gestureActive = true

    private(set) var audioSets = 0
    private(set) var hudKeys = 0
    private var lastChangeAt = CACurrentMediaTime()
    private var keyPostedAt = 0.0
    private(set) var maxSettleMs = 0.0

    init?() {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var sysAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        device = id
        addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(device, &addr) {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
        }
        guard AudioObjectHasProperty(device, &addr), let v = Self.read(device: device, addr: &addr) else { return nil }
        latestT = v
        currentTarget = v
        lastShown = v
        installListener()
    }

    private var listenerBlock: AudioObjectPropertyListenerBlock?

    private func installListener() {
        var listenAddr = addr
        let dev = device
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            var v = Float32(0)
            var sz = UInt32(MemoryLayout<Float32>.size)
            var a = self.addr
            guard AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &v) == noErr else { return }
            let value = Double(v)
            if self.inFlight, abs(value - self.lastWrite) > 1e-4 {
                self.landed(value)
            }
        }
        listenerInstalled = AudioObjectAddPropertyListenerBlock(dev, &listenAddr, q, block) == noErr
        listenerBlock = block
    }

    private func write(_ v: Double) {
        var f = Float32(v)
        var a = addr
        let sz = UInt32(MemoryLayout<Float32>.size)
        AudioObjectSetPropertyData(device, &a, 0, nil, sz, &f)
        lastWrite = v
        audioSets += 1
    }

    func feed(_ t: Double) {
        let now = CACurrentMediaTime()
        q.async {
            self.latestT = t
            self.currentTarget = t
            self.lastChangeAt = now
            self.write(t)
            self.maybeCycle()
        }
    }

    /// Gesture ended with final target `t`; `onDone` fires after the HUD cycle
    /// settles (or immediately if none is needed).
    func end(_ t: Double, onDone: @escaping () -> Void) {
        let now = CACurrentMediaTime()
        q.async {
            self.gestureActive = false
            self.latestT = t
            self.currentTarget = t
            self.lastChangeAt = now
            if self.inFlight {
                self.onIdle = onDone
            } else if abs(t - self.lastShown) >= Self.triggerDelta {
                self.onIdle = onDone
                self.startCycle()
            } else {
                self.write(t)
                self.finish()
                onDone()
            }
        }
    }

    private var onIdle: (() -> Void)?

    private func maybeCycle() {
        guard !inFlight, abs(latestT - lastShown) >= Self.triggerDelta else { return }
        startCycle()
    }

    private func startCycle() {
        let dir = latestT >= lastShown ? 1.0 : -1.0
        let preset = min(max(latestT - dir * Self.step, 0), 1)
        lastPreset = preset
        write(preset)
        KeySynth.volumeStep(up: dir > 0)
        hudKeys += 1
        inFlight = true
        keyPostedAt = CACurrentMediaTime()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.inFlight else { return }
            var v = Float32(0)
            var sz = UInt32(MemoryLayout<Float32>.size)
            var a = self.addr
            let cur = AudioObjectGetPropertyData(self.device, &a, 0, nil, &sz, &v) == noErr ? Double(v) : self.latestT
            self.landed(cur)
        }
        timeout = item
        q.asyncAfter(deadline: .now() + 0.08, execute: item)
    }

    private func landed(_ shown: Double) {
        inFlight = false
        timeout?.cancel()
        timeout = nil
        lastShown = shown
        maxSettleMs = max(maxSettleMs, CACurrentMediaTime() - keyPostedAt)
        write(latestT)
        if !gestureActive {
            finish()
            onIdle?()
            onIdle = nil
        } else {
            maybeCycle()
        }
    }

    private func finish() {
        if listenerInstalled {
            var a = addr
            if let block = listenerBlock {
                AudioObjectRemovePropertyListenerBlock(device, &a, q, block)
            }
            listenerInstalled = false
        }
        maxSettleMs = max(maxSettleMs, CACurrentMediaTime() - lastChangeAt)
    }

    /// One-shot write used by --volume-bench to position the start volume.
    static func setImmediate(_ v: Double) {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var sysAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, &size, &id) == noErr, id != 0 else { return }
        var a = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(id, &a) { a.mSelector = kAudioDevicePropertyVolumeScalar }
        var f = Float32(v)
        AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &f)
    }

    private static func read(device: AudioDeviceID, addr: inout AudioObjectPropertyAddress) -> Double? {
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }
}
