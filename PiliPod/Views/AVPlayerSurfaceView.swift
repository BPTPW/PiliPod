//
//  AVPlayerSurfaceView.swift
//  PiliPod
//

import AVFoundation
import SwiftUI

struct AVPlayerSurfaceView: UIViewRepresentable {
    let player: PlaybackSession

    func makeUIView(context _: Context) -> AVPlayerSurfaceHostView {
        let surface = AVPlayerSurfaceHostView(player: player)
        #if DEBUG
            if PreviewSamples.isActive {
                surface.layer.contents = UIImage(named: "PreviewImageLight")?.cgImage
                surface.layer.contentsGravity = .resizeAspectFill
                surface.clipsToBounds = true
            }
        #endif
        return surface
    }

    func updateUIView(_ uiView: AVPlayerSurfaceHostView, context _: Context) {
        uiView.player = player
    }

    static func dismantleUIView(_ uiView: AVPlayerSurfaceHostView, coordinator _: ()) {
        uiView.layer.sublayers?.forEach { layer in
            if layer is AVPlayerLayer { layer.removeFromSuperlayer() }
        }
    }
}

final class AVPlayerSurfaceHostView: UIView {
    weak var player: PlaybackSession? {
        didSet {
            guard oldValue !== player else { return }
            player?.attachAVPlayer(to: self)
            setNeedsLayout()
        }
    }

    init(player: PlaybackSession) {
        self.player = player
        super.init(frame: .zero)
        backgroundColor = .black
        player.attachAVPlayer(to: self)
    }

    required init?(coder _: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        player?.layoutAVPlayer(in: bounds)
    }
}

#if DEBUG
    #Preview {
        AVPlayerSurfaceView(player: PlaybackSession()).aspectRatio(16 / 9, contentMode: .fit)
    }
#endif
