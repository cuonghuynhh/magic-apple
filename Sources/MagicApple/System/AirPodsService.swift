import AppKit
import IOBluetooth
import MagicCore
import PrivateBridge
import os

/// Tracks connected AirPods-family devices that support the private
/// listening-mode selectors, and lets hotkeys/menu/Touch Bar read and
/// change the mode. Change notification: no KVO/notification exists for
/// `listeningMode`, so we poll every 2 s (0.5 s tolerance) — only while
/// a capable device is connected and the screen is awake.
final class AirPodsService: NSObject {
    struct Device: Equatable {
        let id: ObjectIdentifier
        let name: String
        let productID: Int
        var mode: ListeningMode
        var supported: [ListeningMode]
    }

    /// (devices, targetDeviceID) published whenever either changes.
    var onUpdate: (([Device], ObjectIdentifier?) -> Void)?

    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "airpods")
    private var connectNotif: IOBluetoothUserNotification?
    private var disconnectNotifs: [ObjectIdentifier: IOBluetoothUserNotification] = [:]
    private var devices: [ObjectIdentifier: IOBluetoothDevice] = [:]
    private var supported: [ObjectIdentifier: Set<ListeningMode>] = [:]
    private var modes: [ObjectIdentifier: ListeningMode] = [:]
    private var connectOrder: [ObjectIdentifier] = []   // most recent last
    private var screenAwake = true
    private var pollTimer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    var deviceList: [Device] {
        connectOrder.compactMap { id in
            guard let dev = devices[id], let mode = modes[id] else { return nil }
            return Device(id: id,
                          name: dev.name ?? "AirPods",
                          productID: Int(PBDeviceProductID(dev)),
                          mode: mode,
                          supported: ListeningMode.allCases.filter {
                              supported[id]?.contains($0) ?? true })
        }
    }

    /// The device hotkeys/Touch Bar act on: the most recently connected
    /// capable device (default-output detection left as future work).
    var targetID: ObjectIdentifier? { deviceList.last?.id }

    func device(for id: ObjectIdentifier) -> IOBluetoothDevice? { devices[id] }

    func start() {
        scanPaired()
        connectNotif = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:)))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.screenAwake = false
                self?.updatePoll()
            })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.screenAwake = true
                self?.updatePoll()
            })
        updatePoll()
    }

    private func scanPaired() {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var found = 0
        for d in paired where d.isConnected() && capable(d) {
            adopt(d)
            found += 1
        }
        logger.notice("airpods: paired=\(paired.count) capable-connected=\(found)")
    }

    private func capable(_ d: IOBluetoothDevice) -> Bool {
        PBListeningMode(d) != 0
    }

    private func adopt(_ d: IOBluetoothDevice) {
        let id = ObjectIdentifier(d)
        guard devices[id] == nil else { return }
        devices[id] = d
        supported[id] = Set(ListeningMode.allCases)   // shrink on failed set
        modes[id] = ListeningMode(rawValue: Int(PBListeningMode(d))) ?? .off
        connectOrder.append(id)
        disconnectNotifs[id] = d.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDisconnected(_:device:)))
        let pid = String(Int(PBDeviceProductID(d)), radix: 16)
        let cfgs = String(PBListeningModeConfigs(d), radix: 16)
        let mode = Int(PBListeningMode(d))
        logger.notice("airpods: connected '\(d.name ?? "?", privacy: .public)' pid=0x\(pid, privacy: .public) mode=\(mode) configs=0x\(cfgs, privacy: .public) symbol=\(self.symbolName(for: d), privacy: .public)")
        updatePoll()
        publish()
    }

    func symbolName(for d: IOBluetoothDevice) -> String {
        for s in AirPodsSymbol.symbols(productID: Int(PBDeviceProductID(d)))
        where NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil {
            return s
        }
        return "airpods"
    }

    @objc private func deviceConnected(_ notification: IOBluetoothUserNotification,
                                       device: IOBluetoothDevice) {
        guard device.isConnected(), capable(device) else {
            logger.notice("airpods: connect '\(device.name ?? "?", privacy: .public)' not capable")
            return
        }
        adopt(device)
    }

    @objc private func deviceDisconnected(_ notification: IOBluetoothUserNotification,
                                          device: IOBluetoothDevice) {
        let id = ObjectIdentifier(device)
        devices.removeValue(forKey: id)
        supported.removeValue(forKey: id)
        modes.removeValue(forKey: id)
        connectOrder.removeAll { $0 == id }
        disconnectNotifs.removeValue(forKey: id)?.unregister()
        logger.notice("airpods: disconnected '\(device.name ?? "?", privacy: .public)'")
        updatePoll()
        publish()
    }

    // MARK: - mode changes

    /// Writes a mode on the device and publishes the actual readback.
    func set(_ mode: ListeningMode, on id: ObjectIdentifier) {
        guard let dev = devices[id] else { return }
        let ok = PBSetListeningMode(dev, Int32(mode.rawValue))
        logger.notice("airpods: set \(mode.cap, privacy: .public) on '\(dev.name ?? "?", privacy: .public)' sent=\(ok)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let dev = self.devices[id] else { return }
            let raw = PBListeningMode(dev)
            if let actual = ListeningMode(rawValue: Int(raw)) {
                if actual != mode, ok {
                    self.supported[id]?.remove(mode)
                    self.logger.notice("airpods: mode \(mode.cap, privacy: .public) rejected (readback=\(actual.cap, privacy: .public)) — dropping from supported")
                }
                self.modes[id] = actual
            }
            self.publish()
        }
    }

    func cycle(on id: ObjectIdentifier) {
        guard let dev = devices[id], let cur = modes[id] else { return }
        let cycleSet = ListeningMode.allCases.filter { supported[id]?.contains($0) ?? true }
        let next = ListeningModeCycle.next(current: cur, cycle: cycleSet)
        logger.notice("airpods: cycle '\(dev.name ?? "?", privacy: .public)' \(cur.cap, privacy: .public) -> \(next.cap, privacy: .public)")
        self.set(next, on: id)
    }

    /// Optimistic mode for UI feedback before the readback lands.
    func optimistic(_ mode: ListeningMode, on id: ObjectIdentifier) {
        modes[id] = mode
        publish()
    }

    // MARK: - polling

    private func updatePoll() {
        let want = screenAwake && !devices.isEmpty
        if want, pollTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + 2, repeating: 2.0, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.poll() }
            pollTimer = t
            t.resume()
        } else if !want, let t = pollTimer {
            pollTimer = nil
            t.cancel()
        }
    }

    private func poll() {
        var changed = false
        for (id, dev) in devices {
            let raw = PBListeningMode(dev)
            if raw == 0 { continue }
            if let m = ListeningMode(rawValue: Int(raw)), m != modes[id] {
                modes[id] = m
                changed = true
                logger.notice("airpods: external mode change '\(dev.name ?? "?", privacy: .public)' -> \(m.cap, privacy: .public)")
            }
        }
        if changed { publish() }
    }

    private func publish() {
        onUpdate?(deviceList, targetID)
    }
}
