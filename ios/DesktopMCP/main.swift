import Darwin
import Foundation
import MCP

// `rawboy-mcp`: MCP stdio helper embedded at `RawBoy Desktop.app/Contents/Helpers/rawboy-mcp`.
// Serves `tools/list` directly from `AssistantCatalog` without starting the app, checks the app's
// preference switch before launching or contacting the app, and forwards calls over the private Unix socket.

private func logStderr(_ message: String) {
    FileHandle.standardError.write(Data("rawboy-mcp: \(message)\n".utf8))
}

private func encodeJSONString<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
        return "{\"error\":{\"code\":\"failed\",\"message\":\"Failed to encode JSON.\"}}"
    }
    return text
}

private func errorResult(_ error: AssistantError) -> CallTool.Result {
    let payload = encodeJSONString(["error": error])
    return CallTool.Result(content: [.text(payload)], isError: true)
}

private func toMCPValue(_ json: AssistantJSON) -> Value {
    guard let data = try? JSONEncoder().encode(json),
          let value = try? JSONDecoder().decode(Value.self, from: data)
    else {
        return .object([:])
    }
    return value
}

/** Nil when they can't be read; never an empty list instead, which would run the call without them. */
private func fromMCPArguments(_ arguments: [String: Value]) -> [String: AssistantJSON]? {
    guard let data = try? JSONEncoder().encode(arguments) else { return nil }
    return try? JSONDecoder().decode([String: AssistantJSON].self, from: data)
}

/** Locates the enclosing `.app` bundle three folders up from `Contents/Helpers/rawboy-mcp`. */
private func enclosingAppBundleURL() -> URL? {
    // Not from argv[0], which is whatever the client passed.
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    // rawboy-mcp -> Helpers -> Contents -> RawBoy Desktop.app
    let appURL = executable
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    guard appURL.pathExtension == "app", FileManager.default.fileExists(atPath: appURL.path) else {
        return nil
    }
    return appURL
}

private func enclosingBundleIdentifier() -> String {
    guard let appURL = enclosingAppBundleURL(),
          let id = Bundle(url: appURL)?.bundleIdentifier, !id.isEmpty
    else { return AssistantPreferences.suiteName }
    return id
}

/** Launches the enclosing RawBoy Desktop app and waits up to 20 s for its Unix socket to appear. */
private func ensureLiveSockets(directory: URL) async -> Result<[AssistantSocketPath.InstanceSocket], AssistantError> {
    func live() -> [AssistantSocketPath.InstanceSocket] {
        AssistantSocketPath.discoverSockets(in: directory).filter { AssistantSocketPath.answers($0.url) }
    }
    let existing = live()
    if !existing.isEmpty { return .success(existing) }

    guard let appURL = enclosingAppBundleURL() else {
        return .failure(AssistantError(
            code: .unavailable,
            message: "RawBoy Desktop is not running and could not be located from this helper."
        ))
    }

    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    launcher.arguments = ["-a", appURL.path]
    launcher.standardOutput = FileHandle.nullDevice
    launcher.standardError = FileHandle.nullDevice
    do {
        try launcher.run()
        launcher.waitUntilExit()
        if launcher.terminationStatus != 0 {
            logStderr("open exited with status \(launcher.terminationStatus)")
        }
    } catch {
        logStderr("failed to launch app")
        return .failure(AssistantError(
            code: .unavailable,
            message: "Could not start RawBoy Desktop."
        ))
    }

    let deadline = Date().addingTimeInterval(20.0)
    while Date() < deadline {
        try? await Task.sleep(nanoseconds: 100_000_000)
        let found = live()
        if !found.isEmpty { return .success(found) }
    }

    return .failure(AssistantError(
        code: .unavailable,
        message: "RawBoy Desktop did not start its assistant socket within 20 seconds."
    ))
}

private enum SocketCallOutcome {
    case response(AssistantResponse)
    case connectionBroken
    case connectFailed(Int32)
    case protocolError(String)
}

/** Sends one request to [socketURL] and reads one newline-delimited response off the socket. */
private func sendSocketRequest(_ request: AssistantRequest, to socketURL: URL) -> SocketCallOutcome {
    let path: String
    do {
        path = try AssistantSocketPath.validateSocketPath(socketURL)
    } catch {
        return .protocolError(error.localizedDescription)
    }

    let lineData: Data
    do {
        lineData = try AssistantWire.encodeLine(request)
    } catch {
        return .protocolError(error.localizedDescription)
    }

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return .connectFailed(errno) }
    defer { Darwin.close(fd) }

    var noSigPipe: Int32 = 1
    _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    // Guard against hangs past Claude's 60 s window (brief: no call lasts longer than 45 s).
    var tv = timeval(tv_sec: 45, tv_usec: 0)
    _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr: sockaddr_un
    do {
        addr = try AssistantSocketPath.makeAddress(path: path)
    } catch {
        return .protocolError(error.localizedDescription)
    }

    let connected = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { return .connectFailed(errno) }

    guard AssistantWire.writeAll(fd: fd, data: lineData) else {
        return .connectionBroken
    }

    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n > 0 {
            buffer.append(contentsOf: chunk[0..<n])
            if let nl = buffer.firstIndex(of: 0x0A) {
                let responseData = Data(buffer[buffer.startIndex..<nl])
                do {
                    let response = try AssistantWire.decode(AssistantResponse.self, from: responseData)
                    return .response(response)
                } catch {
                    return .protocolError("Invalid response JSON from RawBoy Desktop.")
                }
            }
            if buffer.count > AssistantWire.maxMessageBytes {
                return .protocolError("Response exceeded 32 MB limit.")
            }
        } else if n == 0 {
            if !buffer.isEmpty, let response = try? AssistantWire.decode(AssistantResponse.self, from: buffer) {
                return .response(response)
            }
            return .connectionBroken
        } else {
            if errno == EINTR { continue }
            return .connectionBroken
        }
    }
}

private func dispatchTool(spec: AssistantToolSpec, arguments: [String: Value]) async -> CallTool.Result {
    // Check the switch BEFORE touching sockets or starting the app.
    guard AssistantPreferences.isEnabled(suiteName: enclosingBundleIdentifier()) else {
        return errorResult(AssistantError(code: .off, message: AssistantPreferences.offMessage))
    }

    guard let parsedArgs = fromMCPArguments(arguments) else {
        return errorResult(AssistantError(code: .invalid, message: "The arguments could not be read."))
    }
    if let rawInstance = parsedArgs["instance"], rawInstance != .null, rawInstance.stringValue == nil {
        return errorResult(AssistantError(code: .invalid, message: "Argument 'instance' must be a string."))
    }
    let requestedInstance = parsedArgs["instance"]?.stringValue

    let directory = AssistantSocketPath.defaultDirectory()
    let sockets: [AssistantSocketPath.InstanceSocket]
    switch await ensureLiveSockets(directory: directory) {
    case .success(let list): sockets = list
    case .failure(let err): return errorResult(err)
    }

    let requestID = UUID().uuidString

    // `rawboy_status` without `instance` lists every running instance.
    if spec.name == "rawboy_status" && requestedInstance == nil {
        var statuses: [AssistantJSON] = []
        var unanswered: [AssistantJSON] = []
        var firstError: AssistantError?
        for sock in sockets {
            let req = AssistantRequest(id: requestID, tool: spec.name, arguments: parsedArgs)
            switch sendSocketRequest(req, to: sock.url) {
            case .response(let resp):
                if let res = resp.result {
                    statuses.append(res)
                } else if let err = resp.error {
                    if firstError == nil { firstError = err }
                    unanswered.append(.object([
                        "instance": .string(sock.id),
                        "error": .object(["code": .string(err.code.rawValue), "message": .string(err.message)]),
                    ]))
                }
            case .connectFailed, .connectionBroken, .protocolError:
                continue
            }
        }
        if statuses.isEmpty {
            return errorResult(firstError ?? AssistantError(code: .unavailable, message: "Could not reach RawBoy Desktop."))
        }
        return .text(encodeJSONString(AssistantJSON.object(["instances": .array(statuses + unanswered)])))
    }

    let target: AssistantSocketPath.InstanceSocket
    if let id = requestedInstance {
        guard let found = sockets.first(where: { $0.id == id }) else {
            return errorResult(AssistantError(
                code: .not_found,
                message: "No running RawBoy Desktop instance with id '\(id)'.",
                allowed: sockets.map(\.id)
            ))
        }
        target = found
    } else if sockets.count == 1 {
        target = sockets[0]
    } else {
        return errorResult(AssistantError(
            code: .invalid,
            message: "Several RawBoy Desktop instances are running; pass 'instance' from rawboy_status.",
            allowed: sockets.map(\.id)
        ))
    }

    let request = AssistantRequest(id: requestID, tool: spec.name, arguments: parsedArgs)
    switch sendSocketRequest(request, to: target.url) {
    case .response(let response):
        let formatted = AssistantMCPFormat.format(tool: spec.name, response: response)
        if formatted.isError {
            return CallTool.Result(content: [.text(formatted.text)], isError: true)
        }
        if let img = formatted.image {
            guard let imageData = Data(base64Encoded: img.data) else {
                return errorResult(AssistantError(code: .failed, message: "Invalid image data from RawBoy Desktop."))
            }
            return CallTool.Result(content: [
                .image(imageData, mimeType: img.mimeType),
                .text(formatted.text),
            ])
        }
        return CallTool.Result(content: [.text(formatted.text)])
    case .connectionBroken:
        // Never retry a changing call.
        if !spec.readOnly {
            let reloadHint = spec.name.hasPrefix("photo_") ? "read the photo state again" : "read the timeline again"
            return errorResult(AssistantError(code: .failed, message: "outcome unknown, \(reloadHint)"))
        }
        return errorResult(AssistantError(code: .unavailable, message: "Connection to RawBoy Desktop closed before a response arrived."))
    case .connectFailed(let code):
        logStderr("connect failed with errno \(code)")
        return errorResult(AssistantError(code: .unavailable, message: "Could not connect to RawBoy Desktop."))
    case .protocolError(let msg):
        logStderr("protocol error")
        return errorResult(AssistantError(code: .failed, message: msg))
    }
}

// Ignore SIGPIPE process-wide so a closed client or socket never kills the helper.
signal(SIGPIPE, SIG_IGN)

let server = Server(name: "rawboy-mcp", version: "1.0.0", instructions: AssistantCatalog.pictureRule)
for spec in AssistantCatalog.tools {
    let annotations = Tool.Annotations(
        title: spec.title,
        readOnlyHint: spec.readOnly,
        destructiveHint: spec.destructive,
        idempotentHint: spec.idempotent,
        openWorldHint: false
    )
    let mcpTool = Tool(
        name: spec.name,
        description: spec.description,
        inputSchema: toMCPValue(spec.inputSchema),
        title: spec.title,
        annotations: annotations
    )
    await server.addTool(mcpTool) { arguments, _ in
        await dispatchTool(spec: spec, arguments: arguments)
    }
}

do {
    try await server.start(transport: StdioTransport())
    try await server.waitUntilFinished()
} catch {
    logStderr("server stopped with error")
    exit(1)
}
