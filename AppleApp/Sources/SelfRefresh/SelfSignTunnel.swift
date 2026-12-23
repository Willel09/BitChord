#if os(iOS)
import Foundation
import os
import BitChordShared

/// `selfsign:` diagnostic lines: DebugLog (stderr), the exportable playback
/// log (Settings › Diagnostic reports) and the unified log (Console.app,
/// subsystem app.bitchord, category selfsign). Never secrets.
enum SelfSignLog {
    private static let logger = Logger(subsystem: "app.bitchord", category: "selfsign")

    static func log(_ message: String) {
        let line = "selfsign: \(message)"
        logger.notice("\(line, privacy: .public)")
        DebugLog.shared.d(message: line)
        PlaybackDebugLog.shared.record(line)
    }
}

/// What the loopback WireGuard peer has seen (mirror of the core's ProxyStatus).
struct TunnelProxyStatus: Sendable, Equatable {
    var running: Bool
    var listening: String
    var datagrams: UInt64
    var handshakes: UInt64
    var handshakeFailures: UInt64
    var initiationsSent: UInt64
    var tunnelPackets: UInt64
    var swapped: UInt64
    var dropped: UInt64
    var rebinds: UInt64
    var secondsSinceHandshake: UInt64?
    var secondsSinceDatagram: UInt64?
    var lastError: String?
    var lastDropped: String?

    static let stopped = TunnelProxyStatus(running: false, listening: "", datagrams: 0, handshakes: 0,
        handshakeFailures: 0, initiationsSent: 0, tunnelPackets: 0, swapped: 0, dropped: 0, rebinds: 0)

    var summary: String {
        "proxy running=\(running) on \(listening.isEmpty ? "-" : listening) datagrams=\(datagrams) handshakes=\(handshakes)"
            + " failed=\(handshakeFailures) initiated=\(initiationsSent) packets=\(tunnelPackets) swapped=\(swapped)"
            + " dropped=\(dropped) rebinds=\(rebinds) last_handshake=\(secondsSinceHandshake.map { "\($0)s ago" } ?? "never")"
            + (lastError.map { " last_error=\($0)" } ?? "") + (lastDropped.map { " last_dropped=\($0)" } ?? "")
    }
}

/// Where the core's lockdown check stopped (mirror of TunnelStage).
enum LockdownStage: String, Sendable {
    case ok, pairingFile, connect, lockdown, session, wrongDevice
}

struct LockdownCheck: Sendable, Equatable {
    var stage: LockdownStage
    var detail: String
    var elapsedMs: UInt64
}

/// Why BitChord can't reach the iPhone through the tunnel, most specific first.
enum TunnelProblem: String, Sendable, Equatable {
    case unavailable
    case pairingFile
    /// WireGuard mode: the in-app WireGuard peer isn't listening.
    case proxyNotRunning
    /// WireGuard mode: the WireGuard app sent nothing to 127.0.0.1:51820.
    case noWireGuardTraffic
    /// WireGuard mode: handshakes arrive but with other keys.
    case wrongKeys
    /// WireGuard mode: packets from another address than 10.7.0.0.
    case wrongAddress
    /// Packets go round the tunnel but lockdownd never answers.
    case lockdownSilent
    /// LocalDevVPN mode (or generic): no TCP answer from 10.7.0.1:62078.
    case connectTimeout
    /// lockdownd refuses network connections (Wi-Fi connections off).
    case refused
    case lockdown
    /// Pairing / TLS rejected.
    case session
    case wrongDevice

    var title: String {
        switch self {
        case .unavailable: return String(localized: "Self-refresh isn’t included in this build.")
        case .pairingFile: return String(localized: "Pairing file missing — run BitChord iPhone Setup on your Mac.")
        case .proxyNotRunning: return String(localized: "BitChord’s WireGuard peer isn’t running. Reopen BitChord, or switch to LocalDevVPN.")
        case .noWireGuardTraffic: return String(localized: "WireGuard isn’t sending anything to BitChord. Switch on the BitChord tunnel in WireGuard (re-add it with Add BitChord to WireGuard if it’s another profile).")
        case .wrongKeys: return String(localized: "The WireGuard profile has other keys. Delete it in WireGuard and tap Add BitChord to WireGuard again.")
        case .wrongAddress: return String(localized: "The WireGuard profile has another address. Delete it in WireGuard and tap Add BitChord to WireGuard again.")
        case .lockdownSilent: return String(localized: "The tunnel works, but the iPhone’s lockdown service doesn’t answer through it. Run BitChord iPhone Setup on your Mac again.")
        case .connectTimeout: return String(localized: "No answer from 10.7.0.1. Switch on LocalDevVPN (or WireGuard), then try again.")
        case .refused: return String(localized: "The iPhone refuses network connections. Run BitChord iPhone Setup on your Mac again.")
        case .lockdown: return String(localized: "The iPhone’s lockdown service answered but didn’t respond. Try again.")
        case .session: return String(localized: "The iPhone no longer accepts the pairing file. Run BitChord iPhone Setup on your Mac again.")
        case .wrongDevice: return String(localized: "The pairing file belongs to another iPhone. Run BitChord iPhone Setup on your Mac again.")
        }
    }

    /// Short stage name shown in the tunnel row and logs.
    var stage: String {
        switch self {
        case .unavailable: return "unavailable"
        case .pairingFile: return "pairing file"
        case .proxyNotRunning: return "proxy not running"
        case .noWireGuardTraffic: return "no WireGuard traffic"
        case .wrongKeys: return "handshake rejected (keys)"
        case .wrongAddress: return "wrong tunnel address"
        case .lockdownSilent: return "lockdownd timeout"
        case .connectTimeout: return "no answer from 10.7.0.1"
        case .refused: return "connection refused"
        case .lockdown: return "lockdown query failed"
        case .session: return "pairing/TLS rejected"
        case .wrongDevice: return "wrong iPhone"
        }
    }

    /// Combines the lockdown check with what the WireGuard peer saw during it.
    /// `before`/`after` are nil in LocalDevVPN mode.
    static func classify(_ check: LockdownCheck, before: TunnelProxyStatus?, after: TunnelProxyStatus?) -> TunnelProblem? {
        switch check.stage {
        case .ok: return nil
        case .pairingFile: return .pairingFile
        case .lockdown: return .lockdown
        case .session: return .session
        case .wrongDevice: return .wrongDevice
        case .connect:
            if check.detail.localizedCaseInsensitiveContains("refused") { return .refused }
            guard let after else { return .connectTimeout }
            guard after.running else { return .proxyNotRunning }
            let b = before ?? .stopped
            if after.handshakeFailures > b.handshakeFailures { return .wrongKeys }
            if after.dropped > b.dropped { return .wrongAddress }
            if after.swapped > b.swapped { return .lockdownSilent }
            if after.datagrams == b.datagrams {
                return after.handshakeFailures > 0 && after.handshakes == 0 ? .wrongKeys : .noWireGuardTraffic
            }
            // Handshakes but none of our packets: the profile doesn't route 10.7.0.1.
            return after.handshakes == 0 ? .wrongKeys : .wrongAddress
        }
    }
}
#endif
