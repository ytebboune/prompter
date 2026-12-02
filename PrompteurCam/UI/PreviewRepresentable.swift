import AVFoundation
import SwiftUI
import UIKit

/// Visée plein écran. Le geste est converti dans le repère du capteur avant d’être renvoyé.
struct PreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    var onLayer: (AVCaptureVideoPreviewLayer) -> Void
    var onTap: (CGPoint) -> Void
    var onPinch: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onTap = onTap
        view.onPinch = onPinch
        DispatchQueue.main.async { onLayer(view.previewLayer) }
        return view
    }

    /// Le calque est déjà branché. Les gestes restent ceux créés au départ.
    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.onTap = onTap
        uiView.onPinch = onPinch
    }
}

/// Vue dont le calque est la visée caméra. Les gestes ne sortent pas d’ici.
final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var onTap: ((CGPoint) -> Void)?
    var onPinch: ((UIGestureRecognizer.State, CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "Visée caméra"
        accessibilityHint = "Toucher pour faire le point. Pincer pour zoomer."
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        addGestureRecognizer(tap)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { nil }

    /// Convertit le toucher vers le capteur, puis demande la mise au point.
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        onTap?(previewLayer.captureDevicePointConverted(fromLayerPoint: point))
    }

    /// Envoie l’échelle du pincement. Le zoom absolu est calculé par l’écran.
    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        onPinch?(gesture.state, gesture.scale)
    }
}
