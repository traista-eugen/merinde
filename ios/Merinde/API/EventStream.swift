import Foundation

/// What others change, from the server's stream of events ([live updates](../../../docs/api.md#live-updates)).
struct EventStream: LiveUpdates {
    let client: APIClient
    /// The server says something every 25 seconds, so after this long the connection is dead.
    var silence: TimeInterval = 60
    /// The first wait before connecting again. It doubles each time up to `longestWait`.
    var wait = Duration.seconds(1)
    var longestWait = Duration.seconds(60)

    func events() -> AsyncStream<LiveEvent> {
        AsyncStream { continuation in
            let task = Task {
                var next = wait
                while !Task.isCancelled {
                    do {
                        var parser = EventParser()
                        for try await byte in try await client.open("v1/live", silence: silence) {
                            guard let event = parser.read(byte) else { continue }
                            if event == .connected { next = wait }
                            continuation.yield(event)
                        }
                    } catch APIError.signedOut, APIError.noHousehold {
                        break // nothing to listen to any more
                    } catch {}
                    try? await Task.sleep(for: next)
                    next = min(next * 2, longestWait)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Reads server-sent events byte by byte. What this app doesn't know is skipped.
struct EventParser {
    private var line: [UInt8] = []
    private var name = ""
    private var data = ""

    mutating func read(_ byte: UInt8) -> LiveEvent? {
        guard byte == UInt8(ascii: "\n") else {
            line.append(byte)
            return nil
        }
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        let text = String(decoding: line, as: UTF8.self)
        line = []
        guard text.isEmpty else {
            take(text)
            return nil
        }
        defer { (name, data) = ("", "") }
        return event
    }

    private mutating func take(_ text: String) {
        guard let colon = text.firstIndex(of: ":") else { return }
        var value = text[text.index(after: colon)...]
        if value.first == " " { value.removeFirst() }
        switch text[..<colon] {
        case "event": name = String(value)
        case "data": data += value
        default: break // ": ping"
        }
    }

    private var event: LiveEvent? {
        struct Change: Decodable { let table: String }
        switch name {
        case "connected": return .connected
        case "changed":
            let change = try? JSONDecoder().decode(Change.self, from: Data(data.utf8))
            return change.flatMap { LiveTable(rawValue: $0.table) }.map(LiveEvent.changed)
        default: return nil
        }
    }
}
