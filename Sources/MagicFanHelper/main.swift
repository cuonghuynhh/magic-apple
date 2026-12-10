import Foundation
import MagicCore
import PrivateBridge
import Security
import os

private let logger = Logger(subsystem: "dev.magicapple.fanhelper", category: "helper")

final class FanHelper: NSObject, FanHelperProtocol {
    private var conn: io_connect_t = 0
    private var minRPM = 1200.0
    private var maxRPM = 7200.0
    private var manualActive = false
    private var lastActivity = Date.distantPast
    private var lastConnection = Date.distantPast
    private var lastLoggedRPM = -1.0
    private var openConnections = 0
    private var hasFtst = false
    private let q = DispatchQueue(label: "dev.magicapple.fanhelper.q")

    func openSMC() {
        conn = PB_SMCOpen()
        if conn == 0 { logger.error("AppleSMC open failed") }
        var f: Float = 0
        if PB_SMCReadFlt(conn, PB_SMCKey("F0Mn"), &f) != 0 { minRPM = Double(f) }
        if PB_SMCReadFlt(conn, PB_SMCKey("F0Mx"), &f) != 0 { maxRPM = Double(f) }
        hasFtst = PB_SMCKeyInfo(conn, PB_SMCKey("Ftst"), nil, nil) != 0
        logger.notice("smc open conn=\(self.conn) limits=\(self.minRPM)…\(self.maxRPM) ftst=\(self.hasFtst, privacy: .public)")
    }

    func noteActivity() { lastActivity = Date() }

    func setManualSMC(rpm: Double) -> Bool {
        guard conn != 0 else { return false }
        if hasFtst { _ = PB_SMCWriteUI8(conn, PB_SMCKey("Ftst"), 1) }
        guard PB_SMCWriteUI8(conn, PB_SMCKey("F0Md"), 1) != 0 else { return false }
        let v = Float(rpm)
        guard PB_SMCWriteFlt(conn, PB_SMCKey("F0Tg"), v) != 0 else { return false }
        manualActive = true
        if abs(rpm - lastLoggedRPM) >= 100 {
            lastLoggedRPM = rpm
            logger.notice("manual target=\(rpm, format: .fixed(precision: 0), privacy: .public)")
        }
        return true
    }

    func setAutoSMC() {
        guard conn != 0 else { return }
        _ = PB_SMCWriteUI8(conn, PB_SMCKey("F0Md"), 0)
        if manualActive {
            logger.notice("auto")
        }
        manualActive = false
    }

    // MARK: - FanHelperProtocol

    func setAuto(reply: @escaping (Bool, String?) -> Void) {
        q.async {
            self.noteActivity()
            self.setAutoSMC()
            reply(true, nil)
        }
    }

    func setTarget(rpm: Double, reply: @escaping (Bool, String?) -> Void) {
        q.async {
            self.noteActivity()
            let clamped = min(max(rpm, self.minRPM), self.maxRPM)
            if self.setManualSMC(rpm: clamped) {
                reply(true, nil)
            } else {
                reply(false, "smc write failed")
            }
        }
    }

    func heartbeat(reply: @escaping (Bool) -> Void) {
        q.async { self.noteActivity(); reply(true) }
    }

    func version(reply: @escaping (String) -> Void) {
        reply(fanHelperVersion)
    }

    // MARK: - watchdog

    func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if self.manualActive && Date().timeIntervalSince(self.lastActivity) > 5 {
                logger.notice("watchdog: no activity for 5s → auto")
                self.setAutoSMC()
            }
            if self.openConnections == 0 && !self.manualActive
                && Date().timeIntervalSince(self.lastConnection) > 60 {
                logger.notice("idle 60s in auto → exit")
                exit(0)
            }
        }
        t.resume()
    }

    func connectionClosed() {
        q.async {
            self.openConnections = max(0, self.openConnections - 1)
            self.lastConnection = Date()
            if self.manualActive {
                logger.notice("client disconnected → auto")
                self.setAutoSMC()
            }
        }
    }

    func connectionOpened() {
        q.async {
            self.openConnections += 1
            self.noteActivity()
        }
    }
}

private let helper = FanHelper()

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private var requirement: SecRequirement?
    private let allowlistURL = URL(fileURLWithPath:
        "/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes")

    override init() {
        super.init()
        var req: SecRequirement?
        SecRequirementCreateWithString(fanClientRequirement as CFString, [], &req)
        requirement = req
    }

    private func authorize(_ c: NSXPCConnection) -> Bool {
        guard let tokenValue = c.value(forKey: "auditToken") as? NSValue else {
            logger.error("client: no auditToken")
            return false
        }
        var token = audit_token_t()
        tokenValue.getValue(&token)
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let attrs = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess,
              let code else {
            logger.error("client: SecCodeCopyGuestWithAttributes failed")
            return false
        }
        var err: Unmanaged<CFError>?
        if let requirement,
           SecCodeCheckValidityWithErrors(code, [], requirement, &err) == errSecSuccess {
            logger.notice("client accepted (requirement)")
            return true
        }
        logger.error("client requirement check failed: \(String(describing: err?.takeUnretainedValue()), privacy: .public)")
        // Fallback: identifier + valid signature + cdhash allowlist
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: 0),
                                            &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            logger.error("client: SecCodeCopySigningInformation failed")
            return false
        }
        let ident = dict[kSecCodeInfoIdentifier as String] as? String ?? ""
        let status = dict[kSecCodeInfoStatus as String] as? Int ?? 0
        let valid = status & 1 != 0 // kSecCodeStatusValid
        let cdhash = (dict[kSecCodeInfoUnique as String] as? Data)
            .map { $0.map { String(format: "%02x", $0) }.joined() } ?? ""
        let allowed = ((try? String(contentsOf: allowlistURL, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if ident == "dev.magicapple.MagicApple" && valid && allowed.contains(cdhash) {
            logger.notice("client accepted (cdhash \(cdhash, privacy: .public))")
            return true
        }
        logger.error("client rejected: ident=\(ident, privacy: .public) valid=\(valid) cdhash=\(cdhash, privacy: .public) allowlist=\(allowed.count)")
        return false
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard authorize(c) else { return false }
        c.exportedInterface = NSXPCInterface(with: FanHelperProtocol.self)
        c.exportedObject = helper
        c.invalidationHandler = { helper.connectionClosed() }
        c.interruptionHandler = { helper.connectionClosed() }
        c.resume()
        helper.connectionOpened()
        return true
    }
}

helper.openSMC()
helper.startWatchdog()

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let sig = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sig.setEventHandler {
    helper.setAutoSMC()
    exit(0)
}
sig.resume()
let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigInt.setEventHandler {
    helper.setAutoSMC()
    exit(0)
}
sigInt.resume()

let listener = NSXPCListener(machServiceName: fanHelperMachService)
let listenerDelegate = ListenerDelegate()
listener.delegate = listenerDelegate
listener.resume()
logger.notice("ready v\(fanHelperVersion, privacy: .public)")
dispatchMain()
