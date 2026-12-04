// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

// A VNC connection's settings: mRemoteNG's own attributes (ProtocolVNC.cs), each with its
// Inherit flag, read the way this app uses them. VNCCompression and the proxy's address,
// port and credentials are not used here; like every attribute, they are written back to
// the file untouched.

/// mRemoteNG's VNCAuthMode.
public enum VNCLogon: String, CaseIterable, Sendable {
    /// The VNC password, or none. Toward a Mac, given a username: Apple's own logon.
    case vnc = "AuthVNC"
    /// A Windows account (UltraVNC's MS-Logon II).
    case windows = "AuthWin"
}

/// mRemoteNG's VNCSmartSizeMode.
public enum VNCScaling: String, CaseIterable, Sendable {
    /// One remote pixel per point, scrolled when the desktop does not fit.
    case none = "SmartSNo"
    /// mRemoteNG stretches the desktop over the whole window. Shown here like `aspect`, as
    /// a stretched desktop distorts the text.
    case free = "SmartSFree"
    /// Fitted into the tab, keeping its proportions. mRemoteNG's default.
    case aspect = "SmartSAspect"

    /// Fitted into the tab (`free` included), rather than one remote pixel per point.
    public var fits: Bool { self != .none }
}

/// mRemoteNG's VNCEncoding: the encoding the server is asked for first.
public enum VNCEncoding: String, CaseIterable, Sendable {
    case raw = "EncRaw"
    case rre = "EncRRE"
    case corre = "EncCorre"
    case hextile = "EncHextile"
    case zlib = "EncZlib"
    case tight = "EncTight"
    case zlibHex = "EncZLibHex"
    case zrle = "EncZRLE"

    /// LibVNCClient's name for it. LibVNCClient has no ZlibHex decoder, so ZlibHex asks for
    /// the encoding after it in mRemoteNG's list, ZRLE.
    public var libVNCName: String {
        switch self {
        case .raw: return "raw"
        case .rre: return "rre"
        case .corre: return "corre"
        case .hextile: return "hextile"
        case .zlib: return "zlib"
        case .tight: return "tight"
        case .zlibHex, .zrle: return "zrle"
        }
    }

    /// What a server that lacks the chosen encoding gets to pick from: the other encodings
    /// LibVNCClient decodes, the most compact first.
    static let fallbackOrder = ["tight", "zrle", "hextile", "zlib", "corre", "rre", "raw"]

    /// LibVNCClient's encodings string: this encoding first, CopyRect next (for windows
    /// moved on the remote screen, whatever the main encoding), then the rest.
    public var libVNCList: String {
        let first = libVNCName
        return ([first, "copyrect"] + Self.fallbackOrder.filter { $0 != first })
            .joined(separator: " ")
    }
}

extension MRNGNode {
    /// mRemoteNG reads its enums ignoring case; a value it does not know falls back to the
    /// default, as it does there.
    private func vncValue<E: RawRepresentable & CaseIterable>(_ key: String, default fallback: E) -> E
    where E.RawValue == String {
        let value = (resolved(key, inheritKey: "Inherit" + key) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return E.allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame } ?? fallback
    }

    public var vncLogon: VNCLogon { vncValue("VNCAuthMode", default: .vnc) }
    public var vncEncoding: VNCEncoding { vncValue("VNCEncoding", default: .hextile) }
    public var vncScaling: VNCScaling { vncValue("VNCSmartSizeMode", default: .aspect) }

    /// VNCColors: "Col8Bit" asks the server for 8 bits per pixel, "ColNormal" for true colour.
    public var vncEightBitColor: Bool {
        (resolved("VNCColors", inheritKey: "InheritVNCColors") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Col8Bit") == .orderedSame
    }

    /// The mouse and the keyboard stay on this Mac: the remote screen is only watched.
    public var vncViewOnly: Bool {
        (resolved("VNCViewOnly", inheritKey: "InheritVNCViewOnly") ?? "false")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    /// The connection is set to go through a proxy (VNCProxyType HTTP, SOCKS5 or UltraVNC
    /// repeater). This app has none, and such a connection is not opened at all: going
    /// around the proxy would reach the server by a way other than the one the file names.
    public var vncUsesProxy: Bool {
        let type = (resolved("VNCProxyType", inheritKey: "InheritVNCProxyType") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["proxyhttp", "proxysocks5", "proxyultra"].contains(type)
    }
}
