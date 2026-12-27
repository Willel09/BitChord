#if os(iOS)
import SwiftUI
import AVFoundation

/// Reads a party invite from a QR code with the camera.
///
/// The code is the invite link the host's Invite sheet shows. It carries the party
/// code and, for a party hosted on a Mac, the Mac's address on the Wi-Fi, so
/// scanning is all it takes to join.
struct PartyQRScanner: View {
    @Environment(\.dismiss) private var dismiss
    /// Called once, with the text of the first invite found.
    let onInvite: (String) -> Void
    @State private var denied = false

    var body: some View {
        NavigationStack {
            ZStack {
                ScannerRepresentable(
                    onCode: { text in
                        guard JamInviteLink.shared.looksLikeInvite(value: text) else { return false }
                        onInvite(text)
                        dismiss()
                        return true
                    },
                    onDenied: { denied = true }
                )
                .ignoresSafeArea()
                if denied {
                    ContentUnavailableView(
                        "Camera is off",
                        systemImage: "camera.fill",
                        description: Text("Allow the camera for BitChord in Settings to scan a party code.")
                    )
                    .background(.background)
                } else {
                    VStack {
                        Spacer()
                        Text("Point the camera at the party’s QR code")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 40)
                    }
                }
            }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

import BitChordShared

private struct ScannerRepresentable: UIViewControllerRepresentable {
    let onCode: (String) -> Bool
    let onDenied: () -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        controller.onDenied = onDenied
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

private final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Bool)?
    var onDenied: (() -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.configure() } else { self?.onDenied?() }
                }
            }
        default:
            onDenied?()
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            onDenied?()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = session
        DispatchQueue.global(qos: .userInitiated).async { if session.isRunning { session.stopRunning() } }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput objects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !finished,
              let text = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first
        else { return }
        if onCode?(text) == true { finished = true }
    }
}
#endif
