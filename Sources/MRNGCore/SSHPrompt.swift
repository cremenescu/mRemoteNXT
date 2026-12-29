// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Darwin

/// Which machine of an SSH connection is asking for a password.
///
/// Every machine is logged on to by an ssh of its own: the one started for the server, under it
/// the one for the last jump host, and so on. They ask one after the other in the same terminal,
/// and what is written there does not tell them apart. ~/.ssh/config can give a machine another
/// name, or send the connection through one the app has never heard of, and a jump host can write
/// what it likes in its banner and in its prompt, the server's name included.
///
/// The processes do tell: ssh opens /dev/tty to ask, and closes it once it is answered.
public enum SSHPrompt {
    /// 0 for the server itself, 1 for the last jump host, 2 for the one before it. nil when none
    /// of them is asking.
    ///
    /// - Parameter process: the ssh that was started for the connection, or the sftp.
    public static func machineAsking(under process: pid_t, ssh: String = "/usr/bin/ssh") -> Int? {
        // Only ssh counts: sftp has it as a child, and a shell may stand between two of them.
        let isSSH = path(of: process) == ssh
        if isSSH, isAsking(process) { return 0 }
        for child in children(of: process) {
            if let machine = machineAsking(under: child, ssh: ssh) { return isSSH ? machine + 1 : machine }
        }
        return nil
    }

    private static func path(of process: pid_t) -> String {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
        return String(decoding: buffer.prefix(max(0, Int(length))), as: UTF8.self)
    }

    private static func children(of process: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(process, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.stride))
        return Array(buffer.prefix(max(0, Int(count))))
    }

    private static func isAsking(_ process: pid_t) -> Bool {
        let size = proc_pidinfo(process, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(process, PROC_PIDLISTFDS, 0, &files, size)
        return files.prefix(max(0, Int(filled)) / MemoryLayout<proc_fdinfo>.stride).contains { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(process, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info,
                                 Int32(MemoryLayout<vnode_fdinfowithpath>.size)) > 0 else { return false }
            return withUnsafeBytes(of: info.pvip.vip_path) { path in
                path.prefix { $0 != 0 }.elementsEqual("/dev/tty".utf8)
            }
        }
    }
}
