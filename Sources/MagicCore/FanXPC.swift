import Foundation

public let fanHelperMachService = "dev.magicapple.fanhelper"
public let fanHelperVersion = "3"

/// Designated requirement for a client connecting to the helper: our bundle
/// id signed by the "MagicApple Local Signing" leaf certificate.
public let fanClientRequirement =
    #"identifier "dev.magicapple.MagicApple" and certificate leaf = H"83FA094F93681DCF37FADEA4C18E8963DE541624""#

@objc public protocol FanHelperProtocol {
    func setAuto(reply: @escaping (Bool, String?) -> Void)
    /// Clamped to the fan's [F0Mn, F0Mx] range inside the helper.
    func setTarget(rpm: Double, reply: @escaping (Bool, String?) -> Void)
    func heartbeat(reply: @escaping (Bool) -> Void)
    func version(reply: @escaping (String) -> Void)
}
