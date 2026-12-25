import SceneKit
import SwiftUI
import UIKit
import NowfrogCore

/// A request to turn the globe so that `point` faces the viewer (a new `token` each time).
struct AtlasFocus: Equatable {
    let point: AtlasPoint
    let token: Int
}

/// The Atlas home: a SceneKit globe with the rendered texture. Drag to rotate (with inertia), pinch to zoom, tap to
/// pick a point (lon/lat straight from the texture coordinate). 60 fps: one textured sphere and a thin rim shell.
struct AtlasGlobe: UIViewRepresentable {
    let texture: UIImage?
    let focus: AtlasFocus?
    let dark: Bool
    let onTap: (AtlasPoint) -> Void

    func makeCoordinator() -> AtlasGlobeController { AtlasGlobeController() }

    func makeUIView(context: Context) -> SCNView {
        let c = context.coordinator
        c.onTap = onTap
        return c.makeView()
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        c.onTap = onTap
        c.set(texture: texture)
        c.set(dark: dark)
        if let focus, focus != c.lastFocus {
            c.lastFocus = focus
            c.fly(to: focus.point)
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: AtlasGlobeController) {
        coordinator.stopInertia()
    }
}

@MainActor
final class AtlasGlobeController: NSObject {
    var onTap: ((AtlasPoint) -> Void)?
    var lastFocus: AtlasFocus?

    private let globe = SCNNode()
    private let halo = SCNNode()
    private let camera = SCNNode()
    private weak var view: SCNView?
    private var texture: UIImage?
    private var dark: Bool?

    /// The point facing the viewer, degrees.
    private var center = AtlasPoint(lon: 12.5, lat: 42)
    private var distance: Float = 3.8
    private var velocity = CGPoint.zero
    private var link: CADisplayLink?
    private var pinchStart: Float = 3.8

    private static let minDistance: Float = 1.35
    private static let maxDistance: Float = 5.0

    func makeView() -> SCNView {
        let v = SCNView(frame: .zero)
        v.backgroundColor = .clear
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 60
        v.isPlaying = false
        let scene = SCNScene()
        v.scene = scene

        globe.geometry = Self.sphere()
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = UIColor.systemGray4
        m.diffuse.mipFilter = .linear
        m.diffuse.maxAnisotropy = 8
        m.isDoubleSided = false
        globe.geometry?.firstMaterial = m
        scene.rootNode.addChildNode(globe)

        let shell = SCNSphere(radius: 1.045)
        shell.segmentCount = 96
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.diffuse.contents = UIColor.black
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        hm.shaderModifiers = [.fragment: Self.rim]
        shell.firstMaterial = hm
        halo.geometry = shell
        halo.renderingOrder = 10
        scene.rootNode.addChildNode(halo)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 820
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 380
        sun.eulerAngles = SCNVector3(-0.5, -0.6, 0)
        scene.rootNode.addChildNode(sun)

        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 34
        camera.camera?.zNear = 0.05
        camera.position = SCNVector3(0, 0, distance)
        scene.rootNode.addChildNode(camera)
        v.pointOfView = camera

        v.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        v.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        v.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        view = v
        apply()
        return v
    }

    func set(texture: UIImage?) {
        guard let texture, texture !== self.texture else { return }
        self.texture = texture
        globe.geometry?.firstMaterial?.diffuse.contents = texture
    }

    func set(dark: Bool) {
        guard dark != self.dark else { return }
        self.dark = dark
        let c: (Float, Float, Float) = dark ? (0.32, 0.52, 0.95) : (0.55, 0.78, 1.0)
        halo.geometry?.firstMaterial?.setValue(NSValue(scnVector3: SCNVector3(c.0, c.1, c.2)), forKey: "rimColor")
    }

    // MARK: orientation

    /// The globe turned so that `center` faces the camera on +Z: R = Rx(lat) · Ry(-lon) (SceneKit applies the euler
    /// angles roll, yaw, then pitch).
    private func apply() {
        globe.eulerAngles = SCNVector3(Float(center.lat) * .pi / 180, -Float(center.lon) * .pi / 180, 0)
        camera.position = SCNVector3(0, 0, distance)
    }

    func fly(to p: AtlasPoint) {
        stopInertia()
        var lon = p.lon
        while lon - center.lon > 180 { lon -= 360 }
        while lon - center.lon < -180 { lon += 360 }
        center = AtlasPoint(lon: lon, lat: max(-80, min(80, p.lat)))
        distance = min(distance, 2.4)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.8
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        apply()
        SCNTransaction.commit()
    }

    // MARK: gestures

    /// Degrees per point at the current zoom: the surface follows the finger.
    private func degreesPerPoint() -> Double {
        let height = Double(view?.bounds.height ?? 600)
        let visible = 2 * Double(distance - 1) * tan(17 * .pi / 180) + 0.6
        return max(0.01, visible / height * 57.3)
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            stopInertia()
        case .changed:
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            rotate(by: t)
        case .ended, .cancelled:
            let v = g.velocity(in: g.view)
            velocity = CGPoint(x: v.x / 60, y: v.y / 60)
            startInertia()
        default:
            break
        }
    }

    private func rotate(by t: CGPoint) {
        let k = degreesPerPoint()
        var lon = center.lon - Double(t.x) * k
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        center = AtlasPoint(lon: lon, lat: max(-80, min(80, center.lat + Double(t.y) * k)))
        apply()
    }

    private func startInertia() {
        guard hypot(velocity.x, velocity.y) > 0.5 else { return }
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step() {
        rotate(by: velocity)
        velocity = CGPoint(x: velocity.x * 0.94, y: velocity.y * 0.94)
        if hypot(velocity.x, velocity.y) < 0.05 { stopInertia() }
    }

    func stopInertia() {
        link?.invalidate()
        link = nil
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            stopInertia()
            pinchStart = distance
        case .changed:
            let d = 1 + (pinchStart - 1) / Float(max(g.scale, 0.05))
            distance = max(Self.minDistance, min(Self.maxDistance, d))
            apply()
        default:
            break
        }
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        guard let v = view else { return }
        let hits = v.hitTest(g.location(in: v), options: [.searchMode: SCNHitTestSearchMode.all.rawValue,
                                                          .ignoreHiddenNodes: true])
        guard let hit = hits.first(where: { $0.node === globe }) else { return }
        let uv = hit.textureCoordinates(withMappingChannel: 0)
        onTap?(AtlasProjection.point(u: Double(uv.x), v: Double(uv.y)))
    }

    // MARK: geometry

    /// A UV sphere whose texture coordinates are exactly the equirectangular projection: lon 0 faces +Z,
    /// u = (lon + 180) / 360, v = (90 - lat) / 180.
    static func sphere(rings: Int = 96, segments: Int = 192) -> SCNGeometry {
        var pos: [SCNVector3] = [], nor: [SCNVector3] = [], uv: [CGPoint] = []
        pos.reserveCapacity((rings + 1) * (segments + 1))
        for i in 0...rings {
            let v = Double(i) / Double(rings)
            let lat = (90 - v * 180) * .pi / 180
            for j in 0...segments {
                let u = Double(j) / Double(segments)
                let lon = (u * 360 - 180) * .pi / 180
                let p = SCNVector3(Float(cos(lat) * sin(lon)), Float(sin(lat)), Float(cos(lat) * cos(lon)))
                pos.append(p)
                nor.append(p)
                uv.append(CGPoint(x: u, y: v))
            }
        }
        var idx: [UInt32] = []
        idx.reserveCapacity(rings * segments * 6)
        let row = UInt32(segments + 1)
        for i in 0..<UInt32(rings) {
            for j in 0..<UInt32(segments) {
                let a = i * row + j, b = a + row
                idx += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nor),
                                        SCNGeometrySource(textureCoordinates: uv)],
                              elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return geo
    }

    /// Additive rim of the shell around the globe: strongest at the silhouette, nothing in the middle.
    static let rim = """
    #pragma arguments
    float3 rimColor;
    #pragma transparent
    #pragma body
    float3 n = normalize(_surface.normal);
    float3 v = normalize(_surface.view);
    float rim = 1.0 - clamp(abs(dot(n, v)), 0.0, 1.0);
    float a = pow(rim, 3.0) * 0.85;
    _output.color = float4(rimColor * a, a);
    """
}
