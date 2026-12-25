import Foundation
import Combine

struct SidecarDeviceInfo: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    var isConnected: Bool
}

@MainActor
final class SidecarManager: ObservableObject {
    static let shared = SidecarManager()

    @Published private(set) var devices: [SidecarDeviceInfo] = []
    @Published private(set) var busyDeviceID: UUID?
    @Published private(set) var busyTarget: Bool?
    @Published private(set) var errorMessage: String?
    /// The connect or disconnect it is about; nil when it is about the list itself.
    private var missed: (id: UUID, target: Bool)?

    private let client: SidecarClientProtocol
    private let operationTimeout: TimeInterval
    private var timer: Timer?
    private var timeoutTask: Task<Void, Never>?
    private var operationID: UUID?
    private var requestAccepted = false
    private var refreshInFlight = false
    private var running = false
    private var generation = 0
    /// The tab went away mid-connect: stop once that connect is confirmed or fails.
    private var stopWhenIdle = false

    init(client: SidecarClientProtocol = SidecarClient(), operationTimeout: TimeInterval = 20) {
        self.client = client
        self.operationTimeout = operationTimeout
    }

    func start() {
        stopWhenIdle = false
        guard !running else { return }
        running = true
        errorMessage = nil
        if DemoMode.isActive {
            devices = [SidecarDeviceInfo(id: UUID(uuidString: "00000000-0000-0000-0000-00000000DE11")!,
                                         name: "iPad Pro", isConnected: true)]
            return
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Stops now, or after the connect or disconnect still being confirmed.
    func stopWhenNotBusy() {
        if busyDeviceID == nil { stop() } else { stopWhenIdle = true }
    }

    func stop() {
        stopWhenIdle = false
        running = false
        generation += 1
        timer?.invalidate()
        timer = nil
        clearBusy()
    }

    func toggle(_ device: SidecarDeviceInfo) {
        guard running, busyDeviceID == nil,
              let current = devices.first(where: { $0.id == device.id }) else { return }
        if DemoMode.isActive {
            busyDeviceID = current.id
            busyTarget = !current.isConnected
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, let index = self.devices.firstIndex(where: { $0.id == current.id }) else { return }
                self.devices[index].isConnected.toggle()
                self.clearBusy()
            }
            return
        }
        let target = !current.isConnected
        let requestID = UUID()
        operationID = requestID
        requestAccepted = false
        busyDeviceID = current.id
        busyTarget = target
        errorMessage = nil

        // Independent of discovery and the private API's callback: neither may return.
        timeoutTask = Task { [weak self, operationTimeout] in
            do { try await Task.sleep(for: .seconds(operationTimeout)) } catch { return }
            guard let self, self.operationID == requestID else { return }
            self.giveUp(target
                ? L("iPad에 연결하지 못했습니다. 전원과 Wi-Fi를 확인한 뒤 다시 시도해 주세요.", "Couldn't connect to the iPad. Check its power and Wi-Fi, then try again.", "连不上 iPad。请检查电源和 Wi-Fi 后重试。")
                : L("연결 해제를 확인하지 못했습니다. 다시 시도해 주세요.", "Couldn't confirm the disconnect. Try again.", "没能确认已断开，请重试。"))
        }
        client.setConnected(target, deviceID: current.id) { [weak self] error in
            Task { @MainActor in
                guard let self, self.operationID == requestID else { return }
                if let error {
                    self.giveUp(error.localizedDescription)
                } else {
                    self.requestAccepted = true
                }
                // A nil callback means accepted, not connected. Poll the actual state.
                self.refresh()
            }
        }
    }

    private func giveUp(_ message: String) {
        missed = busyDeviceID.flatMap { id in busyTarget.map { (id, $0) } }
        errorMessage = message
        clearBusy()
    }

    private func clearBusy() {
        timeoutTask?.cancel()
        timeoutTask = nil
        operationID = nil
        requestAccepted = false
        busyDeviceID = nil
        busyTarget = nil
        if stopWhenIdle { stop() }
    }

    func refresh() {
        guard running, !refreshInFlight else { return }
        refreshInFlight = true
        let currentGeneration = generation
        client.fetchDevices { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.refreshInFlight = false
                guard self.running, self.generation == currentGeneration else { return }
                switch result {
                case .success(let devices):
                    if self.devices != devices { self.devices = devices }
                    // The list is back, or what was given up on came through after all.
                    if self.errorMessage != nil, self.busyDeviceID == nil,
                       self.missed.map({ missed in devices.contains { $0.id == missed.id && $0.isConnected } == missed.target }) ?? true {
                        self.errorMessage = nil
                    }
                    if let id = self.busyDeviceID, let target = self.busyTarget {
                        let current = devices.first { $0.id == id }
                        if self.requestAccepted && (current?.isConnected == target || (!target && current == nil)) {
                            self.clearBusy()
                        } else if target && current == nil {
                            self.giveUp(L("iPad를 더 이상 찾을 수 없습니다.", "The iPad can no longer be found.", "找不到这台 iPad 了。"))
                        }
                    }
                case .failure(let error):
                    self.devices = []
                    self.missed = nil
                    self.errorMessage = error.localizedDescription
                    self.clearBusy()
                }
            }
        }
    }
}
