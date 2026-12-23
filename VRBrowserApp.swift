import SwiftUI
import WebKit
import CoreMotion
import SceneKit
import GameController
import AVFoundation
import Vision
import AudioToolbox

@main
struct VRBrowserApp: App {
    var body: some Scene { WindowGroup { StartView() } }
}

struct StartView: View {
    @AppStorage("address") private var address = "https://www.google.com"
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

struct Item { var x: CGFloat; var y: CGFloat; var age = 0 }

@MainActor
final class VRModel: ObservableObject {
    static let size = CGSize(width: 800, height: 500)
    let buttons = ["Назад", "Домой", "Вверх", "Вниз", "Плей", "Центр", "Экран"]
    let web = VRModel.makeWeb()      // левый глаз и звук
    let web2 = VRModel.makeWeb(muted: true)     // правый глаз, без звука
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
    let side = VRModel.makeWeb()    // боковое окно, левый глаз
    let side2 = VRModel.makeWeb(muted: true)   // боковое окно, правый глаз
    @Published var sideOn = false
    let extra = VRModel.makeWeb()               // левое окно
    let extra2 = VRModel.makeWeb(muted: true)
    @Published var extraOn = false
    @Published var mode3D = 0       // 0 выкл, 1 SBS, 2 Over-Under
    private var camera = false
    private var handsOn = false
    private var pinched = false
    private let tracker = HandTracker()
    private var lost = 0
    private var playing = false
    private var head = CGSize.zero      // куда смотрит голова (offset — где окно)
    private var carryStart = CGSize.zero
    private var still = CGSize.zero
    private var stillTicks = 0
    private var carried = false
    private var resizing = false
    private var loadTicks = 0
    private var waitTicks = 0
    private var rightWait = false
    @Published var loading = false
    @Published var follow = false       // окно взято с собой
    private var pinchStart = CGPoint.zero
    private var dragging = false
    private var moving = false
    @Published var sideX: CGFloat = 850
    @Published var theme = 0
    @Published var game = 0            // 1 шарики, 2 кубы
    @Published var list: [String]?     // история или закладки
    @Published var help = !UserDefaults.standard.bool(forKey: "helped")
    @Published var balloons: [Item] = []
    @Published var score = 0
    @Published var hand: CGSize?    // палец относительно центра взгляда
    var pointer: CGPoint { CGPoint(x: gaze.x + (hand?.width ?? 0), y: gaze.y + (hand?.height ?? 0)) }
    @Published var menu = false
    @Published var keys = false
    @Published var russian = true
    @Published var typed = ""
    @Published var cinema = false
    let tiles = ["YouTube", "Google", "Twitch", "Википедия", "Сохранить сайт", "Закладки", "Шарики", "Закрыть", "История", "Кубы", "Помощь", "Назад"]
    // кнопка под курсором (для подсветки)
    var target: CGRect? {
        let p = pointer
        guard p.x >= 0, p.x < 800, p.y >= 0 else { return nil }
        func cell(_ count: Int, _ top: CGFloat, _ h: CGFloat) -> CGRect {
            let w = 800 / CGFloat(count)
            return CGRect(x: floor(p.x / w) * w, y: top, width: w, height: h)
        }
        if help { return p.y >= 400 && p.y < 500 ? cell(1, 400, 100) : nil }
        if list != nil && p.y < 500 { return cell(1, floor(p.y / (500.0 / 6)) * 500 / 6, 500.0 / 6) }
        if menu && p.y < 500 { return cell(4, floor(p.y / (500.0 / 3)) * 500 / 3, 500.0 / 3) }
        if keys && p.y >= 200 && p.y < 500 {
            let i = min(3, Int((p.y - 200) / 75))
            return cell(keyRows[i].count, 200 + CGFloat(i) * 75, 75)
        }
        if showBar && p.y >= 500 && p.y < 770 { return cell(7, 500 + floor((p.y - 500) / 90) * 90, 90) }
        return nil
    }
    var keyRows: [[String]] {
        let letters = russian ? ["йцукенгшщзх", "фывапролджэ", "ячсмитьбюъ"] : ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        return letters.map { $0.map(String.init) } + [["RU/EN", "Пробел", "Стереть", "Найти"]]
    }
    var showBar: Bool { !cinema && !keys && pointer.y > 470 || pointer.y > 560 }
    private var volume: NSKeyValueObservation?
    private var padA = false
    private var padB = false

    init(address: String) {
        let text = address.contains("://") ? address : "https://" + address
        home = URL(string: text) ?? URL(string: "https://www.google.com")!
        let d = UserDefaults.standard
        zoom = d.object(forKey: "zoom") as? Double ?? 1
        ipd = d.object(forKey: "ipd") as? Double ?? 0
        dark = d.bool(forKey: "dark")
    }

    var gaze: CGPoint { CGPoint(x: 400 - offset.width / zoom, y: 295 - offset.height / zoom) }

    static func makeWeb(muted: Bool = false) -> WKWebView {
        let c = WKWebViewConfiguration()
        if muted {
            c.userContentController.addUserScript(WKUserScript(source: "document.addEventListener('play', function(e){ e.target.muted = true }, true);", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        c.allowsInlineMediaPlayback = true              // видео внутри страницы, а не в плеере iOS
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsPictureInPictureMediaPlayback = false
        c.userContentController.addUserScript(WKUserScript(source: """
            new MutationObserver(function(){
              document.querySelectorAll('video').forEach(function(v){ v.setAttribute('playsinline','') })
            }).observe(document, {childList:true, subtree:true});
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        c.userContentController.addUserScript(WKUserScript(source: """
            (function(){
              function film(){ window.webkit.messageHandlers.film && window.webkit.messageHandlers.film.postMessage(1) }
              var v = HTMLVideoElement.prototype;
              v.webkitEnterFullscreen = film; v.webkitEnterFullScreen = film;
              Element.prototype.requestFullscreen = function(){ film(); return Promise.resolve() };
              Element.prototype.webkitRequestFullscreen = film;
            })();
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
        if ticks % 40 == 0 { save() }
        // пока хоть один глаз грузится, оба показывают «Загрузка» (не дольше 10 секунд)
        let busy = web.isLoading || web2.isLoading
        loadTicks = busy ? loadTicks + 1 : 0
        loading = busy && loadTicks < 200
        guard ticks % 5 == 0 else { return }
        waitTicks = rightWait ? waitTicks + 5 : 0
        let wait = loading || (rightWait && waitTicks < 200) ? 1 : 0
        web.evaluateJavaScript("(function(w){var v=document.querySelector('video');if(!v)return null;if(w&&!v.paused){v.vrHold=true;v.pause()}if(!w&&v.vrHold){v.vrHold=false;v.play()}return [v.paused&&!v.vrHold?1:0,v.currentTime,Date.now()/1000,(v.seeking||v.readyState<3)?1:0]})(\(wait))") { [weak self] result, _ in
            guard let a = result as? [Double], a.count == 4 else { self?.playing = false; return }
            self?.playing = a[0] == 0
            self?.web2.evaluateJavaScript("""
            (function(){
              var v = document.querySelector('video'); if (!v) return;
              v.muted = true;
              var stop = \(a[0]) == 1 || \(a[3]) == 1 || \(wait) == 1;
              var target = \(a[1]) + (stop ? 0 : Date.now()/1000 - \(a[2]));
              var d = target - v.currentTime;
              var free = !v.seeking && Date.now() - (v.vrSeek || 0) > 2000;
              if (stop) {
                v.pause();
                if (Math.abs(d) > 0.1 && free) { v.vrSeek = Date.now(); v.currentTime = target; }
                return;
              }
              if (v.paused) v.play();
              if (Math.abs(d) > 0.6 && free) { v.vrSeek = Date.now(); v.currentTime = target + 0.25; }
              v.playbackRate = Math.abs(d) > 0.04 ? 1 + Math.max(-0.08, Math.min(0.08, d * 0.5)) : 1;
            })();
            (function(){ var v = document.querySelector('video'); return !v || v.readyState < 3 || v.seeking ? 1 : 0; })();
            """) { ready, _ in self?.rightWait = (ready as? Int) == 1 }
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(Double(cinema ? 1 : zoom), forKey: "zoom")
        d.set(Double(ipd), forKey: "ipd")
        d.set(dark, forKey: "dark")
        if let url = web.url { d.set(url.absoluteString, forKey: "address") }
        remember("history")
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { web.load(URLRequest(url: url)) }
    }

    private func remember(_ key: String) {
        guard let url = web.url?.absoluteString else { return }
        var all = UserDefaults.standard.stringArray(forKey: key) ?? []
        if all.first == url { return }
        all.removeAll { $0 == url }
        all.insert(url, at: 0)
        UserDefaults.standard.set(Array(all.prefix(5)), forKey: key)
    }

    private func tile(_ i: Int) {
        menu = false
        switch i {
        case 0: open("https://m.youtube.com")
        case 1: open("https://www.google.com")
        case 2: open("https://m.twitch.tv")
        case 3: open("https://ru.wikipedia.org")
        case 6: game = game == 1 ? 0 : 1; score = 0; balloons = []
        case 9: game = game == 2 ? 0 : 2; score = 0; balloons = []
        case 8: list = UserDefaults.standard.stringArray(forKey: "history") ?? []
        case 10: help = true
        case 11: web.goBack()
        case 7: break
        case 4: remember("marks")
        case 5: list = UserDefaults.standard.stringArray(forKey: "marks") ?? []
        default: break
        }
    }

    private func press(_ key: String) {
        switch key {
        case "RU/EN": russian.toggle()
        case "Пробел": typed += " "
        case "Стереть": if !typed.isEmpty { typed.removeLast() }
        case "Найти":
            var c = URLComponents(string: "https://www.google.com/search")!
            c.queryItems = [URLQueryItem(name: "q", value: typed)]
            if let url = c.url { web.load(URLRequest(url: url)) }
            typed = ""; keys = false
        default: typed += key
        }
    }

    private let fullscreen = FullscreenHandler()

    func toggleCinema() {
        cinema.toggle()
        zoom = cinema ? 1.05 : 1
        if !camera { world.decor.isHidden = cinema }
        applyTheme()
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
        side.evaluateJavaScript(js)
        extra.evaluateJavaScript(js)
        extra2.evaluateJavaScript(js)
        side2.evaluateJavaScript(js + "document.querySelectorAll('video').forEach(function(v){v.muted=true});")
        // в режиме кино видео занимает всё окно
        let film = cinema ? "video{position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;z-index:2147483647!important;object-fit:contain!important;background:#000!important}" : ""
        let filmJS = """
        var f = document.getElementById('vrfilm');
        if (!f) { f = document.createElement('style'); f.id = 'vrfilm'; document.documentElement.appendChild(f); }
        f.textContent = '\(film)';
        """
        web.evaluateJavaScript(filmJS)
        web2.evaluateJavaScript(filmJS)
        apply3D(web, right: false)
        apply3D(web2, right: true)
    }

    // 3D: каждому глазу своя половина кадра, растянутая на всё видео
    private func apply3D(_ view: WKWebView, right: Bool) {
        var clip = "", move = "", origin = ""
        if mode3D == 1 {
            clip = right ? "inset(0 0 0 50%)" : "inset(0 50% 0 0)"
            move = "scaleX(2)"; origin = right ? "right center" : "left center"
        } else if mode3D == 2 {
            clip = right ? "inset(50% 0 0 0)" : "inset(0 0 50% 0)"
            move = "scaleY(2)"; origin = right ? "center bottom" : "center top"
        }
        view.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){v.style.clipPath='\(clip)';v.style.transform='\(move)';v.style.transformOrigin='\(origin)'})")
    }

    private func toggleCamera() {
        camera.toggle()
        world.decor.isHidden = camera
        if !camera { world.set(theme) }
        updateTracker()
    }

    private func updateTracker() {
        tracker.wantImage = camera
        let screen = UIScreen.main.bounds
        tracker.aspect = max(screen.width, screen.height) / 2 / min(screen.width, screen.height)
        tracker.onFrame = { [weak self] tip, pinch, image in
            Task { @MainActor in self?.handle(tip, pinch, image) }
        }
        if camera || handsOn { tracker.start() } else { tracker.stop() }
        if !handsOn { hand = nil }
    }

    private func handle(_ tip: CGPoint?, _ pinch: Bool, _ image: CGImage?) {
        if camera, let image { world.scene.background.contents = image }
        guard handsOn, vr else { hand = nil; pinched = false; return }
        guard let tip else {
            lost += 1   // короткая потеря руки не сбрасывает курсор
            if lost > 8 { hand = nil; pinched = false }
            return
        }
        lost = 0
        let target = CGSize(width: (tip.x - 0.5) * 2200, height: (0.5 - tip.y) * 1400)
        let old = hand ?? target
        // мелкая дрожь гасится сильнее, быстрые движения без задержки
        let k = min(0.7, max(0.15, hypot(target.width - old.width, target.height - old.height) / 200))
        hand = CGSize(width: old.width + (target.width - old.width) * k, height: old.height + (target.height - old.height) * k)
        let dx = (hand!.width - old.width) * zoom, dy = (hand!.height - old.height) * zoom

        if pinch && !pinched {
            pinchStart = pointer
            dragging = false
            let onBar = pointer.y < 0 && pointer.y > -90
            moving = onBar && pointer.x >= 200 && pointer.x < 600
            resizing = onBar && pointer.x >= 600 && pointer.x <= 800
        }
        if pinch {
            if resizing {
                zoom = max(0.4, min(1.8, zoom + (hand!.width - old.width) / 500))
            } else if moving {
                offset.width += dx
                offset.height += dy
            } else {
                if hypot(pointer.x - pinchStart.x, pointer.y - pinchStart.y) > 45 { dragging = true }
                let onPage = pinchStart.y >= 0 && pinchStart.y <= 500 && !menu && !keys && !help && list == nil
                if dragging && onPage { web.evaluateJavaScript("window.scrollBy(0, \(-dy * 2))") }
            }
        } else if pinched && !dragging && !moving && !resizing {
            click(pinchStart)   // клик по отпусканию щипка
        }
        pinched = pinch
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
        fullscreen.action = { [weak self] in self?.toggleCinema() }
        web.configuration.userContentController.add(fullscreen, name: "film")
        web.load(URLRequest(url: home))
        // кнопки громкости = клик взглядом
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, options: .mixWithOthers)
        try? audio.setActive(true)
        volume = audio.observe(\.outputVolume) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.vr else { return }
                self.click(self.gaze)
            }
        }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let r = data?.rotationRate else { return }
            Task { @MainActor in
                guard let self else { return }
                let k = 600.0 / 60   // чувствительность
                let half = 600 * Double.pi   // полный круг 360°
                func wrap(_ v: CGFloat) -> CGFloat { v > half ? v - 2 * half : (v < -half ? v + 2 * half : v) }
                let dx = r.x * k
                let pitch = min(800, max(-800, self.head.height - r.y * k))
                let dy = pitch - self.head.height
                self.head = CGSize(width: wrap(self.head.width + dx), height: pitch)
                // оставленное окно стоит на месте, взятое едет вместе с головой
                if !self.follow {
                    self.offset = CGSize(width: wrap(self.offset.width + dx), height: self.offset.height + dy)
                }
                self.world.look(yaw: self.head.width / 600, pitch: self.head.height / 600)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard vr else { progress = 0; fired = true; return }
        sync()
        if follow {
            if hypot(head.width - carryStart.width, head.height - carryStart.height) > 100 { carried = true }
            if hypot(head.width - still.width, head.height - still.height) > 20 { still = head; stillTicks = 0 }
            stillTicks += 1
            if carried && stillTicks > 40 { follow = false }
            progress = 0
            return
        }
        if game > 0 {
            balloons = balloons.map { Item(x: $0.x, y: game == 1 ? $0.y - 6 : $0.y, age: $0.age + 1) }
                .filter { $0.y > 0 && (game == 1 || $0.age < 60) }
            if balloons.count < (game == 1 ? 4 : 2) && Int.random(in: 0..<12) == 0 {
                balloons.append(Item(x: .random(in: 60...740), y: game == 1 ? 500 : .random(in: 60...440)))
            }
            let before = balloons.count
            let aim = pointer
            balloons.removeAll { hypot($0.x - aim.x, $0.y - aim.y) < 50 }
            if balloons.count < before { score += before - balloons.count; AudioServicesPlaySystemSound(1104) }
        }
        if hand != nil { progress = 0; return }
        // Клик взглядом: смотри в одну точку 1,5 секунды
        let p = gaze
        if hypot(p.x - anchor.x, p.y - anchor.y) > 30 {
            anchor = p; progress = 0; fired = false
        } else if !fired {
            // пока идёт видео, взгляд не трогает страницу (только кнопки)
            if playing && p.y >= 0 && p.y <= 500 && !menu && !keys && !help && list == nil { progress = 0; return }
            progress += 0.05 / 2
            if progress >= 1 { click(p); fired = true; progress = 0 }
        }
    }

    private func click(_ p: CGPoint) {
        if follow { follow = false; return }
        if p.y < 0 && p.y > -90 && p.x >= 0 && p.x < 200 {
            follow = true; carried = false; carryStart = head; still = head; stillTicks = 0
            return
        }
        AudioServicesPlaySystemSound(1104)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if sideOn && p.x >= sideX && p.x <= sideX + 800 && p.y >= 0 && p.y <= 500 {
            let js = "var e=document.elementFromPoint(\((p.x - sideX) / 800)*innerWidth, \(p.y / 500)*innerHeight); if(e){e.focus();e.click();}"
            side.evaluateJavaScript(js)
            side2.evaluateJavaScript(js)
            return
        }
        if extraOn && p.x >= -850 && p.x <= -50 && p.y >= 0 && p.y <= 500 {
            let js = "var e=document.elementFromPoint(\((p.x + 850) / 800)*innerWidth, \(p.y / 500)*innerHeight); if(e){e.focus();e.click();}"
            extra.evaluateJavaScript(js)
            extra2.evaluateJavaScript(js)
            return
        }
        guard p.x >= 0, p.x <= 800, p.y >= 0, p.y <= 770 else { return }
        if help {
            if p.y > 400 && p.y <= 500 { help = false; UserDefaults.standard.set(true, forKey: "helped") }
            return
        }
        if let items = list, p.y <= 500 {
            let i = Int(p.y / (500.0 / 6))
            if i < items.count { open(items[i]) }
            if i < items.count || i >= 5 { list = nil }
            return
        }
        if menu && p.y <= 500 {
            tile(min(11, Int(p.y / (500.0 / 3)) * 4 + Int(p.x / 200)))
            return
        }
        if keys && p.y >= 160 && p.y <= 500 {
            if p.y >= 200 {
                let r = keyRows[min(3, Int((p.y - 200) / 75))]
                press(r[min(r.count - 1, Int(p.x / (800 / CGFloat(r.count))))])
            }
            return
        }
        if p.y > 500 && !showBar { return }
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
        if p.y > 680 {
            switch cell {
            case 0: mode3D = (mode3D + 1) % 3; applyTheme()
            case 1: toggleCamera()
            case 2:   // одно окно справа, второе слева, потом закрыть оба
                guard let url = web.url else { break }
                if !sideOn {
                    sideOn = true
                    side.load(URLRequest(url: url)); side2.load(URLRequest(url: url))
                } else if !extraOn {
                    extraOn = true
                    extra.load(URLRequest(url: url)); extra2.load(URLRequest(url: url))
                } else {
                    sideOn = false; extraOn = false
                    for w in [side, side2, extra, extra2] { w.loadHTMLString("", baseURL: nil) }
                }
            case 6: handsOn.toggle(); updateTracker()
            case 5: toggleCinema()
            default: break
            }
            return
        }
        if p.y > 590 {
            switch cell {
            case 0: zoom = max(0.4, zoom - 0.1)
            case 1: zoom = min(1.8, zoom + 0.1)
            case 2: ipd = max(-30, ipd - 4)
            case 3: ipd = min(30, ipd + 4)
            case 4: dark.toggle(); applyTheme()
            case 5: theme = (theme + 1) % 4; world.set(theme)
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
                    Button(model.cinema ? "Свернуть" : "Во весь экран") { model.toggleCinema() }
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

    func cellWidth(_ name: String, _ count: Int) -> CGFloat {
        if name == "═══" { return 400 }
        if name == "Взять" || name == "Несу…" || name == "⤡ Размер" { return 200 }
        return 800 / CGFloat(count)
    }

    func grid(_ names: [String], height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                Text(name).font(.system(size: 28, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(width: cellWidth(name, names.count), height: height)
                    .background(Color(white: 0.15))
                    .border(Color.gray)
            }
        }
        .foregroundColor(.white)
        .frame(width: 800, height: height)
    }

    func eye(_ camera: SCNNode, web: WKWebView, width: CGFloat, height: CGFloat) -> some View {
        let scale = width * 0.9 / 800
        let s = scale * model.zoom
        let side: CGFloat = camera === model.world.left ? -1 : 1
        return ZStack {
            SceneView(scene: model.world.scene, pointOfView: camera, options: [.rendersContinuously])
                .allowsHitTesting(false)
                .onAppear { camera.camera?.fieldOfView = 2 * atan(height / (1200 * scale)) * 180 / .pi }

            Group {
                row(model.buttons)
                    .scaleEffect(s)
                    .offset(x: model.offset.width * scale, y: model.offset.height * scale + 250 * s)
                row(["Меньше", "Больше", "Глаза−", "Глаза+", "Тема", "Фон", model.status])
                    .scaleEffect(s)
                    .offset(x: model.offset.width * scale, y: model.offset.height * scale + 340 * s)
                row([["3D: выкл", "3D: SBS", "3D: OU"][model.mode3D], "Камера", "Окно", "Меню", "Клава", "Кино", "Руки"])
                    .scaleEffect(s)
                    .offset(x: model.offset.width * scale, y: model.offset.height * scale + 430 * s)
            }
            .opacity(model.showBar ? 1 : 0)

            if model.sideOn {
                WebHost(web: camera === model.world.left ? model.side : model.side2, fixed: true)
                    .frame(width: 800 * s, height: 500 * s)
                    .allowsHitTesting(false)
                    .offset(x: model.offset.width * scale + (model.sideX - 0) * s, y: model.offset.height * scale - 45 * s)
            }

            if model.extraOn {
                WebHost(web: camera === model.world.left ? model.extra : model.extra2, fixed: true)
                    .frame(width: 800 * s, height: 500 * s)
                    .allowsHitTesting(false)
                    .offset(x: model.offset.width * scale - 850 * s, y: model.offset.height * scale - 45 * s)
            }

            if model.loading {
                Text("Загрузка…").font(.headline).foregroundColor(.white)
                    .frame(width: 800 * s, height: 500 * s)
                    .background(Color.black)
                    .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)
                    .zIndex(1)
            }

            // касания отключены: в VR кликаем взглядом
            WebHost(web: web, fixed: true)
                .frame(width: 800 * s, height: 500 * s)
                .allowsHitTesting(false)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)

            if model.menu {
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { grid(Array(model.tiles[$0 * 4..<$0 * 4 + 4]), height: 500.0 / 3) }
                }
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)
            }
            if model.keys {
                VStack(spacing: 0) {
                    grid([model.typed + "_"], height: 40)
                    ForEach(model.keyRows.indices, id: \.self) { grid(model.keyRows[$0], height: 75) }
                }
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale + 35 * s)
            }

            if model.game > 0 {
                ForEach(model.balloons.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: model.game == 1 ? 35 * s : 4)
                        .fill(model.game == 1 ? Color.pink : Color.green)
                        .frame(width: 70 * s, height: 70 * s)
                        .offset(x: model.offset.width * scale + (model.balloons[i].x - 400) * s,
                                y: model.offset.height * scale + (model.balloons[i].y - 295) * s)
                }
                Text("Очки: \(model.score)").font(.headline).foregroundColor(.white)
                    .offset(y: -height * 0.4)
            }
            if let items = model.list {
                VStack(spacing: 0) {
                    ForEach(0..<5, id: \.self) { i in grid([i < items.count ? items[i] : "—"], height: 500.0 / 6) }
                    grid(["Закрыть"], height: 500.0 / 6)
                }
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)
            }
            if model.help {
                VStack(spacing: 0) {
                    Text("Щипнуть и отпустить: нажать\nЩипок и вести: листать\nЩипок за полоску сверху: тащить\nБез рук: смотри 1,5 секунды\nКнопки: посмотри вниз")
                        .font(.system(size: 34)).foregroundColor(.white)
                        .frame(width: 800, height: 400)
                        .background(Color.black)
                    grid(["Понятно"], height: 100)
                }
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 45 * s)
            }
            grid([model.follow ? "Несу…" : "Взять", "═══", "⤡ Размер"], height: 70)
                .scaleEffect(s)
                .offset(x: model.offset.width * scale, y: model.offset.height * scale - 335 * s)
                .opacity(model.cinema && model.pointer.y >= 0 ? 0 : 0.85)
            if let box = model.target {
                Rectangle().fill(Color.cyan.opacity(0.35))
                    .frame(width: box.width * s, height: box.height * s)
                    .offset(x: model.offset.width * scale + (box.midX - 400) * s,
                            y: model.offset.height * scale + (box.midY - 295) * s)
            }
            if let hand = model.hand {
                Path { path in   // луч от низа экрана к пальцу
                    path.move(to: CGPoint(x: width / 2, y: height))
                    path.addLine(to: CGPoint(x: width / 2 + hand.width * s, y: height / 2 + hand.height * s))
                }.stroke(Color.orange.opacity(0.6), lineWidth: 2)
                Circle().fill(Color.orange).frame(width: 12, height: 12)
                    .offset(x: hand.width * s, y: hand.height * s)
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

        set(0)
    }

    func set(_ theme: Int) {
        decor.childNodes.forEach { $0.removeFromParentNode() }
        let night = UIColor(red: 0.02, green: 0.03, blue: 0.1, alpha: 1)
        scene.background.contents = [night, .systemCyan, .darkGray, .black][theme]
        if theme == 1 {   // пляж
            add(SCNBox(width: 80, height: 0.01, length: 40, chamferRadius: 0), .systemYellow, 0, -1.6, 14)
            add(SCNBox(width: 80, height: 0.01, length: 40, chamferRadius: 0), .systemBlue, 0, -1.6, -26)
            add(SCNSphere(radius: 4), .systemOrange, 15, 14, -50)
        }
        if theme == 2 {   // комната с камином
            add(SCNBox(width: 10, height: 0.01, length: 10, chamferRadius: 0), .brown, 0, -1.6, 0)
            for (x, z, w, l) in [(0, -5, 10, 0.1), (0, 5, 10, 0.1), (-5, 0, 0.1, 10), (5, 0, 0.1, 10)] as [(Float, Float, CGFloat, CGFloat)] {
                add(SCNBox(width: w, height: 4, length: l, chamferRadius: 0), UIColor(red: 0.3, green: 0.2, blue: 0.18, alpha: 1), x, 0.4, z)
            }
            add(SCNBox(width: 0.2, height: 1.4, length: 2, chamferRadius: 0), .black, 4.9, -0.9, 0)
            for z in [-0.5, 0, 0.5] as [Float] {
                add(SCNPyramid(width: 0.4, height: CGFloat.random(in: 0.5...0.9), length: 0.4), .systemOrange, 4.6, -1.55, z)
            }
        }
        guard theme == 0 else { return }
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

// Задняя камера: кончики пальцев и картинка комнаты
final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((CGPoint?, Bool, CGImage?) -> Void)?
    private var pinching = false
    var wantImage = false
    var aspect: CGFloat = 1.08   // ширина / высота одного глаза
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "hands")
    private let context = CIContext()
    private var ready = false

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            self.queue.async {
                if !self.ready {
                    guard let device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) ?? AVCaptureDevice.default(for: .video),
                          let input = try? AVCaptureDeviceInput(device: device) else { return }
                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    self.session.sessionPreset = .hd1280x720
                    self.session.addInput(input)
                    self.session.addOutput(output)
                    self.ready = true
                }
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() { queue.async { self.session.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        var cursor: CGPoint?
        if let hand = request.results?.first, let points = try? hand.recognizedPoints(.all),
           let wrist = points[.wrist], let knuckle = points[.indexMCP],
           let index = points[.indexTip], let thumb = points[.thumbTip],
           knuckle.confidence > 0.5, index.confidence > 0.3, thumb.confidence > 0.3 {
            cursor = knuckle.location   // сустав не смещается при щипке
            // щипок считается относительно размера ладони, с запасом на отпускание
            let size = hypot((knuckle.location.x - wrist.location.x) * 1.78, knuckle.location.y - wrist.location.y)
            let gap = hypot((index.location.x - thumb.location.x) * 1.78, index.location.y - thumb.location.y)
            pinching = gap < size * (pinching ? 0.55 : 0.3)
        } else {
            pinching = false
        }
        var image: CGImage?
        if wantImage {
            let frame = CIImage(cvPixelBuffer: pixels)
            let full = frame.extent
            let width = min(full.width, full.height * aspect)
            image = context.createCGImage(frame, from: CGRect(x: (full.width - width) / 2, y: 0, width: width, height: full.height))
        }
        onFrame?(cursor, pinching, image)
    }
}

final class FullscreenHandler: NSObject, WKScriptMessageHandler {
    var action: (() -> Void)?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        action?()
    }
}
