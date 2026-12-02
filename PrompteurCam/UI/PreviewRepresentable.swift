import AVFoundation
import SwiftUI
import UIKit

/// Visée plein écran. Le geste est converti dans le repère du capteur avant d’être renvoyé.
struct PreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    var onView: (PreviewUIView) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async { onView(view) }
        return view
    }

    /// Le calque est déjà branché. Les touchers sont gérés au-dessus, par SwiftUI.
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

/// Visée caméra. Son calque reste toujours visible : le masquer cacherait aussi ce qui est dessiné dessus.
final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// Contient la visée directe et, au-dessus, le rendu coloré. Les deux sont des vues sœurs.
final class PreviewUIView: UIView {
    let cameraView = CameraPreviewView()
    var previewLayer: AVCaptureVideoPreviewLayer { cameraView.previewLayer }
    private let gradedView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Visée caméra"
        cameraView.isUserInteractionEnabled = false
        gradedView.contentMode = .scaleAspectFill
        gradedView.clipsToBounds = true
        gradedView.isHidden = true
        gradedView.isUserInteractionEnabled = false
        addSubview(cameraView)
        addSubview(gradedView)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        cameraView.frame = bounds
        gradedView.frame = bounds
    }

    /// Pose le rendu coloré au-dessus de la visée. Sans image, la caméra directe réapparaît.
    func showGraded(_ image: UIImage?) {
        gradedView.image = image
        gradedView.isHidden = image == nil
    }
}
