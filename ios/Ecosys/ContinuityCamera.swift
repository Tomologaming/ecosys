import AVFoundation
import Combine
import CoreMedia
import CoreVideo
import Foundation
import UIKit
import VideoToolbox

/// Captures the iPhone camera with AVFoundation, encodes H.264 with
/// VideoToolbox and sends the Annex B access units as chunked, encrypted
/// `video.frame` envelopes over the existing Noise session. Streaming is
/// foreground-only and requires the WLAN transport, because BLE is far too
/// slow for a live video stream.
final class ContinuityCameraController: NSObject, ObservableObject {
    @Published private(set) var isStreaming = false
    @Published private(set) var isRequested = false
    @Published private(set) var statusText: String
    @Published private(set) var errorText: String?
    @Published private(set) var framesSent = 0
    @Published private(set) var framesDropped = 0

    /// Capture session shared with the SwiftUI preview layer.
    let session = AVCaptureSession()

    private let bluetooth: BluetoothManager
    private let captureQueue = DispatchQueue(label: "com.tomologaming.ecosys.camera.capture")
    private let stateLock = NSLock()
    private var compressionSession: VTCompressionSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var appActive = true
    private var isConfiguring = false
    private var sessionConfigured = false

    private struct StreamState {
        var streamId: String?
        var active = false
        var frameId = 0
        var captureIndex = 0
        var parameterSets: Data?
        var framesInFlight = 0
    }
    private var state = StreamState()

    init(bluetooth: BluetoothManager) {
        self.bluetooth = bluetooth
        self.statusText = ContinuityCameraText.text(
            german: "Kamera bereit. Die Aufnahme läuft nur, solange Ecosys aktiv ist.",
            english: "Camera ready. Capture runs only while Ecosys is active."
        )
        super.init()
    }

    private func t(_ german: String, _ english: String) -> String {
        ContinuityCameraText.text(german: german, english: english)
    }

    // MARK: - Remote and local control

    /// Called for authenticated `video.*` envelopes from the connected peer.
    func handleVideoMessage(kind: String, payload: [String: Any]) {
        switch kind {
        case "video.request":
            guard let active = ContinuityVideoChunker.requestActive(from: payload) else { return }
            if active {
                if !isRequested {
                    isRequested = true
                }
                startStreaming()
            } else {
                isRequested = false
                stopStreaming(sendStop: true)
            }
        case "video.stop":
            // The peer stopped receiving. Do not echo another stop message.
            isRequested = false
            stopStreaming(sendStop: false)
        default:
            break
        }
    }

    /// Local Start/Stop button in the Ecosys app.
    func toggleLocalStreaming() {
        if isStreaming || isConfiguring || currentStreamId() != nil {
            isRequested = false
            stopStreaming(sendStop: true)
        } else {
            isRequested = true
            startStreaming()
        }
    }

    /// Stops capture as soon as the app leaves the foreground so the Share
    /// Sheet, other apps and the lock screen are never disturbed.
    func setAppActive(_ active: Bool) {
        appActive = active
        if !active {
            isRequested = false
            stopStreaming(sendStop: true)
        } else if isRequested && !isStreaming && !isConfiguring && currentStreamId() == nil {
            startStreaming()
        }
    }

    /// The Noise session ended (disconnect, failed frame or peer switch).
    func handleSecureSessionLost() {
        isRequested = false
        stopStreaming(sendStop: false)
        errorText = t(
            "Sichere Verbindung getrennt – die Kamera wurde gestoppt.",
            "Secure connection closed – the camera stopped."
        )
        statusText = t("Kamera gestoppt.", "Camera stopped.")
    }

    /// A new authenticated session was established; an old stream cannot continue.
    func handleSecureSessionChanged() {
        guard isStreaming || isConfiguring || currentStreamId() != nil else { return }
        isRequested = false
        stopStreaming(sendStop: false)
    }

    // MARK: - Start

    private func startStreaming() {
        guard appActive else {
            statusText = t(
                "Die Kamera läuft nur in der geöffneten Ecosys-App.",
                "The camera only runs while Ecosys is open."
            )
            return
        }
        guard !isStreaming, !isConfiguring else { return }
        guard bluetooth.canSend else {
            isRequested = false
            errorText = t(
                "Verbinde zuerst ein Windows-Gerät über den sicheren Noise-Kanal.",
                "First connect a Windows device over the secure Noise channel."
            )
            statusText = t("Kein sicheres Gerät verbunden.", "No secure device connected.")
            return
        }
        guard bluetooth.isLANTransportActive else {
            isRequested = false
            errorText = t(
                "Die Continuity-Kamera braucht eine WLAN-Verbindung. Bluetooth ist für Live-Video zu langsam.",
                "The Continuity Camera needs a WLAN connection. Bluetooth is too slow for live video."
            )
            statusText = t("WLAN-Verbindung erforderlich.", "WLAN connection required.")
            return
        }
        errorText = nil

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginCapture()
        case .notDetermined:
            isConfiguring = true
            statusText = t("Kameraberechtigung wird angefragt…", "Requesting camera permission…")
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isConfiguring = false
                    if granted {
                        self.beginCapture()
                    } else {
                        self.handlePermissionDenied()
                    }
                }
            }
        default:
            handlePermissionDenied()
        }
    }

    private func handlePermissionDenied() {
        isRequested = false
        isConfiguring = false
        errorText = t(
            "Kamera-Zugriff fehlt. Erlaube Ecosys den Kamerazugriff in den iOS-Einstellungen.",
            "Camera access is missing. Allow camera access for Ecosys in iOS Settings."
        )
        statusText = t("Kamera nicht erlaubt.", "Camera not permitted.")
    }

    private func beginCapture() {
        guard appActive, bluetooth.canSend, bluetooth.isLANTransportActive else { return }
        isConfiguring = true
        let streamId = "v-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        stateLock.lock()
        state.streamId = streamId
        state.active = true
        state.frameId = 0
        state.captureIndex = 0
        state.parameterSets = nil
        state.framesInFlight = 0
        stateLock.unlock()

        captureQueue.async { [weak self] in
            guard let self else { return }
            let configured = self.configureCaptureLocked()
            DispatchQueue.main.async {
                self.isConfiguring = false
                if configured {
                    self.isStreaming = true
                    self.errorText = nil
                    self.framesSent = 0
                    self.framesDropped = 0
                    self.statusText = self.t(
                        "Kamera läuft – Livebild wird verschlüsselt per WLAN gesendet.",
                        "Camera running – live video is sent encrypted over WLAN."
                    )
                    _ = self.sendVideoEnvelope(
                        type: "video.start",
                        payload: ContinuityVideoChunker.startPayload(streamId: streamId)
                    )
                } else {
                    self.stateLock.lock()
                    self.state.active = false
                    self.state.streamId = nil
                    self.stateLock.unlock()
                    self.isStreaming = false
                    self.isRequested = false
                    self.errorText = self.t(
                        "Die Kamera konnte nicht gestartet werden.",
                        "The camera could not be started."
                    )
                    self.statusText = self.t("Kamera nicht verfügbar.", "Camera unavailable.")
                }
            }
        }
    }

    // MARK: - Stop

    private func stopStreaming(sendStop: Bool) {
        stateLock.lock()
        let streamId = state.streamId
        let wasActive = state.active || streamId != nil
        state.active = false
        state.streamId = nil
        state.parameterSets = nil
        state.framesInFlight = 0
        stateLock.unlock()

        guard wasActive || isStreaming || isConfiguring else { return }
        isStreaming = false
        isConfiguring = false
        if sendStop, let streamId {
            _ = sendVideoEnvelope(
                type: "video.stop",
                payload: ContinuityVideoChunker.stopPayload(streamId: streamId)
            )
        }
        captureQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            if let current = self.compressionSession {
                VTCompressionSessionInvalidate(current)
                self.compressionSession = nil
            }
        }
        statusText = t("Kamera gestoppt.", "Camera stopped.")
    }

    private func currentStreamId() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state.streamId
    }

    // MARK: - Capture configuration (captureQueue only)

    private func configureCaptureLocked() -> Bool {
        if !sessionConfigured {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if session.canSetSessionPreset(.hd1280x720) {
                session.sessionPreset = .hd1280x720
            }
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                ?? AVCaptureDevice.default(for: .video)
            guard let device else { return false }
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                return false
            }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            ]
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: captureQueue)
            videoOutput = output
            sessionConfigured = true
        }

        if compressionSession == nil {
            guard let created = makeCompressionSession() else { return false }
            compressionSession = created
        }
        if !session.isRunning {
            session.startRunning()
        }
        return session.isRunning
    }

    private func makeCompressionSession() -> VTCompressionSession? {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(ContinuityCameraCodec.width),
            height: Int32(ContinuityCameraCodec.height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: continuityCompressionCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { return nil }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_AverageBitRate,
            value: NSNumber(value: ContinuityCameraCodec.averageBitRate)
        )
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
            value: NSNumber(value: ContinuityCameraCodec.keyFrameInterval)
        )
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_ExpectedFrameRate,
            value: NSNumber(value: ContinuityCameraCodec.fps)
        )
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_MaxFrameDelayCount,
            value: NSNumber(value: 1)
        )
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_AllowFrameReordering,
            value: kCFBooleanFalse
        )
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: kVTProfileLevel_H264_Main_AutoLevel
        )
        VTCompressionSessionPrepareToEncodeFrames(created)
        return created
    }

    // MARK: - Encoded output (VideoToolbox callback thread)

    fileprivate func handleEncodedSample(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        var keyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? NSArray,
           let first = attachments.firstObject as? NSDictionary {
            let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            keyframe = !notSync
        }

        let freshParameterSets = ContinuityAnnexB.parameterSets(from: formatDescription)

        stateLock.lock()
        if let freshParameterSets, !freshParameterSets.isEmpty {
            state.parameterSets = freshParameterSets
        }
        let active = state.active
        let streamId = state.streamId
        let parameterSets = state.parameterSets
        let frameId = state.frameId
        if active, streamId != nil {
            state.frameId += 1
        }
        let inFlight = state.framesInFlight
        let shouldDrop = !active || streamId == nil || inFlight >= ContinuityCameraCodec.maxFramesInFlight
        if !shouldDrop {
            state.framesInFlight += 1
        }
        stateLock.unlock()

        guard !shouldDrop, let streamId else { return }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            releaseFrameSlot()
            return
        }
        let totalLength = CMBlockBufferGetDataLength(blockBuffer)
        guard totalLength > 0, totalLength <= ContinuityCameraCodec.maximumFrameBytes else {
            releaseFrameSlot()
            noteDroppedFrame()
            return
        }
        var avcc = Data(count: totalLength)
        let copyStatus = avcc.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: totalLength, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            releaseFrameSlot()
            noteDroppedFrame()
            return
        }
        let lengthSize = ContinuityAnnexB.nalLengthSize(from: formatDescription)
        guard let accessUnit = ContinuityAnnexB.accessUnit(
            avcc: avcc,
            parameterSets: parameterSets,
            keyframe: keyframe,
            nalLengthSize: lengthSize
        ) else {
            releaseFrameSlot()
            noteDroppedFrame()
            return
        }
        let chunks = ContinuityVideoChunker.chunks(for: accessUnit)
        guard !chunks.isEmpty else {
            releaseFrameSlot()
            noteDroppedFrame()
            return
        }
        let timestampMs = min(frameId * 1000 / ContinuityCameraCodec.fps, 24 * 60 * 60 * 1000 - 1)

        DispatchQueue.main.async { [weak self] in
            self?.sendFrame(
                streamId: streamId,
                frameId: frameId,
                keyframe: keyframe,
                timestampMs: timestampMs,
                chunks: chunks
            )
        }
    }

    private func releaseFrameSlot() {
        stateLock.lock()
        state.framesInFlight = max(0, state.framesInFlight - 1)
        stateLock.unlock()
    }

    private func noteDroppedFrame() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.framesDropped += 1
        }
    }

    // MARK: - Sending (main thread)

    private func sendFrame(
        streamId: String,
        frameId: Int,
        keyframe: Bool,
        timestampMs: Int,
        chunks: [ContinuityVideoChunker.Chunk]
    ) {
        defer { releaseFrameSlot() }
        stateLock.lock()
        let stillActive = state.active && state.streamId == streamId
        stateLock.unlock()
        guard stillActive, appActive, bluetooth.canSend, bluetooth.isLANTransportActive else {
            framesDropped += 1
            return
        }
        for chunk in chunks {
            let payload = ContinuityVideoChunker.framePayload(
                streamId: streamId,
                frameId: frameId,
                keyframe: keyframe,
                timestampMs: timestampMs,
                chunk: chunk
            )
            guard sendVideoEnvelope(type: "video.frame", payload: payload) else {
                framesDropped += 1
                return
            }
        }
        framesSent += 1
    }

    @discardableResult
    private func sendVideoEnvelope(type: String, payload: Data) -> Bool {
        guard bluetooth.canSend else { return false }
        do {
            let identity = try IOSNoiseIdentityStore().loadOrCreateIdentity()
            let messageID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            var envelope = try IOSNoiseMessageEncoder.videoMessage(
                localPublicKey: identity.publicKey,
                messageID: messageID,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                messageType: type,
                payloadJson: payload
            )
            defer {
                if !envelope.isEmpty {
                    envelope.resetBytes(in: 0..<envelope.count)
                }
            }
            try bluetooth.sendAuthenticatedEnvelope(envelope)
            return true
        } catch {
            if errorText == nil {
                errorText = t(
                    "Senden fehlgeschlagen: \(error.localizedDescription)",
                    "Sending failed: \(error.localizedDescription)"
                )
            }
            return false
        }
    }
}

/// VideoToolbox output callback. `refcon` is the unretained controller pointer.
private let continuityCompressionCallback: VTCompressionOutputCallback = { refcon, _, status, infoFlags, sampleBuffer in
    guard status == noErr, let refcon, let sampleBuffer else { return }
    if infoFlags.contains(.frameDropped) { return }
    let controller = Unmanaged<ContinuityCameraController>.fromOpaque(refcon).takeUnretainedValue()
    controller.handleEncodedSample(sampleBuffer)
}

// MARK: - Capture delegate (runs on captureQueue)

extension ContinuityCameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureVideoDataOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        stateLock.lock()
        let active = state.active
        let index = state.captureIndex
        if active {
            state.captureIndex += 1
        }
        stateLock.unlock()
        guard active, let compressionSession else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMTime(value: Int64(index), timescale: CMTimeScale(ContinuityCameraCodec.fps))
        let duration = CMTime(value: 1, timescale: CMTimeScale(ContinuityCameraCodec.fps))
        // Force the very first frame to be an IDR so the receiver can start at once.
        let properties: CFDictionary? = index == 0
            ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary)
            : nil
        _ = VTCompressionSessionEncodeFrame(
            compressionSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: properties,
            infoFlagsOut: nil,
            outputHandler: { [weak self] status, _ in
                if status != noErr {
                    self?.noteDroppedFrame()
                }
            }
        )
    }
}
