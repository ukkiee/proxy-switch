import Darwin
import Foundation
import ProxySwitchApplication

/// Listening TCP sockets read through libproc, as lsof reads them: no helper,
/// no prompt, and only this user's processes. The calls are in the SDK's
/// libproc.h but Apple does not document them, so a struct change in a
/// later macOS shows as fewer sockets, never as a crash.
public struct LibprocListeningPorts: ListeningPorts {
    public init() {}

    public func scan() -> Result<[ListeningSocket], ListeningScanFailure> {
        let pids: [pid_t]
        switch Self.ownPIDs() {
        case .success(let found): pids = found
        case .failure(let failure): return .failure(failure)
        }
        var sockets: [ListeningSocket] = []
        for pid in pids where pid > 0 {
            let listening = Self.listeningAddresses(of: pid)
            guard !listening.isEmpty else { continue }
            // A process that ended since the list was read gives no name; it listens no more.
            guard let name = Self.name(of: pid) else { continue }
            let directory = Self.workingDirectory(of: pid)
            for (port, address) in listening {
                sockets.append(ListeningSocket(port: port, address: address, pid: pid, process: name, directory: directory))
            }
        }
        return .success(sockets)
    }

    private static func ownPIDs() -> Result<[pid_t], ListeningScanFailure> {
        let type = UInt32(PROC_UID_ONLY)
        let uid = UInt32(getuid())
        let estimate = proc_listpids(type, uid, nil, 0)
        guard estimate > 0 else { return .failure(.processListFailed(errno)) }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(estimate) / MemoryLayout<pid_t>.stride + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listpids(type, uid, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return .failure(.processListFailed(errno)) }
        return .success(Array(pids.prefix(Int(filled) / MemoryLayout<pid_t>.stride)))
    }

    /// Each listening TCP socket's port and bound address. Empty when the
    /// process ended or its descriptors did not read.
    private static func listeningAddresses(of pid: pid_t) -> [(Int, BindAddress)] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for descriptors opened between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let filled = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        var found: [(Int, BindAddress)] = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard read == Int32(MemoryLayout<socket_fdinfo>.size), info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let ini = tcp.tcpsi_ini
            // The port is stored in network byte order in an int.
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
            let address: BindAddress
            if ini.insi_vflag & UInt8(INI_IPV6) != 0 {
                address = BindAddress(ipv6: withUnsafeBytes(of: ini.insi_laddr.ina_6) { Array($0) })
            } else {
                address = BindAddress(ipv4: withUnsafeBytes(of: ini.insi_laddr.ina_46.i46a_addr4) { Array($0) })
            }
            found.append((port, address))
        }
        return found
    }

    private static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
