import AVFoundation
import SwiftUI
import UIKit

/// Visée plein écran. Le geste est converti dans le repère du capteur avant d’être renvoyé.
struct PreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    var onLayer: (AVCaptureVideoPreviewLayer) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async { onLayer(view.previewLayer) }
        return view
    }

    /// Le calque est déjà branché. Les touchers sont gérés au-dessus, par SwiftUI.
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

/// Vue dont le calque est la visée caméra. Elle ne reçoit pas les touchers.
final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Visée caméra"
    }

    required init?(coder: NSCoder) { nil }
}
