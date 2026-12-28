import Foundation
import Testing
@testable import Search

// A stdio MCP server that exits after its tools were read (Fork/Agent/Servers.swift).

@MainActor
@Test func aServerThatExitsIsNotReadyAndCallingItIsAnError() async throws {
    let script = #"""
    read -r a; echo '{"jsonrpc":"2.0","id":1,"result":{}}'
    read -r b; read -r c; echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"echo"}]}}'
    echo 'out of cheese' >&2
    """#
    let server = Server(name: "x", spec: .stdio(command: "/bin/sh", args: ["-c", script], env: [:], cwd: nil))
    await server.connect()
    for _ in 0..<100 where server.ready { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(server.state.hasPrefix("failed: server exited"))
    #expect(server.tools.isEmpty)
    await #expect(throws: Servers.Failure.self) { try await server.call("echo", [:]) }
}

@Test func writingToAServerThatHasExitedThrows() async throws {
    let transport = StdioTransport(command: "/usr/bin/true", args: [], env: [:], cwd: nil)
    try await transport.start()
    try await Task.sleep(nanoseconds: 1_500_000_000)
    // Unguarded, this write is a SIGPIPE and the test process dies here.
    await #expect(throws: (any Error).self) { try await transport.request("tools/call", [:], timeout: 5) }
}
