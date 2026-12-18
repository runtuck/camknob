// The small live preview. Off until you open it; Camera permission is asked only then. Stops when the panel closes.

import AppKit
import AVFoundation
import SwiftUI

@MainActor @Observable
final class PreviewModel {
    enum Status: Equatable { case off, asking, denied, running, unavailable }

    private(set) var status: Status = .off
    /// Snapshots and the video show a drawn frame instead of a camera.
    private(set) var demoImage: NSImage?
    @ObservationIgnored let layer = AVCaptureVideoPreviewLayer()
    @ObservationIgnored private var session: AVCaptureSession?
    @ObservationIgnored private var uniqueID: String?
    @ObservationIgnored private let sessionQueue = DispatchQueue(label: "camknob.preview")

    init() {
        layer.videoGravity = .resizeAspectFill
    }

    var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    /// Shows the camera with this AVFoundation unique ID. Asks for permission the first time.
    func start(uniqueID: String) {
        demoImage = nil
        switch permission {
        case .notDetermined:
            status = .asking
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.status == .asking else { return }
                        if granted { self.run(uniqueID) } else { self.status = .denied }
                    }
                }
            }
        case .authorized:
            run(uniqueID)
        default:
            status = .denied
        }
    }

    private func run(_ id: String) {
        if status == .running, id == uniqueID { return }
        stopSession()
        guard let device = AVCaptureDevice(uniqueID: id), let input = try? AVCaptureDeviceInput(device: device) else {
            status = .unavailable
            return
        }
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
        guard session.canAddInput(input) else { status = .unavailable; return }
        session.addInput(input)
        session.commitConfiguration()
        layer.session = session
        self.session = session
        uniqueID = id
        status = .running
        nonisolated(unsafe) let s = session
        sessionQueue.async { s.startRunning() }
    }

    func showDemo(_ image: NSImage) {
        demoImage = image
        status = .running
    }

    func stop() {
        stopSession()
        status = .off
    }

    private func stopSession() {
        guard let session else { return }
        self.session = nil
        uniqueID = nil
        layer.session = nil
        nonisolated(unsafe) let s = session
        sessionQueue.async { s.stopRunning() }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Hosts the preview layer.
struct PreviewLayerView: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = LayerHost()
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        layer.frame = view.bounds
        view.layer?.addSublayer(layer)
        view.hosted = layer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class LayerHost: NSView {
        var hosted: CALayer?
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }
    }
}
