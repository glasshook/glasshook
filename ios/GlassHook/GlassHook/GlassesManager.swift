import CoreMedia
import Foundation
import MWDATCamera
import MWDATCore
import os
import UIKit

/// Registration, device session and camera stream for Meta smart glasses (Ray-Ban Meta / Oakley Meta, Meta Wearables DAT 1.2.0).
@MainActor
final class GlassesManager: ObservableObject {
    @Published private(set) var registrationText = "—"
    @Published private(set) var isRegistered = false
    @Published private(set) var deviceCount = 0
    @Published private(set) var sessionText = "parado"
    @Published private(set) var streamText = "parado"
    @Published private(set) var isCameraActive = false
    @Published private(set) var isBusy = false
    @Published private(set) var previewImage: UIImage?
    @Published private(set) var lastFrameAt: Date?
    @Published private(set) var lastPhotoAt: Date?

    let sdkConfigured: Bool

    private var latestFrameJPEG: Data?
    private var latestPhotoJPEG: Data?
    private var session: DeviceSession?
    private var camera: Camera?
    private var tokens = ListenerTokenBag()
    private var observers: [Task<Void, Never>] = []
    /// Long-lived selector (Meta sample pattern): it resolves activeDevice asynchronously,
    /// so it must NOT be created inline right before createSession.
    private var deviceSelector: AutoDeviceSelector?
    private var activeDeviceID: DeviceIdentifier?
    private var latestDeviceIDs: [DeviceIdentifier] = []
    private let frameGate = FrameGate(minInterval: 0.4) // ~2.5 fps preview/JPEG encode
    /// Raw-frame tap (every DAT frame, before the preview gate). Used by GPT-Live video sharing.
    nonisolated let videoTap = VideoFrameTap()
    private let log = AppLog.shared

    init(sdkConfigured: Bool) {
        self.sdkConfigured = sdkConfigured
        guard sdkConfigured else {
            registrationText = "SDK não configurado"
            return
        }
        observeWearables()
        let selector = AutoDeviceSelector(wearables: Wearables.shared)
        deviceSelector = selector
        activeDeviceID = selector.activeDevice
        observers.append(Task { [weak self] in
            for await id in selector.activeDeviceStream() {
                guard let self else { return }
                let changed = id != self.activeDeviceID
                if changed {
                    self.log.add("👓 Dispositivo ativo: \(id == nil ? "nenhum" : "sim")")
                }
                self.activeDeviceID = id
                if changed { self.onActiveDeviceChanged?(id != nil) }
            }
        })
    }

    /// Picks a selector that already knows its device: the stored AutoDeviceSelector when it has an
    /// active device, otherwise SpecificDeviceSelector for the first known device. Waits up to ~2 s.
    private func resolveDeviceSelector() async -> (any DeviceSelector)? {
        let deadline = ContinuousClock.now + .seconds(2)
        while true {
            if let selector = deviceSelector, let active = selector.activeDevice ?? activeDeviceID {
                activeDeviceID = active
                return selector
            }
            let known = latestDeviceIDs.isEmpty ? Wearables.shared.devices : latestDeviceIDs
            if ContinuousClock.now >= deadline {
                if let first = known.first {
                    log.add("📷 AutoDeviceSelector sem dispositivo ativo; usando SpecificDeviceSelector")
                    return SpecificDeviceSelector(device: first)
                }
                return deviceSelector
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Returns a glasses image, starting the camera on demand if none is available yet.
    func ensureCameraFrame(timeout: Duration = .seconds(12)) async -> Data? {
        if let jpeg = currentJPEG() { return jpeg }
        log.add("📷 Nenhum quadro disponível; iniciando a câmera sob demanda…")
        // If a manual start is in progress, just wait for its frames.
        if !isBusy, camera == nil {
            await startCamera()
        }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let jpeg = currentJPEG() { return jpeg }
            // Start failed/finished without a stream: stop waiting.
            if !isBusy, camera == nil, session == nil { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return currentJPEG()
    }

    deinit {
        observers.forEach { $0.cancel() }
    }

    // MARK: Status

    /// True when the DAT device selector reports an active glasses device (read-only).
    var hasActiveDevice: Bool { activeDeviceID != nil }

    /// Called on the main actor when the active glasses device appears (true) or goes away (false).
    /// Used by GPT-Live to retry the camera when the glasses wake up after a failed start.
    var onActiveDeviceChanged: ((Bool) -> Void)?

    /// Called on the DAT callback thread for every camera frame (independent of the ~2.5 fps
    /// preview gate). Keep the handler cheap; it must not block. Set to nil to stop receiving.
    nonisolated var onVideoSampleBuffer: (@Sendable (CMSampleBuffer) -> Void)? {
        get { videoTap.handler }
        set { videoTap.handler = newValue }
    }

    /// Best image for vision: a photo taken in the last 15 s, else the latest stream frame, else any photo.
    func currentJPEG() -> Data? {
        if let photo = latestPhotoJPEG, let at = lastPhotoAt, Date().timeIntervalSince(at) < 15 {
            return photo
        }
        return latestFrameJPEG ?? latestPhotoJPEG
    }

    private func observeWearables() {
        let wearables = Wearables.shared
        apply(registration: wearables.registrationState)
        observers.append(Task { [weak self] in
            for await state in wearables.registrationStateStream() {
                guard let self else { return }
                self.apply(registration: state)
            }
        })
        observers.append(Task { [weak self] in
            for await devices in wearables.devicesStream() {
                guard let self else { return }
                if devices.count != self.deviceCount {
                    self.log.add("👓 Dispositivos disponíveis: \(devices.count)")
                }
                self.deviceCount = devices.count
                self.latestDeviceIDs = devices
            }
        })
    }

    private func apply(registration state: RegistrationState) {
        let wasRegistered = isRegistered
        isRegistered = state == .registered
        registrationText = switch state {
        case .unavailable: "indisponível (Meta AI?)"
        case .available: "não registrado"
        case .registering: "registrando…"
        case .registered: "registrado"
        @unknown default: state.description
        }
        if wasRegistered != isRegistered {
            log.add("👓 Registro: \(registrationText)")
        }
    }

    // MARK: URL callback from Meta AI

    func handleOpenURL(_ url: URL) {
        guard sdkConfigured,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.contains(where: { $0.name == "metaWearablesAction" })
        else { return }
        Task {
            do {
                let handled = try await Wearables.shared.handleUrl(url)
                log.add("👓 Retorno do Meta AI \(handled ? "processado" : "ignorado")")
            } catch {
                log.add("⚠️ handleUrl falhou: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Registration

    func pairOrConnect() async {
        guard sdkConfigured else { log.add("⚠️ SDK Meta Wearables não configurado"); return }
        if isRegistered {
            log.add("👓 Já registrado. Dispositivos: \(deviceCount). Use “Iniciar câmera”.")
            return
        }
        log.add("👓 Abrindo o Meta AI para autorizar este app…")
        do {
            try await Wearables.shared.startRegistration()
        } catch {
            log.add("⚠️ Registro falhou: \(error.localizedDescription)")
        }
    }

    func unregister() async {
        guard sdkConfigured else { return }
        await stopCamera()
        do {
            try await Wearables.shared.startUnregistration()
            log.add("👓 Desregistro solicitado")
        } catch {
            log.add("⚠️ Desregistro falhou: \(error.localizedDescription)")
        }
    }

    // MARK: Camera

    func startCamera(resolution: StreamingResolution = .high, frameRate: UInt = 15) async {
        guard sdkConfigured else { log.add("⚠️ SDK Meta Wearables não configurado"); return }
        guard camera == nil, !isBusy else { return }
        guard isRegistered else { log.add("⚠️ Registre os óculos primeiro (Parear / Conectar)"); return }
        isBusy = true
        defer { isBusy = false }

        let wearables = Wearables.shared
        do {
            var permission = try await wearables.checkPermissionStatus(.camera)
            if permission != .granted {
                log.add("👓 Pedindo permissão de câmera no Meta AI…")
                permission = try await wearables.requestPermission(.camera)
            }
            guard permission == .granted else {
                log.add("⚠️ Permissão de câmera negada")
                return
            }
        } catch {
            log.add("⚠️ Permissão de câmera: \(error.localizedDescription)")
            return
        }

        let session: DeviceSession
        do {
            guard let selector = await resolveDeviceSelector() else {
                log.add("⚠️ createSession: seletor de dispositivo indisponível")
                return
            }
            session = try wearables.createSession(deviceSelector: selector)
        } catch {
            log.add("⚠️ createSession: \(error.localizedDescription)")
            return
        }
        self.session = session

        session.statePublisher.listen { [weak self] state in
            Task { @MainActor in self?.sessionText = state.description }
        }.store(in: tokens)
        session.errorPublisher.listen { [weak self] error in
            Task { @MainActor in self?.log.add("⚠️ Sessão: \(error.localizedDescription)") }
        }.store(in: tokens)

        let states = session.stateStream()
        do {
            try session.start()
        } catch {
            log.add("⚠️ session.start: \(error.localizedDescription)")
            await teardown()
            return
        }
        let started = session.state == .started
            ? true
            : await Self.wait(for: .started, in: states, timeout: .seconds(25))
        guard started else {
            log.add("⚠️ Sessão não iniciou (óculos ligados, no rosto e conectados?)")
            await teardown()
            return
        }

        let camera: Camera?
        do {
            camera = try session.addCamera(
                config: StreamConfiguration(videoCodec: .raw, resolution: resolution, frameRate: frameRate)
            )
        } catch {
            log.add("⚠️ addCamera: \(error.localizedDescription)")
            await teardown()
            return
        }
        guard let camera else {
            log.add("⚠️ Câmera indisponível neste dispositivo")
            await teardown()
            return
        }
        self.camera = camera
        let stream = camera.stream
        let gate = frameGate
        let tap = videoTap

        stream.statePublisher.listen { [weak self] state in
            Task { @MainActor in self?.streamText = Self.describe(state) }
        }.store(in: tokens)
        stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor in self?.log.add("⚠️ Stream: \(error.localizedDescription)") }
        }.store(in: tokens)
        // Logs the real size of the first frame once per stream start (shows SDK downgrades).
        let firstFrameSeen = OSAllocatedUnfairLock(initialState: false)
        stream.videoFramePublisher.listen { [weak self] frame in
            tap.deliver(frame.sampleBuffer)
            if !firstFrameSeen.withLock({ seen in defer { seen = true }; return seen }) {
                let desc = Self.describeFrame(frame.sampleBuffer)
                Task { @MainActor in self?.log.add("📷 Primeiro quadro recebido: \(desc)") }
            }
            guard gate.shouldProcess(), let image = frame.makeUIImage() else { return }
            let jpeg = image.jpegData(compressionQuality: 0.7)
            Task { @MainActor in self?.didReceiveFrame(image, jpeg: jpeg) }
        }.store(in: tokens)
        stream.photoDataPublisher.listen { [weak self] photo in
            let data = photo.data
            let isJPEG = photo.format == .jpeg
            Task { @MainActor in self?.didCapturePhoto(data, isJPEG: isJPEG) }
        }.store(in: tokens)

        stream.start()
        isCameraActive = true
        log.add("📷 Câmera iniciada (\(Self.describe(resolution)), \(frameRate) fps)")
    }

    func capturePhoto() {
        guard let stream = camera?.stream else {
            log.add("⚠️ Inicie a câmera antes de tirar foto")
            return
        }
        let accepted = stream.capturePhoto(format: .jpeg)
        log.add(accepted ? "📸 Foto solicitada…" : "⚠️ Óculos recusaram a captura agora")
    }

    func stopCamera() async {
        guard camera != nil || session != nil else { return }
        await teardown()
        log.add("📷 Câmera parada")
    }

    private func teardown() async {
        let bag = tokens
        tokens = ListenerTokenBag()
        await bag.cancelAll()
        camera?.stop()
        session?.stop()
        camera = nil
        session = nil
        isCameraActive = false
        streamText = "parado"
        sessionText = "parado"
    }

    private func didReceiveFrame(_ image: UIImage, jpeg: Data?) {
        previewImage = image
        lastFrameAt = Date()
        if let jpeg { latestFrameJPEG = jpeg }
    }

    private func didCapturePhoto(_ data: Data, isJPEG: Bool) {
        let jpeg: Data? = isJPEG ? data : UIImage(data: data)?.jpegData(compressionQuality: 0.85)
        guard let jpeg else {
            log.add("⚠️ Foto recebida em formato não suportado")
            return
        }
        latestPhotoJPEG = jpeg
        lastPhotoAt = Date()
        if let image = UIImage(data: jpeg) { previewImage = image }
        log.add("📸 Foto recebida (\(jpeg.count / 1024) KB)")
    }

    // MARK: Helpers

    nonisolated private static func wait(
        for target: DeviceSessionState, in stream: AsyncStream<DeviceSessionState>, timeout: Duration
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await state in stream {
                    if state == target { return true }
                    if state == .stopped { return false }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    nonisolated private static func describe(_ state: StreamState) -> String {
        switch state {
        case .stopping: "parando"
        case .stopped: "parado"
        case .waitingForDevice: "aguardando óculos"
        case .starting: "iniciando"
        case .streaming: "transmitindo"
        case .paused: "pausado"
        }
    }

    nonisolated private static func describe(_ resolution: StreamingResolution) -> String {
        let size = resolution.videoFrameSize
        return "\(size.width)x\(size.height)"
    }

    /// "<w>x<h> <fourcc>" of a camera sample buffer's pixel buffer.
    nonisolated private static func describeFrame(_ sampleBuffer: CMSampleBuffer) -> String {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return "sem pixel buffer" }
        let w = CVPixelBufferGetWidth(image)
        let h = CVPixelBufferGetHeight(image)
        let f = CVPixelBufferGetPixelFormatType(image)
        let bytes = [UInt8((f >> 24) & 0xFF), UInt8((f >> 16) & 0xFF), UInt8((f >> 8) & 0xFF), UInt8(f & 0xFF)]
        let printable = bytes.allSatisfy { $0 >= 32 && $0 < 127 }
        let fourcc = printable ? String(decoding: bytes, as: UTF8.self) : String(f)
        return "\(w)x\(h) \(fourcc)"
    }
}

/// Thread-safe holder for an optional raw-frame handler, invoked from the SDK's frame callback.
final class VideoFrameTap: Sendable {
    private let state = OSAllocatedUnfairLock<(@Sendable (CMSampleBuffer) -> Void)?>(initialState: nil)

    var handler: (@Sendable (CMSampleBuffer) -> Void)? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    func deliver(_ buffer: CMSampleBuffer) {
        guard let handler = state.withLock({ $0 }) else { return }
        handler(buffer)
    }
}

/// Thread-safe throttle for the SDK's frame callback.
final class FrameGate: Sendable {
    private let last = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval) {
        self.minInterval = minInterval
    }

    func shouldProcess() -> Bool {
        last.withLock { last in
            let now = Date()
            guard now.timeIntervalSince(last) >= minInterval else { return false }
            last = now
            return true
        }
    }
}
