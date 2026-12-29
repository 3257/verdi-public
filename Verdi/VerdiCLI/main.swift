import Foundation

// `verdi`: sends one request to the running Verdi app and prints its answer.
// Exit codes: 0 done, 1 the command failed, 2 usage error, 3 the app did not answer, 4 wait timed out.

/// Long enough for `verdi prs` over many repositories and `verdi review` over many links,
/// whose GitHub lookups the app bounds itself
let responseTimeoutSeconds = 600
let launchWaitSeconds = 15.0
/// `verdi wait` asks the app again this often
let waitPollSeconds = 2.0

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

let parsed = CLIArguments.parse(
    Array(CommandLine.arguments.dropFirst()),
    standardInputIsTerminal: isatty(STDIN_FILENO) != 0,
    standardInput: { String(bytes: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? "" }
)

let request: CLIRequest
let printsJSON: Bool
switch parsed {
case .help(let text):
    print(text)
    exit(0)
case .usageError(let message):
    printError(message)
    printError("Run `verdi help` for usage.")
    exit(2)
case .request(let value, let json):
    request = value
    printsJSON = json
}

let overridePath = ProcessInfo.processInfo.environment[CLIProtocol.socketEnvironmentKey]
let socketPath = overridePath ?? CLIProtocol.defaultSocketPath

/// Starts the production app without bringing it to the front. Not done for an overridden
/// socket: that one belongs to a test or fixture app the caller started.
func launchApp() -> Bool {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", CLIProtocol.appBundleIdentifier]
    do {
        try open.run()
        open.waitUntilExit()
        return open.terminationStatus == 0
    } catch {
        return false
    }
}

func send() throws -> CLIResponse {
    try CLISocket.send(request, to: socketPath, timeoutSeconds: responseTimeoutSeconds)
}

var response: CLIResponse
do {
    response = try send()
} catch let failure as CLISocket.Failure where failure.meansNoServer && overridePath == nil {
    guard launchApp() else {
        printError("Verdi is not running and could not be started. Is Verdi installed?")
        exit(3)
    }
    let deadline = Date().addingTimeInterval(launchWaitSeconds)
    var answered: CLIResponse?
    var lastError: Error = failure
    while answered == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.25)
        do { answered = try send() } catch { lastError = error }
    }
    guard let answered else {
        let waited = Int(launchWaitSeconds)
        printError("Verdi started but did not answer within \(waited) s: \(lastError.localizedDescription)")
        exit(3)
    }
    response = answered
} catch {
    printError("Could not reach Verdi at \(socketPath): \(error.localizedDescription)")
    exit(3)
}

/// `verdi wait`: asks for the reviews' states until every one has ended or the timeout passes
var timedOut = false
if request.command == .wait, response.succeeded {
    let deadline = request.timeoutSeconds.map { Date().addingTimeInterval(TimeInterval($0)) }
    while let states = response.reviewStates, states.contains(where: { !$0.isFinished }) {
        if let deadline, Date() >= deadline {
            timedOut = true
            break
        }
        Thread.sleep(forTimeInterval: waitPollSeconds)
        do {
            response = try send()
        } catch {
            printError("Verdi stopped answering while waiting: \(error.localizedDescription)")
            exit(3)
        }
        guard response.succeeded else { break }
    }
}

if printsJSON {
    print(CLIOutput.json(response))
} else if response.succeeded {
    print(CLIOutput.text(response))
} else {
    printError(CLIOutput.text(response))
}
if request.command == .version, !printsJSON {
    print("verdi tool protocol \(CLIProtocol.version)")
}
if timedOut {
    printError("Timed out before every review ended.")
    exit(4)
}
if request.command == .wait, let states = response.reviewStates {
    exit(states.allSatisfy { $0.state == .completed } ? 0 : 1)
}
exit(response.succeeded ? 0 : 1)
