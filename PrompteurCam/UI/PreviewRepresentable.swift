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

/// Vue dont le calque est la visée caméra. Elle ne reçoit pas les touchers.
final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private let gradedView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Visée caméra"
        gradedView.contentMode = .scaleAspectFill
        gradedView.clipsToBounds = true
        gradedView.isHidden = true
        gradedView.isUserInteractionEnabled = false
        addSubview(gradedView)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradedView.frame = bounds
    }

    /// Affiche le rendu coloré, ou la visée directe si l’image est absente.
    func showGraded(_ image: UIImage?) {
        gradedView.image = image
        gradedView.isHidden = image == nil
        previewLayer.isHidden = image != nil
    }
}
