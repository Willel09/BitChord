#if os(macOS)
import Foundation
import Network
import CryptoKit

/// A Listen Together server that runs inside the Mac app, for a party on the same
/// Wi-Fi. It speaks the same wire format the app's party client already uses
/// (`PartyProtocol.kt`): REST for create / join / preview / leave, and one
/// WebSocket per member for state, queue and member frames.
///
/// It exists only while a party hosted from this Mac is running. There is one
/// party at most; when the host leaves, everybody gets a `bye` and the server stops.
///
/// Everything below runs on one serial queue, so the party state needs no locks.
final class LocalPartyServer: @unchecked Sendable {

    struct StartError: LocalizedError {
        let errorDescription: String?
    }

    /// Called (on an arbitrary queue) after the server has shut itself down because
    /// the host left, so the app can drop its own membership too.
    var onEnded: (@Sendable () -> Void)?

    /// How long a socket may say nothing before it is taken for dead. The client
    /// pings every 5 s while playing and every 20 s while paused.
    var idleSocketMs: Int64 = 60_000
    /// How long a connection may take to become a request or a WebSocket.
    var requestTimeoutMs: Int64 = 10_000
    /// How long a guest without a socket keeps their slot.
    var awayMemberMs: Int64 = 15 * 60_000

    private let queue = DispatchQueue(label: "app.bitchord.local-party")
    private var listener: NWListener?
    private var clients = Set<Client>()
    private var party: Party?
    private var timer: DispatchSourceTimer?

    // MARK: - Lifecycle

    /// Start listening and return the address other devices should use.
    func start() async throws -> String {
        guard let host = Self.lanAddress() else {
            throw StartError(errorDescription: "This Mac is not on a Wi-Fi or Ethernet network, so nobody could join.")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.take() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.take() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.take() { continuation.resume(throwing: StartError(errorDescription: "The party server was stopped.")) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard port != 0 else { throw StartError(errorDescription: "Couldn’t open a port for the party.") }
        queue.sync {
            self.listener = listener
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
        return "http://\(host):\(port)"
    }

    func stop() {
        queue.sync { shutdown(reason: "The host ended the party.") }
    }

    private func shutdown(reason: String?) {
        if let reason, let party {
            for member in party.members { member.client?.sendText(frame("bye", ["reason": reason])) }
        }
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        // The sockets close a moment after the `bye`, so it has time to arrive.
        let open = clients
        let delay: DispatchTimeInterval = reason == nil ? .milliseconds(0) : .milliseconds(600)
        queue.asyncAfter(deadline: .now() + delay) {
            for client in open { client.connection.cancel() }
        }
        clients.removeAll()
        party = nil
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let client = Client(connection: connection)
        client.lastReceivedMs = now()
        clients.insert(client)
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled:
                self.queue.async { self.dropped(client) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(client)
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                client.lastReceivedMs = self.now()
                client.buffer.append(contentsOf: data)
                if client.buffer.count > 4 * 1024 * 1024 {
                    client.connection.cancel()
                    return
                }
                if client.isSocket { self.readFrames(client) } else { self.readRequest(client) }
            }
            if error != nil || complete {
                client.connection.cancel()
                return
            }
            if client.connection.state != .cancelled { self.receive(client) }
        }
    }

    private func dropped(_ client: Client) {
        guard clients.remove(client) != nil else { return }
        guard let member = client.member, let party, member.client === client else { return }
        member.client = nil
        member.lastSeenMs = now()
        broadcastMembers(party)
    }

    // MARK: - HTTP

    private struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
        var bearer: String? {
            guard let value = headers["authorization"], value.lowercased().hasPrefix("bearer ") else { return nil }
            return String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
    }

    private func readRequest(_ client: Client) {
        let marker: [UInt8] = [13, 10, 13, 10]
        guard client.buffer.count >= 4,
              let split = (0...(client.buffer.count - 4)).first(where: { Array(client.buffer[$0..<($0 + 4)]) == marker })
        else { return }
        let end = split..<(split + 4)
        let head = String(decoding: client.buffer[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { client.connection.cancel(); return }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard (0...1_000_000).contains(length) else { client.connection.cancel(); return }
        let bodyStart = end.upperBound
        guard client.buffer.count - bodyStart >= length else { return }
        let body = Data(client.buffer[bodyStart..<(bodyStart + length)])
        client.buffer.removeFirst(bodyStart + length)
        let path = String(first[1]).components(separatedBy: "?")[0]
        let request = Request(method: String(first[0]), path: path, headers: headers, body: body)
        route(request, client)
    }

    private func route(_ request: Request, _ client: Client) {
        let parts = request.path.split(separator: "/").map(String.init)
        if request.method == "GET", parts == ["healthz"] {
            return respond(client, 200, ["ok": true])
        }
        if request.method == "GET", parts.count == 3, parts[0] == "ws", parts[1] == "parties" {
            return upgrade(request, client, code: parts[2].uppercased())
        }
        guard parts.first == "api", parts.count >= 2, parts[1] == "parties" else {
            return respond(client, 404, error("not_found", "Nothing here."))
        }
        let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        switch (request.method, parts.count, parts.count > 3 ? parts[3] : "") {
        case ("POST", 2, _):
            create(body, client)
        case ("POST", 4, "join"):
            join(code: parts[2].uppercased(), body: body, request: request, client)
        case ("GET", 4, "preview"):
            preview(code: parts[2].uppercased(), client)
        case ("POST", 4, "leave"):
            leave(code: parts[2].uppercased(), request: request, client)
        default:
            respond(client, 404, error("not_found", "Nothing here."))
        }
    }

    private func respond(_ client: Client, _ status: Int, _ object: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        client.connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            client.connection.cancel()
        })
    }

    private func error(_ code: String, _ message: String) -> [String: Any] {
        ["error": code, "message": message]
    }

    // MARK: - REST

    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private func create(_ body: [String: Any], _ client: Client) {
        guard party == nil else {
            return respond(client, 409, error("party_exists", "This Mac is already hosting a party."))
        }
        let created = Party(code: String((0..<6).map { _ in Self.alphabet.randomElement()! }), now: now())
        created.autoplay = body["autoplayEnabled"] as? Bool ?? false
        if let size = (body["maxMembers"] as? NSNumber)?.intValue { created.maxMembers = min(10, max(2, size)) }
        let host = makeMember(body, isHost: true)
        created.members.append(host)
        party = created
        respond(client, 200, membership(created, host))
    }

    private func join(code: String, body: [String: Any], request: Request, _ client: Client) {
        guard let party, party.code == code else {
            return respond(client, 404, error("not_found", "No party with that code."))
        }
        let deviceId = body["deviceId"] as? String ?? ""
        if let existing = party.members.first(where: { $0.deviceId == deviceId && !deviceId.isEmpty }) {
            // The same device coming back. Its token proves it, or its old
            // connection being gone does.
            guard request.bearer == existing.token || existing.client == nil else {
                return respond(client, 403, error("rejoin_denied", "That device is already in this party."))
            }
            if let name = body["displayName"] as? String, !name.isEmpty { existing.displayName = name }
            return respond(client, 200, membership(party, existing))
        }
        guard party.members.count < party.maxMembers else {
            return respond(client, 409, error("party_full", "This party is full."))
        }
        let member = makeMember(body, isHost: false)
        party.members.append(member)
        respond(client, 200, membership(party, member))
        broadcastMembers(party)
        activity(party, by: member, "joined", "joined the party")
    }

    private func preview(code: String, _ client: Client) {
        guard let party, party.code == code else {
            return respond(client, 404, error("not_found", "No party with that code."))
        }
        let members: [[String: Any]] = party.members.map {
            var item: [String: Any] = ["displayName": $0.displayName, "isHost": $0.isHost]
            if let avatar = $0.avatarUrl { item["avatarUrl"] = avatar }
            return item
        }
        respond(client, 200, [
            "code": party.code,
            "hostName": party.members.first(where: \.isHost)?.displayName ?? "",
            "memberCount": party.members.count,
            "maxMembers": party.maxMembers,
            "isFull": party.members.count >= party.maxMembers,
            "members": members,
        ])
    }

    private func leave(code: String, request: Request, _ client: Client) {
        guard let party, party.code == code else {
            return respond(client, 404, error("not_found", "No party with that code."))
        }
        guard let member = party.members.first(where: { $0.token == request.bearer }) else {
            return respond(client, 401, error("bad_token", "Not a member of this party."))
        }
        respond(client, 200, ["ok": true])
        if member.isHost {
            shutdown(reason: "The host ended the party.")
            onEnded?()
            return
        }
        member.client?.connection.cancel()
        party.members.removeAll { $0 === member }
        broadcastMembers(party)
        activity(party, by: member, "left", "left the party")
    }

    private func makeMember(_ body: [String: Any], isHost: Bool) -> Member {
        let name = (body["displayName"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return Member(
            id: UUID().uuidString.prefix(8).lowercased().description,
            userId: body["userId"] as? String ?? "",
            deviceId: body["deviceId"] as? String ?? "",
            displayName: name.isEmpty ? "Guest" : String(name.prefix(48)),
            avatarUrl: body["avatarUrl"] as? String,
            token: UUID().uuidString + UUID().uuidString,
            isHost: isHost,
            joinedAtMs: now()
        )
    }

    // MARK: - WebSocket

    private func upgrade(_ request: Request, _ client: Client, code: String) {
        guard let party, party.code == code else {
            return respond(client, 404, error("not_found", "No party with that code."))
        }
        guard let member = party.members.first(where: { $0.token == request.bearer }) else {
            return respond(client, 401, error("bad_token", "Not a member of this party."))
        }
        guard let key = request.headers["sec-websocket-key"] else {
            return respond(client, 400, error("invalid", "Not a WebSocket request."))
        }
        let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let accept = Data(Insecure.SHA1.hash(data: Data((key + guid).utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        client.connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        // A second socket for the same member replaces the first.
        member.client?.connection.cancel()
        client.isSocket = true
        client.member = member
        member.client = client
        member.lastSeenMs = now()
        client.sendText(frame("welcome", ["you": memberJSON(member), "party": snapshot(party)]))
        broadcastMembers(party, except: client)
        if client.buffer.isEmpty == false { readFrames(client) }
    }

    private func readFrames(_ client: Client) {
        while client.buffer.count >= 2 {
            let b = client.buffer
            let op = b[0] & 0x0F
            let fin = b[0] & 0x80 != 0
            let masked = b[1] & 0x80 != 0
            var length = Int(b[1] & 0x7F)
            var offset = 2
            if length == 126 {
                guard b.count >= 4 else { return }
                length = Int(b[2]) << 8 | Int(b[3])
                offset = 4
            } else if length == 127 {
                guard b.count >= 10 else { return }
                length = 0
                for i in 2..<10 { length = length << 8 | Int(b[i]) }
                offset = 10
            }
            let maskLength = masked ? 4 : 0
            // A 64-bit length can wrap negative, which must not reach the slice.
            guard length >= 0, length < 4 * 1024 * 1024 else { client.connection.cancel(); return }
            guard b.count >= offset + maskLength + length else { return }
            var payload = Array(b[(offset + maskLength)..<(offset + maskLength + length)])
            if masked {
                let mask = Array(b[offset..<(offset + 4)])
                for i in payload.indices { payload[i] ^= mask[i % 4] }
            }
            client.buffer.removeFirst(offset + maskLength + length)
            switch op {
            case 0, 1, 2:
                client.fragment.append(contentsOf: payload)
                if fin {
                    let text = String(decoding: client.fragment, as: UTF8.self)
                    client.fragment.removeAll()
                    handle(text, from: client)
                }
            case 8:
                client.sendRaw(opcode: 8, payload: payload)
                client.connection.cancel()
                return
            case 9:
                client.sendRaw(opcode: 10, payload: payload)
            default:
                break
            }
        }
    }

    // MARK: - Frames from a member

    private func handle(_ text: String, from client: Client) {
        guard let party, let member = client.member, party.members.contains(where: { $0 === member }),
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = object["type"] as? String else { return }
        member.lastSeenMs = now()
        switch type {
        case "ping":
            client.sendText(frame("pong", ["clientMs": (object["clientMs"] as? NSNumber)?.int64Value ?? 0]))
        case "sync":
            client.sendText(frame("state", ["playback": playbackJSON(party)]))
        case "syncQueue":
            client.sendText(frame("queue", ["queue": queueJSON(party)]))
        case "control":
            control(object, by: member, party: party, client: client)
        default:
            break
        }
    }

    private struct Refusal: Error {
        let code: String
        let message: String
    }

    private func control(_ frameObject: [String: Any], by member: Member, party: Party, client: Client) {
        guard let action = frameObject["action"] as? String else { return }
        let hostActions: Set<String> = ["kick", "setMaxMembers", "setAutoplay", "setHostOnlyControl"]
        do {
            if hostActions.contains(action) {
                guard member.isHost else { throw Refusal(code: "host_only", message: "Only the host can do that.") }
            } else if party.hostOnlyControl && !member.isHost {
                throw Refusal(code: "host_only", message: "The host has taken control of the music.")
            }
            let queueBefore = party.queueSeq
            let membersChanged = try apply(action, frameObject, by: member, party: party)
            if membersChanged { broadcastMembers(party) }
            broadcast(party, frame("state", ["playback": playbackJSON(party)]))
            if party.queueSeq != queueBefore {
                broadcast(party, frame("queue", ["queue": queueJSON(party)]))
            }
        } catch let refusal as Refusal {
            client.sendText(frame("error", ["error": refusal.code, "message": refusal.message]))
        } catch {}
    }

    /// Applies one control. Returns whether the member list changed.
    private func apply(_ action: String, _ o: [String: Any], by member: Member, party p: Party) throws -> Bool {
        let t = now()
        switch action {
        case "play":
            if !p.isPlaying, p.track != nil {
                p.anchorMs = t
                p.isPlaying = true
                touch(p, by: member)
                activity(p, by: member, action, "resumed the music")
            }
        case "pause":
            if p.isPlaying {
                p.positionMs = p.effectivePosition(t)
                p.anchorMs = t
                p.isPlaying = false
                touch(p, by: member)
                activity(p, by: member, action, "paused the music")
            }
        case "seek":
            p.positionMs = max(0, (o["positionMs"] as? NSNumber)?.int64Value ?? 0)
            p.anchorMs = t
            touch(p, by: member)
            activity(p, by: member, action, "moved the playhead")
        case "setTrack":
            guard let track = Track(o["track"] as? [String: Any]) else { return false }
            if let index = p.queue.firstIndex(where: { $0.videoId == track.videoId }) {
                p.startTrack(at: index, by: member, now: t)
            } else {
                let at = min(p.queue.count, p.queueIndex + 1)
                p.queue.insert(track, at: at)
                p.queueSeq += 1
                p.startTrack(at: at, by: member, now: t)
            }
            touch(p, by: member)
            activity(p, by: member, action, "started “\(track.title)”")
        case "setQueue":
            let items = (o["queue"] as? [[String: Any]] ?? []).compactMap { Track($0) }
            p.queue = items
            p.queueSeq += 1
            if items.isEmpty {
                p.queueIndex = -1
                p.isPlaying = false
                p.positionMs = 0
            } else {
                let index = min(max(0, (o["queueIndex"] as? Int) ?? 0), items.count - 1)
                p.startTrack(at: index, by: member, now: t)
            }
            touch(p, by: member)
            activity(p, by: member, action, "set the queue")
        case "queueAdd":
            var tracks: [Track] = []
            if let one = Track(o["track"] as? [String: Any]) { tracks = [one] }
            else { tracks = (o["tracks"] as? [[String: Any]] ?? []).compactMap { Track($0) } }
            tracks = tracks.filter { new in !p.queue.contains { $0.videoId == new.videoId } }
            guard !tracks.isEmpty else { return false }
            let wasEmpty = p.queue.isEmpty
            if (o["playNext"] as? Bool) == true, p.queueIndex >= 0 {
                p.queue.insert(contentsOf: tracks, at: min(p.queue.count, p.queueIndex + 1))
            } else {
                p.queue.append(contentsOf: tracks)
            }
            p.queueSeq += 1
            if wasEmpty { p.startTrack(at: 0, by: member, now: t) }
            touch(p, by: member)
            activity(p, by: member, action, tracks.count == 1 ? "added “\(tracks[0].title)”" : "added \(tracks.count) songs")
        case "queueRemove":
            var index = o["index"] as? Int
            if let id = o["videoId"] as? String { index = p.queue.firstIndex { $0.videoId == id } }
            guard let index, p.queue.indices.contains(index) else { return false }
            let removed = p.queue.remove(at: index)
            p.queueSeq += 1
            if index < p.queueIndex {
                p.queueIndex -= 1
            } else if index == p.queueIndex {
                if index < p.queue.count {
                    p.startTrack(at: index, by: member, now: t)
                } else {
                    p.queueIndex = -1
                    p.isPlaying = false
                    p.positionMs = 0
                }
            }
            touch(p, by: member)
            activity(p, by: member, action, "removed “\(removed.title)”")
        case "queueClear":
            let current = p.track
            p.queue = current.map { [$0] } ?? []
            p.queueIndex = current == nil ? -1 : 0
            p.queueSeq += 1
            touch(p, by: member)
            activity(p, by: member, action, "cleared the queue")
        case "queueMove":
            guard let from = o["fromIndex"] as? Int, let to = o["toIndex"] as? Int,
                  p.queue.indices.contains(from), p.queue.indices.contains(to) else { return false }
            let currentId = p.track?.videoId
            p.queue.insert(p.queue.remove(at: from), at: to)
            if let currentId { p.queueIndex = p.queue.firstIndex { $0.videoId == currentId } ?? p.queueIndex }
            p.queueSeq += 1
            touch(p, by: member)
        case "next":
            guard p.queueIndex + 1 < p.queue.count else {
                throw Refusal(code: "end_of_queue", message: "Already at the end of the queue.")
            }
            p.startTrack(at: p.queueIndex + 1, by: member, now: t)
            touch(p, by: member)
            activity(p, by: member, action, "skipped to the next song")
        case "previous":
            if p.effectivePosition(t) > 3_000 || p.queueIndex <= 0 {
                p.positionMs = 0
                p.anchorMs = t
            } else {
                p.startTrack(at: p.queueIndex - 1, by: member, now: t)
            }
            touch(p, by: member)
            activity(p, by: member, action, "went back")
        case "kick":
            guard let id = o["memberId"] as? String,
                  let target = p.members.first(where: { $0.id == id }), !target.isHost else { return false }
            // Closed a moment later: cancelling at once drops the reason.
            if let socket = target.client {
                socket.sendText(frame("bye", ["reason": "The host removed you from the party."]))
                queue.asyncAfter(deadline: .now() + .milliseconds(600)) { socket.connection.cancel() }
            }
            p.members.removeAll { $0 === target }
            activity(p, by: member, action, "removed \(target.displayName)")
            return true
        case "setMaxMembers":
            if let n = (o["maxMembers"] as? NSNumber)?.intValue {
                p.maxMembers = min(10, max(max(2, p.members.count), n))
            }
            return true
        case "setAutoplay":
            p.autoplay = (o["enabled"] as? Bool) ?? p.autoplay
            touch(p, by: member)
        case "setHostOnlyControl":
            p.hostOnlyControl = (o["enabled"] as? Bool) ?? p.hostOnlyControl
            return true
        default:
            break
        }
        return false
    }

    private func touch(_ p: Party, by member: Member?) {
        p.seq += 1
        p.updatedAtMs = now()
        p.updatedBy = member?.id
    }

    // MARK: - Time and heartbeat

    private func now() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

    /// Drop what will never come back: half-open connections, dead sockets,
    /// and guests who have been away long enough to have given up their slot.
    private func prune(_ p: Party, _ t: Int64) {
        for client in clients {
            let limit = client.isSocket ? idleSocketMs : requestTimeoutMs
            if t - client.lastReceivedMs > limit { client.connection.cancel() }
        }
        let gone = p.members.filter { !$0.isHost && $0.client == nil && t - $0.lastSeenMs > awayMemberMs }
        guard !gone.isEmpty else { return }
        p.members.removeAll { member in gone.contains { $0 === member } }
        broadcastMembers(p)
        for member in gone { activity(p, by: member, "left", "was away too long") }
    }

    private func tick() {
        guard let p = party else { return }
        let t = now()
        prune(p, t)
        // A song that reached its end moves the party on, for everybody at once.
        if p.isPlaying, let track = p.track, let duration = track.durationMs, duration > 0,
           p.effectivePosition(t) >= duration {
            if p.queueIndex + 1 < p.queue.count {
                p.startTrack(at: p.queueIndex + 1, by: nil, now: t)
            } else {
                p.positionMs = duration
                p.anchorMs = t
                p.isPlaying = false
            }
            touch(p, by: nil)
            broadcast(p, frame("state", ["playback": playbackJSON(p)]))
            return
        }
        // The heartbeat: the same state again, every few seconds. Less often
        // while paused, when nothing moves and a phone's radio can rest.
        p.beat += 1
        if p.beat >= (p.isPlaying ? 3 : 15) {
            p.beat = 0
            broadcast(p, frame("state", ["playback": playbackJSON(p)]))
        }
    }

    // MARK: - JSON

    private func frame(_ type: String, _ fields: [String: Any]) -> String {
        var object = fields
        object["type"] = type
        object["serverMs"] = now()
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func memberJSON(_ m: Member) -> [String: Any] {
        var item: [String: Any] = [
            "memberId": m.id, "userId": m.userId, "displayName": m.displayName,
            "isHost": m.isHost, "connected": m.client != nil,
            "joinedAtMs": m.joinedAtMs, "lastSeenMs": m.lastSeenMs,
        ]
        if let avatar = m.avatarUrl { item["avatarUrl"] = avatar }
        return item
    }

    private func playbackJSON(_ p: Party) -> [String: Any] {
        let t = now()
        var item: [String: Any] = [
            "seq": p.seq, "queueSeq": p.queueSeq, "queueLength": p.queue.count,
            "queueIndex": p.queueIndex, "isPlaying": p.isPlaying,
            "positionMs": p.positionMs, "anchorMs": p.anchorMs,
            "effectivePositionMs": p.effectivePosition(t),
            "autoplayEnabled": p.autoplay, "updatedAtMs": p.updatedAtMs,
        ]
        if let track = p.track { item["track"] = track.json }
        if let by = p.updatedBy { item["updatedBy"] = by }
        if let by = p.startedBy { item["startedBy"] = by }
        if let name = p.startedByName { item["startedByName"] = name }
        return item
    }

    private func queueJSON(_ p: Party) -> [String: Any] {
        ["seq": p.queueSeq, "index": p.queueIndex, "items": p.queue.map(\.json)]
    }

    private func snapshot(_ p: Party) -> [String: Any] {
        [
            "code": p.code, "createdAtMs": p.createdAtMs, "maxMembers": p.maxMembers,
            "hostOnlyControl": p.hostOnlyControl, "members": p.members.map(memberJSON),
            "playback": playbackJSON(p), "queue": queueJSON(p), "serverMs": now(),
        ]
    }

    private func membership(_ p: Party, _ m: Member) -> [String: Any] {
        ["code": p.code, "token": m.token, "you": memberJSON(m), "party": snapshot(p), "serverMs": now()]
    }

    // MARK: - Broadcasting

    private func broadcast(_ p: Party, _ text: String) {
        for member in p.members { member.client?.sendText(text) }
    }

    private func broadcastMembers(_ p: Party, except: Client? = nil) {
        let text = frame("members", [
            "members": p.members.map(memberJSON),
            "maxMembers": p.maxMembers,
            "hostOnlyControl": p.hostOnlyControl,
        ])
        for member in p.members where member.client !== except { member.client?.sendText(text) }
    }

    private func activity(_ p: Party, by member: Member, _ action: String, _ detail: String) {
        broadcast(p, frame("activity", [
            "action": action, "by": member.displayName, "detail": detail,
            "atMs": Int64(Date().timeIntervalSince1970 * 1000),
        ]))
    }

    // MARK: - The Mac's address

    /// The first private IPv4 address on a Wi-Fi or Ethernet interface.
    static func lanAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var best: String?
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if text.hasPrefix("169.254.") { continue }
            let isPrivate = text.hasPrefix("192.168.") || text.hasPrefix("10.")
                || (text.hasPrefix("172.") && (16...31).contains(Int(text.split(separator: ".")[1]) ?? 0))
            if isPrivate { return text }
            best = best ?? text
        }
        return best
    }
}

// MARK: - Model

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
}

private final class Client: Hashable {
    let connection: NWConnection
    var buffer: [UInt8] = []
    var fragment: [UInt8] = []
    var isSocket = false
    var member: Member?
    var lastReceivedMs: Int64 = 0

    init(connection: NWConnection) { self.connection = connection }

    static func == (a: Client, b: Client) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    func sendText(_ text: String) { sendRaw(opcode: 1, payload: Array(text.utf8)) }

    func sendRaw(opcode: UInt8, payload: [UInt8]) {
        var out: [UInt8] = [0x80 | opcode]
        if payload.count < 126 {
            out.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            out += [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        } else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((payload.count >> shift) & 0xFF)) }
        }
        out += payload
        connection.send(content: Data(out), completion: .contentProcessed { _ in })
    }
}

private final class Member {
    let id: String
    let userId: String
    let deviceId: String
    var displayName: String
    let avatarUrl: String?
    let token: String
    var isHost: Bool
    let joinedAtMs: Int64
    var lastSeenMs: Int64
    var client: Client?

    init(id: String, userId: String, deviceId: String, displayName: String, avatarUrl: String?,
         token: String, isHost: Bool, joinedAtMs: Int64) {
        self.id = id
        self.userId = userId
        self.deviceId = deviceId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.token = token
        self.isHost = isHost
        self.joinedAtMs = joinedAtMs
        self.lastSeenMs = joinedAtMs
    }
}

private struct Track {
    var videoId: String
    var title: String
    var artist: String
    var thumbnailUrl: String?
    var durationMs: Int64?
    var fromAutoplay: Bool

    init?(_ d: [String: Any]?) {
        guard let d, let id = d["videoId"] as? String, !id.isEmpty else { return nil }
        videoId = id
        title = d["title"] as? String ?? ""
        artist = d["artist"] as? String ?? ""
        thumbnailUrl = d["thumbnailUrl"] as? String
        durationMs = (d["durationMs"] as? NSNumber)?.int64Value
        fromAutoplay = d["fromAutoplay"] as? Bool ?? false
    }

    var json: [String: Any] {
        var item: [String: Any] = ["videoId": videoId, "title": title, "artist": artist, "fromAutoplay": fromAutoplay]
        if let thumbnailUrl { item["thumbnailUrl"] = thumbnailUrl }
        if let durationMs { item["durationMs"] = durationMs }
        return item
    }
}

private final class Party {
    let code: String
    let createdAtMs: Int64
    var maxMembers = 5
    var hostOnlyControl = false
    var autoplay = false
    var members: [Member] = []
    var queue: [Track] = []
    var queueIndex = -1
    var queueSeq: Int64 = 0
    var seq: Int64 = 0
    var isPlaying = false
    var positionMs: Int64 = 0
    var anchorMs: Int64
    var updatedBy: String?
    var startedBy: String?
    var startedByName: String?
    var updatedAtMs: Int64
    var beat = 0

    init(code: String, now: Int64) {
        self.code = code
        createdAtMs = now
        anchorMs = now
        updatedAtMs = now
    }

    var track: Track? { queue.indices.contains(queueIndex) ? queue[queueIndex] : nil }

    func effectivePosition(_ now: Int64) -> Int64 {
        guard isPlaying else { return positionMs }
        return max(0, positionMs + (now - anchorMs))
    }

    func startTrack(at index: Int, by member: Member?, now: Int64) {
        queueIndex = index
        positionMs = 0
        anchorMs = now
        isPlaying = true
        if let member {
            startedBy = member.id
            startedByName = member.displayName
        }
    }
}
#endif
