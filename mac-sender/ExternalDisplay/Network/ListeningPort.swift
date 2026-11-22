// =============================================================================
// ListeningPort.swift — Which TCP port this Mac listens on (DEVICES.md D8)
// =============================================================================
// The usual port (9876; 9876 + 10·(n−1) for copy n) may be held by another
// program. Then the next free port of the copy's ten is used. Bonjour carries
// the port and PCs use it (since D2); a typed address needs it (the window
// shows it). The Mac says which program holds the usual port. A second copy
// of this app is not the reason: that one ends at start (SingleInstance).
//
// Why a probe before NWListener: with allowLocalEndpointReuse (SO_REUSEPORT)
// two programs that both ask for it can listen on one port, and connections
// then go to either. The probe asks for SO_REUSEADDR only (a restart after
// TIME_WAIT still works) and so fails whenever anything listens there.
// =============================================================================

import Foundation
import Darwin

enum ListeningPort {
    /// Ports tried, from the copy's own: 9876…9885 for the first copy
    static let candidates = 10

    /// The first port of preferred…preferred + 9 that isFree accepts; nil if none
    static func choose(preferred: UInt16, isFree: (UInt16) -> Bool) -> UInt16? {
        for offset in 0..<candidates {
            let (port, overflow) = preferred.addingReportingOverflow(UInt16(offset))
            if overflow { return nil }
            if isFree(port) { return port }
        }
        return nil
    }

    /// Whether nothing else listens on this TCP port: a bind to every address,
    /// IPv6 (with IPv4 mapped, as NWListener listens) and IPv4; and no program
    /// this Mac can see (this user's) listening on a single address of it (a
    /// LAN address, 127.0.0.1), which such a bind with SO_REUSEADDR does not
    /// notice. This app itself does not count (a restarting listener).
    static func isFree(_ port: UInt16) -> Bool {
        canBind(port, family: AF_INET6) && canBind(port, family: AF_INET) && holder(of: port, besides: getpid()) == nil
    }

    private static func canBind(_ port: UInt16, family: Int32) -> Bool {
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return family == AF_INET6 }   // no IPv6 at all: only IPv4 counts
        defer { Darwin.close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        let result: Int32
        if family == AF_INET6 {
            var off: Int32 = 0   // dual stack, like the listener: an IPv4-only holder counts too
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_any
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = INADDR_ANY
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        return result == 0 && listen(fd, 1) == 0
    }

    /// The program listening on this TCP port, e.g. "node (pid 812)". Only
    /// this user's programs can be seen; nil when it is another user's (or root's).
    static func holder(of port: UInt16, besides ownPid: pid_t? = nil) -> String? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, listed))) where pid > 0 && pid != ownPid {
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.size + 8)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.size))
            guard got > 0 else { continue }
            for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.size)
            where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                      info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let tcp = info.psi.soi_proto.pri_tcp
                let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
                guard localPort == port, tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
                var name = [CChar](repeating: 0, count: 256)
                proc_name(pid, &name, UInt32(name.count))
                let text = String(cString: name)
                return "\(text.isEmpty ? "a program" : text) (pid \(pid))"
            }
        }
        return nil
    }

    /// What the Mac window says when the usual port was taken (nil: it was not)
    static func note(usual: UInt16, got: UInt16?, holder: String?) -> String? {
        guard got != usual else { return nil }
        let who = holder.map { "Port \(usual) is used by \($0)" } ?? "Port \(usual) is used by another program"
        guard let got else {
            return who + ", and so are the next \(candidates - 1). Quit that program: this Mac tries again every few seconds."
        }
        return who + ". This Mac listens on port \(got) instead: PCs find it by themselves; "
            + "a typed address needs :\(got)."
    }
}
