//
//  ScanViewController.swift
//  无纸化点检 · iOS 版
//
//  原生扫码：AVFoundation 识别 QR，只取屏幕中心取景框区域 + 连续多帧确认，
//  避免像早期安卓那样「对准 A 却识别成相邻设备 B」。http 下也能用（不依赖网页摄像头权限）。
//

import UIKit
import AVFoundation
import AudioToolbox

protocol ScanViewControllerDelegate: AnyObject {
    func scanViewController(_ vc: ScanViewController, didScan text: String)
}

class ScanViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {

    weak var delegate: ScanViewControllerDelegate?
    var tipText: String = "把设备二维码放进取景框"

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let frameView = UIView()
    private let tipLabel = UILabel()
    private var metaOutput: AVCaptureMetadataOutput?

    // 取景框占屏幕短边的比例（与识别裁剪一致）
    private let cropRatio: CGFloat = 0.6
    // 连续相同帧数才确认，滤掉瞬时误识别
    private let confirmFrames = 3

    private var lastText: String?
    private var sameCount = 0
    private var confirmed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        buildUI()
        setupCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateRegionOfInterest()
    }

    // MARK: - 界面

    private func buildUI() {
        // 取景框
        frameView.layer.borderColor = UIColor(red: 0.31, green: 0.55, blue: 1.0, alpha: 1).cgColor
        frameView.layer.borderWidth = 3
        frameView.layer.cornerRadius = 10
        frameView.backgroundColor = .clear
        frameView.isUserInteractionEnabled = false
        frameView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(frameView)

        let side = min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * cropRatio
        NSLayoutConstraint.activate([
            frameView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            frameView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            frameView.widthAnchor.constraint(equalToConstant: side),
            frameView.heightAnchor.constraint(equalToConstant: side)
        ])

        // 顶部提示
        tipLabel.text = tipText
        tipLabel.textColor = .white
        tipLabel.font = .systemFont(ofSize: 15, weight: .medium)
        tipLabel.textAlignment = .center
        tipLabel.numberOfLines = 0
        tipLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tipLabel)
        NSLayoutConstraint.activate([
            tipLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            tipLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            tipLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])

        // 底部按钮
        let bar = UIStackView()
        bar.axis = .horizontal
        bar.distribution = .fillEqually
        bar.spacing = 12
        bar.translatesAutoresizingMaskIntoConstraints = false

        let manualBtn = UIButton(type: .system)
        manualBtn.setTitle("手动输入编号", for: .normal)
        manualBtn.backgroundColor = UIColor(white: 1, alpha: 0.16)
        manualBtn.setTitleColor(.white, for: .normal)
        manualBtn.layer.cornerRadius = 8
        manualBtn.addTarget(self, action: #selector(manualInput), for: .touchUpInside)

        let cancelBtn = UIButton(type: .system)
        cancelBtn.setTitle("取消", for: .normal)
        cancelBtn.backgroundColor = UIColor(white: 1, alpha: 0.16)
        cancelBtn.setTitleColor(.white, for: .normal)
        cancelBtn.layer.cornerRadius = 8
        cancelBtn.addTarget(self, action: #selector(cancelScan), for: .touchUpInside)

        bar.addArrangedSubview(manualBtn)
        bar.addArrangedSubview(cancelBtn)
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            bar.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    // MARK: - 相机

    private func setupCamera() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            tipLabel.text = "摄像头不可用，请用「手动输入编号」"
            return
        }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.metadataObjectTypes = [.qr]
            metaOutput = output
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    /// 只识别取景框中心区域，避免扫到相邻设备的码
    private func updateRegionOfInterest() {
        guard let output = metaOutput, let layer = previewLayer else { return }
        let rect = frameView.frame
        // 把屏幕坐标的取景框转成 metadata 的归一化区域（考虑方向/裁剪）
        let converted = layer.metadataOutputRectConverted(fromLayerRect: rect)
        // 再向内收一点，进一步排除边缘干扰码
        let inset: CGFloat = 0.05
        let x = converted.origin.x + converted.width * inset
        let y = converted.origin.y + converted.height * inset
        let w = converted.width * (1 - 2 * inset)
        let h = converted.height * (1 - 2 * inset)
        output.rectOfInterest = CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - AVCaptureMetadataOutputObjectsDelegate

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !confirmed else { return }
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = obj.stringValue, !text.isEmpty else {
            lastText = nil; sameCount = 0
            return
        }
        if text == lastText {
            sameCount += 1
        } else {
            lastText = text
            sameCount = 1
        }
        if sameCount >= confirmFrames {
            confirmed = true
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            finish(text)
        }
    }

    private func finish(_ text: String) {
        if session.isRunning { session.stopRunning() }
        dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            self.delegate?.scanViewController(self, didScan: text)
        }
    }

    // MARK: - 交互

    @objc private func manualInput() {
        let ac = UIAlertController(title: "手动输入设备编号", message: "二维码上的 4-12 位编号", preferredStyle: .alert)
        ac.addTextField { tf in
            tf.placeholder = "例如 ecwsx"
            tf.autocapitalizationType = .none
        }
        ac.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            let v = ac.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !v.isEmpty { self?.confirmed = true; self?.finish(v) }
        })
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(ac, animated: true)
    }

    @objc private func cancelScan() {
        if session.isRunning { session.stopRunning() }
        dismiss(animated: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning { session.stopRunning() }
    }
}
