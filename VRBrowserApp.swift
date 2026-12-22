import SwiftUI
import WebKit
import CoreMotion
import SceneKit

@main
struct VRBrowserApp: App {
    var body: some Scene { WindowGroup { StartView() } }
}

struct StartView: View {
    @State private var address = "https://www.google.com"
    @State private var started = false

    var body: some View {
        if started {
            VRView(model: VRModel(address: address))
        } else {
            VStack(spacing: 20) {
                Text("VR Браузер").font(.largeTitle)
                TextField("Адрес сайта", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                Button("Старт (вставь телефон в бокс)") { started = true }
                    .buttonStyle(.borderedProminent)
            }.padding(40)
        }
    }
}

@MainActor
final class VRModel: ObservableObject {
    static let size = CGSize(width: 800, height: 500)
    let buttons = ["Назад", "Домой", "Вверх", "Вниз", "Центр", "Экран"]
    let web = WKWebView(frame: CGRect(origin: .zero, size: VRModel.size))
    let world = World()
    private let motion = CMMotionManager()
    private let home: URL
    private var timer: Timer?
    private var busy = false
    private var anchor = CGPoint.zero
    private var fired = false

    @Published var image = UIImage()
    @Published var offset = CGSize.zero
    @Published var progress = 0.0
    @Published var vr = true

    init(address: String) {
        let text = address.contains("://") ? address : "https://" + address
        home = URL(string: text) ?? URL(string: "https://www.google.com")!
    }

    var gaze: CGPoint { CGPoint(x: 400 - offset.width, y: 295 - offset.height) }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        web.load(URLRequest(url: home))
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let r = data?.rotationRate else { return }
            Task { @MainActor in
                guard let self else { return }
                let k = 600.0 / 60   // чувствительность
                var x = self.offset.width + r.x * k
                let half = 600 * Double.pi   // полный круг 360°
                if x > half { x -= 2 * half }
                if x < -half { x += 2 * half }
                self.offset.width = x
                self.offset.height = min(800, max(-800, self.offset.height - r.y * k))
                self.world.look(yaw: self.offset.width / 600, pitch: self.offset.height / 600)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard vr else { progress = 0; fired = true; return }
        if !busy {
            busy = true
            web.takeSnapshot(with: nil) { [weak self] img, _ in
                if let img { self?.image = img }
                self?.busy = false
            }
        }
        // Клик взглядом: смотри в одну точку 1,5 секунды
        let p = gaze
        if hypot(p.x - anchor.x, p.y - anchor.y) > 30 {
            anchor = p; progress = 0; fired = false
        } else if !fired {
            progress += 0.05 / 1.5
            if progress >= 1 { click(p); fired = true; progress = 0 }
        }
    }

    private func click(_ p: CGPoint) {
        guard p.x >= 0, p.x <= 800, p.y >= 0, p.y <= 590 else { return }
        if p.y <= 500 {
            web.evaluateJavaScript("""
            var e = document.elementFromPoint(\(p.x / 800) * innerWidth, \(p.y / 500) * innerHeight);
            if (e) { e.focus(); e.click(); }
            """)
            return
        }
        switch min(5, Int(p.x / (800.0 / 6))) {
        case 0: web.goBack()
        case 1: web.load(URLRequest(url: home))
        case 2: web.evaluateJavaScript("window.scrollBy(0, -300)")
        case 3: web.evaluateJavaScript("window.scrollBy(0, 300)")
        case 4: offset = .zero
        default: vr = false
        }
    }
}

final class Box: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }
}

struct WebHost: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> Box {
        let box = Box()
        box.addSubview(web)
        return box
    }
    func updateUIView(_ view: Box, context: Context) {}
}

struct VRView: View {
    @StateObject var model: VRModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // в VR страница скрыта под чёрным фоном, в режиме экрана открыта на весь дисплей
            WebHost(web: model.web)
                .frame(width: model.vr ? 800 : nil, height: model.vr ? 500 : nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if model.vr {
                Color.black.ignoresSafeArea()
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        eye(model.world.left, width: geo.size.width / 2, height: geo.size.height)
                        eye(model.world.right, width: geo.size.width / 2, height: geo.size.height)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.offset = .zero }
                .onLongPressGesture { model.vr = false }
                .ignoresSafeArea()
            } else {
                HStack {
                    Button("Назад") { model.web.goBack() }
                    Button("VR") { model.offset = .zero; model.vr = true }
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
        }
        .statusBarHidden()
        .onAppear { model.start() }
    }

    func eye(_ camera: SCNNode, width: CGFloat, height: CGFloat) -> some View {
        let scale = width * 0.9 / 800
        return ZStack {
            SceneView(scene: model.world.scene, pointOfView: camera, options: [.rendersContinuously])
                .allowsHitTesting(false)
                .onAppear { camera.camera?.fieldOfView = 2 * atan(height / (1200 * scale)) * 180 / .pi }

            VStack(spacing: 0) {
                Image(uiImage: model.image).resizable().frame(width: 800, height: 500)
                HStack(spacing: 0) {
                    ForEach(model.buttons, id: \.self) { name in
                        Text(name).font(.system(size: 30, weight: .bold))
                            .frame(width: 800.0 / 6, height: 90)
                            .background(Color(white: 0.2))
                            .border(Color.gray)
                    }
                }
            }
            .foregroundColor(.white)
            .scaleEffect(scale)
            .offset(x: model.offset.width * scale, y: model.offset.height * scale)

            Circle().fill(Color.cyan).frame(width: 8, height: 8)
            Circle().trim(from: 0, to: model.progress)
                .stroke(Color.cyan, lineWidth: 3).frame(width: 24, height: 24)
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

// Виртуальное пространство вокруг пользователя
final class World {
    let scene = SCNScene()
    let left = SCNNode()
    let right = SCNNode()
    private let head = SCNNode()
    private let neck = SCNNode()

    init() {
        scene.background.contents = UIColor(red: 0.02, green: 0.03, blue: 0.1, alpha: 1)
        for (camera, x) in [(left, -0.032), (right, 0.032)] {
            camera.camera = SCNCamera()
            camera.camera?.zFar = 200
            camera.position.x = Float(x)
            neck.addChildNode(camera)
        }
        head.addChildNode(neck)
        scene.rootNode.addChildNode(head)

        // сетка на полу
        for i in -20...20 {
            add(SCNBox(width: 0.03, height: 0.01, length: 40, chamferRadius: 0), .systemTeal, Float(i), -1.6, 0)
            add(SCNBox(width: 40, height: 0.01, length: 0.03, chamferRadius: 0), .systemTeal, 0, -1.6, Float(i))
        }
        // звёзды
        for _ in 0..<250 {
            let a = Float.random(in: 0..<(2 * .pi))
            let h = Float.random(in: 0.05...1.5)
            add(SCNSphere(radius: 0.12), .white, 60 * cos(h) * cos(a), 60 * sin(h), 60 * cos(h) * sin(a))
        }
        // горы по кругу
        for i in 0..<24 {
            let a = Float(i) / 24 * 2 * .pi
            let tall = CGFloat.random(in: 3...9)
            add(SCNPyramid(width: 10, height: tall, length: 10), .systemIndigo, 35 * cos(a), -1.6, 35 * sin(a))
        }
    }

    private func add(_ shape: SCNGeometry, _ color: UIColor, _ x: Float, _ y: Float, _ z: Float) {
        shape.firstMaterial?.diffuse.contents = color
        shape.firstMaterial?.lightingModel = .constant
        let node = SCNNode(geometry: shape)
        node.position = SCNVector3(x, y, z)
        scene.rootNode.addChildNode(node)
    }

    func look(yaw: Double, pitch: Double) {
        head.eulerAngles.y = Float(yaw)
        neck.eulerAngles.x = Float(pitch)
    }
}
