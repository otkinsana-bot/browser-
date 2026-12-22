import SwiftUI
import WebKit
import CoreMotion
import SceneKit
import GameController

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
    let buttons = ["Назад", "Домой", "Вверх", "Вниз", "Плей", "Центр", "Экран"]
    let web = VRModel.makeWeb()      // левый глаз и звук
    let web2 = VRModel.makeWeb()     // правый глаз, без звука
    private var ticks = 0
    private var copied: URL?
    let world = World()
    private let motion = CMMotionManager()
    private let home: URL
    private var timer: Timer?
    private var anchor = CGPoint.zero
    private var fired = false

    @Published var offset = CGSize.zero
    @Published var progress = 0.0
    @Published var vr = true
    @Published var zoom: CGFloat = 1
    @Published var ipd: CGFloat = 0
    @Published var status = "--"
    private var dark = false
    private var padA = false
    private var padB = false

    init(address: String) {
        let text = address.contains("://") ? address : "https://" + address
        home = URL(string: text) ?? URL(string: "https://www.google.com")!
    }

    var gaze: CGPoint { CGPoint(x: 400 - offset.width / zoom, y: 295 - offset.height / zoom) }

    static func makeWeb() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true              // видео внутри страницы, а не в плеере iOS
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsPictureInPictureMediaPlayback = false
        c.userContentController.addUserScript(WKUserScript(source: """
            new MutationObserver(function(){
              document.querySelectorAll('video').forEach(function(v){ v.setAttribute('playsinline','') })
            }).observe(document, {childList:true, subtree:true});
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        return WKWebView(frame: CGRect(origin: .zero, size: VRModel.size), configuration: c)
    }

    // правая копия повторяет левую: адрес, прокрутку и время видео
    private func sync() {
        if let url = web.url, url != copied { copied = url; web2.load(URLRequest(url: url)) }
        web2.scrollView.contentOffset = web.scrollView.contentOffset
        ticks += 1
        if ticks % 20 == 1 {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let time = Date().formatted(date: .omitted, time: .shortened)
            status = "\(time) \(Int(max(0, UIDevice.current.batteryLevel) * 100))%"
        }
        if ticks % 10 == 5 { applyTheme() }
        guard ticks % 10 == 0 else { return }
        web.evaluateJavaScript("(function(){var v=document.querySelector('video');return v?[v.paused?1:0,v.currentTime]:null})()") { [weak self] result, _ in
            guard let a = result as? [Double], a.count == 2 else { return }
            self?.web2.evaluateJavaScript("""
            var v = document.querySelector('video');
            if (v) { v.muted = true;
              if (\(a[0]) == 1) v.pause(); else v.play();
              if (Math.abs(v.currentTime - \(a[1])) > 0.3) v.currentTime = \(a[1]); }
            """)
        }
    }

    private func applyTheme() {
        let css = dark ? "html{filter:invert(1) hue-rotate(180deg);background:#fff} img,video{filter:invert(1) hue-rotate(180deg)}" : ""
        let js = """
        var s = document.getElementById('vrdark');
        if (!s) { s = document.createElement('style'); s.id = 'vrdark'; document.documentElement.appendChild(s); }
        s.textContent = '\(css)';
        """
        web.evaluateJavaScript(js)
        web2.evaluateJavaScript(js)
    }

    // Bluetooth-геймпад: левый стик скролл, правый двигает экран, A клик, B назад, Y центр
    private func gamepad() {
        guard let pad = GCController.controllers().first?.extendedGamepad else { return }
        let scroll = Double(pad.leftThumbstick.yAxis.value)
        if abs(scroll) > 0.15 { web.evaluateJavaScript("window.scrollBy(0, \(-scroll * 40))") }
        let x = Double(pad.rightThumbstick.xAxis.value), y = Double(pad.rightThumbstick.yAxis.value)
        if abs(x) > 0.15 { offset.width -= x * 20 }
        if abs(y) > 0.15 { offset.height += y * 20 }
        if pad.buttonA.isPressed && !padA { click(gaze) }
        if pad.buttonB.isPressed && !padB { web.goBack() }
        if pad.buttonY.isPressed { offset = .zero }
        padA = pad.buttonA.isPressed
        padB = pad.buttonB.isPressed
    }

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
        sync()
        gamepad()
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
        guard p.x >= 0, p.x <= 800, p.y >= 0, p.y <= 680 else { return }
        if p.y <= 500 {
            let js = """
            var e = document.elementFromPoint(\(p.x / 800) * innerWidth, \(p.y / 500) * innerHeight);
            if (e) { e.focus(); e.click(); }
            """
            web.evaluateJavaScript(js)
            web2.evaluateJavaScript(js)
            return
        }
        let cell = min(6, Int(p.x / (800.0 / 7)))
        if p.y > 590 {
            switch cell {
            case 0: zoom = max(0.6, zoom - 0.1)
            case 1: zoom = min(1.6, zoom + 0.1)
            case 2: ipd = max(-30, ipd - 4)
            case 3: ipd = min(30, ipd + 4)
            case 4: dark.toggle(); applyTheme()
            case 5: world.decor.isHidden.toggle()
            default: break
            }
            return
        }
        switch cell {
        case 0: web.goBack()
        case 1: web.load(URLRequest(url: home))
        case 2: web.evaluateJavaScript("window.scrollBy(0, -300)")
        case 3: web.evaluateJavaScript("window.scrollBy(0, 300)")
        case 4: web.evaluateJavaScript("var v=document.querySelector('video'); if(v){v.muted=false; v.paused?v.play():v.pause()}")
        case 5: offset = .zero
        default: vr = false
        }
    }
}

final class Box: UIView {
    var fixed = false   // в VR страница 800x500, уменьшенная под размер окна
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let web = subviews.first else { return }
        web.transform = .identity
        web.bounds = CGRect(origin: .zero, size: fixed ? VRModel.size : bounds.size)
        web.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if fixed { web.transform = CGAffineTransform(scaleX: bounds.width / 800, y: bounds.width / 800) }
    }
}

struct WebHost: UIViewRepresentable {
    let web: WKWebView
    var fixed = false
    func makeUIView(context: Context) -> Box {
        let box = Box()
        box.fixed = fixed
        box.addSubview(web)
        return box
    }
    func updateUIView(_ view: Box, context: Context) {}
}

struct VRView: View {
    @StateObject var model: VRModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if model.vr {
                Color.black.ignoresSafeArea()
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        eye(model.world.left, web: model.web, width: geo.size.width / 2, height: geo.size.height)
                        eye(model.world.right, web: model.web2, width: geo.size.width / 2, height: geo.size.height)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.offset = .zero }
                .onLongPressGesture { model.vr = false }
                .ignoresSafeArea()
            } else {
                WebHost(web: model.web)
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

    func row(_ names: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                Text(name).font(.system(size: 28, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(width: 800.0 / 7, height: 90)
                    .background(Color(white: 0.2))
                    .border(Color.gray)
            }
        }
        .foregroundColor(.white)
        .frame(width: 800, height: 90)
    }

    func eye(_ camera: SCNNode, web: WKWebView, width: CGFloat, height: CGFloat) -> some View {
        let scale = width * 0.9 / 800
        let s = scale * model.zoom
        let side: CGFloat = camera === model.world.left ? -1 : 1
        return ZStack {
            SceneView(scene: model.world.scene, pointOfView: camera, options: [.rendersContinuously])
                .allowsHitTesting(false)
                .onAppear { camera.camera?.fieldOfView = 2 * atan(height / (1200 * scale)) * 180 / .pi }

            row(model.buttons)
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale + 250 * s)

            row(["Меньше", "Больше", "Глаза−", "Глаза+", "Тема", "Фон", model.status])
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale + 340 * s)

            // касания отключены: в VR кликаем взглядом
            WebHost(web: web, fixed: true)
                .frame(width: 800 * s, height: 500 * s)
                .allowsHitTesting(false)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)

            Circle().fill(Color.cyan).frame(width: 8, height: 8)
            Circle().trim(from: 0, to: model.progress)
                .stroke(Color.cyan, lineWidth: 3).frame(width: 24, height: 24)
        }
        .offset(x: side * model.ipd)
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
    let decor = SCNNode()

    init() {
        scene.background.contents = UIColor(red: 0.02, green: 0.03, blue: 0.1, alpha: 1)
        for (camera, x) in [(left, -0.032), (right, 0.032)] {
            camera.camera = SCNCamera()
            camera.camera?.zFar = 200
            camera.position.x = Float(x)
            neck.addChildNode(camera)
        }
        head.addChildNode(neck)
        scene.rootNode.addChildNode(decor)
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
        decor.addChildNode(node)
    }

    func look(yaw: Double, pitch: Double) {
        head.eulerAngles.y = Float(yaw)
        neck.eulerAngles.x = Float(pitch)
    }
}
