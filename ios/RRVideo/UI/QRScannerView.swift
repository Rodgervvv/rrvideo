import SwiftUI
import AVFoundation
import AudioToolbox
import Vision
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// 二维码扫描（相机实时识别 + 从相册图片识别）。
///
/// 用途单一：把订阅地址从另一种设备上「搬」过来 —— TVBox 配置动辄几十个字符，
/// 手打必错，扫码是最短路径。识别结果只当作**候选地址**送进 TVBox 表单，
/// 是否导入仍由用户点确认，因此这里不做任何自动信任。
#if os(iOS)
struct QRScannerScreen: View {
    /// 识别到内容后回调（已在主线程）
    var onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var showPicker = false
    @State private var errorText: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            QRScannerView(onCode: { code in
                onCode(code)
                dismiss()
            }, onError: { message in
                errorText = message
            })
            .ignoresSafeArea()

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .modifier(GlassCircleChrome())
                    }
                    Spacer()
                    Button {
                        showPicker = true
                    } label: {
                        Image(systemName: "photo")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .modifier(GlassCircleChrome())
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)

                Spacer()

                VStack(spacing: 8) {
                    Text(errorText ?? "把配置二维码放进取景框")
                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("也可以在右上角从相册选一张二维码图片")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.black.opacity(0.45)))
                .padding(.bottom, 40)
            }
        }
        .statusBarHiddenMacSafe(true)
        .sheet(isPresented: $showPicker) {
            QRImagePicker { image in
                showPicker = false
                decode(image: image)
            }
        }
    }

    private func decode(image: UIImage) {
        QRCodeDecoder.decode(image: image) { result in
            switch result {
            case .success(let payload):
                onCode(payload)
                dismiss()
            case .failure(let message):
                errorText = message
            }
        }
    }
}
#else
/// macOS：没有相机扫码的入口（Mac 又没有对准屏幕扫二维码的姿势），
/// 桌面端主入口是「粘贴 URL」（见 ConfigListView 的 TVBox 表单）。
/// 这里保留从**图片文件**识别的能力：用户拖入/选择一张二维码截图即可。
/// `NSCameraUsageDescription` 仍留在 Info-mac.plist，将来接 `AVCaptureDevice` 也不需要改签名。
struct QRScannerScreen: View {
    var onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(AppTheme.secondary)
            Text("从图片识别二维码")
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
            Text(errorText ?? "在桌面端，直接粘贴配置地址更快；\n也可以选择一张包含二维码的截图。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
                .multilineTextAlignment(.center)
            Button("选择图片…") { chooseImage() }
                .pressable()
            Button("取消") { dismiss() }
                .foregroundStyle(AppTheme.secondary)
        }
        .padding(36)
        .frame(minWidth: 380, minHeight: 260)
        .background(AppTheme.background)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let image = platformImage(data: (try? Data(contentsOf: url)) ?? Data()) else {
            errorText = "无法读取这张图片"
            return
        }
        QRCodeDecoder.decode(image: image) { result in
            switch result {
            case .success(let payload):
                onCode(payload)
                dismiss()
            case .failure(let message):
                errorText = message
            }
        }
    }
}
#endif

// MARK: - 二维码解码（两端共用，Vision 在 macOS 10.13+ 可用）

enum QRCodeDecoder {
    enum Result {
        case success(String)
        case failure(String)
    }

    static func decode(image: PlatformImage, completion: @escaping (Result) -> Void) {
        guard let cgImage = platformCGImage(of: image) else {
            completion(.failure("无法读取这张图片"))
            return
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            if let payload = request.results?.compactMap({ $0.payloadStringValue }).first,
               !payload.isEmpty {
                completion(.success(payload))
            } else {
                completion(.failure("这张图片里没有可识别的二维码"))
            }
        } catch {
            completion(.failure("识别失败：\(error.localizedDescription)"))
        }
    }
}

// MARK: - 相机取景

#if os(iOS)
private struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

private final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        didEmit = false
        guard session.inputs.isEmpty == false, !session.isRunning else { return }
        // startRunning 会阻塞主线程若干百毫秒，放后台队列
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            onError?("这台设备没有可用的摄像头")
            return
        }
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            // 必须在 addOutput 之后再设置类型，否则会抛异常
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
        }
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !didEmit else { return }
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue, !value.isEmpty else { return }
        didEmit = true
        AudioServicesPlaySystemSound(1519) // 轻微触感反馈，避免"扫了没反应"
        onCode?(value)
    }
}

// MARK: - 相册选图

#endif

#if os(iOS)
private struct QRImagePicker: UIViewControllerRepresentable {
    var onPick: (UIImage) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let controller = PHPickerViewController(configuration: configuration)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPick: (UIImage) -> Void

        init(onPick: @escaping (UIImage) -> Void) {
            self.onPick = onPick
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                picker.dismiss(animated: true)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [onPick] object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async {
                    picker.dismiss(animated: true)
                    onPick(image)
                }
            }
        }
    }
}
#endif
