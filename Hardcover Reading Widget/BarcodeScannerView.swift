import SwiftUI
import AVFoundation
import AVKit

struct BarcodeScannerView: View {
    let onCodeScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BarcodeCameraPreview(onCodeScanned: onCodeScanned)
                .navigationTitle("Scan barcode")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
        }
    }
}

struct BarcodeCameraPreview: UIViewControllerRepresentable {
    var continuous = false
    let onCodeScanned: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.continuous = continuous
        controller.onCodeScanned = onCodeScanned
        return controller
    }

    func updateUIViewController(_ controller: ScannerViewController, context: Context) {
        controller.continuous = continuous
        controller.onCodeScanned = onCodeScanned
    }

    static func dismantleUIViewController(_ controller: ScannerViewController, coordinator: ()) {
        controller.stopCapture()
    }
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var continuous = false
    private var lastCodes = Set<String>()
    var onCodeScanned: ((String) -> Void)?
    private let capture = ScannerCaptureSession()
    private let overlay = ScannerOverlayView()
    private let instruction = UILabel()
    private var instructionLeading: NSLayoutConstraint!
    private var instructionTrailing: NSLayoutConstraint!
    private var instructionBottom: NSLayoutConstraint!
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var directionCoordinator: AnyObject?
    private var cameraID: String?
    private var cameraGeneration = 0
    private var acceptsMetadata = false
    private var hasScanned = false
    private var isVisible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        previewLayer = AVCaptureVideoPreviewLayer(session: capture.session)
        previewLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        instruction.text = NSLocalizedString("Point camera at a book's barcode", comment: "Barcode scanning instruction")
        instruction.textColor = .white
        instruction.font = .preferredFont(forTextStyle: .body)
        instruction.adjustsFontForContentSizeCategory = true
        instruction.numberOfLines = 0
        instruction.textAlignment = .center
        instruction.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(instruction)
        instructionLeading = instruction.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16)
        instructionTrailing = instruction.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        instructionBottom = instruction.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            instructionLeading, instructionTrailing, instructionBottom
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = view.bounds
        CATransaction.commit()
        let safeBounds = view.safeAreaLayoutGuide.layoutFrame
        let panel = ScannerLayout.usableRegion(in: safeBounds, divisions: divisionFrames)
        instructionLeading.constant = panel.minX - safeBounds.minX + 16
        instructionTrailing.constant = panel.maxX - safeBounds.maxX - 16
        instructionBottom.constant = panel.maxY - safeBounds.maxY - 16
        let labelHeight = instruction.sizeThatFits(CGSize(width: max(0, panel.width - 32), height: .greatestFiniteMagnitude)).height
        let available = CGRect(x: panel.minX, y: panel.minY, width: panel.width,
                               height: max(0, panel.height - labelHeight - 40))
        overlay.scanArea = ScannerLayout.scanArea(in: available, divisions: [])
        updatePreviewRotation()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: startCapture()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.isVisible else { return }
                    if granted { self.startCapture() } else { self.showCameraUnavailable() }
                }
            }
        default: showCameraUnavailable()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        stopCapture()
    }

    func stopCapture() {
        cameraGeneration += 1
        acceptsMetadata = false
        directionCoordinator = nil
        rotationObservation = nil
        rotationCoordinator = nil
        capture.stop()
    }

    private var divisionFrames: [CGRect] {
        if #available(iOS 27.1, *) {
            return view.reservedRegions(kind: .division).filter(\.isActive).map(\.frame)
        }
        return []
    }

    private func startCapture() {
        guard !hasScanned else { return }
        cameraGeneration += 1
        capture.start(delegate: self, generation: cameraGeneration) { [weak self] device, generation in
            Task { @MainActor in
                guard let self, self.isVisible, generation == self.cameraGeneration else { return }
                guard let device else { self.showCameraUnavailable(); return }
                self.acceptsMetadata = true
                self.overlay.isHidden = false
                self.previewLayer.isHidden = false
                self.instruction.text = NSLocalizedString("Point camera at a book's barcode", comment: "Barcode scanning instruction")
                self.cameraID = device.uniqueID
                self.rotationObservation = nil
                self.rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: self.previewLayer)
                self.rotationObservation = self.rotationCoordinator?.observe(\.videoRotationAngleForHorizonLevelPreview,
                    options: [.initial, .new]) { [weak self] _, _ in
                        Task { @MainActor in self?.updatePreviewRotation() }
                    }
            }
        }
        if #available(iOS 27.1, *) {
            directionCoordinator = AVCaptureDeviceDirectionCoordinator(view: view,
                deviceTypes: [.builtInWideAngleCamera, .builtInOuterUltraWideCamera, .builtInInnerUltraWideCamera]) { [weak self] map in
                    guard let self, self.isVisible else { return }
                    self.cameraGeneration += 1
                    self.acceptsMetadata = false
                    self.previewLayer.isHidden = true
                    let cameras = map.backwardFacingDeviceDescriptors
                    guard !cameras.isEmpty else {
                        self.showCameraUnavailable()
                        self.capture.suspendForCameraDirection(generation: self.cameraGeneration)
                        return
                    }
                    let camera = cameras.first(where: { $0.uniqueID == self.cameraID })
                        ?? cameras.first(where: { $0.position == .back }) ?? cameras[0]
                    self.capture.selectCamera(uniqueID: camera.uniqueID, generation: self.cameraGeneration)
                }
        }
    }

    private func updatePreviewRotation() {
        guard let connection = previewLayer.connection, let rotationCoordinator else { return }
        let angle = rotationCoordinator.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    private func showCameraUnavailable() {
        cameraID = nil
        acceptsMetadata = false
        previewLayer.isHidden = true
        instruction.text = NSLocalizedString("Camera not available", comment: "Barcode camera unavailable or permission denied")
        overlay.isHidden = true
        view.setNeedsLayout()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard isVisible, acceptsMetadata, !hasScanned else { return }
        if continuous {
            let codes = Set(objects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue })
            for code in codes.subtracting(lastCodes).sorted() { onCodeScanned?(code) }
            lastCodes = codes
            return
        }
        guard let object = objects.first as? AVMetadataMachineReadableCodeObject,
              let code = object.stringValue else { return }
        hasScanned = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        capture.stop()
        onCodeScanned?(code)
    }
}

/// Serializes camera configuration, direction changes and start/stop operations.
private final class ScannerCaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.softcover.barcode-capture", qos: .userInitiated)
    private var input: AVCaptureDeviceInput?
    private let metadataOutput = AVCaptureMetadataOutput()
    private var wantsRunning = false
    private var cameraChanged: (@Sendable (AVCaptureDevice?, Int) -> Void)?

    func start(delegate: AVCaptureMetadataOutputObjectsDelegate, generation: Int,
               cameraChanged: @escaping @Sendable (AVCaptureDevice?, Int) -> Void) {
        queue.async { [self] in
            self.cameraChanged = cameraChanged
            wantsRunning = true
            if input == nil {
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      replaceInput(with: device) else { cameraChanged(nil, generation); return }
            }
            metadataOutput.setMetadataObjectsDelegate(delegate, queue: .main)
            guard configureMetadata() else { suspend(generation: generation); return }
            if let input { cameraChanged(input.device, generation) }
            if !session.isRunning { session.startRunning() }
        }
    }

    func selectCamera(uniqueID: String, generation: Int) {
        queue.async { [self] in
            guard let device = AVCaptureDevice(uniqueID: uniqueID) else { suspend(generation: generation); return }
            if input?.device.uniqueID != uniqueID, !replaceInput(with: device) { suspend(generation: generation); return }
            guard configureMetadata() else { suspend(generation: generation); return }
            cameraChanged?(device, generation)
            if wantsRunning && !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
        }
    }

    func suspendForCameraDirection(generation: Int) { queue.async { [self] in suspend(generation: generation) } }

    private func suspend(generation: Int) {
        if session.isRunning { session.stopRunning() }
        cameraChanged?(nil, generation)
    }

    private func configureMetadata() -> Bool {
        // A previous attempt may have installed the input but failed to add its output.
        if !session.outputs.contains(metadataOutput) {
            session.beginConfiguration()
            guard session.canAddOutput(metadataOutput) else { session.commitConfiguration(); return false }
            session.addOutput(metadataOutput)
            session.commitConfiguration()
        }
        // Supported barcode types depend on the current input, which changes when Duo folds.
        let types: [AVMetadataObject.ObjectType] = [.ean13, .ean8]
        let supported = types.filter(metadataOutput.availableMetadataObjectTypes.contains)
        metadataOutput.metadataObjectTypes = supported
        return !supported.isEmpty
    }

    private func replaceInput(with device: AVCaptureDevice) -> Bool {
        guard let replacement = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let previous = input
        if let previous { session.removeInput(previous) }
        guard session.canAddInput(replacement) else {
            if let previous { session.addInput(previous) }
            return false
        }
        session.addInput(replacement)
        input = replacement
        return true
    }
}


private final class ScannerOverlayView: UIView {
    var scanArea: CGRect = .zero { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)
        context.fill(rect)
        context.setBlendMode(.clear)
        context.fill(scanArea)
        context.setBlendMode(.normal)
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(3)
        context.stroke(scanArea)
    }
}
