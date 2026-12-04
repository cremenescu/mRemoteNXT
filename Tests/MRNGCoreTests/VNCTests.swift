// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class VNCSettingsTests: XCTestCase {
    private func connection(_ attributes: [String: String] = [:]) -> MRNGNode {
        let node = MRNGNode.makeConnection(name: "vnc", protocolType: "VNC", hostname: "h")
        for (k, v) in attributes { node.setAttribute(k, v) }
        return node
    }

    func testNewConnectionHasMRemoteNGDefaults() {
        let node = connection()
        XCTAssertEqual(node.port, 5900)
        XCTAssertEqual(node.vncLogon, .vnc)
        XCTAssertEqual(node.vncEncoding, .hextile)
        XCTAssertEqual(node.vncScaling, .aspect)
        XCTAssertFalse(node.vncEightBitColor)
        XCTAssertFalse(node.vncViewOnly)
        XCTAssertFalse(node.vncUsesProxy)
    }

    func testValuesFromTheFile() {
        let node = connection([
            "VNCAuthMode": "AuthWin", "VNCEncoding": "EncTight", "VNCSmartSizeMode": "SmartSNo",
            "VNCColors": "Col8Bit", "VNCViewOnly": "true", "VNCProxyType": "ProxySocks5",
        ])
        XCTAssertEqual(node.vncLogon, .windows)
        XCTAssertEqual(node.vncEncoding, .tight)
        XCTAssertEqual(node.vncScaling, .none)
        XCTAssertTrue(node.vncEightBitColor)
        XCTAssertTrue(node.vncViewOnly)
        XCTAssertTrue(node.vncUsesProxy)
    }

    func testCaseIsIgnoredAndUnknownValuesFallBack() {
        let node = connection([
            "VNCAuthMode": "authwin", "VNCEncoding": " enczrle ", "VNCSmartSizeMode": "Bogus",
            "VNCColors": "COL8BIT", "VNCViewOnly": "True", "VNCProxyType": "ProxyCarrierPigeon",
        ])
        XCTAssertEqual(node.vncLogon, .windows)
        XCTAssertEqual(node.vncEncoding, .zrle)
        XCTAssertEqual(node.vncScaling, .aspect)
        XCTAssertTrue(node.vncEightBitColor)
        XCTAssertTrue(node.vncViewOnly)
        XCTAssertFalse(node.vncUsesProxy)
    }

    func testEveryProxyTypeButNoneIsAProxy() {
        XCTAssertFalse(connection(["VNCProxyType": "ProxyNone"]).vncUsesProxy)
        XCTAssertFalse(connection(["VNCProxyType": ""]).vncUsesProxy)
        for type in ["ProxyHTTP", "ProxySocks5", "ProxyUltra", "proxyhttp"] {
            XCTAssertTrue(connection(["VNCProxyType": type]).vncUsesProxy, type)
        }
    }

    func testInheritsFromTheFolder() {
        let folder = MRNGNode.makeContainer(name: "f")
        for (k, v) in ["VNCAuthMode": "AuthWin", "VNCEncoding": "EncZlib", "VNCSmartSizeMode": "SmartSFree",
                       "VNCColors": "Col8Bit", "VNCViewOnly": "true", "VNCProxyType": "ProxyHTTP"] {
            folder.setAttribute(k, v)
        }
        let node = connection()
        folder.addChild(node)
        // Own values while the Inherit flags are off.
        XCTAssertEqual(node.vncEncoding, .hextile)
        XCTAssertFalse(node.vncUsesProxy)
        for key in ["VNCAuthMode", "VNCEncoding", "VNCSmartSizeMode", "VNCColors", "VNCViewOnly", "VNCProxyType"] {
            node.setAttribute("Inherit" + key, "true")
        }
        XCTAssertEqual(node.vncLogon, .windows)
        XCTAssertEqual(node.vncEncoding, .zlib)
        XCTAssertEqual(node.vncScaling, .free)
        XCTAssertTrue(node.vncScaling.fits)
        XCTAssertTrue(node.vncEightBitColor)
        XCTAssertTrue(node.vncViewOnly)
        XCTAssertTrue(node.vncUsesProxy)
    }

    func testEncodingListPutsTheChosenOneFirst() {
        XCTAssertEqual(VNCEncoding.hextile.libVNCList, "hextile copyrect tight zrle zlib corre rre raw")
        XCTAssertEqual(VNCEncoding.tight.libVNCList, "tight copyrect zrle hextile zlib corre rre raw")
        XCTAssertEqual(VNCEncoding.raw.libVNCList, "raw copyrect tight zrle hextile zlib corre rre")
        XCTAssertEqual(VNCEncoding.zrle.libVNCList, "zrle copyrect tight hextile zlib corre rre raw")
    }

    func testZlibHexFallsToZRLE() {
        XCTAssertEqual(VNCEncoding.zlibHex.libVNCName, "zrle")
        XCTAssertEqual(VNCEncoding.zlibHex.libVNCList, VNCEncoding.zrle.libVNCList)
    }

    func testEveryListNamesEachEncodingOnce() {
        for encoding in VNCEncoding.allCases {
            let names = encoding.libVNCList.split(separator: " ")
            XCTAssertEqual(names.count, Set(names).count, encoding.rawValue)
            XCTAssertEqual(names.count, 8, encoding.rawValue)
            XCTAssertFalse(names.contains("zlibhex"), encoding.rawValue)
        }
    }

    func testOnlyNoScalingShowsOnePixelPerPoint() {
        XCTAssertFalse(VNCScaling.none.fits)
        XCTAssertTrue(VNCScaling.free.fits)
        XCTAssertTrue(VNCScaling.aspect.fits)
    }
}
