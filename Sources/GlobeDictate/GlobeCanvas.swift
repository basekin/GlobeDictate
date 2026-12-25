import AppKit
import GlobeDictateCore
import MetalKit
import os

/// A transparent view that shows globe scenes while it is not paused. Subclasses say which.
class GlobeCanvas: MTKView {
    private let renderer: GlobeRenderer
    /// Runs once on main when the next frame is finished.
    var onFirstFrame: (() -> Void)?
    /// Frames the GPU has not finished. With two of them the next frame is skipped, which makes
    /// waiting for a free drawable on the main thread unlikely. It can still happen: a finished
    /// frame keeps its drawable until the display has shown it.
    private let framesInFlight = OSAllocatedUnfairLock(initialState: 0)

    init(renderer: GlobeRenderer) {
        self.renderer = renderer
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = GlobeRenderer.pixelFormat
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        preferredFramesPerSecond = 60
        isPaused = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("not used")
    }

    override var isOpaque: Bool { false }

    /// What to draw now, a `CACurrentMediaTime`. Called once per frame.
    func nextScene(at now: Double) -> GlobeScene {
        GlobeScene()
    }

    override func draw(_ dirtyRect: NSRect) {
        let scene = nextScene(at: CACurrentMediaTime())
        guard framesInFlight.withLock({ $0 }) < 2,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = renderer.encode(
                  scene, into: pass, scale: Float(drawableSize.width / max(bounds.width, 1))
              )
        else { return }
        framesInFlight.withLock { $0 += 1 }
        commands.addCompletedHandler { [framesInFlight] _ in framesInFlight.withLock { $0 -= 1 } }
        if let onFirstFrame {
            self.onFirstFrame = nil
            commands.addCompletedHandler { _ in DispatchQueue.main.async(execute: onFirstFrame) }
        }
        commands.present(drawable)
        commands.commit()
    }
}
