import SwiftUI
import WebKit
import CoreMotion
import SceneKit
import GameController
import AVFoundation
import Vision

@main
struct VRBrowserApp: App {
    var body: some Scene { WindowGroup { StartView() } }
}

struct StartView: View {
    @State private var address = "https://www.google.com"
    @State private var started = false
    private let bookmarks = [
        ("Google", "https://www.google.com"),
        ("YouTube", "https://m.youtube.com"),
        ("GitHub", "https://github.com"),
        ("DuckDuckGo", "https://duckduckgo.com")
    ]

    var body: some View {
        if started {
            VRView(model: VRModel(address: address))
        } else {
            VStack(spacing: 18) {
                Text("VR Браузер").font(.largeTitle)
                TextField("Адрес сайта", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                HStack(spacing: 10) {
                    ForEach(bookmarks, id: \.1) { item in
                        Button(item.0) {
                            address = item.1
                            started = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Button("Старт (вставь телефон в бокс)") { started = true }
                    .buttonStyle(.borderedProminent)
            }.padding(40)
        }
    }
}

enum SkyMode: Int, CaseIterable {
    case space = 0
    case room = 1
    case sunset = 2
    case cinema = 3
    case neon = 4
    case amoled = 5
    case passthrough = 6

    var title: String {
        switch self {
        case .space: return "Космос"
        case .room: return "Комната"
        case .sunset: return "Закат"
        case .cinema: return "Кинозал"
        case .neon: return "Неон"
        case .amoled: return "AMOLED"
        case .passthrough: return "Камера"
        }
    }
}

enum Video3DMode: Int, CaseIterable {
    case normal = 0
    case sbs = 1
    case overUnder = 2

    var title: String {
        switch self {
        case .normal: return "2D"
        case .sbs: return "SBS"
        case .overUnder: return "OU"
        }
    }
}

enum ScreenPreset: Int, CaseIterable {
    case hud = 0
    case hall = 1
    case imax = 2

    var title: String {
        switch self {
        case .hud: return "HUD"
        case .hall: return "Зал"
        case .imax: return "IMAX"
        }
    }

    var zoom: CGFloat {
        switch self {
        case .hud: return 0.85
        case .hall: return 1.05
        case .imax: return 1.32
        }
    }
}

enum VRTab: Int, CaseIterable {
    case nav = 0
    case settings = 1
}

struct HandPinchEvent {
    let normalizedPoint: CGPoint
    let isPinching: Bool
}

@MainActor
final class VRModel: ObservableObject {
    static let size = CGSize(width: 800, height: 500)
    let navRow = ["Назад", "Домой", "Вверх", "Вниз", "Плей", "Рецентр", "⚙ Настр."]
    let web = VRModel.makeWeb()
    let web2 = VRModel.makeWeb()
    let cameraController = PassthroughCameraController()
    private var ticks = 0
    private var copied: URL?
    private var syncingVideo = false
    private var lastLeftPaused = true
    private var wasPinching = false
    private var lastPinchTime: TimeInterval = 0
    let world = World()
    private let motion = CMMotionManager()
    private let home: URL
    private var timer: Timer?
    private var anchor = CGPoint.zero
    private var fired = false
    private var lastVolume: Float = -1
    private var volumeObs: NSKeyValueObservation?

    @Published var offset = CGSize.zero
    @Published var progress = 0.0
    @Published var vr = true
    @Published var activeTab: VRTab = .nav
    @Published var zoom: CGFloat = 1
    @Published var ipd: CGFloat = 0
    @Published var status = "--"
    @Published var curved = true
    @Published var skyMode: SkyMode = .space
    @Published var videoMode: Video3DMode = .normal
    @Published var screenPreset: ScreenPreset = .hall
    @Published var lieDown = false
    @Published var videoFull = false
    @Published var handTrackingEnabled = true
    @Published var handPoints: [CGPoint] = []
    @Published var pinchActive = false
    @Published var adBlockEnabled = true
    @Published var warmFilter = false
    @Published var autoDimEnv = true
    @Published var edgeScrollEnabled = true
    @Published var isVideoPlaying = false
    @Published var lockScreen = true

    private var dark = false
    private var padA = false
    private var padB = false
    private var rawYaw = 0.0
    private var rawPitch = 0.0
    private var baseYaw = 0.0
    private var basePitch = 0.0
    private var hasBase = false

    init(address: String) {
        let text = address.contains("://") ? address : "https://" + address
        home = URL(string: text) ?? URL(string: "https://www.google.com")!
    }

    var gaze: CGPoint { CGPoint(x: 400 - offset.width / zoom, y: 295 - offset.height / zoom) }

    var settingsRow1: [String] {
        [
            "⚙ \(skyMode.title)",
            "⚙ \(videoMode.title)",
            "⚙ \(screenPreset.title)",
            curved ? "⚙ Изгиб" : "⚙ Плоск.",
            dark ? "⚙ Светл." : "⚙ Тёмн.",
            warmFilter ? "⚙ Тёплый" : "⚙ Фильтр",
            "⚙ Браузер"
        ]
    }

    var settingsRow2: [String] {
        [
            "⚙ Зум−",
            "⚙ Зум+",
            "⚙ IPD−",
            "⚙ IPD+",
            handTrackingEnabled ? "⚙ Руки:ВКЛ" : "⚙ Руки:ВЫКЛ",
            videoFull ? "⚙ Обычн." : "⚙ ВоВесь",
            lieDown ? "⚙ Лёжа" : "⚙ Прямо"
        ]
    }

    var settingsRow3: [String] {
        [
            adBlockEnabled ? "⚙ Адблок:ВКЛ" : "⚙ Адблок:ВЫКЛ",
            autoDimEnv ? "⚙ Дим:ВКЛ" : "⚙ Дим:ВЫКЛ",
            edgeScrollEnabled ? "⚙ Край:ВКЛ" : "⚙ Край:ВЫКЛ",
            lockScreen ? "⚙ Фикс:ВКЛ" : "⚙ Фикс:ВЫКЛ",
            "⚙ Обнов.",
            "⚙ Выход",
            status,
            "⚙ Назад"
        ]
    }

    static func makeWeb() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsPictureInPictureMediaPlayback = false
        c.userContentController.addUserScript(WKUserScript(source: """
            new MutationObserver(function(){
              document.querySelectorAll('video').forEach(function(v){
                v.setAttribute('playsinline','');
                v.setAttribute('webkit-playsinline','');
              });
            }).observe(document, {childList:true, subtree:true});
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        return WKWebView(frame: CGRect(origin: .zero, size: VRModel.size), configuration: c)
    }

    func handleHandUpdate(points: [CGPoint], pinch: HandPinchEvent?) {
        guard handTrackingEnabled else {
            handPoints = []
            pinchActive = false
            wasPinching = false
            return
        }
        handPoints = points
        let pinching = pinch?.isPinching ?? false
        pinchActive = pinching
        let now = CACurrentMediaTime()
        if pinching && !wasPinching && (now - lastPinchTime) > 0.45 {
            lastPinchTime = now
            if let pt = pinch?.normalizedPoint {
                let mapped = CGPoint(x: pt.x * 800.0, y: (1.0 - pt.y) * 770.0)
                click(mapped)
            } else {
                click(gaze)
            }
        }
        wasPinching = pinching
    }

    private func sync() {
        if let url = web.url, url != copied {
            copied = url
            web2.load(URLRequest(url: url))
        }
        web2.scrollView.setContentOffset(web.scrollView.contentOffset, animated: false)
        ticks += 1
        if ticks % 20 == 1 {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let time = Date().formatted(date: .omitted, time: .shortened)
            status = "\(time) \(Int(max(0, UIDevice.current.batteryLevel) * 100))%"
        }
        if ticks % 10 == 5 { applyTheme() }
        if ticks % 30 == 0 && adBlockEnabled { applyAdBlock() }
        guard ticks % 4 == 0, !syncingVideo else { return }
        syncingVideo = true

        web.evaluateJavaScript("""
        (function(){
            var list = Array.from(document.querySelectorAll('video'));
            if (!list.length) return null;
            list.sort(function(a,b){
                var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                return (rb.width*rb.height) - (ra.width*ra.height);
            });
            var v = list[0];
            return [v.paused ? 1 : 0, v.currentTime || 0, v.playbackRate || 1, v.readyState || 0];
        })()
        """) { [weak self] result, _ in
            guard let self else { return }
            guard let a = result as? [Double], a.count >= 3 else {
                self.isVideoPlaying = false
                self.world.setDim(false)
                self.syncingVideo = false
                return
            }
            let paused = a[0] == 1
            let time = a[1]
            let rate = max(0.25, a[2])
            let playing = !paused
            self.isVideoPlaying = playing
            self.world.setDim(self.autoDimEnv && playing)
            let justStartedPlaying = self.lastLeftPaused && !paused
            self.lastLeftPaused = paused

            self.web2.evaluateJavaScript("""
            (function(){
                var list = Array.from(document.querySelectorAll('video'));
                if (!list.length) return;
                list.sort(function(a,b){
                    var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                    return (rb.width*rb.height) - (ra.width*ra.height);
                });
                var v = list[0];
                v.setAttribute('playsinline', '');
                v.setAttribute('webkit-playsinline', '');
                v.muted = true;
                v.volume = 0;
                var diff = \(time) - (v.currentTime || 0);
                if (Math.abs(diff) > 0.2) {
                    v.currentTime = \(time);
                    v.playbackRate = \(rate);
                } else if (!\(paused ? "true" : "false")) {
                    var adj = \(rate) + Math.max(-0.2, Math.min(0.2, diff * 0.9));
                    if (Math.abs(v.playbackRate - adj) > 0.02) v.playbackRate = adj;
                }
                if (\(paused ? "true" : "false")) {
                    if (!v.paused) v.pause();
                } else {
                    if (v.paused) {
                        var p = v.play();
                        if (p && p.catch) p.catch(function(){
                            if (\(justStartedPlaying ? "true" : "false")) v.click();
                        });
                    }
                }
            })()
            """) { [weak self] _, _ in
                self?.syncingVideo = false
            }
        }
    }

    private func applyAdBlock() {
        let js = """
        (function(){
            var css = '[class*="ad-banner"],[class*="ads-box"],[id*="cookie-banner"],.popup-overlay{display:none!important}';
            var s = document.getElementById('vradblock');
            if (!s) { s = document.createElement('style'); s.id = 'vradblock'; document.documentElement.appendChild(s); }
            s.textContent = css;
        })();
        """
        web.evaluateJavaScript(js)
        web2.evaluateJavaScript(js)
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

    private func applyVideoLayout() {
        let fullCSS = videoFull ? """
        video.vr-full {
            position: fixed !important;
            top: 0 !important; left: 0 !important;
            width: 100vw !important; height: 100vh !important;
            max-width: none !important; max-height: none !important;
            z-index: 2147483647 !important;
            background: #000 !important;
            object-fit: contain !important;
        }
        """ : ""

        let modeCSS: String
        switch videoMode {
        case .normal: modeCSS = ""
        case .sbs: modeCSS = "video{object-fit:cover!important; width:200vw!important; height:100vh!important; max-width:none!important;}"
        case .overUnder: modeCSS = "video{object-fit:cover!important; width:100vw!important; height:200vh!important; max-height:none!important;}"
        }

        let js = """
        (function(){
            var s = document.getElementById('vrmode');
            if (!s) { s = document.createElement('style'); s.id = 'vrmode'; document.documentElement.appendChild(s); }
            s.textContent = `\(fullCSS) \(modeCSS)`;
            document.querySelectorAll('video').forEach(function(v){ v.classList.remove('vr-full'); });
            if (\(videoFull ? "true" : "false")) {
                var list = Array.from(document.querySelectorAll('video'));
                if (list.length) {
                    list.sort(function(a,b){
                        var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                        return (rb.width*rb.height) - (ra.width*ra.height);
                    });
                    list[0].classList.add('vr-full');
                }
            }
        })();
        """
        web.evaluateJavaScript(js)
        web2.evaluateJavaScript(js)
    }

    private func setupVolumeClick() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        lastVolume = session.outputVolume
        volumeObs = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let self, let newVal = change.newValue else { return }
            Task { @MainActor in
                if self.vr && abs(newVal - self.lastVolume) > 0.001 {
                    self.click(self.gaze)
                }
                self.lastVolume = newVal
            }
        }
    }

    private func gamepad() {
        guard let pad = GCController.controllers().first?.extendedGamepad else { return }
        let scroll = Double(pad.leftThumbstick.yAxis.value)
        if abs(scroll) > 0.15 { web.evaluateJavaScript("window.scrollBy(0, \(-scroll * 40))") }
        let x = Double(pad.rightThumbstick.xAxis.value), y = Double(pad.rightThumbstick.yAxis.value)
        if abs(x) > 0.15 { offset.width -= x * 20 }
        if abs(y) > 0.15 { offset.height += y * 20 }
        if pad.buttonA.isPressed && !padA { click(gaze) }
        if pad.buttonB.isPressed && !padB { web.goBack() }
        if pad.buttonY.isPressed { recenter() }
        padA = pad.buttonA.isPressed
        padB = pad.buttonB.isPressed
    }

    func recenter() {
        offset = .zero
        baseYaw = rawYaw
        basePitch = rawPitch
        hasBase = true
    }

    func cycleSky() {
        let next = (skyMode.rawValue + 1) % SkyMode.allCases.count
        skyMode = SkyMode(rawValue: next) ?? .space
        world.setSky(skyMode)
        if skyMode == .passthrough || handTrackingEnabled {
            cameraController.start()
        } else {
            cameraController.stop()
        }
    }

    func cycleVideoMode() {
        let next = (videoMode.rawValue + 1) % Video3DMode.allCases.count
        videoMode = Video3DMode(rawValue: next) ?? .normal
        applyVideoLayout()
    }

    func cycleScreenPreset() {
        let next = (screenPreset.rawValue + 1) % ScreenPreset.allCases.count
        screenPreset = ScreenPreset(rawValue: next) ?? .hall
        zoom = screenPreset.zoom
    }

    func toggleVideoFull() {
        videoFull.toggle()
        applyVideoLayout()
    }

    func toggleHandTracking() {
        handTrackingEnabled.toggle()
        if handTrackingEnabled || skyMode == .passthrough {
            cameraController.start()
        } else {
            handPoints = []
            pinchActive = false
            cameraController.stop()
        }
    }

    private func togglePlayPause() {
        web.evaluateJavaScript("""
        (function(){
            var list = Array.from(document.querySelectorAll('video'));
            if (!list.length) return;
            list.sort(function(a,b){
                var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                return (rb.width*rb.height) - (ra.width*ra.height);
            });
            var v = list[0];
            v.muted = false;
            if (v.paused) v.play().catch(function(){}); else v.pause();
        })()
        """)
    }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        setupVolumeClick()
        web.load(URLRequest(url: home))
        world.setSky(skyMode)
        if skyMode == .passthrough || handTrackingEnabled { cameraController.start() }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let r = data?.rotationRate else { return }
            Task { @MainActor in
                guard let self else { return }
                let dt = 1.0 / 60
                if self.lieDown {
                    self.rawYaw += r.z * dt
                    self.rawPitch += r.x * dt
                } else {
                    self.rawYaw -= r.x * dt
                    self.rawPitch += r.y * dt
                }
                if !self.hasBase {
                    self.baseYaw = self.rawYaw
                    self.basePitch = self.rawPitch
                    self.hasBase = true
                }
                var x = (self.rawYaw - self.baseYaw) * 600.0
                let half = 600 * Double.pi
                if x > half { x -= 2 * half }
                if x < -half { x += 2 * half }
                let y = min(420, max(-420, (self.rawPitch - self.basePitch) * 900.0))
                self.offset.width = x
                self.offset.height = y
                self.world.look(yaw: x / 600, pitch: y / 600)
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
        let p = gaze
        if edgeScrollEnabled && activeTab == .nav && p.y <= 500 {
            if p.y < 60 { web.evaluateJavaScript("window.scrollBy(0, -14)") }
            else if p.y > 440 { web.evaluateJavaScript("window.scrollBy(0, 14)") }
        }
        if hypot(p.x - anchor.x, p.y - anchor.y) > 30 {
            anchor = p; progress = 0; fired = false
        } else if !fired {
            progress += 0.05 / 1.5
            if progress >= 1 { click(p); fired = true; progress = 0 }
        }
    }

    private func click(_ p: CGPoint) {
        guard p.x >= 0, p.x <= 800, p.y >= 0, p.y <= 770 else { return }
        if p.y <= 500 {
            let js = """
            (function(){
                var e = document.elementFromPoint(\(p.x / 800) * innerWidth, \(p.y / 500) * innerHeight);
                if (e) { e.focus(); e.click(); }
            })()
            """
            web.evaluateJavaScript(js)
            return
        }
        let cell = min(6, Int(p.x / (800.0 / 7)))
        if activeTab == .nav {
            if p.y <= 590 {
                switch cell {
                case 0: web.goBack()
                case 1: web.load(URLRequest(url: home))
                case 2: web.evaluateJavaScript("window.scrollBy(0, -300)")
                case 3: web.evaluateJavaScript("window.scrollBy(0, 300)")
                case 4: togglePlayPause()
                case 5: recenter()
                default: activeTab = .settings
                }
            } else {
                activeTab = .settings
            }
            return
        }

        // Вкладка ⚙ Настройки
        if p.y <= 590 {
            switch cell {
            case 0: cycleSky()
            case 1: cycleVideoMode()
            case 2: cycleScreenPreset()
            case 3: curved.toggle()
            case 4: dark.toggle(); applyTheme()
            case 5: warmFilter.toggle()
            default: activeTab = .nav
            }
            return
        }
        if p.y <= 680 {
            switch cell {
            case 0: zoom = max(0.5, zoom - 0.1)
            case 1: zoom = min(1.8, zoom + 0.1)
            case 2: ipd = max(-40, ipd - 4)
            case 3: ipd = min(40, ipd + 4)
            case 4: toggleHandTracking()
            case 5: toggleVideoFull()
            default: lieDown.toggle(); recenter()
            }
            return
        }
        switch cell {
        case 0: adBlockEnabled.toggle(); if adBlockEnabled { applyAdBlock() }
        case 1: autoDimEnv.toggle()
        case 2: edgeScrollEnabled.toggle()
        case 3: lockScreen.toggle()
        case 4: web.reload(); web2.reload()
        case 5: vr = false
        default: activeTab = .nav
        }
    }
}

final class Box: UIView {
    var fixed = false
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

final class PassthroughCameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "vr.camera.queue")
    private var configured = false
    private let ciContext = CIContext()
    private var lastRender = CACurrentMediaTime()
    private var lastHandCheck = CACurrentMediaTime()
    private var handBusy = false

    var onFrame: ((UIImage) -> Void)?
    var onHandUpdate: (([CGPoint], HandPinchEvent?) -> Void)?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted { self?.configureAndRun() }
            }
        default:
            break
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureAndRun() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .medium
                if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                   let input = try? AVCaptureDeviceInput(device: device),
                   self.session.canAddInput(input) {
                    self.session.addInput(input)
                }
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.setSampleBufferDelegate(self, queue: self.queue)
                if self.session.canAddOutput(output) {
                    self.session.addOutput(output)
                }
                if let conn = output.connection(with: .video) {
                    if #available(iOS 17.0, *) {
                        if conn.isVideoRotationAngleSupported(0) {
                            conn.videoRotationAngle = 0
                        }
                    } else if conn.isVideoOrientationSupported {
                        conn.videoOrientation = .landscapeRight
                    }
                }
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if now - lastRender >= 0.05 {
            lastRender = now
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let oriented = ciImage.oriented(.down)
            if let cgImage = ciContext.createCGImage(oriented, from: oriented.extent) {
                let image = UIImage(cgImage: cgImage)
                DispatchQueue.main.async { [weak self] in
                    self?.onFrame?(image)
                }
            }
        }

        if now - lastHandCheck >= 0.12, !handBusy {
            lastHandCheck = now
            handBusy = true
            let req = VNDetectHumanHandPoseRequest()
            req.maximumHandCount = 2
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .down, options: [:])
            do {
                try handler.perform([req])
                let observations = req.results ?? []
                var pts: [CGPoint] = []
                var pinchEvent: HandPinchEvent?
                for obs in observations {
                    let joints: [VNHumanHandPoseObservation.JointName] = [
                        .wrist, .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip
                    ]
                    var jointMap: [VNHumanHandPoseObservation.JointName: CGPoint] = [:]
                    for j in joints {
                        if let p = try? obs.recognizedPoint(j), p.confidence > 0.35 {
                            let pt = CGPoint(x: p.location.x, y: p.location.y)
                            jointMap[j] = pt
                            pts.append(pt)
                        }
                    }
                    if let thumb = jointMap[.thumbTip], let index = jointMap[.indexTip] {
                        let dist = hypot(thumb.x - index.x, thumb.y - index.y)
                        let pinching = dist < 0.065
                        let mid = CGPoint(x: (thumb.x + index.x) * 0.5, y: (thumb.y + index.y) * 0.5)
                        pinchEvent = HandPinchEvent(normalizedPoint: mid, isPinching: pinching)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.handBusy = false
                    self.onHandUpdate?(pts, pinchEvent)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.handBusy = false
                }
            }
        }
    }
}

struct VRView: View {
    @StateObject var model: VRModel
    @State private var cameraFrame: UIImage?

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
                .onTapGesture { model.recenter() }
                .onLongPressGesture { model.vr = false }
                .ignoresSafeArea()
            } else {
                WebHost(web: model.web)
                HStack {
                    Button("Назад") { model.web.goBack() }
                    Button("VR") { model.recenter(); model.vr = true }
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
        }
        .statusBarHidden()
        .onAppear {
            model.cameraController.onFrame = { img in cameraFrame = img }
            model.cameraController.onHandUpdate = { pts, pinch in
                model.handleHandUpdate(points: pts, pinch: pinch)
            }
            model.start()
        }
        .onDisappear {
            model.cameraController.stop()
        }
    }

    func row(_ names: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                Text(name).font(.system(size: 22, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.45)
                    .frame(width: 800.0 / 7, height: 85)
                    .background(Color(white: 0.18).opacity(0.92))
                    .border(Color.gray.opacity(0.7))
            }
        }
        .foregroundColor(.white)
        .frame(width: 800, height: 85)
    }

    func eye(_ camera: SCNNode, web: WKWebView, width: CGFloat, height: CGFloat) -> some View {
        let scale = width * 0.9 / 800
        let s = scale * model.zoom
        let side: CGFloat = camera === model.world.left ? -1 : 1
        let angle = model.curved ? Angle(degrees: Double(side) * 8) : .zero
        let screenX: CGFloat = model.lockScreen ? 0 : max(-width * 0.25, min(width * 0.25, model.offset.width * scale * 0.25))
        let screenY: CGFloat = model.lockScreen ? 0 : max(-height * 0.2, min(height * 0.2, model.offset.height * scale * 0.25))
        return ZStack {
            if model.skyMode == .passthrough {
                if let cameraFrame {
                    Image(uiImage: cameraFrame)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .clipped()
                } else {
                    Color.black
                }
            } else {
                SceneView(scene: model.world.scene, pointOfView: camera, options: [.rendersContinuously])
                    .allowsHitTesting(false)
                    .onAppear { camera.camera?.fieldOfView = 2 * atan(height / (1200 * scale)) * 180 / .pi }
            }

            WebHost(web: web, fixed: true)
                .frame(width: 800 * s, height: 500 * s)
                .rotation3DEffect(angle, axis: (x: 0, y: 1, z: 0), perspective: 0.35)
                .allowsHitTesting(false)
                .offset(x: screenX, y: -45 * s + screenY)

            if model.activeTab == .nav {
                row(model.navRow)
                    .scaleEffect(s)
                    .offset(x: screenX, y: 250 * s + screenY)
            } else {
                row(model.settingsRow1)
                    .scaleEffect(s)
                    .offset(x: screenX, y: 250 * s + screenY)
                row(model.settingsRow2)
                    .scaleEffect(s)
                    .offset(x: screenX, y: 335 * s + screenY)
                row(model.settingsRow3)
                    .scaleEffect(s)
                    .offset(x: screenX, y: 420 * s + screenY)
            }

            if model.warmFilter {
                Color.orange.opacity(0.14)
                    .allowsHitTesting(false)
            }

            if model.handTrackingEnabled {
                ForEach(Array(model.handPoints.enumerated()), id: \.offset) { _, pt in
                    Circle()
                        .fill(model.pinchActive ? Color.green : Color.yellow)
                        .frame(width: 10, height: 10)
                        .position(x: pt.x * width, y: (1.0 - pt.y) * height)
                }
            }

            Circle().fill(Color.cyan).frame(width: 8, height: 8)
            Circle().trim(from: 0, to: model.progress)
                .stroke(Color.cyan, lineWidth: 3).frame(width: 24, height: 24)
        }
        .offset(x: side * model.ipd)
        .frame(width: width, height: height)
        .clipped()
    }
}

final class World {
    let scene = SCNScene()
    let left = SCNNode()
    let right = SCNNode()
    private let head = SCNNode()
    private let neck = SCNNode()
    private let dimNode = SCNNode()
    let decor = SCNNode()
    let room = SCNNode()
    let sunset = SCNNode()
    let cinema = SCNNode()
    let neon = SCNNode()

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
        scene.rootNode.addChildNode(room)
        scene.rootNode.addChildNode(sunset)
        scene.rootNode.addChildNode(cinema)
        scene.rootNode.addChildNode(neon)
        scene.rootNode.addChildNode(head)

        // Космос
        for i in -20...20 {
            add(SCNBox(width: 0.03, height: 0.01, length: 40, chamferRadius: 0), .systemTeal, Float(i), -1.6, 0, to: decor)
            add(SCNBox(width: 40, height: 0.01, length: 0.03, chamferRadius: 0), .systemTeal, 0, -1.6, Float(i), to: decor)
        }
        for _ in 0..<250 {
            let a = Float.random(in: 0..<(2 * .pi))
            let h = Float.random(in: 0.05...1.5)
            add(SCNSphere(radius: 0.12), .white, 60 * cos(h) * cos(a), 60 * sin(h), 60 * cos(h) * sin(a), to: decor)
        }
        for i in 0..<24 {
            let a = Float(i) / 24 * 2 * .pi
            let tall = CGFloat.random(in: 3...9)
            add(SCNPyramid(width: 10, height: tall, length: 10), .systemIndigo, 35 * cos(a), -1.6, 35 * sin(a), to: decor)
        }

        // Комната
        let wallColor = UIColor(white: 0.07, alpha: 1)
        let floorColor = UIColor(white: 0.04, alpha: 1)
        add(SCNBox(width: 16, height: 0.2, length: 16, chamferRadius: 0), floorColor, 0, -2.2, 0, to: room)
        add(SCNBox(width: 16, height: 0.2, length: 16, chamferRadius: 0), wallColor, 0, 5.2, 0, to: room)
        add(SCNBox(width: 16, height: 8, length: 0.2, chamferRadius: 0), wallColor, 0, 1.5, -8, to: room)
        add(SCNBox(width: 16, height: 8, length: 0.2, chamferRadius: 0), wallColor, 0, 1.5, 8, to: room)
        add(SCNBox(width: 0.2, height: 8, length: 16, chamferRadius: 0), wallColor, -8, 1.5, 0, to: room)
        add(SCNBox(width: 0.2, height: 8, length: 16, chamferRadius: 0), wallColor, 8, 1.5, 0, to: room)
        add(SCNBox(width: 15.8, height: 0.08, length: 0.08, chamferRadius: 0), .systemCyan, 0, -2.0, -7.8, to: room)
        add(SCNBox(width: 15.8, height: 0.08, length: 0.08, chamferRadius: 0), .systemPurple, 0, 5.0, -7.8, to: room)
        room.isHidden = true

        // Закат
        add(SCNSphere(radius: 6), .systemOrange, 0, 5, -55, to: sunset)
        add(SCNBox(width: 140, height: 1.2, length: 0.4, chamferRadius: 0), .systemPink, 0, -0.5, -54, to: sunset)
        for i in -12...12 {
            add(SCNBox(width: 0.04, height: 0.01, length: 60, chamferRadius: 0), .systemOrange, Float(i) * 1.5, -1.6, -15, to: sunset)
        }
        sunset.isHidden = true

        // Кинозал
        add(SCNBox(width: 24, height: 0.2, length: 24, chamferRadius: 0), UIColor(white: 0.03, alpha: 1), 0, -2.4, 0, to: cinema)
        for row in 0..<4 {
            add(SCNBox(width: 18, height: 0.06, length: 0.06, chamferRadius: 0), .systemRed, 0, -2.25, Float(-4 - row * 2), to: cinema)
        }
        cinema.isHidden = true

        // Неон
        for i in -16...16 {
            add(SCNBox(width: 0.05, height: 0.02, length: 50, chamferRadius: 0), .systemPink, Float(i) * 1.2, -1.8, -10, to: neon)
        }
        add(SCNBox(width: 40, height: 0.12, length: 0.12, chamferRadius: 0), .systemCyan, 0, 4.5, -24, to: neon)
        neon.isHidden = true

        // Сфера затемнения окружения при просмотре видео
        let dimSphere = SCNSphere(radius: 90)
        dimSphere.isGeodesic = true
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.black.withAlphaComponent(0.0)
        mat.isDoubleSided = true
        dimSphere.materials = [mat]
        dimNode.geometry = dimSphere
        scene.rootNode.addChildNode(dimNode)
    }

    func setDim(_ dimmed: Bool) {
        let target: CGFloat = dimmed ? 0.65 : 0.0
        dimNode.geometry?.firstMaterial?.diffuse.contents = UIColor.black.withAlphaComponent(target)
    }

    func setSky(_ mode: SkyMode) {
        decor.isHidden = mode != .space
        room.isHidden = mode != .room
        sunset.isHidden = mode != .sunset
        cinema.isHidden = mode != .cinema
        neon.isHidden = mode != .neon

        switch mode {
        case .space:
            scene.background.contents = UIColor(red: 0.02, green: 0.03, blue: 0.1, alpha: 1)
        case .room:
            scene.background.contents = UIColor.black
        case .sunset:
            scene.background.contents = UIColor(red: 0.18, green: 0.05, blue: 0.16, alpha: 1)
        case .cinema:
            scene.background.contents = UIColor(red: 0.03, green: 0.02, blue: 0.04, alpha: 1)
        case .neon:
            scene.background.contents = UIColor(red: 0.04, green: 0.01, blue: 0.12, alpha: 1)
        case .amoled:
            scene.background.contents = UIColor.black
        case .passthrough:
            scene.background.contents = UIColor.clear
        }
    }

    private func add(_ shape: SCNGeometry, _ color: UIColor, _ x: Float, _ y: Float, _ z: Float, to parent: SCNNode) {
        shape.firstMaterial?.diffuse.contents = color
        shape.firstMaterial?.lightingModel = .constant
        let node = SCNNode(geometry: shape)
        node.position = SCNVector3(x, y, z)
        parent.addChildNode(node)
    }

    func look(yaw: Double, pitch: Double) {
        head.eulerAngles.y = Float(yaw)
        neck.eulerAngles.x = Float(pitch)
    }
}
