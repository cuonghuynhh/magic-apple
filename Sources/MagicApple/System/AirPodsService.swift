import AppKit
import CoreAudio
import Foundation
import IOBluetooth
import MagicCore
import PrivateBridge
import os

/// Core Audio 'lstm'/'lsms' properties (AirPods listening mode). Both are
/// global-scope UInt32 on the output device; lstm is settable, lsms is the
/// supported-mode bitmask (bit i → mode i+2).
private let kLSTM = AudioObjectPropertySelector(0x6c73746d) // 'lstm'
private let kLSMS = AudioObjectPropertySelector(0x6c736d73) // 'lsms'
private func mainAddr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

final class AirPodsService {
    struct Device: Equatable {
        let id: String              // UID minus ":output" (BT address)
        let name: String
        let productID: Int          // -1 unknown
        var mode: ListeningMode?    // nil = unknown (raw outside 1...4)
        var supported: [ListeningMode]
    }

    private(set) var devices: [String: Device] = [:]
    /// audio object id keyed by device id
    private var audioIDs: [String: AudioObjectID] = [:]
    private var connectAddr = mainAddr(AudioObjectPropertySelector(kAudioHardwarePropertyDevices))
    private var lstmAddr = mainAddr(kLSTM)
    private var lsmsAddr = mainAddr(kLSMS)
    private var listening = false
    private var listBlock: AudioObjectPropertyListenerBlock?
    private var lstmBlocks: [String: AudioObjectPropertyListenerBlock] = [:]
    private var lsmsBlocks: [String: AudioObjectPropertyListenerBlock] = [:]
    private var confirmWork: DispatchWorkItem?
    private var initialScan = false
    /// Keys whose published mode is hidden while Core Audio settles
    /// after a reconnect (lstm reads 1 for ~4 s before the real mode).
    private var provisionalWork: [String: DispatchWorkItem] = [:]
    var onUpdate: (() -> Void)?

    private let log = Logger(subsystem: "dev.magicapple.MagicApple", category: "airpods")

    func start() {
        guard !listening else { return }
        listening = true
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rescan()
        }
        listBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &connectAddr, .main, block)
        initialScan = true
        rescan()
        initialScan = false
    }

    func stop() {
        guard listening else { return }
        listening = false
        if let block = listBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &connectAddr, .main, block)
            listBlock = nil
        }
        for key in audioIDs.keys { unadopt(key) }
    }

    // MARK: - discovery (device list listener fires on .main)

    private func rescan() {
        var addr = mainAddr(AudioObjectPropertySelector(kAudioHardwarePropertyDevices))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &addr, 0, nil, &size) == noErr else { return }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &ids) == noErr else { return }
        var seen = Set<String>()
        for id in ids {
            guard AudioObjectHasProperty(id, &lstmAddr),
                  let uid = stringProp(id, kAudioDevicePropertyDeviceUID),
                  uid.hasSuffix(":output") else { continue }
            let key = String(uid.dropLast(":output".count))
            seen.insert(key)
            if let cur = audioIDs[key], cur != id { unadopt(key) }
            if audioIDs[key] == nil { adopt(key: key, audioID: id) }
        }
        for key in audioIDs.keys where !seen.contains(key) { unadopt(key) }
    }

    private func stringProp(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = mainAddr(sel)
        var s: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    private func u32(_ id: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> UInt32? {
        var v: UInt32 = 0
        var sz: UInt32 = 4
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &sz, &v) == noErr else { return nil }
        return v
    }

    private func adopt(key: String, audioID: AudioObjectID) {
        audioIDs[key] = audioID
        let name = stringProp(audioID, kAudioObjectPropertyName) ?? "AirPods"
        let rawMode = u32(audioID, &lstmAddr) ?? 0
        // Post-connect lstm reports a placeholder (1) for a few seconds;
        // keep the mode unpublished (…) until the first delivery or 6 s.
        let provisional = !initialScan
        let mode = provisional ? nil : ListeningMode(rawValue: Int(rawMode))
        let mask = u32(audioID, &lsmsAddr) ?? 0
        let supported = ListeningMode.supportedModes(mask: mask)
        let pid = IOBluetoothDevice(addressString: key).map { Int(PBDeviceProductID($0)) } ?? -1
        devices[key] = Device(id: key, name: name, productID: pid,
                              mode: mode, supported: supported)
        let info = "connected '\(name)' uid=\(key) pid=0x\(String(pid, radix: 16)) "
            + "mode=\(rawMode) mask=0x\(String(mask, radix: 16))"
        log.notice("\(info, privacy: .public)")
        // listeners publish real mode changes (stem squeeze / Control Center)
        let lstmBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.modeChanged(key: key)
        }
        let lsmsBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.maskChanged(key: key)
        }
        lstmBlocks[key] = lstmBlock
        lsmsBlocks[key] = lsmsBlock
        AudioObjectAddPropertyListenerBlock(audioID, &lstmAddr, .main, lstmBlock)
        AudioObjectAddPropertyListenerBlock(audioID, &lsmsAddr, .main, lsmsBlock)
        if provisional {
            log.notice("\(key, privacy: .public) provisional mode (post-connect placeholder)")
            let work = DispatchWorkItem { [weak self] in self?.provisionalEnd(key: key) }
            provisionalWork[key] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
        }
        publish()
    }

    private func provisionalEnd(key: String) {
        provisionalWork.removeValue(forKey: key)
        guard let audioID = audioIDs[key], devices[key] != nil else { return }
        let mode = ListeningMode(rawValue: Int(u32(audioID, &lstmAddr) ?? 0))
        devices[key]?.mode = mode
        log.notice("\(key, privacy: .public) provisional end (timeout) mode=\(mode?.rawValue ?? -1)")
        publish()
    }

    private func provisionalCancel(key: String, reason: String) {
        guard let work = provisionalWork.removeValue(forKey: key) else { return }
        work.cancel()
        log.notice("\(key, privacy: .public) provisional end (\(reason, privacy: .public))")
    }

    private func unadopt(_ key: String) {
        guard let audioID = audioIDs.removeValue(forKey: key) else { return }
        if let b = lstmBlocks.removeValue(forKey: key) {
            AudioObjectRemovePropertyListenerBlock(audioID, &lstmAddr, .main, b)
        }
        if let b = lsmsBlocks.removeValue(forKey: key) {
            AudioObjectRemovePropertyListenerBlock(audioID, &lsmsAddr, .main, b)
        }
        devices.removeValue(forKey: key)
        provisionalWork.removeValue(forKey: key)?.cancel()
        log.notice("disconnected \(key, privacy: .public)")
        publish()
    }

    private func modeChanged(key: String) {
        guard let audioID = audioIDs[key], devices[key] != nil else { return }
        let raw = u32(audioID, &lstmAddr) ?? 0
        let mode = ListeningMode(rawValue: Int(raw))
        provisionalCancel(key: key, reason: "lstm delivery")
        if mode != nil { confirmWork?.cancel(); confirmWork = nil } // delivery confirms
        if devices[key]?.mode != mode {
            devices[key]?.mode = mode
            log.notice("\(key, privacy: .public) mode -> \(raw)")
            publish()
        }
    }

    private func maskChanged(key: String) {
        guard let audioID = audioIDs[key], devices[key] != nil else { return }
        let mask = u32(audioID, &lsmsAddr) ?? 0
        let modes = ListeningMode.supportedModes(mask: mask)
        if devices[key]?.supported != modes {
            devices[key]?.supported = modes
            publish()
        }
    }

    // MARK: - control

    /// The capable device that is the current default audio output if any,
    /// else any connected capable device.
    private var tid: String? {
        var addr = mainAddr(AudioObjectPropertySelector(kAudioHardwarePropertyDefaultOutputDevice))
        var defID = AudioObjectID(0)
        var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                      &addr, 0, nil, &sz, &defID) == noErr {
            if let key = audioIDs.first(where: { $0.value == defID })?.key,
               devices[key]?.supported.isEmpty == false { return key }
        }
        for (key, dev) in devices where !dev.supported.isEmpty { return key }
        return nil
    }

    var targetDeviceID: String? { tid }

    /// First SF Symbol candidate that exists on this macOS.
    func symbolName(for dev: Device) -> String {
        for name in AirPodsSymbol.symbols(productID: dev.productID) {
            if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
                return name
            }
        }
        return "airpods"
    }

    func set(_ mode: ListeningMode, on key: String? = nil) {
        guard let key = key ?? tid, let audioID = audioIDs[key],
              var dev = devices[key], dev.supported.contains(mode) else { return }
        confirmWork?.cancel()
        provisionalCancel(key: key, reason: "user set")
        dev.mode = mode   // optimistic
        devices[key] = dev
        publish()
        var m = UInt32(mode.rawValue)
        let st = AudioObjectSetPropertyData(audioID, &lstmAddr, 0, nil, 4, &m)
        log.notice("\(key, privacy: .public) set lstm=\(mode.rawValue) err=\(st)")
        let work = DispatchWorkItem { [weak self] in
            self?.revertIfUnconfirmed(key: key, target: mode)
        }
        confirmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func revertIfUnconfirmed(key: String, target: ListeningMode) {
        confirmWork = nil
        guard let audioID = audioIDs[key], var dev = devices[key],
              dev.mode == target else { return }
        let actual = ListeningMode(rawValue: Int(u32(audioID, &lstmAddr) ?? 0))
        guard actual != target else { return }
        dev.mode = actual
        if actual != nil { dev.supported.removeAll { $0 == target } }
        devices[key] = dev
        log.notice("\(key, privacy: .public) set \(target.rawValue) unconfirmed -> actual=\(actual?.rawValue ?? 0), reverted")
        publish()
    }

    func cycle(on key: String? = nil) {
        guard let key = key ?? tid, let dev = devices[key] else { return }
        let next: ListeningMode
        if let cur = dev.mode {
            next = ListeningModeCycle.next(current: cur, cycle: dev.supported)
        } else {
            next = ListeningMode.allCases.first { dev.supported.contains($0) } ?? .off
        }
        log.notice("\(key, privacy: .public) cycle \(dev.mode?.title ?? "nil", privacy: .public) -> \(next.title, privacy: .public)")
        set(next, on: key)
    }

    // MARK: - publish

    var deviceList: [Device] {
        devices.values.sorted { $0.id < $1.id }
    }

    private func publish() {
        dispatchPrecondition(condition: .onQueue(.main))
        onUpdate?()
    }
}
