import AppKit
import Darwin
import Foundation

/**
 * Private Unix domain socket server for RawBoy Desktop's MCP assistant.
 *
 * - Listens on `<directory>/<pid>.sock` (mode 0600) inside a mode 0700 folder.
 * - Rejects peers whose effective UID (`getpeereid`) does not match this process.
 * - Accepts, reads and writes completely off `@MainActor`, with one concurrent task per call.
 * - When a modal panel (or anything else) holds `@MainActor` for `busyTimeout` seconds (default 5 s),
 *   marks the call dead before answering `app_busy` so the queued main-actor work never runs afterwards.
 */
final class AssistantServer: @unchecked Sendable {
    typealias MainActorHandler = @MainActor (AssistantRequest) async -> AssistantResponse

    static let busyMessage = "RawBoy Desktop is asking something on screen"

    let directory: URL
    let pid: pid_t
    let socketURL: URL
    private let busyTimeout: TimeInterval
    private let isModalActive: @MainActor () -> Bool
    private let handler: MainActorHandler

    private let stateLock = NSLock()
    /** Watches the listening socket; cancelling it closes the socket. */
    private var listener: DispatchSourceRead?
    private var running = false
    private var connections: [Int32: ClientConnection] = [:]
    private let acceptQueue = DispatchQueue(label: "app.rawboy.desktop.assistant.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "app.rawboy.desktop.assistant.worker", qos: .userInitiated, attributes: .concurrent)

    /** Coordinates racing a MainActor call against the 5 s busy timer with zero TOCTOU window. */
    private final class CallGate: @unchecked Sendable {
        private enum State { case pending, running, dead }
        private let lock = NSLock()
        private var state: State = .pending

        func beginRunning() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard state == .pending else { return false }
            state = .running
            return true
        }

        func markDead() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard state == .pending else { return false }
            state = .dead
            return true
        }

        var isPending: Bool {
            lock.lock()
            defer { lock.unlock() }
            return state == .pending
        }
    }

    /** Serialises writes and tracks active handler tasks for one client socket. */
    private final class ClientConnection: @unchecked Sendable {
        let fd: Int32
        private let writeLock = NSLock()
        private var closed = false
        private var tasks: [UUID: Task<Void, Never>] = [:]

        init(fd: Int32) { self.fd = fd }

        func registerTask(_ id: UUID, _ task: Task<Void, Never>) {
            let shouldCancel: Bool = writeLock.withLock {
                if closed { return true }
                tasks[id] = task
                return false
            }
            if shouldCancel { task.cancel() }
        }

        func unregisterTask(_ id: UUID) {
            writeLock.withLock { _ = tasks.removeValue(forKey: id) }
        }

        func cancelTasks() {
            let active: [Task<Void, Never>] = writeLock.withLock { Array(tasks.values) }
            for t in active { t.cancel() }
        }

        func isPeerGone() -> Bool {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let r = Darwin.poll(&pfd, 1, 0)
            return r > 0 && (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0
        }

        @discardableResult
        func send(_ response: AssistantResponse) -> Bool {
            let tooLarge = AssistantResponse(id: response.id, error: AssistantError(code: .failed, message: "The answer is too large; ask for less."))
            guard let data = (try? AssistantWire.encodeLine(response)) ?? (try? AssistantWire.encodeLine(tooLarge)) else { return false }
            writeLock.lock()
            defer { writeLock.unlock() }
            guard !closed else { return false }
            return AssistantWire.writeAll(fd: fd, data: data)
        }

        func close() {
            let active: [Task<Void, Never>] = writeLock.withLock {
                guard !closed else { return [] }
                closed = true
                let list = Array(tasks.values)
                tasks.removeAll()
                Darwin.shutdown(fd, SHUT_RDWR)
                Darwin.close(fd)
                return list
            }
            for t in active { t.cancel() }
        }
    }

    init(
        directory: URL = AssistantSocketPath.defaultDirectory(),
        pid: pid_t = getpid(),
        busyTimeout: TimeInterval = 5.0,
        isModalActive: @escaping @MainActor () -> Bool = { NSApp?.modalWindow != nil },
        handler: @escaping MainActorHandler
    ) {
        self.directory = directory
        self.pid = pid
        self.socketURL = AssistantSocketPath.socketURL(directory: directory, pid: pid)
        self.busyTimeout = busyTimeout
        self.isModalActive = isModalActive
        self.handler = handler
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    func start() throws {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let path = try AssistantSocketPath.validateSocketPath(socketURL)
        try AssistantSocketPath.ensureDirectory(directory)
        _ = AssistantSocketPath.discoverSockets(in: directory, pruneDead: true)
        _ = Darwin.unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw AssistantError(code: .failed, message: "Could not create Unix socket (errno \(errno)).")
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try AssistantSocketPath.makeAddress(path: path)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw AssistantError(code: .failed, message: "Could not bind Unix socket (errno \(err)).")
        }

        guard Darwin.chmod(path, mode_t(0o600)) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(path)
            throw AssistantError(code: .failed, message: "Could not set 0600 permissions on Unix socket (errno \(err)).")
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(path)
            throw AssistantError(code: .failed, message: "Could not listen on Unix socket (errno \(err)).")
        }

        stateLock.lock()
        if running {
            stateLock.unlock()
            Darwin.close(fd)
            return
        }
        // Never blocks in accept: a client may be gone again before it is taken.
        _ = Darwin.fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptClient(from: fd) }
        source.setCancelHandler { Darwin.close(fd) }
        listener = source
        running = true
        stateLock.unlock()
        source.resume()
    }

    func stop() {
        stateLock.lock()
        let source = listener
        listener = nil
        running = false
        let activeConnections = Array(connections.values)
        // Only shut down here: each client's own task closes its socket. Closed twice, the number could already belong to
        // another file of the app. A task takes its socket off the list under this lock before it closes it.
        for conn in activeConnections { Darwin.shutdown(conn.fd, SHUT_RDWR) }
        stateLock.unlock()

        for conn in activeConnections { conn.cancelTasks() }
        if let source {
            _ = Darwin.unlink(socketURL.path)
            source.cancel()
        }
    }

    private func acceptClient(from listenFD: Int32) {
        let clientFD = Darwin.accept(listenFD, nil, nil)
        guard clientFD >= 0 else { return }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == Darwin.geteuid() else {
            Darwin.close(clientFD)
            return
        }

        // Reads and writes block (a new socket takes O_NONBLOCK over from the listening one), but not for ever: a client that
        // says nothing or doesn't read its answer must not keep a thread.
        _ = Darwin.fcntl(clientFD, F_SETFL, 0)
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 60, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        let connection = ClientConnection(fd: clientFD)
        stateLock.lock()
        let active = running
        if active { connections[clientFD] = connection }
        stateLock.unlock()
        guard active else {
            Darwin.close(clientFD)
            return
        }

        // Strong on purpose: the task owns the socket and has to close it.
        workerQueue.async { self.serveClient(connection) }
    }

    private func serveClient(_ connection: ClientConnection) {
        defer {
            stateLock.lock()
            connections.removeValue(forKey: connection.fd)
            stateLock.unlock()
            connection.close()
        }

        let maxBytes = AssistantWire.maxMessageBytes
        var buffer = Data()
        var scanOffset = 0
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let inFlight = DispatchGroup()

        readLoop: while true {
            let n = Darwin.read(connection.fd, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                // Scan only newly received bytes so large messages stay O(N) instead of O(N^2).
                while scanOffset < buffer.count {
                    let searchStart = buffer.index(buffer.startIndex, offsetBy: scanOffset)
                    guard let newlineIndex = buffer[searchStart...].firstIndex(of: 0x0A) else {
                        scanOffset = buffer.count
                        break
                    }
                    let lineLength = buffer.distance(from: buffer.startIndex, to: newlineIndex)
                    if lineLength > maxBytes {
                        _ = connection.send(AssistantResponse(
                            id: "",
                            error: AssistantError(code: .invalid, message: "Request exceeds the \(maxBytes) byte limit.")
                        ))
                        break readLoop
                    }
                    let lineData = Data(buffer[buffer.startIndex..<newlineIndex])
                    buffer.removeSubrange(buffer.startIndex...newlineIndex)
                    scanOffset = 0
                    if lineData.isEmpty { continue }
                    handleLine(lineData, on: connection, group: inFlight)
                }
                if buffer.count > maxBytes {
                    _ = connection.send(AssistantResponse(
                        id: "",
                        error: AssistantError(code: .invalid, message: "Request exceeds the \(maxBytes) byte limit.")
                    ))
                    break readLoop
                }
            } else if n == 0 {
                // EOF: process any trailing unterminated line if present and valid; otherwise cancel if peer hung up.
                if !buffer.isEmpty {
                    if buffer.count > maxBytes {
                        _ = connection.send(AssistantResponse(
                            id: "",
                            error: AssistantError(code: .invalid, message: "Request exceeds the \(maxBytes) byte limit.")
                        ))
                    } else {
                        handleLine(buffer, on: connection, group: inFlight)
                    }
                } else if connection.isPeerGone() {
                    connection.cancelTasks()
                }
                break readLoop
            } else {
                if errno == EINTR { continue }
                connection.cancelTasks()
                break readLoop
            }
        }

        // Wait for any in-flight responses for requests already received on this connection before closing.
        inFlight.wait()
    }

    private func handleLine(_ lineData: Data, on connection: ClientConnection, group: DispatchGroup) {
        let request: AssistantRequest
        do {
            request = try AssistantWire.decode(AssistantRequest.self, from: lineData)
        } catch {
            _ = connection.send(AssistantResponse(
                id: "",
                error: AssistantError(code: .invalid, message: "Malformed request JSON.")
            ))
            return
        }

        group.enter()
        let gate = CallGate()
        let handler = self.handler
        let isModal = self.isModalActive
        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(deadline: .now() + busyTimeout)
        timer.setEventHandler {
            if gate.markDead() {
                _ = connection.send(AssistantResponse(
                    id: request.id,
                    error: AssistantError(code: .app_busy, message: Self.busyMessage)
                ))
                group.leave()
            }
            timer.cancel()
        }
        timer.resume()

        let taskID = UUID()
        let task = Task { @MainActor in
            defer { connection.unregisterTask(taskID) }
            while gate.isPending && isModal() {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            guard gate.beginRunning() else { return }
            timer.cancel()
            // Switched off or disconnected while the call waited: it must not run any more.
            let response: AssistantResponse
            if Task.isCancelled {
                response = AssistantResponse(id: request.id, error: AssistantError(code: .failed, message: "Client disconnected."))
            } else if self.isRunning {
                response = await handler(request)
            } else {
                response = AssistantResponse(id: request.id, error: AssistantError(code: .off, message: AssistantPreferences.offMessage))
            }
            // Written away from the main actor: a client that reads slowly would stop the app.
            self.workerQueue.async {
                _ = connection.send(response)
                group.leave()
            }
        }
        // Only looking is given up when the client leaves. A change that has begun runs to its end, as it always did: nobody could
        // tell what became of half of it.
        if AssistantMCPFormat.imageToolNames.contains(request.tool) { connection.registerTask(taskID, task) }
    }
}
