import ReplayKit
import SwiftUI

extension Color {
    static let argusGreen = Color(red: 0, green: 0.902, blue: 0.463)       // #00E676
    static let argusTeal = Color(red: 0.114, green: 0.914, blue: 0.714)    // #1DE9B6
    static let argusSubtext = Color(red: 0.541, green: 0.541, blue: 0.6)   // #8A8A99
    static let argusWarn = Color(red: 1, green: 0.42, blue: 0.29)
    static let glass = Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.72)
}

private let argusGradient = LinearGradient(colors: [.argusGreen, .argusTeal], startPoint: .leading, endPoint: .trailing)

struct ContentView: View {
    @EnvironmentObject var model: ArgusViewModel
    @State private var typed = ""
    @State private var showSettings = false
    @FocusState private var typing: Bool

    var body: some View {
        ZStack {
            background
            VStack(spacing: 10) {
                header
                modePicker
                if model.scanningQR {
                    scanBanner
                } else if model.mode == .screen {
                    screenPanel
                } else {
                    cameraPicker
                    if model.mode == .slt { signPanel }
                }
                Spacer(minLength: 0)
                transcript
                inputRow
                controls
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(model) }
    }

    // MARK: Background

    private var headView: Bool {
        !model.scanningQR && model.mode != .screen && model.cameraEnabled && model.cameraSource == .head
    }

    @ViewBuilder private var background: some View {
        let ownView = model.camera.isRunning && (model.scanningQR || (model.mode != .screen && !headView))
        if headView, let image = model.headImage {
            // The head-mount picture is landscape, much wider than the screen. The GeometryReader keeps
            // it inside the screen: a bare scaledToFill image is as wide as the picture and made the
            // whole layout that wide, which pushed the buttons off both sides.
            GeometryReader { geo in
                ZStack {
                    Color.black
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)  // the whole picture ARGUS sees
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityLabel("Head-mount camera")
            shade
        } else if ownView {
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            shade
        } else {
            LinearGradient(colors: [Color(red: 0.03, green: 0.04, blue: 0.06), .black],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: model.mode == .screen ? "iphone" : (headView ? CameraSource.head.symbol : "camera"))
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(argusGradient)
                Text(model.mode == .screen
                     ? (model.screenSharing ? "ARGUS can see this iPhone's screen" : "Screen mode looks at this iPhone's screen")
                     : headView ? (model.headNote.isEmpty ? "Waiting for the head-mount camera…" : model.headNote)
                     : "Camera is off")
                    .font(.footnote).foregroundColor(.argusSubtext).multilineTextAlignment(.center).padding(.horizontal, 30)
            }
        }
    }

    private var shade: some View {
        LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.75)],
                       startPoint: .top, endPoint: .bottom).ignoresSafeArea()
    }

    // MARK: Cameras and screen

    /// Back camera, front camera, or the head-mount camera plugged into the PC.
    private var cameraPicker: some View {
        HStack(spacing: 4) {
            ForEach(CameraSource.allCases) { source in
                let selected = model.cameraEnabled && model.cameraSource == source
                Button { model.selectCamera(source) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: source.symbol).font(.system(size: 12, weight: .semibold))
                        Text(source.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .padding(.vertical, 7).frame(maxWidth: .infinity)
                    .foregroundColor(selected ? .black : .white)
                    .background(Capsule().fill(selected ? Color.argusGreen.opacity(0.9) : Color.clear))
                }
                .accessibilityLabel("\(source.title) camera")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.glass))
    }

    /// Screen mode: ARGUS looks at this iPhone's own screen, never the camera.
    private var screenPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.screenSharing ? "Sharing this iPhone's screen" : "Screen mode uses this iPhone's screen",
                  systemImage: "iphone")
                .font(.caption.weight(.semibold)).foregroundColor(.argusTeal)
            Text(model.screenSharing ? "Open any app and say \"Hey Argus, what's on my screen?\""
                 : "Tap Share screen, pick ARGUS Screen and press Start Broadcast. The camera is not used.")
                .font(.system(size: 14)).foregroundColor(.white)
            HStack(spacing: 10) {
                pill(model.screenSharing ? "Stop sharing" : "Share screen",
                     model.screenSharing ? "stop.circle" : "rectangle.on.rectangle") {}
                    .allowsHitTesting(false)
                    .overlay(BroadcastButton().opacity(0.02))  // the real system button sits on top of the label
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.glass))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.argusTeal.opacity(0.35)))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("A.R.G.U.S.")
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                    .foregroundStyle(argusGradient)
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusText).font(.caption).foregroundColor(.argusSubtext)
                }
            }
            Spacer()
            metric("VRAM", "\(model.metrics.vramUsed)/\(model.metrics.vramTotal)G")
            metric("GPU", model.metrics.temperature == "--" ? "--" : "\(model.metrics.temperature)°")
            if model.guiding, let guideMs = Double(model.metrics.guideLatency) {
                // While guiding: how long guidance takes from the camera picture to its voice
                metric("Guide", String(format: "%.1fs", guideMs / 1000))
            } else {
                metric("Reply", model.metrics.latency == "--" ? "--" : "\(model.metrics.latency)ms")
            }
            languageChip
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.title3).foregroundColor(.white.opacity(0.85))
            }
            .accessibilityLabel("Settings")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.glass))
        .padding(.top, 4)
    }

    /// বাং | EN: the language ARGUS speaks and listens in, in every mode. Bangla is the default; tap EN for
    /// English (or say "speak English" / "speak Bengali").
    private var languageChip: some View {
        HStack(spacing: 0) {
            ForEach([ReplyLanguage.bengali, ReplyLanguage.english]) { l in
                let active = model.replyLanguage == l
                Button { model.selectLanguage(l) } label: {
                    Text(l.short).font(.caption.weight(.semibold)).foregroundColor(active ? .black : .white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(active ? Color.argusTeal : Color.clear))
                }
                .accessibilityLabel(active ? "ARGUS speaks \(l.title)" : "Switch ARGUS to \(l.title)")
            }
        }
        .padding(2)
        .overlay(Capsule().stroke(Color.argusTeal.opacity(0.6), lineWidth: 1))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(.white)
            Text(label).font(.system(size: 9)).foregroundColor(.argusSubtext)
        }
    }

    private var statusColor: Color {
        switch model.connection {
        case .connected: return .argusGreen
        case .connecting: return .yellow
        case .disconnected: return .red
        }
    }

    private var statusText: String {
        switch model.connection {
        case .connected:
            if !model.findTarget.isEmpty { return "Connected • Finding \(model.findTarget)" }
            return model.guiding ? "Connected • Guiding" : "Connected • \(model.mode.title)"
        case .connecting: return "Connecting…"
        case .disconnected: return "Offline • tap ⚙︎ to connect to your PC"
        }
    }

    private var scanBanner: some View {
        VStack(spacing: 10) {
            Label("Point the camera at the QR code", systemImage: "qrcode.viewfinder")
                .font(.headline).foregroundColor(.white)
            Text("On the PC, press Connect phone to show it.")
                .font(.footnote).foregroundColor(.argusSubtext)
            Button("Cancel") { model.stopQRScan() }
                .font(.footnote.weight(.semibold)).foregroundColor(.black)
                .padding(.horizontal, 18).padding(.vertical, 7)
                .background(Capsule().fill(Color.argusGreen))
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.glass))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.argusGreen.opacity(0.5)))
    }

    // MARK: Modes

    private var modePicker: some View {
        HStack(spacing: 8) {
            ForEach(ArgusMode.allCases) { m in
                if m != .slt || model.sltAvailable {
                    Button { model.selectMode(m) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: m.symbol).font(.system(size: 13, weight: .semibold))
                            Text(m.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .padding(.vertical, 8).frame(maxWidth: .infinity)
                        .foregroundColor(model.mode == m ? .black : .white)
                        .background(Capsule().fill(model.mode == m ? AnyShapeStyle(argusGradient) : AnyShapeStyle(Color.glass)))
                    }
                    .accessibilityLabel("\(m.title) mode")
                    .accessibilityAddTraits(model.mode == m ? .isSelected : [])
                }
            }
        }
    }

    // MARK: Sign language

    private var signPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(model.signStatus, systemImage: "hand.raised.fill")
                    .font(.caption.weight(.semibold)).foregroundColor(.argusTeal)
                Spacer()
                Menu {
                    ForEach(model.signLanguages) { l in
                        Button {
                            model.selectSignLanguage(l.code)
                        } label: {
                            Text(l.ready ? l.signLanguage : "\(l.signLanguage) (not ready)")
                        }
                        .disabled(!l.ready)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(currentSignLabel).font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().stroke(Color.argusTeal.opacity(0.6)))
                    .foregroundColor(.white)
                }
            }
            Text(model.signCaption.isEmpty ? "Sign in front of the camera, then pause." : model.signCaption)
                .font(.system(size: model.signCaption.isEmpty ? 15 : 24, weight: .bold))
                .foregroundColor(model.signCaption.isEmpty ? .argusSubtext : .white)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !model.signCaptionEnglish.isEmpty {
                Text(model.signCaptionEnglish).font(.system(size: 17, weight: .medium)).foregroundColor(.argusGreen)
            }
            HStack(spacing: 10) {
                pill("Translate now", "text.bubble") { model.signControl("translate") }
                pill("Clear", "xmark") { model.signControl("clear") }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.glass))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.argusTeal.opacity(0.35)))
    }

    private var currentSignLabel: String {
        model.signLanguages.first { $0.code == model.signLanguage }?.signLanguage ?? model.signLanguage.uppercased()
    }

    private func pill(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .foregroundColor(.white)
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(model.messages) { m in
                        bubble(m).id(m.id)
                    }
                    if model.thinking {
                        HStack(spacing: 6) {
                            ProgressView().tint(.argusGreen).scaleEffect(0.8)
                            Text("Thinking…").font(.caption).foregroundColor(.argusSubtext)
                        }
                    }
                    if !model.speech.partial.isEmpty {
                        Text(model.speech.partial).font(.callout.italic()).foregroundColor(.white.opacity(0.6))
                            .id("partial")
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: model.mode == .slt ? 170 : 300)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.glass))
            .onChange(of: model.messages) { msgs in
                if let last = msgs.last { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: model.speech.partial) { _ in proxy.scrollTo("partial", anchor: .bottom) }
        }
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        switch m.sender {
        case .system:
            Text(m.text).font(.caption).foregroundColor(.argusSubtext)
        case .you:
            HStack {
                Spacer(minLength: 40)
                Text(m.text).font(.callout).foregroundColor(.black)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.argusGreen))
            }
        case .argus:
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.isWarning ? "⚠︎ A.R.G.U.S." : "A.R.G.U.S.")
                        .font(.caption2.weight(.bold)).foregroundColor(m.isWarning ? .argusWarn : .argusTeal)
                    if m.translation.isEmpty {
                        Text(m.text.isEmpty ? "…" : m.text).font(.callout).foregroundColor(.white)
                            .textSelection(.enabled)
                    } else {
                        Text(m.translation).font(.body).foregroundColor(.white).textSelection(.enabled)  // what was spoken, in Bangla
                        Text(m.text).font(.caption).foregroundColor(.argusSubtext)                        // the English it came from
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14).fill(m.isWarning ? Color.argusWarn.opacity(0.25) : Color.white.opacity(0.1)))
                Spacer(minLength: 40)
            }
        }
    }

    // MARK: Input

    private var inputRow: some View {
        HStack(spacing: 8) {
            Button { model.ocrMode.toggle() } label: {
                Text("OCR").font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(Capsule().fill(model.ocrMode ? Color.argusGreen : Color.glass))
                    .foregroundColor(model.ocrMode ? .black : .white)
            }
            .accessibilityLabel(model.ocrMode ? "OCR on" : "OCR off")
            TextField("Ask ARGUS…", text: $typed)
                .focused($typing)
                .submitLabel(.send)
                .onSubmit(send)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Capsule().fill(Color.glass))
                .foregroundColor(.white)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)).foregroundStyle(argusGradient)
            }
            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Send")
        }
    }

    private func send() {
        model.sendTyped(typed)
        typed = ""
        typing = false
    }

    // MARK: Controls

    private var controls: some View {
        HStack(alignment: .center) {
            let cameraOn = model.cameraEnabled && model.mode != .screen
            control(cameraOn ? "video.fill" : "video.slash.fill", "Camera", on: cameraOn) { model.toggleCamera() }
            Spacer()
            control("doc.text.viewfinder", "Read this", on: false) { model.readThis() }
            Spacer()
            Button { model.toggleVoice() } label: {
                ZStack {
                    Circle().fill(model.voiceOn ? AnyShapeStyle(argusGradient) : AnyShapeStyle(Color.glass))
                        .frame(width: 72, height: 72)
                        .shadow(color: model.voiceOn ? .argusGreen.opacity(0.6) : .clear, radius: 14)
                    Image(systemName: model.voiceOn ? "mic.fill" : "mic.slash.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(model.voiceOn ? .black : .white)
                }
            }
            .accessibilityLabel(model.voiceOn ? "Voice on" : "Voice off")
            Spacer()
            control("figure.walk.motion", model.guiding ? "Stop guide" : "Guide", on: model.guiding) { model.toggleGuide() }
            Spacer()
            control("stop.fill", "Stop", on: false) { model.stopTalking() }
        }
        .padding(.horizontal, 6)
    }

    private func control(_ icon: String, _ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(on ? Color.argusGreen.opacity(0.9) : Color.glass))
                    .foregroundColor(on ? .black : .white)
                Text(title).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.8))
            }
        }
        .accessibilityLabel(title)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: ArgusViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.finder.servers.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Looking for ARGUS on this network…").foregroundColor(.secondary)
                        }
                    }
                    ForEach(model.finder.servers) { server in
                        Button {
                            model.connect(to: server)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer").foregroundColor(.argusGreen)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name).foregroundColor(.primary)
                                    Text(server.urls.first?.replacingOccurrences(of: "ws://", with: "")
                                        .replacingOccurrences(of: "/ws", with: "") ?? "")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                if model.connection == .connected && server.name == model.pcName {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(.argusGreen)
                                }
                            }
                        }
                    }
                } header: {
                    Text("PCs on this network")
                } footer: {
                    Text("Start ARGUS on your PC and put the phone on the same Wi-Fi, or join the PC to this phone's hotspot. "
                         + "The phone sends your voice and camera; the models run on the PC.")
                }

                Section {
                    Button {
                        model.startQRScan()
                        dismiss()
                    } label: {
                        Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text("In the PC app press Connect phone, then point this phone at the QR code.")
                }

                Section {
                    TextField("192.168.1.10", text: $address)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect to this address") {
                        model.reconnect(to: normalized(address))
                        dismiss()
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Or type the PC's address")
                } footer: {
                    Text("It is shown in the PC app's Connect phone panel. Port 8000 is added for you.")
                }

                Section {
                    ForEach([ReplyLanguage.bengali, ReplyLanguage.english]) { l in
                        Button { model.selectLanguage(l) } label: {
                            HStack {
                                Text(l.native == l.title ? l.title : "\(l.native) (\(l.title))").foregroundColor(.primary)
                                Spacer()
                                if model.replyLanguage == l { Image(systemName: "checkmark").foregroundColor(.argusGreen) }
                            }
                        }
                    }
                } header: {
                    Text("Language")
                } footer: {
                    Text("ARGUS speaks, answers and listens in this language in every mode. Bangla is the default. \"Hey Argus\" wakes it in both languages. You can also say \"speak English\" or \"বাংলায় বলো\".")
                }

                Section {
                    Toggle(isOn: $model.handsFree) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hands-free")
                            Text("Opens ready to talk, says its status out loud").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .tint(.argusGreen)
                } header: {
                    Text("Blind use")
                } footer: {
                    Text("For a blind user: when the app opens it starts Assistive mode with the back camera and listens straight away, and it says \"connected\", \"connection lost\" and \"going to sleep\" out loud. Say \"Hey Argus, guide me\", \"where is the door\", \"torch on\" or \"open WhatsApp\".")
                }

                Section("Connected PC") {
                    LabeledContent("Name", value: model.pcName.isEmpty ? "--" : model.pcName)
                    LabeledContent("GPU", value: model.metrics.gpuName.isEmpty ? "--" : model.metrics.gpuName)
                    LabeledContent("Last reply", value: model.metrics.latency == "--" ? "--" : "\(model.metrics.latency) ms")
                    LabeledContent("Guidance", value: Double(model.metrics.guideLatency).map { String(format: "%.1f s", $0 / 1000) } ?? "--")
                }
                Section {
                    Button("Clear conversation", role: .destructive) { model.clearChat() }
                }
            }
            .navigationTitle("Connect to PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                address = model.serverURL.replacingOccurrences(of: "ws://", with: "")
                    .replacingOccurrences(of: ":8000/ws", with: "").replacingOccurrences(of: "/ws", with: "")
            }
        }
    }

    /// Accepts "192.168.1.10" or "192.168.1.10:8000" and fills in the rest.
    private func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.hasPrefix("ws://") && !s.hasPrefix("wss://") { s = "ws://" + s }
        let afterScheme = s.components(separatedBy: "://").last ?? s
        let hostPort = afterScheme.split(separator: "/").first.map(String.init) ?? afterScheme
        if !hostPort.contains(":") { s = s.replacingOccurrences(of: hostPort, with: hostPort + ":8000") }
        if !afterScheme.contains("/") { s += "/ws" }
        return s
    }
}

/// The system "Start Broadcast" button, set to the ARGUS Screen extension. Starting and stopping the
/// screen broadcast can only be done through it (iOS rule).
struct BroadcastButton: UIViewRepresentable {
    static let extensionID = "edu.nsu.argus.companion.screen"

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 150, height: 34))
        picker.preferredExtension = Self.extensionID
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        // Stretch the picker's own button over the whole area so a tap anywhere on the label works.
        for case let button as UIButton in uiView.subviews {
            button.frame = uiView.bounds
            button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
    }
}
