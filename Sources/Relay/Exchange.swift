import Foundation
import Network

/// Where requests for the service go. A relay built for the tests can be
/// pointed at a plain listener on loopback; the one that ships has no such
/// case, so it never speaks to anything but the real service, over TLS.
enum Upstream {
    case service
    #if TESTING
    case loopback(UInt16)
    #endif

    func connect() async throws -> Wire {
        let connection: NWConnection
        switch self {
        case .service:
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            // A Mac that slept mid-answer hears nothing more, and a wait
            // that never ends keeps a relay from ever stepping aside.
            let tcp = NWProtocolTCP.Options()
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 60
            tcp.keepaliveInterval = 15
            tcp.keepaliveCount = 4
            connection = NWConnection(host: NWEndpoint.Host(UsagePool.host), port: 443,
                                      using: NWParameters(tls: tls, tcp: tcp))
        #if TESTING
        case .loopback(let port):
            connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!,
                                      using: .tcp)
        #endif
        }
        let wire = Wire(connection, label: "relay.upstream")
        try await wire.open(timeout: 20)
        return wire
    }
}

/// One TLS connection from Claude Code, and every request that comes down it.
///
/// A model request is read whole before anything is sent, because it may have
/// to go out more than once; anything else goes as it arrives. The answer is
/// never held: once an attempt is the one being delivered, its bytes go back
/// as they arrive, which is what keeps a streamed reply streaming.
final class Exchange {
    static let headLimit = 64 * 1024
    /// Far beyond any request with a long history and a few images in it; past
    /// this a body is something other than a conversation.
    static let bodyLimit = 256 * 1024 * 1024
    /// The most the service takes in one model request: a byte more is refused
    /// on the declared length alone, before any of the body is read.
    static let serviceLimit = 128 * 1024 * 1024
    static let nobodyLeft = "None of the accounts under Shared usage in Claude Graft can answer right now, "
        + "and Use own account is off there."

    private let client: Wire
    private let state: PoolState
    private let upstream: Upstream
    /// The relay's port, on a connection from Pi, whose requests come as plain
    /// HTTP addressed through `PiDoor`; nil on one taken out of a tunnel.
    private let door: UInt16?
    private var connection: Wire?
    /// The error type of the last refusal read and found not to be a missing
    /// thread, for the diagnostics line that follows it.
    private var refusal: String?

    init(client: Wire, state: PoolState, upstream: Upstream, door: UInt16? = nil) {
        self.client = client
        self.state = state
        self.upstream = upstream
        self.door = door
    }

    func run() async {
        do {
            try await client.open(timeout: 20)
        } catch {
            client.close()
            return
        }
        await serve(from: nil)
    }

    /// For a connection already open whose first request has been read, as
    /// Pi's has by the time the relay knows where it goes.
    func serve(from first: (head: HTTPHead, raw: Data)?) async {
        var given = first
        do {
            while try await serveOne(given) { given = nil }
        } catch {}
        connection?.close()
        client.close()
    }

    /// False when the connection should close after this request.
    private func serveOne(_ given: (head: HTTPHead, raw: Data)?) async throws -> Bool {
        let read: (head: HTTPHead, raw: Data)?
        if let given { read = given } else { read = try await client.readHead(limit: Self.headLimit) }
        guard var (head, raw) = read else { return false }
        var session = head.value("x-claude-code-session-id")
        if let port = door {
            guard let (id, target) = PiDoor.open(target: head.target, host: head.value("host"), port: port) else {
                try? await client.send(HTTPMessage.failure(404, "Not Found", "The relay takes Pi's requests at /pi/ alone."))
                return false
            }
            head = PiDoor.addressed(head, to: target)
            raw = head.data
            session = id
        }
        guard head.line.count == 3, head.method != "CONNECT", let framing = head.requestBody else {
            try? await client.send(HTTPMessage.failure(400, "Bad Request", "The relay could not read that request."))
            return false
        }
        await state.began()
        defer { Task { await self.state.ended() } }

        if head.tokens("expect").contains("100-continue") {
            try await client.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        var own: String?
        if let bearer = PoolRequest.bearer(in: head.pairs) {
            own = await state.member(for: bearer, atPiDoor: door != nil)
        }
        // Only a model request from a Claude the pool knows can change
        // accounts, so only that one is ever taken apart. Remote Control's own
        // session, artifacts, a socket the connection is upgraded into: all of
        // it belongs to the account that sent it, and rebuilding a request
        // drops `Upgrade` as a hop's field, which is all it takes to stop a
        // socket opening.
        guard PoolRequest.isInference(method: head.method, target: head.target), let own,
              !head.asksToUpgrade else {
            return try await passThrough(head, raw: raw, framing: framing)
        }
        let body: Data
        do {
            body = try await client.readBody(framing, limit: Self.bodyLimit)
        } catch RelayError.tooLarge {
            try? await client.send(HTTPMessage.failure(413, "Payload Too Large", "That request is too large for the relay."))
            return false
        }
        if body.count > Self.serviceLimit { return await refuseOversized(body.count) }

        let routing = PoolRequest.routing(body, contentEncoding: head.value("content-encoding"), atPiDoor: door != nil)
        let continuing = routing.continuesThread
        let begins = routing.startsConversation
        let model = routing.model
        let family = PoolRequest.family(of: model)
        if door == nil, let session, !begins, await state.wantsLaunchers(of: session) {
            let started = PoolLineage.launchers(of: session)
            if let beside = started.first {
                await state.learn(launchers: started, of: session)
                Diagnostics.note("relay side chat", ["session": String(session.prefix(8)),
                                                     "beside": String(beside.prefix(8))])
            }
        }
        let attempts = await state.plan(own: own, session: session, pinned: routing.mustStayWithSender,
                                        bound: continuing || routing.carriesBoundReasoning,
                                        family: family, begins: begins)
        let purpose = door == nil ? PoolCompaction.purpose(head.value("x-claude-code-request-class")) : .other
        var summary: (body: Data, model: String)?
        if purpose == .summary, let session, let model = await state.summaryModel(for: session) {
            summary = PoolCompaction.summaryRequest(body, by: model).map { ($0, model) }
        }

        var passed: [PoolPass] = []
        var index = 0
        var again = true
        // Set once an account was passed over for something that says
        // nothing of its room, so the answer found elsewhere moves nothing.
        var detour = false
        while index < attempts.count {
            let attempt = attempts[index]
            let last = index == attempts.count - 1
            let borrowed = attempt.token != nil
            // A continued thread carries its newest turn alone. The account it
            // moves to asks for the rest, and that request is the one to judge.
            if purpose == .turn, !begins, !continuing, !detour, !routing.mustStayWithSender, let session, let member = attempt.member,
               passed.allSatisfy({ $0.reason == .full || $0.reason == .login }),
               await state.moves(session, from: own, to: member, family: family) {
                let length = PoolCompaction.length(of: body)
                if length >= PoolCompaction.worthwhile, PoolCompaction.isOn() {
                    await state.askedToCompact(session)
                    Diagnostics.note("relay asked to compact", ["session": String(session.prefix(8)),
                                                                "to": member, "tokens": length])
                    try? await client.send(HTTPMessage.failure(400, "Bad Request", PoolCompaction.refusal,
                                                               type: "invalid_request_error"))
                    return false
                }
            }
            // A lent account's refusal is read to tell what it refuses, and a
            // compressed one cannot be.
            let request = HTTPMessage.request(head, body: summary?.body ?? body,
                                              authorization: attempt.token.map { "Bearer \($0)" },
                                              plainAnswer: borrowed)
            let answer: (head: HTTPHead, raw: Data)
            do {
                answer = try await send(request)
            } catch {
                connection?.close()
                connection = nil
                // Every account is the same host, so a connection that
                // failed is tried once more before another account is.
                if again {
                    again = false
                    continue
                }
                detour = true
                if last {
                    Diagnostics.note("relay unreachable", ["error": error.localizedDescription, "bytes": body.count])
                    try? await client.send(HTTPMessage.failure(
                        502, "Bad Gateway", "The relay could not reach \(UsagePool.host): \(error.localizedDescription)"))
                    return false
                }
                if let member = attempt.member { passed.append(PoolPass(id: member, reason: .unreachable)) }
                index += 1
                continue
            }

            let status = answer.head.status ?? 502
            if let member = attempt.member {
                await state.observe(member, answer.head.pairs)
                var outcome = PoolPolicy.outcome(status: status, headers: answer.head.pairs,
                                                 borrowed: borrowed, now: Date())
                if let writer = summary?.model {
                    Diagnostics.note("relay summary", ["member": member, "model": writer, "status": status])
                    var isOut = borrowed && status == 401
                    if case .exhausted = outcome {
                        isOut = answer.head.value("anthropic-ratelimit-unified-status") == "rejected"
                    }
                    // Whatever the cheaper model was refused for, the
                    // conversation's own may still write it here.
                    if status >= 400, !isOut {
                        summary = nil
                        connection?.close()
                        connection = nil
                        continue
                    }
                }
                // Only the body tells a plan without the model from a busy service.
                var credits = false
                if status == 429, borrowed, !last, let said = try? await refusalBody(answer, method: head.method) {
                    credits = PoolRequest.wantsCredits(said)
                }
                if credits {
                    outcome = .refusedForAccount
                    refusal = "credits_required"
                }
                if outcome == .refusedForAccount, status == 404, continuing, !last,
                   let missing = try? await threadMissing(answer, method: head.method) {
                    // The thread is stored on the account the conversation
                    // left, and sending the request there would undo the move.
                    // Claude Code answers this by sending everything as a new
                    // thread, which this account can take.
                    Diagnostics.note("relay thread restarted", ["member": member])
                    await state.served(by: member, from: own, session: session, status: status,
                                       passedOver: passed, model: model, threaded: true,
                                       starts: begins,
                                       prompted: routing.startsTurn)
                    return try await deliver(answer, body: missing, method: head.method, keepAlive: head.keepsAlive)
                }
                if case .modelExhausted = outcome, last { await state.apply(outcome, to: member, family: family) }
                // Claude Code meets either with "Please run /login", which
                // would sign in again an account that was never asked.
                let misleads = borrowed && (status == 401 || status == 403)
                if outcome != .deliver, !last || misleads {
                    // A thread it does not hold, or a request it cannot
                    // read, says nothing of whether its plan has the model.
                    let lacking = outcome == .refusedForAccount && !credits && (continuing || status == 400)
                    await state.apply(outcome, to: member, family: lacking ? nil : family, token: attempt.token)
                    // A 429 that names no limit is the service being busy.
                    if status == 429, !credits, answer.head.value("anthropic-ratelimit-unified-status") != "rejected" {
                        detour = true
                    }
                    // Its answer is a few hundred bytes nobody will read, and
                    // dropping the connection is cheaper than draining it.
                    connection?.close()
                    connection = nil
                    switch outcome {
                    case .exhausted, .modelExhausted:
                        passed.append(PoolPass(id: member, reason: .full))
                        index += 1
                    case .loginRefused:
                        passed.append(PoolPass(id: member, reason: .login))
                        index += 1
                    default:
                        // What one plan lacks the next may lack too; the
                        // account Claude chose the request for is the one sure
                        // to take it. That is the sender's next attempt, and
                        // not merely the last one, which is a lender whenever
                        // the sender ranked ahead. A sender with no room is
                        // sure of nothing, and one turned off is not asked, so
                        // then the next lender is.
                        passed.append(PoolPass(id: member, reason: .refused))
                        if let home = attempts[(index + 1)...].firstIndex(where: { $0.token == nil }),
                           !attempts[home].lastResort,
                           !passed.contains(where: { $0.id == own && $0.reason == .full }) {
                            index = home
                        } else {
                            index += 1
                        }
                    }
                    var noted: [String: Any] = ["member": member, "status": status,
                                                "reason": passed.last!.reason.rawValue]
                    if continuing { noted["thread"] = "continue" }
                    if let refusal { noted["error"] = refusal }
                    refusal = nil
                    Diagnostics.note("relay passed over", noted)
                    continue
                }
                await state.served(by: member, from: own, session: session, status: status,
                                   passedOver: passed, model: summary?.model ?? model,
                                   threaded: routing.carriesThread,
                                   starts: begins,
                                   prompted: routing.startsTurn, moves: !detour, turn: purpose == .turn)
            }
            return try await deliver(answer, method: head.method, keepAlive: head.keepsAlive)
        }
        // Only with the sender's own account turned off. A 400 is the refusal
        // Claude Code shows as it is written and does not send again.
        Diagnostics.note("relay nobody left", ["from": own, "passedOver": passed.map(\.id)])
        try? await client.send(HTTPMessage.failure(400, "Bad Request", Self.nobodyLeft, type: "invalid_request_error"))
        return false
    }

    /// A request that leaves under its sender's login whatever happens goes as
    /// it arrived. One with a stated length is read first, so a connection kept
    /// from the last request can be tried and, if the service had dropped it,
    /// tried again. A chunked body may still be coming when its answer starts —
    /// a stream that ends only when its sender does, waiting on what comes back
    /// — and an upgraded connection carries no more HTTP at all, so neither is
    /// held: each gets a connection of its own and its body is forwarded
    /// alongside the answer.
    private func passThrough(_ head: HTTPHead, raw: Data, framing: HTTPBody) async throws -> Bool {
        let upgrade = head.asksToUpgrade
        let answer: (head: HTTPHead, raw: Data)
        var upload: Task<Void, Error>?
        if !upgrade, framing != .chunked {
            let body: Data
            do {
                body = try await client.readBody(framing, limit: Self.bodyLimit)
            } catch RelayError.tooLarge {
                try? await client.send(HTTPMessage.failure(413, "Payload Too Large", "That request is too large for the relay."))
                return false
            }
            if body.count > Self.serviceLimit, PoolRequest.isInference(method: head.method, target: head.target) {
                return await refuseOversized(body.count)
            }
            do {
                answer = try await send(raw + body)
            } catch {
                connection?.close()
                connection = nil
                try? await client.send(HTTPMessage.failure(
                    502, "Bad Gateway", "The relay could not reach \(UsagePool.host): \(error.localizedDescription)"))
                return false
            }
        } else {
            connection?.close()
            connection = nil
            let fresh: Wire
            do {
                fresh = try await upstream.connect()
            } catch {
                try? await client.send(HTTPMessage.failure(
                    502, "Bad Gateway", "The relay could not reach \(UsagePool.host): \(error.localizedDescription)"))
                return false
            }
            connection = fresh
            try await fresh.send(raw)
            upload = Task { try await self.forward(framing, to: fresh) }
            guard let first = try await finalHead(fresh) else { throw RelayError.closed }
            answer = first
        }

        if upgrade, answer.head.status == 101, let up = connection {
            try await upload?.value
            try await client.send(answer.raw)
            connection = nil
            await splice(client, up)
            return false
        }
        let more = try await deliver(answer, method: head.method, keepAlive: head.keepsAlive)
        try await upload?.value
        return more
    }

    /// The service's own answer, given here because after giving it the service
    /// hangs up on the body still arriving, which reaches the relay as a reset.
    private func refuseOversized(_ bytes: Int) async -> Bool {
        Diagnostics.note("relay refused oversized", ["bytes": bytes])
        try? await client.send(HTTPMessage.failure(413, "Payload Too Large", "Request exceeds the maximum size",
                                                   type: "request_too_large"))
        return false
    }

    /// The rest of a request's body, as it comes, to the connection its head
    /// went down.
    private func forward(_ framing: HTTPBody, to up: Wire) async throws {
        switch framing {
        case .none, .untilClose:
            return
        case .length(let total):
            var remaining = total
            while remaining > 0 {
                if client.buffer.isEmpty { guard try await client.fill() else { throw RelayError.truncated } }
                let piece = client.take(min(remaining, client.buffer.count))
                remaining -= piece.count
                try await up.send(piece)
            }
        case .chunked:
            var framing = ChunkedFraming()
            var nothing: Data?
            while true {
                if !client.buffer.isEmpty {
                    let taken = try framing.consume(client.buffer, collecting: &nothing)
                    try await up.send(client.take(taken))
                }
                if framing.isDone { return }
                guard try await client.fill() else { throw RelayError.truncated }
            }
        }
    }

    /// A connection kept from the last request may have been closed by the
    /// far end while it sat idle, which shows up as a dead connection before a
    /// byte of answer. That one is tried again on a fresh connection; anything
    /// that failed after an answer had started is not.
    private func send(_ request: Data) async throws -> (head: HTTPHead, raw: Data) {
        if let reused = connection {
            let before = reused.received
            do {
                try await reused.send(request)
                if let answer = try await finalHead(reused) { return answer }
            } catch where reused.received == before {
            }
            guard reused.received == before else { throw RelayError.truncated }
            reused.close()
            connection = nil
        }
        let fresh = try await upstream.connect()
        connection = fresh
        try await fresh.send(request)
        guard let answer = try await finalHead(fresh) else { throw RelayError.closed }
        return answer
    }

    /// Skips interim answers. The relay has already said `100 Continue` to
    /// Claude Code itself, and never asks the service for one.
    private func finalHead(_ wire: Wire) async throws -> (head: HTTPHead, raw: Data)? {
        while true {
            guard let answer = try await wire.readHead(limit: Self.headLimit) else { return nil }
            if let status = answer.head.status, (100..<200).contains(status), status != 101 { continue }
            return answer
        }
    }

    /// The body of a refusal, where it can be read: an error is a few hundred
    /// bytes, and which error it is decides whether it goes back or on.
    private func refusalBody(_ answer: (head: HTTPHead, raw: Data), method: String) async throws -> Data? {
        guard let up = connection else { return nil }
        let framing = answer.head.responseBody(to: method)
        guard framing != .untilClose else { return nil }
        if let encoding = answer.head.value("content-encoding"), !encoding.isEmpty,
           encoding.lowercased() != "identity" { return nil }
        return try await up.readBody(framing, limit: 64 * 1024)
    }

    /// The body of a refusal, when it is the service saying it holds no such
    /// thread.
    private func threadMissing(_ answer: (head: HTTPHead, raw: Data), method: String) async throws -> Data? {
        guard let body = try await refusalBody(answer, method: method) else { return nil }
        if body.range(of: PoolRequest.threadMissing) != nil { return body }
        // The last live run could only guess why a moved thread was refused;
        // the service's own error type settles it next time.
        let error = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        refusal = ((error?["error"] as? [String: Any])?["type"] as? String) ?? "unreadable"
        return nil
    }

    /// An answer whose body was read to decide on it. A chunked one goes back
    /// as a single chunk, which is the same body however it was cut.
    private func deliver(_ answer: (head: HTTPHead, raw: Data), body: Data, method: String,
                         keepAlive: Bool) async throws -> Bool {
        try await client.send(answer.raw)
        if answer.head.responseBody(to: method) == .chunked {
            if !body.isEmpty {
                try await client.send(Data(String(body.count, radix: 16).utf8) + Data("\r\n".utf8)
                                      + body + Data("\r\n".utf8))
            }
            try await client.send(Data("0\r\n\r\n".utf8))
        } else {
            try await client.send(body)
        }
        if !answer.head.keepsAlive || connection?.buffer.isEmpty == false {
            connection?.close()
            connection = nil
        }
        return keepAlive && answer.head.keepsAlive
    }

    private func deliver(_ answer: (head: HTTPHead, raw: Data), method: String, keepAlive: Bool) async throws -> Bool {
        guard let up = connection else { return false }
        try await client.send(answer.raw)
        switch answer.head.responseBody(to: method) {
        case .none:
            break
        case .length(let total):
            var remaining = total
            while remaining > 0 {
                if up.buffer.isEmpty { guard try await up.fill() else { throw RelayError.truncated } }
                let piece = up.take(min(remaining, up.buffer.count))
                remaining -= piece.count
                try await client.send(piece)
            }
        case .chunked:
            var framing = ChunkedFraming()
            var nothing: Data?
            while true {
                if !up.buffer.isEmpty {
                    let taken = try framing.consume(up.buffer, collecting: &nothing)
                    try await client.send(up.take(taken))
                }
                if framing.isDone { break }
                guard try await up.fill() else { throw RelayError.truncated }
            }
        case .untilClose:
            try await client.send(up.takeAll())
            while try await up.fill() { try await client.send(up.takeAll()) }
            up.close()
            connection = nil
            return false
        }
        if !answer.head.keepsAlive || !up.buffer.isEmpty {
            up.close()
            connection = nil
        }
        // A `Connection: close` from the service went back to Claude Code with
        // the rest of the head, so it is closing its end too.
        return keepAlive && answer.head.keepsAlive
    }
}
