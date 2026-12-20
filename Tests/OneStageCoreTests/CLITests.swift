import Foundation
import Testing
@testable import OneStageCore

struct CLIInvocationTests {
    @Test func noArgumentsOrAppFlagsRunTheApp() {
        #expect(OneStageCLI.Invocation(["OneStage"]) == nil)
        #expect(OneStageCLI.Invocation(["OneStage", "--dump-windows", "/tmp/w.txt"]) == nil)
    }

    @Test func aCommandWithArgumentsAndJSON() {
        let i = OneStageCLI.Invocation(["onestage", "group", "1", "2", "--json"])
        #expect(i?.kind == .command(CommandRequest(name: "group", arguments: ["1", "2"])))
        #expect(i?.json == true)
    }

    @Test func helpAndVersionNeedNoApp() {
        #expect(OneStageCLI.Invocation(["onestage", "help", "group"])?.kind == .help("group"))
        #expect(OneStageCLI.Invocation(["onestage", "--version"])?.kind == .version)
        let (out, code) = OneStageCLI.run(OneStageCLI.Invocation(["onestage", "help"])!)
        #expect(code == 0 && out.out.contains("onestage group <window> <other>"))
    }

    @Test func usageErrorsAreAnsweredWithoutTheApp() {
        let (out, code) = OneStageCLI.run(OneStageCLI.Invocation(["onestage", "activate"])!)
        #expect(code == 1 && out.err.hasPrefix("Usage: activate"))
    }
}

struct CLIOutputTests {
    let single = WindowEntry(id: 7, isGroup: false, children: [], title: "Inbox", app: "Mail", bundleID: "com.apple.mail", active: true, position: nil)
    let pair = WindowEntry(id: 8, isGroup: true, children: [8, 9], title: "Safari + Code", app: nil, bundleID: nil, active: false, position: 0)

    @Test func plainTextIsOneTabSeparatedLinePerWindow() {
        let response = CommandWire.Response(.success(.entries([single, pair])))
        #expect(OneStageCLI.format(response, json: false, pretty: false) == "7\t*\t-\tMail\tInbox\n8\t-\t8,9\t-\tSafari + Code")
    }

    @Test func jsonUsesSnakeCaseKeys() {
        let text = OneStageCLI.format(CommandWire.Response(.success(.entry(single))), json: true, pretty: false)
        #expect(text.contains(#""is_group":false"#) && text.contains(#""bundle_id":"com.apple.mail""#))
    }

    @Test func aCommandWithNoDataPrintsNothing() {
        #expect(OneStageCLI.format(CommandWire.Response(.success(.done)), json: false, pretty: false).isEmpty)
    }
}

struct CommandSocketTests {
    @Test func aRequestTravelsToTheHandlerAndBack() async throws {
        let path = "/tmp/onestage-test-\(getpid()).sock"
        let server = CommandServer(path: path) { request in
            request.name == "list" ? .success(.entries([])) : .failure(CommandError("nope: \(request.arguments.joined(separator: ","))"))
        }
        #expect(server.start())
        defer { server.stop() }
        let ok = await Task.detached { OneStageCLI.send(.init(command: "list", args: []), to: path) }.value
        #expect(try ok.get() == CommandWire.Response(.success(.entries([]))))
        let failed = await Task.detached { OneStageCLI.send(.init(command: "x", args: ["1", "2"]), to: path) }.value
        #expect(try failed.get().error == "nope: 1,2")
    }

    @Test func noServerMeansNotRunning() {
        let result = OneStageCLI.send(.init(command: "list"), to: "/tmp/onestage-nothing-here.sock")
        #expect(result == .failure(CommandError("OneStage isn't running.")))
    }
}
