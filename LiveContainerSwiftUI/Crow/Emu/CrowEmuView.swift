import AVFoundation
import GameController
import SwiftUI
import UIKit
import CrowSyncCore

/// Core used by the Play action. GB/GBC/GBA always use the existing mGBA path.
func crowMakeEmuCore(for system: CrowEmuSystem) throws -> CrowEmuCore {
    switch system {
    case .gba, .gb, .gbc: return CrowMGBACore()
    case .nes, .snes:
        guard let core = CrowRetroRegistry.core(for: system) else {
            throw CrowEmuError.failed("This system isn't available in this build")
        }
        return core
    case .n64, .nds:
        // TODO: N64 needs an analog stick and C buttons; DS needs two screens and touch input.
        throw CrowEmuError.failed("N64 and DS playback is not supported yet.")
    }
}

// MARK: - Session (emulation loop, saves, input)

/// Runs one game: owns the core, the display link loop, audio and battery/state saves. Main thread only.
final class CrowEmuSession: ObservableObject {
    let game: CrowEmuGame
    let screenView = CrowEmuScreenView()
    @Published var errorText: String?
    @Published var toast: String?
    @Published var integerScale: Bool {
        didSet {
            screenView.integerScale = integerScale
            UserDefaults.standard.set(integerScale, forKey: "crow.emu.integerScale")
        }
    }

    private var core: CrowEmuCore?
    private let ring = CrowAudioRing(capacity: 48000 / 10 * 2) // ~100 ms of stereo
    private var audio: CrowEmuAudio?
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var accumulator: CFTimeInterval = 0
    private var lastFlush: CFTimeInterval = 0
    private var touchButtons: CrowEmuButtons = []
    private let frameDuration: CFTimeInterval

    init(game: CrowEmuGame) {
        self.game = game
        frameDuration = 1 / game.system.frameRate
        integerScale = UserDefaults.standard.bool(forKey: "crow.emu.integerScale")
        screenView.integerScale = integerScale
        do {
            let core = try crowMakeEmuCore(for: game.system)
            try FileManager.default.createDirectory(at: CrowEmuStorage.savesDir, withIntermediateDirectories: true)
            try core.load(romURL: game.romURL, batterySaveURL: game.batteryURL)
            self.core = core
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: Loop

    func start() {
        guard let core, link == nil else { return }
        audio = CrowEmuAudio(ring: ring, sampleRate: core.audioSampleRate)
        audio?.start()
        lastTick = 0
        accumulator = 0
        lastFlush = CACurrentMediaTime()
        // the proxy keeps the display link from retaining the session
        let link = CADisplayLink(target: CrowEmuLinkProxy(self), selector: #selector(CrowEmuLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Stops the loop and writes the battery save (pause, background, close).
    func stop() {
        link?.invalidate()
        link = nil
        audio?.stop()
        audio = nil
        ring.clear()
        core?.flushBatterySave()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let core else { return }
        let now = link.timestamp
        if lastTick == 0 { lastTick = now }
        accumulator += min(now - lastTick, 0.25)
        lastTick = now
        var ran = 0
        while accumulator >= frameDuration && ran < 3 {
            core.setInput(touchButtons.union(CrowEmuSession.padButtons(for: game.system)))
            core.runFrame()
            core.drainAudio(into: ring)
            accumulator -= frameDuration
            ran += 1
        }
        if ran == 3 { accumulator = 0 } // too far behind: drop time instead of spiralling
        if ran > 0 { present() }
        if now - lastFlush >= 30 {
            lastFlush = now
            core.flushBatterySave()
        }
    }

    private func present() {
        guard let core else { return }
        let frame = core.videoFrame
        guard let data = CFDataCreate(nil, frame.pixels.assumingMemoryBound(to: UInt8.self), frame.bytesPerRow * frame.height),
              let provider = CGDataProvider(data: data),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: frame.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                  // the 4th byte is padding, not alpha
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        screenView.show(image)
    }

    // MARK: Input

    func set(_ button: CrowEmuButtons, pressed: Bool) {
        if pressed { touchButtons.formUnion(button) } else { touchButtons.subtract(button) }
    }

    func setDpad(_ direction: CrowEmuButtons) {
        touchButtons.subtract([.up, .down, .left, .right])
        touchButtons.formUnion(direction)
    }

    /// VoiceOver activation: hold for a few frames so the game sees it.
    func tap(_ button: CrowEmuButtons) {
        set(button, pressed: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.set(button, pressed: false) }
    }

    /// Bluetooth pads, read every frame. Face buttons go by position: the right one is GBA A, the bottom one is GBA B.
    private static func padButtons(for system: CrowEmuSystem) -> CrowEmuButtons {
        var out: CrowEmuButtons = []
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            if pad.buttonB.isPressed { out.insert(.a) }
            if pad.buttonA.isPressed { out.insert(.b) }
            if system == .snes {
                if pad.buttonY.isPressed { out.insert(.x) }
                if pad.buttonX.isPressed { out.insert(.y) }
            }
            if pad.leftShoulder.isPressed || pad.leftTrigger.isPressed { out.insert(.l) }
            if pad.rightShoulder.isPressed || pad.rightTrigger.isPressed { out.insert(.r) }
            if pad.buttonMenu.isPressed { out.insert(.start) }
            if pad.buttonOptions?.isPressed == true { out.insert(.select) }
            if pad.dpad.up.isPressed { out.insert(.up) }
            if pad.dpad.down.isPressed { out.insert(.down) }
            if pad.dpad.left.isPressed { out.insert(.left) }
            if pad.dpad.right.isPressed { out.insert(.right) }
            out.formUnion(.dpad(x: Double(pad.leftThumbstick.xAxis.value), y: Double(pad.leftThumbstick.yAxis.value), deadzone: 0.4))
        }
        return out
    }

    // MARK: Save state (one slot)

    func saveState() {
        do {
            guard let core else { throw CrowEmuError.failed("No game is running.") }
            let data = try core.saveState()
            try FileManager.default.createDirectory(at: CrowEmuStorage.savesDir, withIntermediateDirectories: true)
            try data.write(to: game.stateURL, options: .atomic)
            show("State saved")
        } catch {
            errorText = "Could not save the state. \(error.localizedDescription)"
        }
    }

    func loadState() {
        do {
            guard let core else { throw CrowEmuError.failed("No game is running.") }
            try core.loadState(Data(contentsOf: game.stateURL))
            show("State loaded")
        } catch {
            errorText = "Could not load the state. \(error.localizedDescription)"
        }
    }

    func reset() {
        guard let core else { return }
        core.reset()
        show("Reset")
    }

    private func show(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }
}

private final class CrowEmuLinkProxy: NSObject {
    weak var session: CrowEmuSession?
    init(_ session: CrowEmuSession) { self.session = session }
    @objc func tick(_ link: CADisplayLink) {
        guard let session else { link.invalidate(); return }
        session.tick(link)
    }
}

// MARK: - Audio

/// AVAudioEngine output fed from the ring. Not tied to the main actor: the render block runs on the audio thread.
final class CrowEmuAudio {
    private let engine = AVAudioEngine()
    private let scratchFrames = 8192
    private let scratch: UnsafeMutablePointer<Int16>

    init(ring: CrowAudioRing, sampleRate: Double) {
        let frames = scratchFrames
        let scratch = UnsafeMutablePointer<Int16>.allocate(capacity: frames * 2)
        self.scratch = scratch
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        // standard format = Float32, one buffer per channel
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let n = min(Int(frameCount), frames)
            let got = ring.read(into: scratch, count: n * 2) / 2
            for (channel, buffer) in buffers.enumerated() {
                guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let side = min(channel, 1)
                for i in 0..<Int(frameCount) {
                    out[i] = i < got ? Float(scratch[i * 2 + side]) / 32768 : 0
                }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    deinit { scratch.deallocate() }

    func start() {
        // shortcut: .ambient follows the silent switch and mixes with other audio; add a "sound with silent mode" setting later
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        try? AVAudioSession.sharedInstance().setActive(true)
        engine.prepare()
        try? engine.start()
    }

    func stop() { engine.stop() }
}

// MARK: - Screen

/// Shows frames as CALayer contents, nearest-neighbour, aspect fit, optionally whole-pixel scale only.
final class CrowEmuScreenView: UIView {
    private let screen = CALayer()
    private var contentSize = CGSize(width: 240, height: 160)
    var integerScale = false { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        screen.magnificationFilter = .nearest
        screen.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(screen)
        isAccessibilityElement = true
        accessibilityLabel = "Game screen"
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.contents = image
        CATransaction.commit()
        let size = CGSize(width: image.width, height: image.height)
        if size != contentSize {
            contentSize = size
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pixelsPerPoint = window?.screen.scale ?? UIScreen.main.scale
        // scale in device pixels so integer mode is exact on screen
        var scale = min(bounds.width * pixelsPerPoint / contentSize.width, bounds.height * pixelsPerPoint / contentSize.height)
        if integerScale && scale >= 1 { scale = scale.rounded(.down) }
        let size = CGSize(width: contentSize.width * scale / pixelsPerPoint, height: contentSize.height * scale / pixelsPerPoint)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                              width: size.width, height: size.height)
        CATransaction.commit()
    }
}

private struct CrowEmuScreen: UIViewRepresentable {
    let view: CrowEmuScreenView
    func makeUIView(context: Context) -> CrowEmuScreenView { view }
    func updateUIView(_ uiView: CrowEmuScreenView, context: Context) {}
}

// MARK: - Full-screen player

struct CrowEmuView: View {
    @StateObject private var session: CrowEmuSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(game: CrowEmuGame) {
        _session = StateObject(wrappedValue: CrowEmuSession(game: game))
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                if session.game.system == .n64 || session.game.system == .nds {
                    Text("N64 and DS playback is not supported yet.")
                        .foregroundColor(.crowTextPrimary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                } else if landscape {
                    HStack(spacing: 12) {
                        leftCluster
                        CrowEmuScreen(view: session.screenView)
                        rightCluster
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 52)
                } else {
                    VStack(spacing: 16) {
                        CrowEmuScreen(view: session.screenView)
                            .frame(height: min(geo.size.width * 2 / 3, geo.size.height * 0.5))
                            .padding(.top, 52)
                        Spacer(minLength: 0)
                        HStack(alignment: .bottom) {
                            leftCluster
                            Spacer(minLength: 8)
                            rightCluster
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                    }
                }
                topBar
                if let toast = session.toast {
                    Text(toast)
                        .font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                        .foregroundColor(.crowTextPrimary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.crowCard))
                        .padding(.top, 60)
                        .transition(.opacity)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear { session.start() }
        .onDisappear { session.stop() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { session.start() } else { session.stop() }
        }
        .alert("Can't play this game", isPresented: Binding(get: { session.errorText != nil }, set: { if !$0 { session.errorText = nil } })) {
            Button("OK") {}
        } message: {
            Text(session.errorText ?? "")
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                session.stop()
                dismiss()
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close game")
            Spacer()
            Text(session.game.title)
                .font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                .foregroundColor(.crowTextSecondary)
                .lineLimit(1)
            Spacer()
            Menu {
                Button { session.saveState() } label: { Label("Save state", systemImage: "square.and.arrow.down") }
                Button { session.loadState() } label: { Label("Load state", systemImage: "square.and.arrow.up") }
                Button { session.integerScale.toggle() } label: {
                    if session.integerScale { Label("Whole-pixel scaling", systemImage: "checkmark") } else { Text("Whole-pixel scaling") }
                }
                Button(role: .destructive) { session.reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Game menu")
        }
        .font(.title3)
        .foregroundColor(.crowTextPrimary)
        .padding(.horizontal, 8)
    }

    private var leftCluster: some View {
        VStack(spacing: 18) {
            if session.game.system != .nes {
                CrowPadButton(title: "L", button: .l, session: session, size: CGSize(width: 76, height: 44), accessibility: "L shoulder")
            }
            CrowDpad(session: session)
            CrowPadButton(title: "SELECT", button: .select, session: session, size: CGSize(width: 76, height: 44), accessibility: "Select")
        }
    }

    private var rightCluster: some View {
        VStack(spacing: session.game.system == .snes ? 8 : 18) {
            if session.game.system != .nes {
                CrowPadButton(title: "R", button: .r, session: session, size: CGSize(width: 76, height: 44), accessibility: "R shoulder")
            }
            if session.game.system == .snes {
                HStack(spacing: 14) {
                    CrowPadButton(title: "Y", button: .y, session: session, size: CGSize(width: 64, height: 64), accessibility: "Y")
                    CrowPadButton(title: "X", button: .x, session: session, size: CGSize(width: 64, height: 64), accessibility: "X")
                }
            }
            HStack(spacing: 14) {
                CrowPadButton(title: "B", button: .b, session: session, size: CGSize(width: 64, height: 64), accessibility: "B").padding(.top, 36)
                CrowPadButton(title: "A", button: .a, session: session, size: CGSize(width: 64, height: 64), accessibility: "A")
            }
            CrowPadButton(title: "START", button: .start, session: session, size: CGSize(width: 76, height: 44), accessibility: "Start")
        }
    }
}

// MARK: - Controls

/// Press-and-hold button. @GestureState resets on end or cancel, so a button can't stick down.
private struct CrowPadButton: View {
    let title: String
    let button: CrowEmuButtons
    let session: CrowEmuSession
    let size: CGSize
    let accessibility: String
    @GestureState private var pressed = false

    var body: some View {
        let round = size.width == size.height
        Text(title)
            .font(round ? Font.crowDisplay(24, weight: .bold, relativeTo: .title2) : Font.crowMono(13, weight: .semibold, relativeTo: .footnote))
            .foregroundColor(.crowTextPrimary)
            .frame(width: size.width, height: size.height)
            .background(
                RoundedRectangle(cornerRadius: round ? size.width / 2 : 14, style: .continuous)
                    .fill(pressed ? Color.crowViolet : Color.crowCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: round ? size.width / 2 : 14, style: .continuous)
                    .strokeBorder(Color.crowCardEdge, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
            .onChange(of: pressed) { session.set(button, pressed: $0) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.tap(button) }
    }
}

/// One touch area for all four directions, so sliding a thumb (and diagonals) works.
private struct CrowDpad: View {
    let session: CrowEmuSession
    @GestureState private var direction: CrowEmuButtons = []
    private let side: CGFloat = 150

    var body: some View {
        ZStack {
            Circle().fill(Color.crowCard).overlay(Circle().strokeBorder(Color.crowCardEdge, lineWidth: 1))
            VStack(spacing: 0) {
                arrow("chevron.up", .up, "Up")
                HStack(spacing: 0) {
                    arrow("chevron.left", .left, "Left")
                    Color.clear.frame(width: 50, height: 50)
                    arrow("chevron.right", .right, "Right")
                }
                arrow("chevron.down", .down, "Down")
            }
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0).updating($direction) { value, state, _ in
                let half = side / 2
                state = .dpad(x: Double((value.location.x - half) / half), y: Double((half - value.location.y) / half), deadzone: 0.2)
            }
        )
        .onChange(of: direction) { session.setDpad($0) }
    }

    private func arrow(_ symbol: String, _ button: CrowEmuButtons, _ label: String) -> some View {
        Image(systemName: symbol)
            .font(.title2.weight(.bold))
            .foregroundColor(direction.contains(button) ? Color.crowViolet : Color.crowTextSecondary)
            .frame(width: 50, height: 50)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.tap(button) }
    }
}
