import Testing
import Foundation

@testable import MagicCore

// MARK: - ListeningModeCycle

@Test func cycleFullOrder() {
    let all = ListeningMode.allCases
    #expect(ListeningModeCycle.next(current: .off, cycle: all) == .noiseCancellation)
    #expect(ListeningModeCycle.next(current: .noiseCancellation, cycle: all) == .transparency)
    #expect(ListeningModeCycle.next(current: .transparency, cycle: all) == .adaptive)
    #expect(ListeningModeCycle.next(current: .adaptive, cycle: all) == .off)
}

@Test func cycleSubsetAlternates() {
    let set: [ListeningMode] = [.noiseCancellation, .transparency]
    #expect(ListeningModeCycle.next(current: .noiseCancellation, cycle: set) == .transparency)
    #expect(ListeningModeCycle.next(current: .transparency, cycle: set) == .noiseCancellation)
}

@Test func cycleCurrentNotInSetReturnsFirst() {
    let set: [ListeningMode] = [.noiseCancellation, .transparency]
    #expect(ListeningModeCycle.next(current: .off, cycle: set) == .noiseCancellation)
}

@Test func cycleSingleElementStays() {
    #expect(ListeningModeCycle.next(current: .off, cycle: [.off]) == .off)
}

@Test func cycleEmptySetStays() {
    #expect(ListeningModeCycle.next(current: .adaptive, cycle: []) == .adaptive)
}

// MARK: - AirPodsSymbol

@Test func symbolKnownProductIDs() {
    #expect(AirPodsSymbol.name(productID: 0x201B) == "airpods.gen4")
    #expect(AirPodsSymbol.name(productID: 0x2013) == "airpods.gen3")
    #expect(AirPodsSymbol.name(productID: 0x200F) == "airpods")
    #expect(AirPodsSymbol.name(productID: 0x200E) == "airpodspro")
    #expect(AirPodsSymbol.name(productID: 0x200A) == "airpodsmax")
}

@Test func symbolUnknownFallsBack() {
    #expect(AirPodsSymbol.name(productID: 0x9999) == "airpods")
    #expect(AirPodsSymbol.symbols(productID: 0x9999).last == "airpods")
    #expect(AirPodsSymbol.symbols(productID: 0x201B).last == "airpods")
}

// MARK: - ListeningMode labels

@Test func modeTitles() {
    #expect(ListeningMode.off.title == "Tắt")
    #expect(ListeningMode.noiseCancellation.title == "Chống ồn")
    #expect(ListeningMode.transparency.title == "Xuyên âm")
    #expect(ListeningMode.adaptive.title == "Thích ứng")
    #expect(ListeningMode.off.touchBarCap == "OFF")
    #expect(ListeningMode.noiseCancellation.touchBarCap == "NOISE CANCEL")
    #expect(ListeningMode.transparency.touchBarCap == "TRANSPARENCY")
    #expect(ListeningMode.adaptive.touchBarCap == "ADAPTIVE")
}

// MARK: - lsms mask → supported modes

@Test func maskSupportedModes() {
    #expect(ListeningMode.supportedModes(mask: 7) == [.off, .noiseCancellation, .transparency, .adaptive])
    #expect(ListeningMode.supportedModes(mask: 0) == ListeningMode.allCases)
    #expect(ListeningMode.supportedModes(mask: 1) == [.off, .noiseCancellation])
    #expect(ListeningMode.supportedModes(mask: 2) == [.off, .transparency])
    #expect(ListeningMode.supportedModes(mask: 4) == [.off, .adaptive])
}

// MARK: - AirPodsDockLayout

@Test func dockSlots() {
    #expect(AirPodsDockLayout.slots(airPodsWidth: 0) == 9.5)
    #expect(AirPodsDockLayout.slots(airPodsWidth: 98) == 6.5)
    #expect(AirPodsDockLayout.slots(airPodsWidth: 84) == 6.5)
    #expect(AirPodsDockLayout.slots(airPodsWidth: 32) == 8.5)
}

// MARK: - KeyShortcut validation & display

@Test func shortcutValidation() {
    #expect(KeyShortcut(keyCode: 45, modifiers: [.control, .option]).isValid)
    #expect(KeyShortcut(keyCode: 96, modifiers: []).isValid)          // F5 alone
    #expect(KeyShortcut(keyCode: 122, modifiers: []).isValid)         // F1
    #expect(KeyShortcut(keyCode: 90, modifiers: []).isValid)          // F20
    #expect(!KeyShortcut(keyCode: 0, modifiers: []).isValid)          // A alone
    #expect(!KeyShortcut(keyCode: 45, modifiers: []).isValid)         // N alone
}

@Test func shortcutDisplay() {
    #expect(KeyShortcut(keyCode: 45, modifiers: [.control, .option]).display == "⌃⌥N")
    #expect(KeyShortcut(keyCode: 96, modifiers: [.command, .shift]).display == "⇧⌘F5")
    #expect(KeyShortcut(keyCode: 96, modifiers: []).display == "F5")
    #expect(KeyShortcut(keyCode: 49, modifiers: [.command]).display == "⌘␣")
}

// MARK: - ModeIconTable

private func tableJSON(_ s: String) -> Data { s.data(using: .utf8)! }

@Test func modeIconTableProductOverridesDefault() {
    let bundle = tableJSON(#"{"default":{"adaptive":["privateSymbol:a"]},"products":{"0x201B":{"adaptive":["asset:FW/N","symbol:b"]}}}"#)
    let t = ModeIconTable(bundle: bundle, user: nil)
    #expect(t.sources(productID: 0x201B, mode: .adaptive)
        == [.asset(framework: "FW", name: "N"), .symbol("b"), .privateSymbol("a")])
}

@Test func modeIconTableMissingProductFallsToDefault() {
    let t = ModeIconTable(bundle: tableJSON(#"{"default":{"off":["text:OFF"]}}"#), user: nil)
    #expect(t.sources(productID: 0x9999, mode: .off) == [.text("OFF")])
}

@Test func modeIconTableUserPrecedence() {
    let bundle = tableJSON(#"{"default":{"adaptive":["symbol:old"]},"products":{"0x201B":{"adaptive":["symbol:prod"]}}}"#)
    let user = tableJSON(#"{"default":{"adaptive":["privateSymbol:new"]}}"#)
    let t = ModeIconTable(bundle: bundle, user: user)
    // user "default" replaces bundled default; product list still comes first
    #expect(t.sources(productID: 0x201B, mode: .adaptive) == [.symbol("prod"), .privateSymbol("new")])
    #expect(t.sources(productID: 0x9999, mode: .adaptive) == [.privateSymbol("new")])
}

@Test func modeIconTableUnknownModeKeysIgnored() {
    let t = ModeIconTable(bundle: tableJSON(#"{"default":{"spatial":["symbol:x"],"off":["text:OFF"]}}"#), user: nil)
    #expect(t.sources(productID: 0x201B, mode: .off) == [.text("OFF")])
}

@Test func modeIconTableEmptyGivesNoSources() {
    let t = ModeIconTable(bundle: nil, user: nil)
    #expect(t.sources(productID: 0x201B, mode: .adaptive).isEmpty)
}

@Test func modeIconSourceParses() {
    #expect(ModeIconSource("asset:HeadphoneCommonUIKit/Noise Cancellation")
        == .asset(framework: "HeadphoneCommonUIKit", name: "Noise Cancellation"))
    #expect(ModeIconSource("privateSymbol:person.and.sparkles.fill") == .privateSymbol("person.and.sparkles.fill"))
    #expect(ModeIconSource("symbol:airpods") == .symbol("airpods"))
    #expect(ModeIconSource("text:OFF") == .text("OFF"))
    #expect(ModeIconSource("bogus:x") == nil)
}
