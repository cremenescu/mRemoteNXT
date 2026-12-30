// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Deciding whether a VNC server may have the password of its connection.
///
/// Most VNC logons say nothing about who is at the other end. Apple's (Screen Sharing) and
/// UltraVNC's MS-Logon II encrypt the account with numbers the server picks, and VeNCrypt over
/// TLS without a certificate with a key agreed on with whoever answered: in all three, a
/// computer that answers in the server's place reads the account. Only VeNCrypt's X509 logons
/// check a certificate, and LibVNCClient has done that by the time it asks for the password.
///
/// The classic VNC password is different: the server gets an answer worked out from it, not
/// the password itself, so there is no question.
///
/// For the others the user is asked, once for each server: what was answered is kept by its
/// address and port (KnownServers). A server that had a certificate and comes without one is
/// asked about again, with a warning and whatever the logon, because that is how a computer
/// in its place would look.
public enum VNCServerTrust {

    public static func key(host: String, port: Int) -> String {
        RDPCertificateTrust.storeKey(host: host, port: port)
    }

    // MARK: - The decision

    public enum Verdict: Equatable, Sendable {
        /// Log on without asking.
        case logOn
        /// Nothing is remembered about this server: ask whether it may have the password.
        case askNew
        /// It proved who it is before, and does not any more: warn before going on.
        case askChanged
    }

    /// - Parameters:
    ///   - verified: the server has shown a certificate this Mac trusts for its address.
    ///   - passwordSent: the logon hands the server the password itself. False for the classic
    ///     VNC one.
    public static func evaluate(verified: Bool, passwordSent: Bool, remembered: KnownServer?) -> Verdict {
        if verified { return .logOn }
        guard let remembered else { return passwordSent ? .askNew : .logOn }
        return remembered.verified ? .askChanged : .logOn
    }
}
