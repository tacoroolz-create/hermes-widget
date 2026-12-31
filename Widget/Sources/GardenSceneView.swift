import AppKit
import RealityKit

/// RealityKit garden view with clamped zoom, gentle orbit, and click-versus-drag picking.
/// `ARView` is the AppKit host, so mouse, scroll, pinch, and hit-testing stay on the
/// main actor without a SwiftUI hosting layer.
final class GardenSceneView: ARView {
    var onZoom: ((Double) -> Void)?
    var onOrbit: ((Double, Double) -> Void)?
    var onClick: ((NSPoint) -> Void)?

    private var dragStart: NSPoint?
    private var lastDrag: NSPoint?
    private var dragged = false

    required init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cameraMode = .nonAR
        automaticallyConfigureSession = false
    }

    convenience init() {
        self.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        cameraMode = .nonAR
        automaticallyConfigureSession = false
    }

    required init(frame frameRect: NSRect, cameraMode: ARView.CameraMode, automaticallyConfigureSession: Bool) {
        super.init(frame: frameRect, cameraMode: cameraMode, automaticallyConfigureSession: automaticallyConfigureSession)
        self.cameraMode = .nonAR
        self.automaticallyConfigureSession = false
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Double(event.scrollingDeltaY) * GardenCamera.scrollSensitivity
        if abs(delta) > 0.0001 {
            onZoom?(delta)
        }
    }

    override func magnify(with event: NSEvent) {
        let delta = -Double(event.magnification) * GardenCamera.pinchSensitivity
        if abs(delta) > 0.0001 {
            onZoom?(delta)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        dragStart = point
        lastDrag = point
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let start = dragStart, let last = lastDrag else { return }
        if !GardenCamera.isClick(dx: Double(point.x - start.x), dy: Double(point.y - start.y)) {
            dragged = true
        }
        if dragged {
            onOrbit?(Double(point.x - last.x), Double(point.y - last.y))
        }
        lastDrag = point
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !dragged {
            onClick?(point)
        }
        dragStart = nil
        lastDrag = nil
        dragged = false
    }

    func hitEntities(at point: NSPoint) -> [Entity] {
        var hits = entities(at: point)
        if hits.isEmpty, let first = entity(at: point) {
            hits = [first]
        }
        return hits
    }
}
