import SceneKit
import SwiftUI
import UIKit
import NowfrogCore

/// The Atlas globe: one SceneKit sphere with one equirectangular texture (sea, land, visited places, borders, drawn on
/// the phone), and nothing floating above it. A new texture crossfades in (the shader mixes the old one out), so the
/// land never pops; the cached texture of last time is on the sphere from the first frame. The globe zooms only as close
/// as its texture stays sharp: a deeper pinch hands over to the flat map of the country under the centre. During a
/// reveal a sharp close-up of the place's neighbourhood is blended into the same sphere (no second surface).
///
/// Turning keeps north up (`AtlasGlobeCamera`): yaw is free, pitch stops at ±60°, a fling keeps turning and slows down,
/// pinch zooms within limits, a double tap goes back home (Italy), a tap gives the point under the finger.
struct AtlasGlobe: UIViewRepresentable {
    let controller: AtlasGlobeController
    let texture: UIImage?
    let dark: Bool

    func makeUIView(context: Context) -> AtlasSceneView {
        controller.makeView()
    }

    func updateUIView(_ view: AtlasSceneView, context: Context) {
        // the first texture at once (the cached one of last time), every later one crossfades in
        if !controller.holdsTexture { controller.set(texture: texture, crossfade: true) }
        controller.set(dark: dark)
    }

    static func dismantleUIView(_ view: AtlasSceneView, coordinator: ()) {
        view.controller?.stopMotion()
    }
}

/// The SCNView, telling its controller its size (the camera maths works in its points).
final class AtlasSceneView: SCNView {
    weak var controller: AtlasGlobeController?

    override func layoutSubviews() {
        super.layoutSubviews()
        controller?.viewDidLayout(bounds.size)
    }
}

@MainActor
final class AtlasGlobeController: NSObject, UIGestureRecognizerDelegate {
    var onTap: ((AtlasPoint) -> Void)?
    /// The camera came to rest (after a drag, a fling, a pinch or a flight): time to draw the detail level.
    var onSettled: ((AtlasGlobeCamera) -> Void)?
    /// A pinch past the globe's closest zoom: the point at the centre and about the area the fingers asked for.
    var onDeepZoom: ((AtlasPoint, AtlasBox) -> Void)?
    /// False while a place is being scratched: the globe stays still under the card.
    var interactive = true {
        didSet { gestures.forEach { $0.isEnabled = interactive } }
    }
    /// While the reveal or the replay sets the textures itself.
    var holdsTexture = false
    /// The sky behind, drifting a little as the globe turns.
    weak var starfield: AtlasStarfieldView? {
        didSet { starfield?.follow(lon: camera.lon, lat: camera.lat) }
    }

    private(set) var camera = AtlasGlobeCamera()
    /// Coin, coating card and flourish go here: same coordinates as the camera's screen points.
    let overlay = AtlasOverlayView(frame: .zero)

    private let globe = SCNNode()
    private let halo = SCNNode()
    private let cameraNode = SCNNode()
    private weak var view: AtlasSceneView?
    private var texture: UIImage?
    private var dark: Bool?
    private var gestures: [UIGestureRecognizer] = []

    private var velocity = CGPoint.zero
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var flight: (from: AtlasGlobeCamera, to: AtlasGlobeCamera, start: CFTimeInterval, duration: Double,
                         done: (@MainActor () -> Void)?)?
    private var pinchStart = AtlasGlobeCamera.homeDistance
    private var laidOut = false
    private var detailFade: (from: Float, to: Float, start: CFTimeInterval)?
    private var textureFade: CFTimeInterval?
    private var handedOver = false
    private var detailAlpha: Float = 0
    /// The area the detail texture covers (nil: none shown).
    private(set) var detailBox: AtlasBox?

    var hostView: UIView? { view }

    func makeView() -> AtlasSceneView {
        if let v = view { return v }
        let v = AtlasSceneView(frame: .zero)
        v.controller = self
        v.backgroundColor = .clear
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 60
        v.isPlaying = false
        let scene = SCNScene()
        v.scene = scene

        globe.geometry = Self.sphere()
        let m = SCNMaterial()
        m.lightingModel = .lambert
        // an image from the start: the shader reads the texture coordinates SceneKit only has with a texture
        m.diffuse.contents = Self.placeholder
        m.diffuse.mipFilter = .linear
        m.diffuse.minificationFilter = .linear
        m.diffuse.magnificationFilter = .linear
        m.diffuse.maxAnisotropy = 16
        m.diffuse.wrapS = .repeat
        m.diffuse.wrapT = .clamp
        m.isDoubleSided = false
        m.shaderModifiers = [.surface: Self.detailShader]
        m.setValue(SCNMaterialProperty(contents: Self.blank), forKey: "detailTexture")
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "detailBox")
        m.setValue(NSNumber(value: Float(0)), forKey: "detailAlpha")
        m.setValue(SCNMaterialProperty(contents: Self.placeholder), forKey: "previousTexture")
        m.setValue(NSNumber(value: Float(1)), forKey: "textureMix")
        globe.geometry?.firstMaterial = m
        scene.rootNode.addChildNode(globe)

        let shell = SCNSphere(radius: 1.04)
        shell.segmentCount = 96
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.diffuse.contents = UIColor.black
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        hm.readsFromDepthBuffer = true
        hm.shaderModifiers = [.fragment: Self.rim]
        shell.firstMaterial = hm
        halo.geometry = shell
        halo.renderingOrder = 10
        scene.rootNode.addChildNode(halo)

        // soft light from the viewer's side: the globe reads round, nothing is ever in the dark
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 700
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 420
        sun.eulerAngles = SCNVector3(-0.35, -0.3, 0)
        scene.rootNode.addChildNode(sun)

        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = CGFloat(camera.fieldOfView)
        cam.zNear = 0.002
        cam.zFar = 20
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)
        v.pointOfView = cameraNode

        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.require(toFail: double)
        let all: [UIGestureRecognizer] = [pan, pinch, double, tap]
        for g in all {
            g.delegate = self
            v.addGestureRecognizer(g)
        }
        gestures = all

        overlay.frame = v.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.addSubview(overlay)
        view = v
        apply()
        return v
    }

    func viewDidLayout(_ size: CGSize) {
        guard size.width > 1, size.height > 1,
              Double(size.width) != camera.width || Double(size.height) != camera.height else { return }
        let wasHome = !laidOut || abs(camera.distance - camera.wholeGlobeDistance()) < 0.01
        camera.width = Double(size.width)
        camera.height = Double(size.height)
        // the home distance depends on the view's shape: the whole globe with sky around it
        if wasHome { camera.distance = camera.wholeGlobeDistance() }
        camera.distance = camera.clampedDistance(camera.distance)
        laidOut = true
        apply()
    }

    // MARK: textures

    /// A new texture; with `crossfade` the old one fades out over half a second in the shader (the first texture
    /// crossfades from the plain sea of the placeholder).
    func set(texture: UIImage?, crossfade: Bool = false) {
        guard let texture, texture !== self.texture, let m = globe.geometry?.firstMaterial else { return }
        let old = self.texture ?? Self.placeholder
        let first = self.texture == nil && !laidOut
        self.texture = texture
        guard crossfade, !first else {
            m.diffuse.contents = texture
            m.setValue(NSNumber(value: Float(1)), forKey: "textureMix")
            textureFade = nil
            return
        }
        m.setValue(SCNMaterialProperty(contents: old), forKey: "previousTexture")
        m.setValue(NSNumber(value: Float(0)), forKey: "textureMix")
        m.diffuse.contents = texture
        textureFade = CACurrentMediaTime()
        startLink()
    }

    func set(dark: Bool) {
        guard dark != self.dark else { return }
        self.dark = dark
        let c: (Float, Float, Float) = dark ? (0.30, 0.52, 0.95) : (0.55, 0.78, 1.0)
        halo.geometry?.firstMaterial?.setValue(NSValue(scnVector3: SCNVector3(c.0, c.1, c.2)), forKey: "rimColor")
    }

    /// The sharp texture of `box` blended into the sphere (`image` covers the box exactly, north up).
    func set(detail image: UIImage, box: AtlasBox, animated: Bool = true) {
        guard let m = globe.geometry?.firstMaterial else { return }
        let u0 = (box.west + 180) / 360, v0 = (90 - box.north) / 180
        let u1 = (box.east + 180) / 360, v1 = (90 - box.south) / 180
        m.setValue(SCNMaterialProperty(contents: image), forKey: "detailTexture")
        m.setValue(NSValue(scnVector4: SCNVector4(Float(u0), Float(v0), Float(u1), Float(v1))), forKey: "detailBox")
        detailBox = box
        if !animated {
            detailFade = nil
            setDetailAlpha(1)
        } else if detailAlpha >= 1 {
            // already shown: the new image replaces the old at once (same place, sharper or newer)
            nudge()
        } else {
            fadeDetail(to: 1)
        }
    }

    /// Back to the world texture alone (zoomed out).
    func hideDetail() {
        guard detailAlpha > 0 || detailFade != nil else { return }
        fadeDetail(to: 0)
    }

    private func fadeDetail(to target: Float) {
        detailFade = (detailAlpha, target, CACurrentMediaTime())
        startLink()
    }

    private func setDetailAlpha(_ a: Float) {
        detailAlpha = a
        globe.geometry?.firstMaterial?.setValue(NSNumber(value: a), forKey: "detailAlpha")
    }

    /// A frame or two of rendering after a change SceneKit does not watch (shader values).
    private func nudge() {
        detailFade = (detailAlpha, detailAlpha, CACurrentMediaTime())
        startLink()
    }

    // MARK: camera

    /// The globe turned to the camera: Rx(lat) · Ry(-lon), the camera on +Z.
    private func apply() {
        let yaw = simd_quatf(angle: Float(-camera.lon * .pi / 180), axis: SIMD3<Float>(0, 1, 0))
        let pitch = simd_quatf(angle: Float(camera.lat * .pi / 180), axis: SIMD3<Float>(1, 0, 0))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        globe.simdOrientation = pitch * yaw
        cameraNode.simdPosition = SIMD3<Float>(0, 0, Float(camera.distance))
        SCNTransaction.commit()
        starfield?.follow(lon: camera.lon, lat: camera.lat)
    }

    /// Where a point of the globe is on screen (this view's points); `visible` false on the far side.
    func screen(_ p: AtlasPoint) -> AtlasGlobeCamera.ScreenPoint { camera.screen(p) }

    /// Flies to `target` (eased, zooming out a little on long flights); `completion` once there.
    func fly(to target: AtlasGlobeCamera, duration: Double = 0.9, completion: (@MainActor () -> Void)? = nil) {
        velocity = .zero
        if let f = flight {
            flight = nil
            f.done?()
        }
        var t = target
        t.width = camera.width
        t.height = camera.height
        guard duration > 0 else {
            camera = t
            apply()
            completion?()
            settled()
            return
        }
        flight = (camera, t, CACurrentMediaTime(), duration, completion)
        startLink()
    }

    func flyAndWait(to target: AtlasGlobeCamera, duration: Double = 0.9) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            fly(to: target, duration: duration) { c.resume() }
        }
    }

    /// The camera on a place, keeping this view's size.
    func framing(_ box: AtlasBox, fill: Double = 0.7, minDistance: Double = AtlasGlobeCamera.minDistance) -> AtlasGlobeCamera {
        camera.framing(box, fill: fill, minDistance: minDistance)
    }

    /// Home: Italy, at the usual distance.
    func goHome(animated: Bool = true) {
        var c = camera
        c.lon = AtlasGlobeCamera.home.lon
        c.lat = AtlasGlobeCamera.home.lat
        c.distance = camera.wholeGlobeDistance()
        fly(to: c, duration: animated ? 0.9 : 0)
    }

    func stopMotion() {
        link?.invalidate()
        link = nil
        view?.isPlaying = false
        velocity = .zero
        if let f = flight {
            flight = nil
            f.done?()
        }
    }

    private func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        lastTick = CACurrentMediaTime()
        link = l
        // SceneKit draws every frame while something moves, and rests otherwise
        view?.isPlaying = true
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(1.0 / 30, max(1.0 / 240, now - lastTick))
        lastTick = now
        var busy = false
        if let f = flight {
            let t = min(1, (now - f.start) / f.duration)
            let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            camera = AtlasGlobeCamera.interpolate(f.from, f.to, e)
            apply()
            if t >= 1 {
                camera = f.to
                apply()
                flight = nil
                f.done?()
                settled()
            } else {
                busy = true
            }
        } else if hypot(velocity.x, velocity.y) > 4 {
            // a fling: the turn slows down by itself (frame-rate independent)
            camera = camera.dragged(dx: Double(velocity.x) * dt, dy: Double(velocity.y) * dt)
            apply()
            let k = CGFloat(exp(-3.2 * dt))
            velocity = CGPoint(x: velocity.x * k, y: velocity.y * k)
            busy = true
            if hypot(velocity.x, velocity.y) <= 4 {
                velocity = .zero
                settled()
            }
        }
        if let start = textureFade {
            let t = min(1, (now - start) / 0.55)
            let e = Float(t * t * (3 - 2 * t))
            globe.geometry?.firstMaterial?.setValue(NSNumber(value: e), forKey: "textureMix")
            if t >= 1 { textureFade = nil } else { busy = true }
        }
        if let d = detailFade {
            let t = Float(min(1, (now - d.start) / 0.3))
            setDetailAlpha(d.from + (d.to - d.from) * t)
            if t >= 1 {
                detailFade = nil
                if d.to == 0 { detailBox = nil }
            } else {
                busy = true
            }
        }
        if !busy {
            link?.invalidate()
            link = nil
            view?.isPlaying = false
        }
    }

    private func settled() {
        onSettled?(camera)
    }

    // MARK: gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // drag and pinch together, like Maps
        (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
            || (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            if let f = flight {
                flight = nil
                f.done?()
            }
            velocity = .zero
        case .changed:
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            camera = camera.dragged(dx: Double(t.x), dy: Double(t.y))
            apply()
        case .ended, .cancelled:
            let v = g.velocity(in: g.view)
            // a gentle fling, not a spin; mostly sideways (the pitch is the axis that tips the globe over)
            let cap: CGFloat = 2600
            velocity = CGPoint(x: max(-cap, min(cap, v.x)), y: max(-cap, min(cap, v.y)) * 0.6)
            if hypot(velocity.x, velocity.y) > 60 {
                startLink()
            } else {
                velocity = .zero
                settled()
            }
        default:
            break
        }
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            if let f = flight {
                flight = nil
                f.done?()
            }
            pinchStart = camera.distance
            handedOver = false
        case .changed:
            camera = camera.pinched(from: pinchStart, scale: Double(g.scale))
            apply()
            // past the globe's closest zoom: the flat map of the country under the centre
            if !handedOver, onDeepZoom != nil, camera.asksForFlatMap(pinchFrom: pinchStart, scale: Double(g.scale)),
               let centre = camera.point(atScreen: camera.width / 2, camera.height / 2) {
                handedOver = true
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                let tall = AtlasGlobeCamera.closestDegrees * 0.6
                let wide = tall * camera.width / max(camera.height, 1) / max(cos(centre.lat * .pi / 180), 0.2)
                onDeepZoom?(centre, AtlasBox(west: centre.lon - wide / 2, south: centre.lat - tall / 2,
                                             east: centre.lon + wide / 2, north: centre.lat + tall / 2))
            }
        case .ended, .cancelled:
            settled()
        default:
            break
        }
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: g.view)
        guard let point = camera.point(atScreen: Double(p.x), Double(p.y)) else { return }
        onTap?(point)
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        goHome()
    }

    // MARK: geometry

    /// A UV sphere whose texture coordinates are exactly the equirectangular projection: lon 0 faces +Z,
    /// u = (lon + 180) / 360, v = (90 - lat) / 180 (the maths of `AtlasGlobeCamera.local`).
    static func sphere(rings: Int = 128, segments: Int = 256) -> SCNGeometry {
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
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nor),
                                     SCNGeometrySource(textureCoordinates: uv)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// Grey until the first texture is drawn.
    private static let placeholder: UIImage = {
        let f = UIGraphicsImageRendererFormat()
        f.opaque = true
        f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 2), format: f).image { ctx in
            UIColor(red: 0.37, green: 0.62, blue: 0.86, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        }
    }()

    /// 2 × 2 transparent texture: the detail slot before the first detail.
    private static let blank: UIImage = {
        let f = UIGraphicsImageRendererFormat()
        f.opaque = false
        f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2), format: f).image { _ in }
    }()

    /// The previous texture mixed out while a new one fades in (`textureMix` 0 → 1); then the close-up of a reveal:
    /// inside `detailBox` (u0, v0, u1, v1) the sharp texture replaces the world one, fading out over the last few
    /// percent of the box so its edge never shows.
    static let detailShader = """
    #pragma arguments
    texture2d<float, access::sample> detailTexture;
    texture2d<float, access::sample> previousTexture;
    float4 detailBox;
    float detailAlpha;
    float textureMix;
    #pragma body
    if (textureMix < 0.999) {
        constexpr sampler previousSampler(coord::normalized, filter::linear, address::repeat);
        float4 before = previousTexture.sample(previousSampler, _surface.diffuseTexcoord);
        _surface.diffuse = float4(mix(before.rgb, _surface.diffuse.rgb, textureMix), _surface.diffuse.a);
    }
    if (detailAlpha > 0.001) {
        float2 uvd = _surface.diffuseTexcoord;
        float2 boxSize = detailBox.zw - detailBox.xy;
        if (boxSize.x > 0.0 && boxSize.y > 0.0) {
            float2 d = (uvd - detailBox.xy) / boxSize;
            if (d.x >= 0.0 && d.x <= 1.0 && d.y >= 0.0 && d.y <= 1.0) {
                constexpr sampler detailSampler(coord::normalized, filter::linear, address::clamp_to_edge);
                float4 c = detailTexture.sample(detailSampler, d);
                float edge = min(min(d.x, 1.0 - d.x), min(d.y, 1.0 - d.y));
                float k = smoothstep(0.0, 0.04, edge) * detailAlpha * c.a;
                _surface.diffuse = float4(mix(_surface.diffuse.rgb, c.rgb, k), _surface.diffuse.a);
            }
        }
    }
    """

    /// Additive rim of the shell around the globe: strongest at the silhouette, nothing in the middle.
    static let rim = """
    #pragma arguments
    float3 rimColor;
    #pragma transparent
    #pragma body
    float3 n = normalize(_surface.normal);
    float3 v = normalize(_surface.view);
    float rim = 1.0 - clamp(abs(dot(n, v)), 0.0, 1.0);
    float a = pow(rim, 3.0) * 0.8;
    _output.color = float4(rimColor * a, a);
    """
}

/// A transparent view over the globe (and the flat map) for the scratch card, the coin and the flourish. It lets
/// touches through unless a card is up.
final class AtlasOverlayView: UIView {
    /// Touches are taken only while a card is being scratched.
    var takesTouches = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        takesTouches && super.point(inside: point, with: event)
    }
}
