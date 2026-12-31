// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit

/// mRemoteNG's icon set (v1.76.20), bundled in Resources/Icons as one TIFF per icon with
/// 16, 32, 64 and 128 pixel versions, so it stays sharp at any size and on any screen.
/// `scripts/render-icons.swift` draws them. Names match the values of the `Icon` attribute
/// in confCons.xml.
enum IconLibrary {
    static let names: [String] = [
        "Anti Virus", "Backup", "Build Server", "Database", "Domain Controller", "ESX",
        "Fax", "File Server", "Finance", "Firewall", "Linux", "Log", "Mail Server", "PuTTY",
        "Remote Desktop", "Router", "SSH", "SharePoint", "Switch", "Tel", "Telnet",
        "Terminal Server", "Test Server", "Virtual Machine", "Web Server", "WiFi", "Windows",
        "Workstation", "mRemote", "mRemoteNG",
    ]

    /// Values whose picture is another one's. mRemote and mRemoteNG show this app's own icon;
    /// the value in confCons.xml stays as it is, so mRemoteNG on Windows still shows its own.
    private static let pictures: [String: String] = [
        "mRemote": "mRemoteNXT",
        "mRemoteNG": "mRemoteNXT",
    ]

    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if name.isEmpty { return nil }
        if let cached = cache[name] { return cached }
        let picture = pictures[name] ?? name
        guard let url = Bundle.main.url(forResource: picture, withExtension: "tiff"),
              let img = NSImage(contentsOf: url) else { return nil }
        cache[name] = img
        return img
    }
}
