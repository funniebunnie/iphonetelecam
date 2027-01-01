import SwiftUI
import AVFoundation
import AVKit

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// Live camera picture. The main preview also drives rotation and face
/// coordinates; secondary previews (external display) just show the feed.
struct CameraPreview: UIViewRepresentable {
    let camera: CameraManager
    var isMain = true
    /// Fill the view (cropping the edges) or show the whole recorded frame.
    var fill = true

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = camera.session
        view.previewLayer.videoGravity = (isMain && fill) ? .resizeAspectFill : .resizeAspect
        if isMain { camera.attach(previewLayer: view.previewLayer) }
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        let gravity: AVLayerVideoGravity = (isMain && fill) ? .resizeAspectFill : .resizeAspect
        if uiView.previewLayer.videoGravity != gravity { uiView.previewLayer.videoGravity = gravity }
    }
}

/// System AirPlay button, so a wireless monitor can be connected without
/// leaving the app.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .systemYellow
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
