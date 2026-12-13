import Darwin
import Foundation
import Network

/// Minimal RFC 959 passive/EPSV FTP server built purely on Apple's `Network.framework` (`NWListener`).
///
/// Designed specifically for **Sony Alpha** (`A7 IV`, `A7R V`, `A6700`, `A7C II`, `A7CR`, `A9 III`, `A1`, `FX3`)
/// and **Panasonic LUMIX / Canon / Nikon** built-in **Auto FTP Transfer** over iPhone Personal Hotspot
/// (`172.20.10.1:2121`) or shared Wi-Fi.
///
/// Streams incoming `.ARW` / `.DNG` / `.JPG` / `.HIF` uploads directly to disk via `FileHandle`
/// (constant low RAM even for 61 MP RAW bursts) and invokes `onFileReceived` on completion.
final class LocalFTPServer: @unchecked Sendable {
    struct InterfaceAddress: Identifiable, Hashable, Sendable {
        let id: String
        let label: String
        let ip: String
        let isHotspot: Bool
    }

    let port: UInt16
    private let queue = DispatchQueue(label: "com.filmic.ftp.server", qos: .userInitiated)
    private let inboxDirectory: URL

    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: FTPClientSession] = [:]

    var onStateChanged: (@Sendable (Bool, String?) -> Void)?
    var onClientActivity: (@Sendable (String) -> Void)?
    var onFileReceived: (@Sendable (URL, String) -> Void)?

    init(port: UInt16 = 2121, inboxDirectory: URL? = nil) {
        self.port = port
        if let dir = inboxDirectory {
            self.inboxDirectory = dir
        } else {
            self.inboxDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FilmicFTPInbox", isDirectory: true)
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.listener == nil else { return }

            try? FileManager.default.createDirectory(at: self.inboxDirectory, withIntermediateDirectories: true)

            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                guard let nwPort = NWEndpoint.Port(rawValue: self.port) else {
                    self.onStateChanged?(false, "Invalid port \(self.port)")
                    return
                }
                let listener = try NWListener(using: params, on: nwPort)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.onStateChanged?(true, nil)
                    case .failed(let err):
                        self.listener = nil
                        self.onStateChanged?(false, "FTP listener failed: \(err.localizedDescription)")
                    case .cancelled:
                        self.onStateChanged?(false, nil)
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    self?.acceptConnection(conn)
                }
                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                self.onStateChanged?(false, "Could not start FTP server: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for session in self.sessions.values {
                session.close()
            }
            self.sessions.removeAll()
            self.onStateChanged?(false, nil)
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        let client = FTPClientSession(
            connection: connection,
            queue: queue,
            inboxDirectory: inboxDirectory,
            onActivity: { [weak self] msg in self?.onClientActivity?(msg) },
            onFileReceived: { [weak self] url, name in self?.onFileReceived?(url, name) },
            onClosed: { [weak self] session in
                guard let self else { return }
                self.sessions[ObjectIdentifier(session)] = nil
            }
        )
        sessions[ObjectIdentifier(client)] = client
        client.start()
    }

    /// Returns active IPv4 addresses on this iPhone/Mac (Personal Hotspot `bridge100` first, then Wi-Fi `en0`).
    static func localIPv4Addresses() -> [InterfaceAddress] {
        var result: [InterfaceAddress] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if name.hasPrefix("bridge") {
                        result.append(InterfaceAddress(id: name + ip, label: "iPhone Hotspot", ip: ip, isHotspot: true))
                    } else if name == "en0" || name == "en1" {
                        result.append(InterfaceAddress(id: name + ip, label: "Wi-Fi", ip: ip, isHotspot: false))
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result.sorted { ($0.isHotspot ? 0 : 1) < ($1.isHotspot ? 0 : 1) }
    }
}

// MARK: - Per-Connection RFC 959 FTP Session (PASV + EPSV + Streaming STOR)

private final class FTPClientSession: @unchecked Sendable {
    private let control: NWConnection
    private let queue: DispatchQueue
    private let inboxDirectory: URL
    private let onActivity: @Sendable (String) -> Void
    private let onFileReceived: @Sendable (URL, String) -> Void
    private let onClosed: @Sendable (FTPClientSession) -> Void

    private var commandBuffer = Data()
    private var currentDir = "/"
    private var isClosed = false

    // Passive data channel state
    private var dataListener: NWListener?
    private var dataConnection: NWConnection?
    private var pendingStoreFilename: String?
    private var activeFileHandle: FileHandle?
    private var activeTempURL: URL?
    private var activeOriginalName: String?
    private var bytesReceived: Int64 = 0

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        inboxDirectory: URL,
        onActivity: @escaping @Sendable (String) -> Void,
        onFileReceived: @escaping @Sendable (URL, String) -> Void,
        onClosed: @escaping @Sendable (FTPClientSession) -> Void
    ) {
        self.control = connection
        self.queue = queue
        self.inboxDirectory = inboxDirectory
        self.onActivity = onActivity
        self.onFileReceived = onFileReceived
        self.onClosed = onClosed
    }

    func start() {
        control.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onActivity("Camera connected")
                self.sendLine("220 Filmic Wireless FTP Ready")
                self.readNextCommandChunk()
            case .failed, .cancelled:
                self.close()
            default:
                break
            }
        }
        control.start(queue: queue)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        teardownDataChannel()
        control.cancel()
        onClosed(self)
    }

    private func sendLine(_ line: String) {
        guard !isClosed else { return }
        let payload = Data((line + "\r\n").utf8)
        control.send(content: payload, completion: .contentProcessed { _ in })
    }

    private func readNextCommandChunk() {
        guard !isClosed else { return }
        control.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.commandBuffer.append(data)
                self.drainCommandLines()
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.readNextCommandChunk()
            }
        }
    }

    private func drainCommandLines() {
        while let range = commandBuffer.range(of: Data([0x0A])) { // '\n'
            let lineData = commandBuffer.subdata(in: 0..<range.lowerBound)
            commandBuffer.removeSubrange(0..<range.upperBound)
            let raw = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                handleCommand(raw)
            }
        }
    }

    private func handleCommand(_ rawLine: String) {
        let parts = rawLine.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = parts.first else { return }
        let cmd = first.uppercased()
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        switch cmd {
        case "USER":
            sendLine("331 Password required")
        case "PASS":
            onActivity("Camera logged in")
            sendLine("230 Logged in")
        case "SYST":
            sendLine("215 UNIX Type: L8")
        case "FEAT":
            sendLine("211-Features:\r\n PASV\r\n EPSV\r\n SIZE\r\n UTF8\r\n211 End")
        case "OPTS":
            sendLine("200 OK")
        case "TYPE":
            sendLine("200 Type set to \(arg.isEmpty ? "I" : arg)")
        case "MODE", "STRU":
            sendLine("200 OK")
        case "PWD", "XPWD":
            sendLine("257 \"\(currentDir)\" is current directory")
        case "CWD":
            currentDir = arg.isEmpty ? "/" : arg
            sendLine("250 Directory changed to \(currentDir)")
        case "CDUP":
            currentDir = "/"
            sendLine("250 OK")
        case "MKD", "XMKD":
            sendLine("257 \"\(arg)\" created")
        case "SIZE":
            // Always report not found so cameras proceed cleanly with STOR upload
            sendLine("550 File not found")
        case "NOOP":
            sendLine("200 NOOP ok")
        case "PASV":
            openPassiveListener(extended: false)
        case "EPSV":
            openPassiveListener(extended: true)
        case "STOR":
            beginStore(filename: arg)
        case "LIST", "NLST":
            // Some clients send LIST on connect; return empty listing cleanly over passive socket if open
            sendLine("150 Opening list")
            teardownDataChannel()
            sendLine("226 Directory send OK")
        case "QUIT":
            let payload = Data("221 Goodbye\r\n".utf8)
            control.send(content: payload, completion: .contentProcessed { [weak self] _ in
                self?.close()
            })
        default:
            sendLine("502 Command \(cmd) not implemented")
        }
    }

    // MARK: - Passive / Extended Passive Data Socket

    private func openPassiveListener(extended: Bool) {
        teardownDataChannel()
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.isClosed else { return }
                switch state {
                case .ready:
                    guard let assignedPort = listener.port?.rawValue else {
                        self.sendLine("425 Can't open passive connection")
                        return
                    }
                    if extended {
                        self.sendLine("229 Entering Extended Passive Mode (|||\(assignedPort)|)")
                    } else {
                        let ip = self.controlLocalIPv4() ?? LocalFTPServer.localIPv4Addresses().first?.ip ?? "127.0.0.1"
                        let octets = ip.split(separator: ".").map(String.init)
                        let p1 = assignedPort >> 8
                        let p2 = assignedPort & 0xFF
                        if octets.count == 4 {
                            self.sendLine("227 Entering Passive Mode (\(octets[0]),\(octets[1]),\(octets[2]),\(octets[3]),\(p1),\(p2))")
                        } else {
                            self.sendLine("227 Entering Passive Mode (127,0,0,1,\(p1),\(p2))")
                        }
                    }
                case .failed:
                    self.sendLine("425 Passive listener failed")
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] dataConn in
                guard let self, !self.isClosed else {
                    dataConn.cancel()
                    return
                }
                self.dataConnection?.cancel()
                self.dataConnection = dataConn
                dataConn.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    if st == .ready, let pending = self.pendingStoreFilename {
                        self.pendingStoreFilename = nil
                        self.startReceivingFile(filename: pending, over: dataConn)
                    }
                }
                dataConn.start(queue: self.queue)
            }
            self.dataListener = listener
            listener.start(queue: queue)
        } catch {
            sendLine("425 Can't open passive listener")
        }
    }

    private func beginStore(filename rawName: String) {
        let baseName = (rawName as NSString).lastPathComponent
        guard !baseName.isEmpty else {
            sendLine("550 Invalid filename")
            return
        }
        sendLine("150 Opening binary data connection for \(baseName)")
        if let conn = dataConnection, conn.state == .ready {
            startReceivingFile(filename: baseName, over: conn)
        } else {
            pendingStoreFilename = baseName
        }
    }

    private func startReceivingFile(filename: String, over conn: NWConnection) {
        let uniqueName = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6))_\(filename)"
        let tempURL = inboxDirectory.appendingPathComponent(uniqueName)
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: tempURL) else {
            sendLine("451 Local file write error")
            teardownDataChannel()
            return
        }
        activeFileHandle = handle
        activeTempURL = tempURL
        activeOriginalName = filename
        bytesReceived = 0
        onActivity("Receiving \(filename)…")
        readNextDataChunk(from: conn)
    }

    private func readNextDataChunk(from conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.activeFileHandle?.write(data)
                self.bytesReceived += Int64(data.count)
            }
            if isComplete || error != nil {
                self.finishStore(succeeded: error == nil || isComplete)
            } else {
                self.readNextDataChunk(from: conn)
            }
        }
    }

    private func finishStore(succeeded: Bool) {
        try? activeFileHandle?.close()
        activeFileHandle = nil
        let url = activeTempURL
        let name = activeOriginalName
        let totalBytes = bytesReceived
        activeTempURL = nil
        activeOriginalName = nil
        bytesReceived = 0
        teardownDataChannel()

        if succeeded, let url, let name, totalBytes > 0 {
            sendLine("226 Transfer complete")
            let mb = String(format: "%.1f MB", Double(totalBytes) / (1024 * 1024))
            onActivity("Received \(name) (\(mb))")
            onFileReceived(url, name)
        } else {
            if let url { try? FileManager.default.removeItem(at: url) }
            sendLine("426 Connection closed; transfer aborted")
        }
    }

    private func teardownDataChannel() {
        pendingStoreFilename = nil
        try? activeFileHandle?.close()
        activeFileHandle = nil
        dataConnection?.cancel()
        dataConnection = nil
        dataListener?.cancel()
        dataListener = nil
    }

    private func controlLocalIPv4() -> String? {
        guard case .hostPort(let host, _) = control.currentPath?.localEndpoint else { return nil }
        switch host {
        case .ipv4(let addr):
            let s = "\(addr)"
            return s.components(separatedBy: "%").first
        default:
            return nil
        }
    }
}
