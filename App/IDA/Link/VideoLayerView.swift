import AVFoundation
import Link
import SwiftUI
import UIKit

/// Shows the iPhone's camera video on the iPad. `AVSampleBufferDisplayLayer` takes the compressed
/// HEVC frames as they are and decodes them on the hardware decoder, so nothing is copied or
/// converted on the way to the screen.
///
/// iOS note: a `UIView` subclass can choose the class of its backing layer (`layerClass`); here the
/// view's own layer *is* the display layer, so it resizes with the view for free.
@MainActor
final class VideoSink {
    private weak var layer: AVSampleBufferDisplayLayer?
    private var assembler = LinkVideoAssembler()

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
        assembler.reset()
    }

    func show(_ frame: LinkVideoFrame) {
        guard let layer else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            assembler.reset()
        }
        guard let sample = assembler.sampleBuffer(for: frame) else { return }
        renderer.enqueue(sample)
    }

    /// Link dropped: clear the picture and start again from the next keyframe.
    func reset() {
        assembler.reset()
        layer?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }
}

struct VideoLayerView: UIViewRepresentable {
    let sink: VideoSink

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.displayLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        sink.attach(v.displayLayer)
        return v
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}
