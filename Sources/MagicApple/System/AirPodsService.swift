import AppKit
import IOBluetooth
import MagicCore
import PrivateBridge
import os

/// Tracks connected AirPods-family devices that support the private
/// listening-mode selectors, and lets hotkeys/menu/Touch Bar read and
/// change the mode. Devices are keyed by Bluetooth address so a reconnect
/// (or a second IOBluetoothDevice instance for the same headset) never
/// creates a duplicate. Change notification: no KVO/notification exists
/// for `listeningMode`, so we poll every 2 s (0.5 s tolerance) — only
/// while a capable device is connected and the screen is awake.
final class AirPodsService: NSObject {
    struct Device: Equatable {
        /// Bluetooth address (or an instance-key fallback if unreadable).
        let id: String
        let name: String
        let productID: Int
        /// nil until a valid mode (1–4) has been read.
        var mode: ListeningMode?
        var supported: [ListeningMode]
    }

    /// (devices, targetDeviceID) published whenever either changes.
    var onUpdate: (([Device], String?) -> Void)?

    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "airpods")
    private var connectNotif: IOBluetoothUserNotification?
    private var disconnectNotifs: [String: IOBluetoothUserNotification] = [:]
    private var devices: [String: IOBluetoothDevice] = [:]
    private var supported: [String: Set<ListeningMode>] = [:]
    private var modes: [String: ListeningMode] = [:]
    private var rawLogged: Set<String> = []
    private var connectOrder: [String] = []   // most recent last
    private var screenAwake = true
    private var pollTimer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    private static func key(_ d: IOBluetoothDevice) -> String {
        d.addressString ?? "obj-\(ObjectIdentifier(d).hashValue)"
    }

    var deviceList: [Device] {
        connectOrder.compactMap { id in
            guard let dev = devices[id] else { return nil }
            return Device(id: id,
                          name: dev.name ?? "AirPods",
                          productID: Int(PBDeviceProductID(dev)),
                          mode: modes[id],
                          supported: ListeningMode.allCases.filter {
                              supported[id]?.contains($0) ?? true })
        }
    }

    /// The device hotkeys/Touch Bar act on: the most recently connected
    /// capable device (default-output detection left as future work).
    var targetID: String? { deviceList.last?.id }

    func device(for id: String) -> IOBluetoothDevice? { devices[id] }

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

    /// An Apple audio product (0x20xx productID). Mode 0 while idle is
    /// normal, so capability is the product family, not a nonzero read.
    private func capable(_ d: IOBluetoothDevice) -> Bool {
        PBIsAppleAudioDevice(d)
    }

    /// Returns the mode for a raw `listeningMode` value, logging unknown
    /// values once per device. Only 1–4 are published.
    private func readMode(_ d: IOBluetoothDevice, id: String) -> ListeningMode? {
        let raw = Int(PBListeningMode(d))
        if let m = ListeningMode(rawValue: raw) { return m }
        if rawLogged.insert(id).inserted {
            logger.notice("airpods: unknown raw listeningMode=\(raw) on '\(d.name ?? "?", privacy: .public)'")
        }
        return nil
    }

    private func adopt(_ d: IOBluetoothDevice) {
        let id = Self.key(d)
        guard devices[id] == nil else { return }
        devices[id] = d
        supported[id] = Set(ListeningMode.allCases)   // shrink on failed set
        modes[id] = readMode(d, id: id)               // may be nil until poll
        connectOrder.append(id)
        disconnectNotifs[id] = d.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDisconnected(_:device:)))
        let pid = String(Int(PBDeviceProductID(d)), radix: 16)
        let cfgs = String(PBListeningModeConfigs(d), radix: 16)
        let mode = Int(PBListeningMode(d))
        logger.notice("airpods: connected '\(d.name ?? "?", privacy: .public)' addr=\(id, privacy: .public) pid=0x\(pid, privacy: .public) mode=\(mode) configs=0x\(cfgs, privacy: .public) symbol=\(self.symbolName(for: d), privacy: .public)")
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
        let id = Self.key(device)
        devices.removeValue(forKey: id)
        supported.removeValue(forKey: id)
        modes.removeValue(forKey: id)
        rawLogged.remove(id)
        connectOrder.removeAll { $0 == id }
        disconnectNotifs.removeValue(forKey: id)?.unregister()
        logger.notice("airpods: disconnected '\(device.name ?? "?", privacy: .public)'")
        updatePoll()
        publish()
    }

    // MARK: - mode changes

    /// Writes a mode on the device and publishes the actual readback.
    func set(_ mode: ListeningMode, on id: String) {
        guard let dev = devices[id] else { return }
        PBSetListeningMode(dev, Int32(mode.rawValue))
        logger.notice("airpods: set \(mode.cap, privacy: .public) on '\(dev.name ?? "?", privacy: .public)'")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let dev = self.devices[id] else { return }
            if let actual = self.readMode(dev, id: id) {
                if actual != mode {
                    self.supported[id]?.remove(mode)
                    self.logger.notice("airpods: mode \(mode.cap, privacy: .public) rejected (readback=\(actual.cap, privacy: .public)) — dropping from supported")
                }
                self.modes[id] = actual
            }
            self.publish()
        }
    }

    func cycle(on id: String) {
        guard let dev = devices[id] else { return }
        let cur = modes[id] ?? .off
        let cycleSet = ListeningMode.allCases.filter { supported[id]?.contains($0) ?? true }
        let next = ListeningModeCycle.next(current: cur, cycle: cycleSet)
        logger.notice("airpods: cycle '\(dev.name ?? "?", privacy: .public)' \(cur.cap, privacy: .public) -> \(next.cap, privacy: .public)")
        self.set(next, on: id)
    }

    /// Optimistic mode for UI feedback before the readback lands.
    func optimistic(_ mode: ListeningMode, on id: String) {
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
            logger.notice("airpods: poll timer started (2 s)")
        } else if !want, let t = pollTimer {
            pollTimer = nil
            t.cancel()
            logger.notice("airpods: poll timer stopped")
        }
    }

    private func poll() {
        var changed = false
        for (id, dev) in devices {
            if let m = readMode(dev, id: id), m != modes[id] {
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
