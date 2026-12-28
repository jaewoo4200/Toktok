import Foundation
import Network
import os
import Testing

/// 127.0.0.1 에서 무엇을 물어도 같은 그림을 주고, 받은 요청을 세는 서버
final class LoopbackServer: Sendable {
    private let listener: NWListener
    private let requests = OSAllocatedUnfairLock(initialState: 0)

    var requestCount: Int { requests.withLock { $0 } }
    var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(response: Data) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "loopback-server")
        listener.newConnectionHandler = { [requests] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                guard data != nil else { return connection.cancel() }
                requests.withLock { $0 += 1 }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(response.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let isWaiting = OSAllocatedUnfairLock(initialState: true)
            listener.stateUpdateHandler = { state in
                let result: Result<Void, Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error), .waiting(let error): result = .failure(error)
                default: return
                }
                if isWaiting.withLock({ waiting in defer { waiting = false }; return waiting }) { ready.resume(with: result) }
            }
            listener.start(queue: queue)
        }
    }

    /// 늦게 온 요청까지 세도록, 확인용 요청 하나가 도착한 뒤에 센다 (그 요청은 뺀다)
    func settledRequestCount() async throws -> Int {
        _ = try await URLSession(configuration: .ephemeral).data(from: #require(URL(string: "\(address)/last")))
        return requestCount - 1
    }

    func stop() { listener.cancel() }
}
