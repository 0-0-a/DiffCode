import XCTest
@testable import DifKit

/// The shell a terminal runs (#92): the login shell, or the command chosen in Settings.
final class TerminalShellTests: XCTestCase {
    func testNothingChosenIsTheLoginShell() {
        let launch = Shell.launch(nil)
        XCTAssertEqual(launch.executable, Shell.path)
        XCTAssertEqual(launch.argv, ["-" + Shell.name])
        XCTAssertEqual(launch.execWords, [Shell.path, "-l"])
        XCTAssertEqual(Shell.launch("\"open").executable, Shell.path, "a quote left open")
    }

    func testAProgramAloneStartsAsALoginShell() {
        let bash = Shell.launch("/bin/bash")
        XCTAssertEqual(bash.executable, "/bin/bash")
        XCTAssertEqual(bash.argv, ["-bash"])
        XCTAssertEqual(bash.execWords, ["/bin/bash", "-l"])
        XCTAssertEqual(bash.name, "bash")
    }

    func testArgumentsGoAsWritten() {
        let shell = Shell.launch("/bin/zsh -f -i")
        XCTAssertEqual(shell.argv, ["zsh", "-f", "-i"])
        XCTAssertEqual(shell.execWords, ["/bin/zsh", "-f", "-i"])
        // Without a folder, the program is looked for on the PATH.
        XCTAssertEqual(Shell.launch("sh -i").executable, "/bin/sh")
    }

    func testTheShellsListedAreThoseThereEachOnce() {
        let listed = "# List of acceptable shells\n/bin/zsh\n\n/bin/bash\n/bin/zsh\nfish\n/opt/gone/sh\n"
        XCTAssertEqual(Shell.listed(listed, exists: { $0 != "/opt/gone/sh" }), ["/bin/zsh", "/bin/bash"])
    }

    /// Back to the chosen shell after a review: its words, quoted for `sh`.
    func testAReviewEndsInTheChosenShell() {
        let line = AICommand.reviewLine("llm", file: "/r/x", then: Shell.launch("'/opt/my shells/fish' -i").execWords)
        XCTAssertTrue(line.hasSuffix("exec '/opt/my shells/fish' -i"), line)
    }
}
