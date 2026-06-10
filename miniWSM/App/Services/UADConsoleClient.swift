//
//  UADConsoleClient.swift
//  miniWSM
//
//  UAD Console / UA Mixer Engine 의 로컬 TCP 컨트롤 인터페이스 클라이언트.
//
//  프로토콜 (raduvarga/UA-Midi-Control 리버스 결과):
//  - 호스트: 127.0.0.1, 포트: 4710 (TCP)
//  - 메시지 형식: 텍스트, NULL byte (0x00) 종결
//  - 명령: `<method> <path> [<value>]`  e.g. `get /devices`, `set /devices/.../Mute/value true`
//  - 응답: JSON `{"path":..., "data":{"properties":..., "children":...}}` 역시 NULL 종결
//  - method: get / set / subscribe
//  - subscribe 후엔 해당 path의 값이 바뀔 때마다 push 응답 옴
//
//  주의: UA Mixer Engine 프로세스가 떠있어야 함 (UAD Console 한 번 실행하면 백그라운드 데몬이 뜨고
//        Console 종료 후에도 엔진은 살아있음).
//

import Foundation
import Network

class UADConsoleClient: ObservableObject {
    static let shared = UADConsoleClient()

    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)
    }

    // MARK: - 외부 관찰

    @Published private(set) var state: ConnectionState = .disconnected
    @Published private(set) var lastRawResponse: String?

    // MARK: - 설정

    private let host = "127.0.0.1"
    private let port: NWEndpoint.Port = 4710
    private let reconnectDelay: TimeInterval = 3.0

    // MARK: - 내부 상태 (전부 `queue` 위에서만 접근)

    private let queue = DispatchQueue(label: "uad.console.client")
    private var connection: NWConnection?
    private var isReady = false
    private var receiveBuffer = Data()
    private var shouldReconnect = false
    private var reconnectWorkItem: DispatchWorkItem?

    /// 일회성 콜백: get/set 의 응답 1회 받고 제거
    private var pendingRequests: [String: (Result<[String: Any], Error>) -> Void] = [:]
    /// 지속 콜백: subscribe 의 push 응답을 매번 호출
    private var subscriptions: [String: ([String: Any]) -> Void] = [:]

    private init() {}

    // MARK: - 연결 라이프사이클

    func connect() {
        queue.async { [weak self] in
            self?.startConnectionInternal()
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.shouldReconnect = false
            self?.reconnectWorkItem?.cancel()
            self?.tearDownConnection()
            self?.publish(state: .disconnected)
        }
    }

    private func startConnectionInternal() {
        shouldReconnect = true
        guard connection == nil else { return }

        publish(state: .connecting)
        SSCLogger.log("UAD Console TCP 연결 시도 \(host):\(port)", category: .network)

        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        connection = conn
        isReady = false

        conn.stateUpdateHandler = { [weak self] s in
            self?.queue.async { self?.handleStateChange(s) }
        }
        conn.start(queue: queue)
        startReceive()
    }

    private func tearDownConnection() {
        connection?.cancel()
        connection = nil
        isReady = false
        receiveBuffer.removeAll()
        pendingRequests.removeAll()
        // subscriptions는 유지 — 재연결 시 재구독
    }

    private func scheduleReconnect() {
        guard shouldReconnect else { return }
        tearDownConnection()
        publish(state: .connecting)

        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.startConnectionInternal()
        }
        reconnectWorkItem = work
        queue.asyncAfter(deadline: .now() + reconnectDelay, execute: work)
    }

    private func handleStateChange(_ s: NWConnection.State) {
        switch s {
        case .ready:
            isReady = true
            SSCLogger.log("UAD Console 연결됨", category: .success)
            publish(state: .connected)
            // 재연결 케이스: 기존 subscribe 다시 걸기
            for path in subscriptions.keys {
                sendRawInternal("subscribe \(path)")
            }
        case .failed(let err):
            SSCLogger.log("UAD Console 연결 실패: \(err)", category: .error)
            publish(state: .failed(err.localizedDescription))
            scheduleReconnect()
        case .cancelled:
            publish(state: .disconnected)
        case .waiting(let err):
            SSCLogger.log("UAD Console 연결 대기 (\(err.localizedDescription))", category: .warning)
        default:
            break
        }
    }

    // MARK: - 송신 API

    func get(_ path: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        queue.async { [weak self] in
            self?.pendingRequests[path] = completion
            self?.sendRawInternal("get \(path)")
        }
    }

    /// `value`는 그대로 명령 끝에 붙음 — bool은 "true"/"false", 숫자는 "0.5", 문자열은 그대로.
    func set(_ path: String, value: String, completion: ((Result<[String: Any], Error>) -> Void)? = nil) {
        queue.async { [weak self] in
            if let completion = completion {
                self?.pendingRequests[path] = completion
            }
            self?.sendRawInternal("set \(path) \(value)")
        }
    }

    func subscribe(_ path: String, handler: @escaping ([String: Any]) -> Void) {
        queue.async { [weak self] in
            self?.subscriptions[path] = handler
            self?.sendRawInternal("subscribe \(path)")
        }
    }

    /// 디버그용 원시 송신 (e.g. `"get /devices"`)
    func sendRaw(_ command: String) {
        queue.async { [weak self] in
            self?.sendRawInternal(command)
        }
    }

    private func sendRawInternal(_ command: String) {
        guard let conn = connection, isReady else {
            SSCLogger.log("UAD Console 미연결 — 명령 보류: \(command)", category: .warning)
            return
        }
        var data = command.data(using: .utf8) ?? Data()
        data.append(0)  // NULL terminator
        conn.send(content: data, completion: .contentProcessed { err in
            if let err = err {
                SSCLogger.log("UAD send 실패 (\(command)): \(err.localizedDescription)", category: .error)
            } else {
                SSCLogger.log("UAD → \(command)", category: .network, level: .debug)
            }
        })
    }

    // MARK: - 수신

    private func startReceive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.drainBuffer()
            }
            if let error = error {
                SSCLogger.log("UAD receive 에러: \(error.localizedDescription)", category: .error)
                self.scheduleReconnect()
                return
            }
            if isComplete {
                SSCLogger.log("UAD Console 연결 종료됨 (peer closed)", category: .warning)
                self.scheduleReconnect()
                return
            }
            self.startReceive()
        }
    }

    private func drainBuffer() {
        // NULL byte 단위로 메시지 분리. 한 번의 read에 N개의 메시지가 올 수 있음.
        while let nullIdx = receiveBuffer.firstIndex(of: 0) {
            let messageData = receiveBuffer.subdata(in: 0..<nullIdx)
            receiveBuffer.removeSubrange(0...nullIdx)
            handleMessage(messageData)
        }
    }

    private func handleMessage(_ data: Data) {
        guard !data.isEmpty else { return }

        let text = String(data: data, encoding: .utf8) ?? "<non-utf8 \(data.count) bytes>"
        DispatchQueue.main.async { self.lastRawResponse = text }
        SSCLogger.log("UAD ← \(text.prefix(300))", category: .network, level: .debug)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            SSCLogger.log("UAD 응답 JSON 파싱 실패", category: .warning)
            return
        }
        guard let path = json["path"] as? String else {
            SSCLogger.log("UAD 응답에 path 필드 없음", category: .warning)
            return
        }

        if let cb = pendingRequests.removeValue(forKey: path) {
            cb(.success(json))
        }
        if let sub = subscriptions[path] {
            sub(json)
        }
    }

    // MARK: - 헬퍼

    private func publish(state newState: ConnectionState) {
        DispatchQueue.main.async { self.state = newState }
    }
}
