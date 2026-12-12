import AppKit
import MagicCore
import os

final class ConfigStore {
    static let shared = ConfigStore()

    private(set) var config: AppConfig
    private(set) var isFirstRun = false
    let directory: URL
    private let configURL: URL
    private let thresholdsURL: URL
    private var thresholdsByDevice: [String: Thresholds] = [:]
    private var saveWork: DispatchWorkItem?
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "config")

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MagicApple", isDirectory: true)
        self.directory = dir
        configURL = dir.appendingPathComponent("config.json")
        thresholdsURL = dir.appendingPathComponent("thresholds.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
            let m = AppConfig.migrated(cfg)
            config = m
            if m != cfg { save() }
        } else {
            if FileManager.default.fileExists(atPath: configURL.path) {
                let bak = configURL.appendingPathExtension("bak")
                try? FileManager.default.removeItem(at: bak)
                try? FileManager.default.moveItem(at: configURL, to: bak)
                logger.warning("config.json corrupted — backed up to config.json.bak")
            } else {
                isFirstRun = true
            }
            config = .default
            save()
        }
        if let data = try? Data(contentsOf: thresholdsURL),
           let t = try? JSONDecoder().decode([String: Thresholds].self, from: data) {
            thresholdsByDevice = t
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    func save() {
        try? Self.makeEncoder().encode(config).write(to: configURL, options: .atomic)
    }

    func setCalibrationEnabled(_ on: Bool) {
        config.calibrationEnabled = on
        save()
    }

    func setFanMode(_ m: FanMode) {
        config.fanMode = m
        save()
    }

    func setScrollInvertVertical(_ on: Bool) {
        config.scrollInvertVertical = on
        save()
    }

    func setScrollInvertHorizontal(_ on: Bool) {
        config.scrollInvertHorizontal = on
        save()
    }

    func setAirPodsHotkeys(_ hk: AirPodsHotkeys) {
        config.airPodsHotkeys = hk
        save()
    }

    func thresholds(for deviceKey: String) -> Thresholds {
        thresholdsByDevice[deviceKey] ?? .default
    }

    func setThresholds(_ t: Thresholds, for deviceKey: String) {
        thresholdsByDevice[deviceKey] = t
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            try? Self.makeEncoder().encode(self.thresholdsByDevice)
                .write(to: self.thresholdsURL, options: .atomic)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func resetCalibration() {
        thresholdsByDevice.removeAll()
        try? FileManager.default.removeItem(at: thresholdsURL)
    }
}
