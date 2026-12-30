// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Deciding whether to go on with an RDP server that has no TLS.
///
/// Such a server has at most RDP's own old encryption, and no certificate: nothing says which
/// computer it is, and one that answers in its place, or stands in between, reads the password
/// and the whole session. Windows Server 2003 is one until Service Pack 1 and a certificate
/// are put on it, and so is an xrdp that cannot read its certificate.
///
/// It counts as a server whose certificate this Mac does not trust, so the policy for those
/// (RDPCertificateTrust) decides here as well: ask, once for each server, refuse, or go on. A
/// server that used to show a certificate is asked about with a warning, because that is how
/// a computer in its place would look.
public enum RDPServerTrust {

    public enum Verdict: Equatable, Sendable {
        /// Go on without asking.
        case accept
        /// Refuse without asking (strict policy).
        case reject
        /// Nothing says that this server ever had a certificate: ask about it.
        case askNew
        /// It had one when it was connected to before: warn before going on.
        case askChanged
    }

    /// - Parameters:
    ///   - policy: the one for this connection (RDPCertificateTrust.effectivePolicy).
    ///   - certificateRemembered: the user has trusted a certificate of this server.
    ///   - remembered: what KnownServers.rdp has about it.
    public static func evaluate(policy: RDPCertificateTrust.Policy, certificateRemembered: Bool,
                                remembered: KnownServer?) -> Verdict {
        if policy == .acceptAll { return .accept }
        // Accepted without TLS, after any certificate it had (see keepCertificate).
        if remembered?.verified == false { return .accept }
        if policy == .strict { return .reject }
        return certificateRemembered || remembered != nil ? .askChanged : .askNew
    }

    /// The server came with TLS and its certificate was let through without a question, or
    /// trusted for good: from now on it is held to having one.
    ///
    /// A certificate the user has trusted is in `certificates`. One that this Mac trusts by
    /// itself is kept nowhere else, so the server goes into `servers`. Under Accept all nobody
    /// has looked at the certificate, and nothing is kept.
    public static func keepCertificate(of key: String, policy: RDPCertificateTrust.Policy,
                                       certificates: RDPCertificateTrust.Store, servers: KnownServers) {
        guard policy != .acceptAll else { return }
        if certificates.fingerprint(for: key) == nil {
            servers.remember(key, verified: true)
        } else if servers.server(for: key) != nil {
            servers.forget([key])
        }
    }
}
