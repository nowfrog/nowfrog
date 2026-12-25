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
    var sheen: UIImage?
    let focus: AtlasFocus?
    let dark: Bool
    /// The automatic reveal drives the globe through this (camera, patches, screen points).
    var handle: AtlasGlobeHandle?
    let onTap: (AtlasPoint) -> Void

    func makeCoordinator() -> AtlasGlobeController { AtlasGlobeController() }

    func makeUIView(context: Context) -> SCNView {
        let c = context.coordinator
        c.onTap = onTap
        handle?.controller = c
        return c.makeView()
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        c.onTap = onTap
        handle?.controller = c
        if handle?.holdsTexture != true { c.set(texture: texture) }
        c.set(sheen: sheen)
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

/// The reveal's way to the globe of the current view.
@MainActor
final class AtlasGlobeHandle {
    weak var controller: AtlasGlobeController?
    /// While a reveal plays it sets the textures itself (the view's texture is the "after" one).
    var holdsTexture = false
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

    private static let minDistance: Float = 1.7  // closer, the 4096 px texture blurs: the country map takes over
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
        // blinn: the coating (sheen map) catches the light like foil as the globe turns
        m.lightingModel = .blinn
        m.specular.contents = UIColor(white: 0.1, alpha: 1)
        m.shininess = 0.32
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

    func set(texture: UIImage?, crossfade: Bool = false) {
        guard let texture, texture !== self.texture else { return }
        self.texture = texture
        guard crossfade, let v = view else {
            globe.geometry?.firstMaterial?.diffuse.contents = texture
            return
        }
        UIView.transition(with: v, duration: 0.6, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.globe.geometry?.firstMaterial?.diffuse.contents = texture },
                          completion: nil)
    }

    private var sheen: UIImage?

    func set(sheen: UIImage?) {
        guard let sheen, sheen !== self.sheen else { return }
        self.sheen = sheen
        globe.geometry?.firstMaterial?.specular.contents = sheen
        globe.geometry?.firstMaterial?.specular.intensity = 0.55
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
        fly(to: p, distance: min(distance, 2.4), duration: 0.8)
    }

    /// Turns `p` to the viewer at `distance` (the reveal may come much closer than pinching: 1.02 shows ~80 km).
    func fly(to p: AtlasPoint, distance d: Float, duration: Double, completion: (@MainActor @Sendable () -> Void)? = nil) {
        stopInertia()
        var lon = p.lon
        while lon - center.lon > 180 { lon -= 360 }
        while lon - center.lon < -180 { lon += 360 }
        center = AtlasPoint(lon: lon, lat: max(-80, min(80, p.lat)))
        distance = max(1.02, min(Self.maxDistance, d))
        guard duration > 0 else {
            apply()
            completion?()
            return
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = duration
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        if let completion {
            SCNTransaction.completionBlock = {
                Task { @MainActor in completion() }
            }
        }
        apply()
        SCNTransaction.commit()
    }

    /// Camera distance that shows an angle of `degrees` across the view's height.
    static func distance(showing degrees: Double) -> Float {
        let rad = degrees * .pi / 180
        return Float(1 + rad / (2 * tan(17 * .pi / 180)))
    }

    // MARK: reveal patches

    /// A layer over the globe showing `image` on the part of the sphere inside `box` (lon/lat), turning with it.
    /// `lift` orders the layers (the coating above the revealed place). The image needs a transparent margin of
    /// `margin` pixels: outside the box the edge colour (transparent) is repeated.
    func addPatch(_ image: CGImage, box: AtlasBox, margin: Int, lift: Float) -> SCNNode {
        let node = SCNNode(geometry: Self.patchSphere.copy() as? SCNGeometry)
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = image
        m.diffuse.wrapS = .clamp
        m.diffuse.wrapT = .clamp
        m.diffuse.mipFilter = .linear
        m.specular.contents = UIColor(white: lift > 0.0025 ? 0.5 : 0.05, alpha: 1)
        m.shininess = 0.32
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        // texture coordinates (u, v) of the sphere → the patch image's (pixel margin included)
        let pw = Double(image.width), ph = Double(image.height)
        let du = box.width / 360 * pw / (pw - 2 * Double(margin))
        let dv = box.height / 180 * ph / (ph - 2 * Double(margin))
        let u0 = (box.west + 180) / 360 - du * Double(margin) / pw
        let v0 = (90 - box.north) / 180 - dv * Double(margin) / ph
        var t = SCNMatrix4Identity
        t.m11 = Float(1 / du)
        t.m22 = Float(1 / dv)
        t.m41 = Float(-u0 / du)
        t.m42 = Float(-v0 / dv)
        m.diffuse.contentsTransform = t
        node.geometry?.firstMaterial = m
        node.scale = SCNVector3(1 + lift, 1 + lift, 1 + lift)
        node.renderingOrder = 2 + Int(lift * 1000)
        globe.addChildNode(node)
        return node
    }

    private static let patchSphere = AtlasGlobeController.sphere(rings: 128, segments: 256)

    /// Where a point of the globe is on screen (view points), nil on the far side.
    func screenPoint(_ p: AtlasPoint) -> CGPoint? {
        guard let v = view else { return nil }
        let lat = p.lat * .pi / 180, lon = p.lon * .pi / 180
        let local = SCNVector3(Float(cos(lat) * sin(lon) * 1.003), Float(sin(lat) * 1.003), Float(cos(lat) * cos(lon) * 1.003))
        let world = globe.presentation.convertPosition(local, to: nil)
        let cam = camera.presentation.worldPosition
        let toCam = SCNVector3(cam.x - world.x, cam.y - world.y, cam.z - world.z)
        guard world.x * toCam.x + world.y * toCam.y + world.z * toCam.z > 0 else { return nil }
        let s = v.projectPoint(world)
        return CGPoint(x: CGFloat(s.x), y: CGFloat(s.y))
    }

    var hostView: UIView? { view }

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
