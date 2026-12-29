import Foundation

/// MCP over standard input and output: one JSON-RPC message per line. Used when
/// a client starts the editor as a child process. Logs go to standard error.
public enum StdioTransport {
    public static func run(_ handler: MCPHandler) async {
        let out = FileHandle.standardOutput
        for await message in messages() {
            if var reply = await handler.handle(message) {
                reply.append(0x0A)
                out.write(reply)
            }
        }
    }

    /// Standard input, one message per line, until it closes. Split at the
    /// newline byte only: JSON may hold U+2028 and other line separators.
    static func messages() -> AsyncStream<Data> {
        AsyncStream { c in
            Thread.detachNewThread {
                var buffer = Data()
                while case let chunk = FileHandle.standardInput.availableData, !chunk.isEmpty {
                    buffer.append(chunk)
                    guard chunk.contains(0x0A) else { continue }
                    while let end = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<end])
                        buffer = Data(buffer[(end + 1)...])
                        if line.contains(where: { $0 != 0x20 && $0 != 0x0D && $0 != 0x09 }) { c.yield(line) }
                    }
                }
                if !buffer.isEmpty { c.yield(buffer) }
                c.finish()
            }
        }
    }
}

public func log(_ message: String) {
    FileHandle.standardError.write(Data("[bombilla] \(message)\n".utf8))
}
