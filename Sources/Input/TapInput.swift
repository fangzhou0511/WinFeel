import CoreGraphics
import IOKit.hidsystem

/// Physical keyboard key, 1000 + Quartz button number, or -1 for a discrete wheel.
struct TapInput {
    let key: Int
    let flags: CGEventFlags
    let rightCommand: Bool
    let leftCommand: Bool

    static func reading(_ key: Int, _ flags: CGEventFlags) -> Self {
        let command = flags.contains(.maskCommand)
        return Self(
            key: key,
            flags: flags,
            rightCommand: command && flags.rawValue & UInt64(NX_DEVICERCMDKEYMASK) != 0,
            leftCommand: command && flags.rawValue & UInt64(NX_DEVICELCMDKEYMASK) != 0
        )
    }
}

enum TapPlan {
    case pass
    case replace(Int, CGEventFlags)
    case command(String)
    case switchStep(Bool)
    case invertScroll
}
