import Testing
import Foundation
@testable import MagicCore

@Test func defaultHasSevenBindingsInOrder() {
    let b = AppConfig.default.bindings
    #expect(b.count == 7)
    #expect(b[0].trigger == .tap(fingers: 3) && b[0].actions == [.middleClick])
    #expect(b[1].trigger == .click(fingers: 4) && b[1].actions == [.keyShortcut(KeyShortcut(keyCode: 13, modifiers: [.command]))])
    #expect(b[2].trigger == .tipTap(side: .left) && b[2].actions == [.keyShortcut(KeyShortcut(keyCode: 123, modifiers: [.option, .command]))])
    #expect(b[3].trigger == .tipTap(side: .right) && b[3].actions == [.keyShortcut(KeyShortcut(keyCode: 124, modifiers: [.option, .command]))])
    #expect(b[4].trigger == .edgeSlide(edge: .left, fingers: 1) && b[4].actions == [.volumeSlider])
    #expect(b[5].trigger == .swipe(fingers: 3, direction: .down) && b[5].actions == [.openApp(bundleID: "com.apple.finder")])
    #expect(b[6].trigger == .horizontalDrag(fingers: 3) && b[6].actions == [.tabScrub])
    #expect(b.allSatisfy { $0.enabled })
    #expect(AppConfig.default.touchBar == [.dateTime(format: "EEE dd/MM h:mm a"), .batteryRemaining, .airPods, .dock, .temperatures])
    #expect(AppConfig.default.calibrationEnabled)
    #expect(AppConfig.default.version == 3)
}

@Test func configRoundTripsThroughJSON() throws {
    let data = try JSONEncoder().encode(AppConfig.default)
    #expect(try JSONDecoder().decode(AppConfig.self, from: data) == AppConfig.default)
}

@Test func thresholdAdjustClamps() {
    var t = Thresholds.default
    t.adjust(.tapMaxDuration, by: 100)
    #expect(t[.tapMaxDuration] == 0.30)
    t.adjust(.tapMaxDuration, by: -100)
    #expect(t[.tapMaxDuration] == 0.12)
    var t2 = Thresholds.default
    t2.adjust(.tabStepMM, by: 1)
    #expect(t2[.tabStepMM] == 10.5)
}

@Test func oldConfigWithoutVolumeGainDecodes() throws {
    let json = """
    {"version":1,"calibrationEnabled":true,"bindings":[],"touchBar":[]}
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(AppConfig.self, from: json)
    #expect(cfg.volumeGain == 1.25)
    #expect(cfg.volumeMaxGain == 2.0)
    #expect(cfg.fourFingerClickForceRatio == 1.12)
}

@Test func oldConfigWithoutScrollInvertDecodes() throws {
    // configs written before the scroll-inversion feature decode false
    let json = """
    {"version":3,"calibrationEnabled":true,"bindings":[],"touchBar":[]}
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(AppConfig.self, from: json)
    #expect(cfg.scrollInvertVertical == false)
    #expect(cfg.scrollInvertHorizontal == false)
}

@Test func oldConfigWithForceDecodes() throws {
    // configs written by the force-gate build must still decode
    let json = """
    {"version":1,"calibrationEnabled":true,"bindings":[],"touchBar":[],"fourFingerClickForce":0.7}
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(AppConfig.self, from: json)
    #expect(cfg.calibrationEnabled == true)
}

@Test func defaultIncludesTemperatures() {
    #expect(AppConfig.default.touchBar.contains(.temperatures))
}

@Test func v1ConfigMigratesAddingTemperatures() throws {
    let v1 = AppConfig(version: 1, bindings: [],
                       touchBar: [.dateTime(format: "x"), .batteryRemaining, .dock],
                       calibrationEnabled: true)
    let m = AppConfig.migrated(v1)
    #expect(m.version == 3)
    #expect(m.touchBar == [.dateTime(format: "x"), .batteryRemaining, .airPods, .dock, .temperatures])
}

@Test func v1ConfigWithoutDockAppendsTemperatures() {
    let v1 = AppConfig(version: 1, bindings: [],
                       touchBar: [.batteryRemaining], calibrationEnabled: true)
    #expect(AppConfig.migrated(v1).touchBar == [.batteryRemaining, .airPods, .temperatures])
}

@Test func v2ConfigUnchanged() {
    let v2 = AppConfig.default
    #expect(AppConfig.migrated(v2) == v2)
}

@Test func defaultFormatSplits() {
    let p = TouchBarDateParts.split(format: "EEE dd/MM h:mm a")
    #expect(p.label == "EEE dd/MM" && p.value == "h:mm a")
}

@Test func customFormatValueOnly() {
    let p = TouchBarDateParts.split(format: "HH:mm")
    #expect(p.label == "" && p.value == "HH:mm")
}

@Test func labelHoursMinutes() {
    #expect(BatteryText.label(.seconds(4500)) == "1H15M")
}
@Test func labelUnderAnHour() {
    #expect(BatteryText.label(.seconds(2700)) == "45M")
}
@Test func labelOnAC() {
    #expect(BatteryText.label(.unlimited) == "∞")
}
@Test func labelUnknown() {
    #expect(BatteryText.label(.unknown) == "…")
}

@Test func v2ConfigMigratesAddingAirPodsAfterBattery() {
    let v2 = AppConfig(version: 2, bindings: [],
                       touchBar: [.dateTime(format: "x"), .batteryRemaining, .dock, .temperatures],
                       calibrationEnabled: true)
    let m = AppConfig.migrated(v2)
    #expect(m.version == 3)
    #expect(m.touchBar == [.dateTime(format: "x"), .batteryRemaining, .airPods, .dock, .temperatures])
}

@Test func v2ConfigWithoutBatteryInsertsAirPodsBeforeDock() {
    let v2 = AppConfig(version: 2, bindings: [],
                       touchBar: [.dock], calibrationEnabled: true)
    #expect(AppConfig.migrated(v2).touchBar == [.airPods, .dock])
}

@Test func v2JSONWithoutAirPodsHotkeysDecodesWithDefault() throws {
    let json = """
    {"version":2,"calibrationEnabled":true,"bindings":[],"touchBar":[]}
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(AppConfig.self, from: json)
    #expect(cfg.airPodsHotkeys.cycle == KeyShortcut(keyCode: 45, modifiers: [.control, .option]))
    #expect(cfg.airPodsHotkeys.off == nil)
    #expect(cfg.airPodsHotkeys.adaptive == nil)
}

@Test func airPodsHotkeysRoundTripsNilShortcuts() throws {
    var cfg = AppConfig.default
    cfg.airPodsHotkeys.transparency = KeyShortcut(keyCode: 99, modifiers: [.command])
    let data = try JSONEncoder().encode(cfg)
    let back = try JSONDecoder().decode(AppConfig.self, from: data)
    #expect(back.airPodsHotkeys == cfg.airPodsHotkeys)
    #expect(back.airPodsHotkeys.noiseCancellation == nil)
}
