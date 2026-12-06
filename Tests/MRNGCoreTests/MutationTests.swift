// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

/// Damaged copies of a few sample files, fed to the parsers: bits flipped, bytes replaced,
/// pieces cut, copied or truncated, XML fragments inserted, values swapped for extreme ones.
/// For every input, nothing may stop the test process or take longer than `slowest`; a
/// confCons.xml that opens has to save, open again and save the same way; and a connection
/// imported from an .rdp file or an rdp:// link has to save into a file that opens again.
///
/// Not guided by coverage: the swiftc in Xcode has no libFuzzer on macOS. Every run uses the
/// same seed, so a failure repeats exactly, unless MRNG_FUZZ_SEED says otherwise: `random`
/// picks a new one (CI's weekly run does), a number repeats that run. MRNG_FUZZ_ROUNDS sets
/// how many inputs each test tries. The seed goes to standard error at the start, unbuffered,
/// so it is in the log even when an input crashes the test process.
final class MutationTests: XCTestCase {
    /// No input should take this long: the most a file can ask for, 50,000 KDF iterations,
    /// takes about 0.02 s, and a file asking for two billion used to hold the app 12 minutes.
    private static let slowest: TimeInterval = 2

    private static let seed: UInt64 = {
        let asked = ProcessInfo.processInfo.environment["MRNG_FUZZ_SEED"] ?? ""
        let seed = asked == "random" ? UInt64.random(in: 1...UInt64.max) : UInt64(asked) ?? 20_261_206
        let line = "MutationTests: seed \(seed). MRNG_FUZZ_SEED=\(seed) swift test --filter MutationTests repeats it.\n"
        FileHandle.standardError.write(Data(line.utf8))
        return seed
    }()

    func testConfConsFiles() {
        run(1, rounds: 10_000, seeds: Self.confConsSeeds, confCons: true) { input in
            guard let opened = try? ConfConsParser.parse(data: Data(input)) else { return nil }
            _ = opened.acceptsMasterPassword(MRNGCrypto.defaultPassword)
            return Self.savesAndOpensAgain(opened)
        }
    }

    func testRDPFiles() {
        run(2, rounds: 1_000, seeds: [Self.rdpSeed], confCons: false) { input in
            let settings = RDPFile.parse(data: Data(input))
            _ = RDPFile.address(settings)
            return Self.importedConnectionSaves(RDPFile.makeConnection(name: "rdp", settings: settings))
        }
    }

    func testRDPLinks() {
        run(3, rounds: 1_000, seeds: [Self.rdpLinkSeed], confCons: false) { input in
            guard let settings = RDPFile.parse(uri: String(decoding: input, as: UTF8.self)) else { return nil }
            _ = RDPFile.address(settings)
            return Self.importedConnectionSaves(RDPFile.makeConnection(name: "rdp", settings: settings))
        }
    }

    /// Feeds `rounds` damaged seeds to `check`, which answers what went wrong or nil. Stops at
    /// the first failure and reports it with the seed, the round and the input itself.
    private func run(_ stream: UInt64, rounds standard: Int, seeds: [String], confCons: Bool,
                     check: ([UInt8]) -> String?) {
        var rng = SplitMix64(state: Self.seed ^ (stream &* 0x9E37_79B9_7F4A_7C15))
        let seeds = seeds.map { Array($0.utf8) }
        let rounds = Int(ProcessInfo.processInfo.environment["MRNG_FUZZ_ROUNDS"] ?? "") ?? standard
        for round in 0..<rounds {
            let input = Self.mutate(seeds.randomElement(using: &rng)!, confCons: confCons, using: &rng)
            let started = Date()
            var problem = check(input)
            let took = Date().timeIntervalSince(started)
            if problem == nil, took > Self.slowest { problem = String(format: "it took %.1f s", took) }
            if let problem {
                XCTFail("Round \(round), seed \(Self.seed): \(problem). The input, in base64: "
                        + Data(input).base64EncodedString())
                return
            }
        }
    }

    /// Nil when `doc` saves, opens again and saves the same way the second time.
    private static func savesAndOpensAgain(_ doc: ConfCons) -> String? {
        guard let saved = ConfConsSerializer.serialize(doc) else { return "a file that opened did not save" }
        let again: ConfCons
        do { again = try ConfConsParser.parse(data: Data(saved.utf8)) } catch {
            return "the saved file did not open again (\(error))"
        }
        return plainText(again) == plainText(doc) ? nil : "the saved file opened as something else"
    }

    /// A connection made from an .rdp file or link, saved in a file of its own.
    private static func importedConnectionSaves(_ connection: MRNGNode?) -> String? {
        guard let connection else { return nil }
        return savesAndOpensAgain(ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                                           fullFileEncryption: false, protected: "", confVersion: "2.6",
                                           roots: [connection]))
    }

    /// The document saved without whole-file encryption: the same document always gives the
    /// same text, where an encrypted save differs each time by its random salt and nonce.
    private static func plainText(_ doc: ConfCons) -> String? {
        var doc = doc
        doc.fullFileEncryption = false
        return ConfConsSerializer.serialize(doc)
    }

    // MARK: - Mutations

    private static let values: [String] = [
        "", "0", "-1", "1", "1000", "50000", "50001", "4294967296", "99999999999999999999", "true",
        "false", "NaN", "-0", "1e9", "2.6", "2.8", "9.9", "1.0", "0x10", " ", "\t", "&amp;", "&#10;",
        "&#0;", "%", "%Host%", "\\\\server\\share", "ä", "\u{1F600}", String(repeating: "A", count: 5000),
        "RDP", "SSH2", "VNC", "Container", "Connection", "AES", "GCM", "Serpent", "CBC",
    ]

    private static let fragments: [String] = [
        "<", ">", "&", "\"", "'", "=", "/>", "</Node>", "<Node ", "]]>", "<![CDATA[", "<!--", "-->",
        "<!DOCTYPE x [<!ENTITY a \"aaaaaaaaaa\">]>", "&a;", "&#xFFFF;", "&#x1;", "\u{0}", "\u{FEFF}",
        "\r\n", "\n", ":", ";", "\u{FFFD}", "<?xml version=\"1.0\"?>",
    ]

    /// One to four damages to `input`. `confCons` picks what a value is: the text between
    /// the quotes of an attribute, or for .rdp files and links also what follows a colon.
    private static func mutate(_ input: [UInt8], confCons: Bool, using rng: inout SplitMix64) -> [UInt8] {
        var b = input
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            if b.isEmpty { b = Array("<x/>".utf8) }
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: // flip a bit
                b[Int.random(in: 0..<b.count, using: &rng)] ^= UInt8(1 << Int.random(in: 0..<8, using: &rng))
            case 1: // replace a byte
                b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            case 2: // insert a fragment
                b.insert(contentsOf: Array(fragments.randomElement(using: &rng)!.utf8),
                         at: Int.random(in: 0...b.count, using: &rng))
            case 3: // cut a piece
                let i = Int.random(in: 0..<b.count, using: &rng)
                b.removeSubrange(i..<min(b.count, i + Int.random(in: 1...64, using: &rng)))
            case 4: // copy a piece after itself
                let i = Int.random(in: 0..<b.count, using: &rng)
                let j = min(b.count, i + Int.random(in: 1...256, using: &rng))
                b.insert(contentsOf: b[i..<j], at: j)
            case 5: // truncate
                b.removeSubrange(Int.random(in: 0..<b.count, using: &rng)..<b.count)
            default: // swap a value for one of `values`
                let quote = UInt8(ascii: "\""), colon = UInt8(ascii: ":"), newline = UInt8(ascii: "\n")
                let starts = b.indices.filter { i in
                    (b[i] == quote && i > 0 && b[i - 1] == UInt8(ascii: "=")) || (!confCons && b[i] == colon)
                }
                guard let s = starts.randomElement(using: &rng) else { continue }
                let end = b[(s + 1)...].firstIndex(of: b[s] == quote ? quote : newline) ?? b.count
                b.replaceSubrange((s + 1)..<end, with: Array(values.randomElement(using: &rng)!.utf8))
            }
        }
        return b
    }

    // MARK: - Seeds

    /// Invented connections (RFC 5737 addresses, example names) under mRemoteNG's default
    /// master password. Generated once: their encrypted values carry a random salt and nonce,
    /// and a seed has to be the same bytes on every run.
    private static let confConsSeeds: [String] = [
        // schema 2.6, the format mRemoteNG 1.76 writes
        #"""
<?xml version="1.0" encoding="utf-8"?>
<mrng:Connections xmlns:mrng="http://mremoteng.org" Name="Connections" Export="false" EncryptionEngine="AES" BlockCipherMode="GCM" KdfIterations="1000" FullFileEncryption="false" Protected="iSaJOIuIN0oNVzfZ9DWKDq8xYZy00pJqcC/WLEm3B/4hgVuSK4gWM4qWrAnBT64XOYyu7+6S1u+p41CMFvgzowWE" ConfVersion="2.6">
    <Node Name="Invented folder" Type="Container" Expanded="true" Id="6f2c1c7e-0000-4000-8000-000000000001" Username="folder.user" Domain="EXAMPLE" Password="zmYw7hq2FELtJhSZAM77Jc67JUL7cNPLas8Yutn/7CBwgE+BUfeAkUD3mLipVd1spbLbt4zZxjiyIkI3Sqz1Cw==">
        <Node Name="host-a" Type="Connection" Descr="R&amp;D &lt;lab&gt; &quot;x&quot; &apos;y&apos;&#x9;z" Id="6f2c1c7e-0000-4000-8000-000000000002" Username="user.a" Password="nMtw507cg2upJqf5ksTcmbasGDEy3jxH2OOshJ6hksQ0jE1tcr5iSaD7I2T+V9s+Mqm82XkevgT6bb2yAw==" Hostname="192.0.2.10" Protocol="RDP" Port="3389" Resolution="FitToWindow" RDGatewayHostname="gw.example.test" RDGatewayPassword="iJPl5QvqVqiZt4Or0lkwJCeW+rLWqURedo6f4dYJZOZzGdduxwEuLmTTwrZnoyuhJfF0v0H7ap96iCrJ" InheritDomain="true" InheritPanel="false" />
        <Node Name="host-b" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000003" Hostname="192.0.2.11" Protocol="SSH2" Port="2222" InheritPassword="false" InheritUsername="true" />
        <Node Name="host-c" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000004" Hostname="192.0.2.12" Protocol="VNC" Port="5901" VNCProxyPassword="fXSJ0asVQcchbr27aX8811R+w91yt3fQ+kl4RlM0JvEgSbD451z93zhqliGyybJM+smuP0rrHTYi/UXtxp+Z">
            <PluginData>&lt;x a=&quot;1&quot;&gt;plugin &amp;amp; data&lt;/x&gt;</PluginData>
        </Node>
    </Node>
</mrng:Connections>
"""#,
        // the same, encrypted as a whole (FullFileEncryption)
        #"""
<?xml version="1.0" encoding="utf-8"?>
<mrng:Connections xmlns:mrng="http://mremoteng.org" Name="Connections" Export="false" EncryptionEngine="AES" BlockCipherMode="GCM" KdfIterations="1000" FullFileEncryption="true" Protected="cMVV1aRlC+YXUlLvvt/tYxXX+TRITnyuneiLb0LHHs4Vv3587t/waBuQo8430aU/FzRfy7nG99j/yk1ZrA8BPIUx" ConfVersion="2.6">kIz5jp9bNjlaTJXBF5AhYU+3cJDL8lRsZ1a/SAZ36UBEeYMkMJL0Kma+O/x9NYtYdaSF5EzQQCxqGSNnwf4XRLZm/d8RvMWpRZOZFcNCJR2hsgOo3jF8sv1hHUFclHvGtwEWU/S27ACcHw0chopjOqjG7JTX5hsKmJRlhCD0truBTIYsD9IVkdkYRrM/627cex/TROd68yt/y2OrzvrYn8+vkqn+4OAsLYHabZE8d3wou3qMkN0wYM2pDkIIFiYLbw7BgBMP8EraOvFX8pOqudh4U4/fQq/wUFPoCsTIKELACiDLqtrwBJGiYttjEi0LPGuDMCCyww7UjNNHGVZOsEpmbBuH1W9fsV07jGne1HPv7rtQsCVDUm3lotdupp592iOedEO3HZQHRtR62GW110f9dOAJKI964OKyD5wfS8QvdLZQmX68k5pTiA3gd0VPTo8SsPimxaCxYPskiORe0+qbRaBMg8TZsP9Khg08v8pRQK3SKZDUn3KhHxUAM7uuP/RhCEtlY0rndYimswG03+8Ron4YoSuB9cLR4+Z1BV4FxIhUaOKRnm55dXTFrvUJw05jVJnLRJUwDl0/Fyy2uYI9UCU7wNcs0dKw0kNs2mB2s2JYV51Lyveb324g9RNQ7YU7GNnppyBsJEWlcV0m/9HsbVpu2xrA+meuqQX6WRgIG6J5+jPx9UMu5bPOtA3kPgNfJsjWr2C350kOhzb/hRnRPraEeefrwkPWldZcQo5RZ0rYL610NImHtdB0Rn7hXTFG3mw4elWbcLSJ689XM1v8FSt5MTYWj/vQVmYSl1mzRz5fqvzOWDJosXRI7UmsV1vqi4KUwJmXboyHAW88picz3uLaH6mSuZWZD5ka2NsdqMgGmKixLBErNkwMpSbWsMBUF3zabCCEHXfSPyqPevO1O76t3VaAsS/h/bEgkCkTWymK067bX2ppN1Y893G4XBh63a5e1HPQ+QVTUrY6gl/kYnEVgP8eqsMUKqNumxYDeFQo/znvij1IPiSl3GZkovzIjg4wCmhBfHGXnOfzDDOvvqhQuhD5g+b7edOQBzsFentF+xoX8uoPC3gqHKnFU85wTpF/GJODcYy8SSHDB9sUaKVAZPwIOFsCvZSNgB01vxZ0jKKIzTOUC7E4dEvDkMCKiYejYXL9eq82rqBh+o9hNyPYxqTrenPaax3kp7XpMDRlVUEaStxOi82PyrzolZRBvEpKLXJvkB2amCqQ4NImyZy49Jx89A8WCnj2SCa9zL+A5MTtP1W367zoGluNP6Jg6Pu/k5ggMo7fgWKU8RpjJkSwQuWP37+obKq56YXtcujXLtAvvtkEV6tjTIJkjaVgsPIBhianGsauXnnAaEZucbApjNTSY804OI1B+sceVqzHzh1zBbKbGEOeOfn0Gm+oxOzfZuJl2+1T55n78j8+zt5+c0Df3lbldUTMHIVZbBPppG/s4xHhaAskGdvK41kvZY5X1EumiXOYVivB7uy9wADdqqw7fcAAO+SIX6VVZEHrhZ/2ewXMMtc48ZL9al+aYX6dZCQ1kTsVlDBM1pt00JfA7i9tFQRm/aA3/fEBFI9Z2iYa3wb4erS7Iwsb35SoqXrCo0883W0785PAfvRu2PetyWewPnf4U0/ueEQh1fXkxQVLCRrKv6QCWEMyp7KSJK+xAmnGmjwZaoPiPb5RGg1xw+E1NjkOcab6Fsj9jDcypYvjVRhY12A8TomUFYnznllFwyhK5nLAiX4FBsOWa9Vjkn7wqCYjhHN1lEVIlPYwf1j9KQ++cmL7Cjz1Xlhq3uRYWtFlkfnKqv9fqy6t2GN/PYrFxQ==</mrng:Connections>
"""#,
        // schema 2.8 (mRemoteNG 1.78), with a PluginData element
        #"""
<?xml version="1.0" encoding="utf-8"?>
<mrng:Connections xmlns:mrng="http://mremoteng.org" Name="Connections" Export="false" EncryptionEngine="AES" BlockCipherMode="GCM" KdfIterations="1000" FullFileEncryption="false" Protected="8tt4LtDy5n5oH53LI+1lE5ina/k+xvkr0Y2wCo8Q9fDT05cQE6F7fbdNz3Wy+VXczZLXp1ePvjcSF3GNPsabsAlf" ConfVersion="2.8">
    <Node Name="Invented folder" Type="Container" Expanded="true" Id="6f2c1c7e-0000-4000-8000-000000000001" Username="folder.user" Domain="EXAMPLE" Password="hiGvF5PGiu+zffp6QXgqls9TijH3NHTSmflrhmNAzX3o9WO3dYDnVfcK/Uysa7HuwMIyGNfskMTqQD1HMPqWGw==">
        <Node Name="host-a" Type="Connection" Descr="R&amp;D &lt;lab&gt; &quot;x&quot; &apos;y&apos;&#x9;z" Id="6f2c1c7e-0000-4000-8000-000000000002" Username="user.a" Password="6ng0zYEHfMJQg5bX7MPeK7mJMkwscp2L2x+VObInkpXEYJ7DzNl7gz6zRlXzXHj7KMrYEoyJ4E6XjitECw==" Hostname="192.0.2.10" Protocol="RDP" Port="3389" Resolution="FitToWindow" RDGatewayHostname="gw.example.test" RDGatewayPassword="Fw2FipdpKxpYUlKeeEzU3rIqV7Ww0BfIe53lDcfewN5JXTEZ5m6BKGLuZg5OmKz+4zsdZVqUteg/w/fA" InheritDomain="true" />
        <Node Name="host-b" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000003" Hostname="192.0.2.11" Protocol="SSH2" Port="2222" InheritUsername="true" />
        <Node Name="host-c" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000004" Hostname="192.0.2.12" Protocol="VNC" Port="5901" VNCProxyPassword="Cd7r+TaprMz9MgkQ6vgstY7kXtc4f7GH6f/TjSMEtSDojmG8dbtPiUAJosgCmv777RRJsBzY+QR+hmMKmTrA">
            <PluginData>&lt;x a=&quot;1&quot;&gt;plugin &amp;amp; data&lt;/x&gt;</PluginData>
        </Node>
    </Node>
</mrng:Connections>
"""#,
        // schema 2.5, with the encryption of mRemoteNG 1.75 and older
        #"""
<?xml version="1.0" encoding="utf-8"?>
<mrng:Connections xmlns:mrng="http://mremoteng.org" Name="Connections" Export="false" EncryptionEngine="AES" BlockCipherMode="GCM" KdfIterations="1000" FullFileEncryption="false" Protected="pjI/tSfH8AsMybethK/yJiFR7lxX6WBY8AGBUYUqtztUHGDM21P/mIMyt/xlctuX" ConfVersion="2.5">
    <Node Name="Invented folder" Type="Container" Expanded="true" Id="6f2c1c7e-0000-4000-8000-000000000001" Username="folder.user" Domain="EXAMPLE" Password="I9obOoa7PKA/9e9Aoh10BUTGyf0F/C2JhRZnihx9WclNVEnx9ksQEvb6wDepuF9S">
        <Node Name="host-a" Type="Connection" Descr="R&amp;D &lt;lab&gt; &quot;x&quot; &apos;y&apos;&#x9;z" Id="6f2c1c7e-0000-4000-8000-000000000002" Username="user.a" Password="Dt76bpi6zX4Mkp7dUbUl3kgC24BSfIYx/LN2MHNB2Vo=" Hostname="192.0.2.10" Protocol="RDP" Port="3389" Resolution="FitToWindow" RDGatewayHostname="gw.example.test" RDGatewayPassword="6I+zaa7X8oOKwA7kE2pvQgiPu7+fvEFH4SjByf5HuXw=" InheritDomain="true" InheritPanel="false" />
        <Node Name="host-b" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000003" Hostname="192.0.2.11" Protocol="SSH2" Port="2222" InheritPassword="false" InheritUsername="true" />
        <Node Name="host-c" Type="Connection" Id="6f2c1c7e-0000-4000-8000-000000000004" Hostname="192.0.2.12" Protocol="VNC" Port="5901" VNCProxyPassword="wSxKoBmnD75BzX0ZVtZUCUHnTyhxo3fb4pr7W+PTkug=">
            <PluginData>&lt;x a=&quot;1&quot;&gt;plugin &amp;amp; data&lt;/x&gt;</PluginData>
        </Node>
    </Node>
</mrng:Connections>
"""#
    ]

    private static let rdpSeed = """
        full address:s:192.0.2.20:3390\r\nusername:s:EXAMPLE\\user.r\r\nscreen mode id:i:2\r\n\
        desktopwidth:i:1920\r\ndesktopheight:i:1080\r\nsession bpp:i:32\r\n\
        gatewayhostname:s:gw.example.test\r\ngatewayusagemethod:i:1\r\nredirectclipboard:i:1\r\n\
        audiomode:i:0\r\nalternate shell:s:\r\nprompt for credentials:i:0\r\n
        """

    private static let rdpLinkSeed =
        "rdp://full%20address=s:192.0.2.21:3389&username=s:user.u&screen%20mode%20id=i:1"
}

/// SplitMix64: a small generator whose sequence depends only on its seed.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
