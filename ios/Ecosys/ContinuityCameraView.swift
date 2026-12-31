import AVFoundation
import SwiftUI
import UIKit

/// Continuity Camera card: local camera preview, Start/Stop and status. The
/// stream itself is sent only over the authenticated Noise session (WLAN).
struct ContinuityCameraView: View {
    @ObservedObject var camera: ContinuityCameraController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func t(_ german: String, _ english: String) -> String {
        ContinuityCameraText.text(german: german, english: english)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel(t("CONTINUITY-KAMERA", "CONTINUITY CAMERA"))

            VStack(alignment: .leading, spacing: 12) {
                CameraPreviewView(session: camera.session)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: EcosysTheme.innerCorner, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: EcosysTheme.innerCorner, style: .continuous)
                            .strokeBorder(EcosysTheme.line, lineWidth: 1)
                    }
                    .overlay(alignment: .topLeading) {
                        if camera.isStreaming {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(EcosysTheme.success)
                                    .frame(width: 8, height: 8)
                                Text(t("LIVE", "LIVE"))
                                    .font(EcosysFont.captionStrong)
                                    .foregroundStyle(EcosysTheme.ink)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(10)
                        }
                    }
                    .accessibilityLabel(t("Kameravorschau", "Camera preview"))

                HStack(alignment: .top, spacing: 10) {
                    EcosysIconTile(
                        symbol: camera.isStreaming ? "video.fill" : "video.slash.fill",
                        tone: camera.isStreaming ? .success : .neutral,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(camera.statusText)
                            .font(EcosysFont.footnoteMedium)
                            .foregroundStyle(EcosysTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if camera.isStreaming || camera.framesSent > 0 {
                            Text(t(
                                "\(camera.framesSent) Bilder gesendet · \(camera.framesDropped) verworfen",
                                "\(camera.framesSent) frames sent · \(camera.framesDropped) dropped"
                            ))
                            .font(EcosysFont.caption)
                            .foregroundStyle(EcosysTheme.muted)
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let error = camera.errorText {
                    EcosysBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .danger)
                        .transition(.opacity)
                }

                streamButton

                Text(t(
                    "Das iPhone sendet das Livebild verschlüsselt per WLAN an den Windows-Client. Dort erscheint es als virtuelle Kamera „Ecosys Continuity-Kamera“ für Zoom, Teams und den Browser. Die Aufnahme läuft nur, solange Ecosys geöffnet ist – im Share Sheet bleibt die Kamera aus.",
                    "The iPhone sends the live picture encrypted over WLAN to the Windows client. There it appears as the virtual camera “Ecosys Continuity-Kamera” for Zoom, Teams and the browser. Capture runs only while Ecosys is open – the camera stays off in the Share Sheet."
                ))
                .font(EcosysFont.caption)
                .foregroundStyle(EcosysTheme.faint)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: camera.isStreaming)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: camera.errorText)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: camera.statusText)
        }
    }

    private var streamButtonLabel: some View {
        HStack(spacing: 10) {
            Image(systemName: camera.isStreaming ? "stop.circle.fill" : "video.fill")
            Text(camera.isStreaming
                 ? t("Kamera stoppen", "Stop camera")
                 : t("Kamera starten", "Start camera"))
            Spacer(minLength: 0)
            Image(systemName: "lock.fill")
                .font(EcosysFont.captionStrong)
        }
    }

    @ViewBuilder
    private var streamButton: some View {
        if camera.isStreaming {
            Button {
                EcosysHaptics.tap()
                camera.toggleLocalStreaming()
            } label: {
                streamButtonLabel
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.controlCorner, foreground: EcosysTheme.ink))
            .accessibilityHint(t(
                "Beendet die Kameraaufnahme und den Live-Stream.",
                "Stops camera capture and the live stream."
            ))
        } else {
            Button {
                EcosysHaptics.tap()
                camera.toggleLocalStreaming()
            } label: {
                streamButtonLabel
            }
            .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.sendButtonGradient))
            .accessibilityHint(t(
                "Startet die Kamera und sendet das Livebild verschlüsselt per WLAN an den verbundenen Windows-Client.",
                "Starts the camera and sends the live picture encrypted over WLAN to the connected Windows client."
            ))
        }
    }
}

/// Hosts an `AVCaptureVideoPreviewLayer` for the shared capture session.
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> CameraPreviewContainerView {
        let view = CameraPreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: CameraPreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.updateRotation()
    }
}

final class CameraPreviewContainerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateRotation()
    }

    func updateRotation() {
        guard let connection = previewLayer.connection else { return }
        let orientation = window?.windowScene?.interfaceOrientation ?? .portrait
        let angle: CGFloat
        switch orientation {
        case .portrait:
            angle = 90
        case .portraitUpsideDown:
            angle = 270
        case .landscapeLeft:
            angle = 0
        case .landscapeRight:
            angle = 180
        @unknown default:
            angle = 90
        }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }
}
