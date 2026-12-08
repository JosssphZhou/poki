// swiftc native/ios-app/Poki/Bear/{BearSleeveFit,BearIdle,BearEyeBounds}.swift scripts/wardrobe-gen/render-frames.swift -o /tmp/render-frames
// /tmp/render-frames <Bear/Model> <headwear> <garment> <directory> <before|sequence|thumbnails>.
import CoreGraphics
import Foundation
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers

typealias RenderError = CocoaError

func image(at url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let result = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw RenderError(.fileReadCorruptFile) }
    return result
}

func save(_ texture: MTLTexture, to file: URL) throws {
    let w = texture.width, h = texture.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    texture.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let frame = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info, provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
    context.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw RenderError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(dest, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { throw RenderError(.fileWriteUnknown) }
}

@MainActor
func render() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 5, ["before", "sequence", "thumbnails"].contains(args[4]) else { throw RenderError(.fileReadInvalidFileName) }
    let model = URL(fileURLWithPath: args[0]), directory = URL(fileURLWithPath: args[3])
    let bear = try await Entity(contentsOf: model.appending(path: "PokiBear.usdz"))
    let r = try RealityRenderer()
    r.entities.append(bear)
    let camera = PerspectiveCamera()
    camera.camera.fieldOfViewOrientation = .vertical
    camera.camera.near = 0.05
    camera.camera.far = 100
    r.entities.append(camera)
    r.activeCamera = camera
    r.lighting.resource = try await EnvironmentResource(equirectangular: image(at: model.appending(path: "PokiBear-light.png")), withName: "Bear")
    r.lighting.intensityExponent = 0
    r.cameraSettings.isToneMappingEnabled = false
    r.cameraSettings.antialiasing = .multisample4X
    r.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 0))
    let clothes = model.appending(path: "Outfits")
    let light = Entity()
    let environment = try await EnvironmentResource(equirectangular: image(at: clothes.appending(path: "BearOutfit-light.png")), withName: "Wardrobe")
    light.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: 0.55))
    r.entities.append(light)
    func descendants(_ root: Entity) -> [Entity] { [root] + root.children.flatMap(descendants) }
    let body = descendants(bear)
    let animations = body.flatMap { e in e.availableAnimations.map { e.playAnimation($0, startsPaused: true) } }
    guard !animations.isEmpty, let skin = body.compactMap({ $0 as? ModelEntity }).first(where: {
        $0.jointNames.contains { $0.hasSuffix("Forearm_L") }
    }) else { throw RenderError(.fileReadCorruptFile) }
    var bindings: [(ModelEntity, [Int], BearSleeveFit?)] = []
    var pieces: [Entity] = []
    for key in args[1...2] {
        let piece = try await Entity(contentsOf: clothes.appending(path: "BearOutfit-\(key).usdz"))
        pieces.append(piece)
        r.entities.append(piece)
        let models = descendants(piece).compactMap { $0 as? ModelEntity }.filter { !$0.jointNames.isEmpty }
        guard !models.isEmpty else { throw RenderError(.fileReadCorruptFile) }
        for mesh in models {
            let indices = mesh.jointNames.compactMap { skin.jointNames.firstIndex(of: $0) }
            guard indices.count == mesh.jointNames.count else { throw RenderError(.fileReadCorruptFile) }
            mesh.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light))
            let sleeve = key == args[2] ? BearSleeveFit(model: mesh, joints: skin.jointNames) : nil
            bindings.append((mesh, indices, sleeve))
        }
    }
    func dress() {
        let joints = skin.jointTransforms
        for (mesh, indices, sleeve) in bindings {
            mesh.jointTransforms = indices.map { joints[$0] }
            sleeve?.apply(to: mesh, joints: joints)
        }
    }
    func pose(_ frame: Int) throws {
        for a in animations { a.time = Double(frame) / 30 }
        try r.update(0)
        dress()
    }
    let device = MTLCreateSystemDefaultDevice()!
    func snapshot(_ name: String, size: Int = 1440, angle: Float = 0, height: Float = 0.73,
                  span: Float = 1.70, width: Int? = nil) async throws {
        let theta = angle * .pi / 180
        camera.look(at: [0,height,0], from: [3.5 * sin(theta),height,3.5 * cos(theta)], relativeTo: nil)
        camera.camera.fieldOfViewInDegrees = 2 * atan(span / 7) * 180 / .pi
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width ?? size, height: size, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let texture = device.makeTexture(descriptor: desc)!
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        for _ in 0..<2 {
            let finished = DispatchSemaphore(value: 0)
            try r.updateAndRender(deltaTime: 0, cameraOutput: output, onComplete: { _ in finished.signal() })
            while finished.wait(timeout: .now()) == .timedOut { try await Task.sleep(for: .milliseconds(1)) }
        }
        try save(texture, to: directory.appending(path: name + ".png"))
    }
    try pose(95)
    if args[4] == "thumbnails" {
        try await snapshot("set", size: 180, height: 0.9, span: 7 * tan(19.458 * .pi / 360))
        pieces[0].isEnabled = false
        try await snapshot("garment", size: 144, height: 0.9, span: 7 * tan(19.458 * .pi / 360))
        return
    }
    try await snapshot("static/front-f095")
    try await snapshot("static/side-f095", angle: 82)
    try await snapshot("static/idle-f095-2x", height: 0.48, span: 0.85, width: 2160)
    let frames = args[4] == "before" ? [42] : Array(20...105)
    for f in frames {
        try pose(f)
        let folder = f < 95 ? "wave" : "idle"
        let name = String(format: "f%03d", f)
        try await snapshot("\(folder)/\(name)")
        try await snapshot("\(folder)-2x/\(name)", height: 0.61, span: 0.85, width: 2160)
    }
    // Procedural idle gestures use the same joint driver and authored wave apex as the application.
    let gestureSkins = body.compactMap { $0 as? ModelEntity }.filter { !$0.jointNames.isEmpty }
    try pose(42)
    let hello = gestureSkins.map(\.jointTransforms)
    try pose(95)
    let standing = gestureSkins.map(\.jointTransforms)
    animations.forEach { $0.stop() }
    try r.update(0)
    var stretch = BearIdle.Pose()
    stretch.arms = 1
    stretch.smile = 1
    stretch.headPitch = -0.14
    var scratch = BearIdle.Pose()
    scratch.scratch = 1
    for (name, gesture) in [("stretch", stretch), ("scratch", scratch)] {
        for (i, model) in gestureSkins.enumerated() {
            guard let driver = BearIdleJoints(names: model.jointNames) else { continue }
            var joints = standing[i]
            driver.show(gesture, from: hello[i], in: &joints)
            driver.apply(gesture, to: &joints)
            model.jointTransforms = joints
        }
        dress()
        try await snapshot("static/" + name)
        try await snapshot("static/" + name + "-2x", height: 0.61, span: 0.85, width: 2160)
    }
}
@main
struct RenderFrames {
    static func main() async throws { try await render() }
}
