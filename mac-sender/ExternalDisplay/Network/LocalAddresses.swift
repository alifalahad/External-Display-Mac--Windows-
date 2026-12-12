// =============================================================================
// LocalAddresses.swift — What a PC can type when it cannot find this Mac
// =============================================================================
// DEVICES.md D7: discovery uses multicast, which many networks block. The Mac
// window shows its addresses and its Bonjour name under "If the PC cannot find
// this Mac"; the PC accepts both (IPv4, name.local), with the port of a second
// copy of the app.
// =============================================================================

import Foundation
import SystemConfiguration
import AppKit   // NSWorkspace: the Tailscale app

enum LocalAddresses {
    /// IPv4 addresses of the interfaces that are up (no loopback). 169.254.x.x
    /// (a direct cable, no router) comes last.
    static func ipv4() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !result.contains(text) { result.append(text) }
        }
        return result.filter { !$0.hasPrefix("169.254.") } + result.filter { $0.hasPrefix("169.254.") }
    }

    /// This Mac's address in a Tailscale network (100.64.0.0/10), when it is on:
    /// the PCs of the same account reach it there from any network
    static func tailnet(in addresses: [String] = ipv4()) -> String? {
        addresses.first { address in
            let parts = address.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
        }
    }

    /// The Tailscale app, when it is installed (App Store or download): opened
    /// to sign in when this Mac has no Tailscale address yet
    static func tailscaleApp() -> URL? {
        for id in ["io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    /// "Alifs-MacBook-Air.local" (the name Bonjour answers to)
    static func localHostName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    /// "192.168.1.20 · 10.0.0.5 · Alifs-MacBook-Air.local", each with the port
    /// when it is not the default (a second copy of the app)
    static func whatToType(port: UInt16) -> String {
        let suffix = port == ProtocolConstants.tcpPort ? "" : ":\(port)"
        var items = ipv4().map { $0 + suffix }
        if let name = localHostName() { items.append(name + suffix) }
        return items.isEmpty ? "no network" : items.joined(separator: " · ")
    }
}
