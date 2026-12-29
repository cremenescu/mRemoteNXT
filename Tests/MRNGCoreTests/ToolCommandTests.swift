// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

/// External Tool command lines run through the shells macOS can have as /bin/sh, with values a
/// connection file from someone else could hold. Every payload here, had it run, would print a
/// line of its own saying INJECTED, and would not leave printf one argument with the whole value.
final class ToolCommandTests: XCTestCase {
    /// Values that close a quote, end the command, substitute a command, start a new line or
    /// escape what follows, alone and in the combinations that defeat the obvious fixes.
    private static let hostile = [
        "x; echo INJECTED",
        "x'; echo INJECTED; '",
        "x\"; echo INJECTED; \"",
        "'", "\"", ";", "\\", "x\\", "\\'", "\\\"", "'\\''",
        "$(echo INJECTED)", "\"$(echo INJECTED)\"", "'$(echo INJECTED)'",
        "`echo INJECTED`", "'\"`echo INJECTED`\"'",
        "x\necho INJECTED", "x\n", "\n",
        "${IFS}echo${IFS}INJECTED", "$HOME", "$$",
        "*", "a b", "  spaced  ", "-n",
        "() { :; }; echo INJECTED",
        "%Name%", "%Host%", "%Password%",
        "ș ț ü 😀", "",
    ]

    /// A place a macro can stand in, and what printf gets there for a value.
    private struct Place {
        let template: String
        let expected: (String) -> String
        /// Uses `$'…'`, which dash does not have.
        var ansiC = false
    }

    private static let places: [Place] = [
        Place(template: #"printf '[%s]\n' %Name%"#) { "[\($0)]\n" },
        Place(template: #"printf '[%s]\n' x%Name%y"#) { "[x\($0)y]\n" },
        Place(template: #"printf '[%s]\n' "%Name%""#) { "[\($0)]\n" },
        Place(template: #"printf '[%s]\n' "<%Name%>""#) { "[<\($0)>]\n" },
        Place(template: #"printf '[%s]\n' '%Name%'"#) { "[\($0)]\n" },
        Place(template: #"printf '[%s]\n' '<%Name%>'"#) { "[<\($0)>]\n" },
        Place(template: #"printf '[%s]\n' "a'b"%Name%'c"d'"#) { "[a'b\($0)c\"d]\n" },
        Place(template: #"printf '[%s]\n' $'<%Name%>\t'"#, expected: { "[<\($0)>\t]\n" }, ansiC: true),
        // In $( … ) the command line starts again, inside the double quotes around it. The dot
        // keeps the line breaks a command substitution would strip from the end.
        Place(template: #"printf '[%s]\n' "$(printf '%s.' %Name%)""#) { "[\($0).]\n" },
        Place(template: #"printf '[%s]\n' "$(printf '%s.' '%Name%')""#) { "[\($0).]\n" },
        Place(template: #"printf '[%s]\n' "$(printf '%s.' "%Name%")""#) { "[\($0).]\n" },
        Place(template: #"printf '[%s]\n' "$( (printf '%s.' "%Name%") )""#) { "[\($0).]\n" },
        // Characters next to the macro that would otherwise run into the reference.
        Place(template: #"printf '[%s]\n' "\%Name%""#) { "[\\\($0)]\n" },
        Place(template: #"printf '[%s]\n' $%Name%"#) { "[$\($0)]\n" },
        Place(template: #"printf '[%s]\n' "$%Name%""#) { "[$\($0)]\n" },
        Place(template: #"printf '[%s]\n' '$%Name%'"#) { "[$\($0)]\n" },
    ]

    /// The shells /bin/sh can be on macOS, which may be set to dash instead of bash.
    private static let shells = ["/bin/sh", "/bin/dash"].filter { FileManager.default.isExecutableFile(atPath: $0) }

    /// Runs the command as the app does, with nothing in the environment but the tool's variables
    /// and a PATH. What the shell writes to the error stream is part of the output, so a shell
    /// that complains fails the test too.
    private func run(_ tool: ToolCommand, in shell: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", tool.command]
        var environment = tool.environment
        environment["PATH"] = "/usr/bin:/bin"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func hasANSIC(_ shell: String) throws -> Bool {
        try run(ToolCommand(template: "printf %s $'a'", values: [:]), in: shell) == "a"
    }

    func testEveryValueReachesTheProgramWholeWhereverTheMacroIs() throws {
        XCTAssertFalse(Self.shells.isEmpty)
        var runs: [(shell: String, place: Place, value: String)] = []
        for shell in Self.shells {
            let ansiC = try hasANSIC(shell)
            for place in Self.places where ansiC || !place.ansiC {
                runs += Self.hostile.map { (shell, place, $0) }
            }
        }
        // A shell of its own for each, as the app runs them, a thousand of them: side by side.
        var outputs = [String](repeating: "", count: runs.count)
        outputs.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: runs.count) { i in
                let tool = ToolCommand(template: runs[i].place.template, values: [.name: runs[i].value])
                do {
                    out[i] = try run(tool, in: runs[i].shell)
                } catch {
                    out[i] = "could not run: \(error)"
                }
            }
        }
        for (run, output) in zip(runs, outputs) {
            XCTAssertEqual(output, run.place.expected(run.value),
                           "\(run.shell): \(run.place.template) with \(run.value.debugDescription)")
        }
    }

    /// The two that were found to run the payload, as they were tried.
    func testTheTemplatesThatRanThePayload() throws {
        let tried = [("echo '%Name%'", "x; echo INJECTED"), (#"echo "%Host%""#, #"x"; echo INJECTED; ""#)]
        for shell in Self.shells {
            for (template, value) in tried {
                let tool = ToolCommand(template: template, values: [.name: value, .host: value])
                XCTAssertEqual(try run(tool, in: shell), value + "\n", "\(shell): \(template)")
            }
        }
    }

    /// The password, in the quotes where it used to arrive as the text `"$MRNG_PASSWORD"`.
    func testThePasswordWhereverTheMacroIs() throws {
        let password = #"p'w"d $(echo INJECTED) `echo INJECTED`"#
        for shell in Self.shells {
            for template in [#"printf '[%s]\n' %Password%"#, #"printf '[%s]\n' "%Password%""#,
                             #"printf '[%s]\n' '%Password%'"#, #"printf '[%s]\n' '-p%Password%'"#] {
                let tool = ToolCommand(template: template, values: [.password: password])
                let expected = template.contains("-p") ? "[-p\(password)]\n" : "[\(password)]\n"
                XCTAssertEqual(try run(tool, in: shell), expected, "\(shell): \(template)")
            }
        }
    }

    /// A value is never read for macros. Before, a host of `%Name%` made `ping -c 5 %Host%` run
    /// whatever the name said, on the launches where the host happened to be replaced first.
    func testAValueThatHoldsAMacroStaysAsItIs() throws {
        let tool = ToolCommand(template: #"printf '[%s]\n' %Host%"#,
                               values: [.host: "%Name%", .name: "x; echo INJECTED"])
        XCTAssertEqual(tool.environment, ["MRNG_HOST": "%Name%"])
        for shell in Self.shells {
            XCTAssertEqual(try run(tool, in: shell), "[%Name%]\n", shell)
        }
    }

    func testTheCommandHoldsNoValue() {
        let template = ToolCommand.macros.map(\.token).joined(separator: " \"x\" 'y' ")
        let values = Dictionary(uniqueKeysWithValues: ToolCommand.Value.allCases.map { ($0, "q'\"; echo INJECTED") })
        let tool = ToolCommand(template: template, values: values)
        XCTAssertFalse(tool.command.contains("INJECTED"))
        XCTAssertEqual(tool.command, ToolCommand(template: template, values: [:]).command)
    }

    func testTheReferenceIsWrittenForTheQuotesItStandsIn() {
        let written = [
            // The tools a new installation starts with.
            ("ping -c 5 %Host%", #"ping -c 5 "$MRNG_HOST""#),
            ("traceroute %Host%", #"traceroute "$MRNG_HOST""#),
            ("open http://%Host%", #"open http://"$MRNG_HOST""#),
            (#"echo "%Host%:%Port%""#, #"echo "${MRNG_HOST}:${MRNG_PORT}""#),
            ("echo '%Name%'", #"echo ''"$MRNG_NAME"''"#),
            ("echo $'%Name%'", #"echo $''"$MRNG_NAME"$''"#),
            (#"echo "$(id %User%)""#, #"echo "$(id "$MRNG_USERNAME")""#),
            // A backslash outside quotes makes the % an ordinary character, so no macro.
            (#"echo \%Name%"#, #"echo \%Name%"#),
            (#"echo "\%Name%""#, #"echo "\\${MRNG_NAME}""#),
            ("echo $%Name%", #"echo \$"$MRNG_NAME""#),
            (#"echo "$%Name%""#, #"echo "\$${MRNG_NAME}""#),
            // Kept as written, between the macros.
            (#"echo 'ș ț 😀' "ü" %Name% # „notă”"#, #"echo 'ș ț 😀' "ü" "$MRNG_NAME" # „notă”"#),
            ("%Host%%Name%%%Port%", #""$MRNG_HOST""$MRNG_NAME"%"$MRNG_PORT""#),
        ]
        for (template, command) in written {
            XCTAssertEqual(ToolCommand(template: template, values: [:]).command, command, template)
        }
    }

    func testTheEnvironmentHoldsOnlyWhatTheTemplateUses() {
        let values: [ToolCommand.Value: String] = [.host: "h", .username: "u", .port: "22", .domain: "d",
                                                   .name: "n", .description: "about", .password: "pw"]
        XCTAssertEqual(ToolCommand(template: "ping -c 5 %Host%", values: values).environment, ["MRNG_HOST": "h"])
        XCTAssertEqual(ToolCommand(template: "x %Hostname% %User%@%Username%", values: values).environment,
                       ["MRNG_HOST": "h", "MRNG_USERNAME": "u"])
        XCTAssertEqual(ToolCommand(template: "x %Domain% %Description%", values: values).environment,
                       ["MRNG_DOMAIN": "d", "MRNG_DESCRIPTION": "about"])
        XCTAssertEqual(ToolCommand(template: "x '%Password%'", values: values).environment, ["MRNG_PASSWORD": "pw"])
        // No password asked for, none handed over, even when the session has one.
        XCTAssertNil(ToolCommand(template: "ping %Host%", values: values).environment["MRNG_PASSWORD"])
        XCTAssertEqual(ToolCommand(template: #"echo \%Password%"#, values: values).environment, [:])
        // Asked for and missing: empty, rather than whatever a variable of that name held.
        XCTAssertEqual(ToolCommand(template: "x %Password%", values: [:]).environment, ["MRNG_PASSWORD": ""])
        // Matched with their case, as mRemoteNXT always has.
        XCTAssertEqual(ToolCommand(template: "ping %HOST% %host%", values: values).environment, [:])
    }

    /// The shell's arithmetic reads an expanded value as an expression, and bash runs the command
    /// substitutions in an array subscript there. A macro in `$(( … ))` keeps its double quotes,
    /// which bash 3.2, macOS's /bin/sh, and dash refuse there, so nothing runs. A newer bash takes
    /// them and would run it: arithmetic is a place for code, like `eval`.
    func testAMacroInArithmeticIsNotEvaluated() throws {
        for shell in Self.shells {
            for template in ["echo $(( %Name% ))", #"echo "$(( %Name% ))""#] {
                let tool = ToolCommand(template: template, values: [.name: "a[$(echo INJECTED >&2)]"])
                let lines = try run(tool, in: shell).split(separator: "\n")
                XCTAssertFalse(lines.contains("INJECTED"), "\(shell): \(template)")
            }
        }
    }
}
