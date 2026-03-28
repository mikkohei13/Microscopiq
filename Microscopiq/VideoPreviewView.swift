import AppKit
import AVFoundation
import SwiftUI

final class PreviewContainerView: NSView {
    var session: AVCaptureSession? {
        didSet {
            if oldValue !== session {
                attachPreview()
            }
        }
    }

    private let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func attachPreview() {
        previewLayer.session = session
        previewLayer.frame = bounds
        if previewLayer.superlayer !== layer {
            layer?.addSublayer(previewLayer)
        }
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}

struct VideoPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.session = session
        return view
    }

    func updateNSView(_ nsView: PreviewContainerView, context: Context) {
        nsView.session = session
    }
}
