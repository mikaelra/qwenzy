import SwiftUI

private let qwenBlue = Color(red: 0.55, green: 0.80, blue: 1.0)

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.screen {
        case .home: HomeView()
        case .chat: ChatView()
        case .ended: EndedView()
        }
    }
}

// ---------- home: the Hetzner server, or another server by QR ----------

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false
    @State private var confirmStart = false
    @State private var confirmStop = false
    @State private var confirmDelete = false
    @State private var confirmRemove = false
    @State private var keyEntry = false
    @State private var token = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Qwenzy").font(.largeTitle.bold()).foregroundStyle(qwenBlue)
                if !model.bill.isEmpty {
                    Text(model.bill).font(.footnote.weight(.semibold)).padding(8)
                        .frame(maxWidth: .infinity).background(Color.orange.opacity(0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                hetzner
                other
                if model.busy { ProgressView() }
                if !model.status.isEmpty {
                    Text(model.status).font(.callout).foregroundStyle(.orange)
                }
            }
            .padding(22)
        }
        .refreshable { await model.refreshHetzner() }
        .task {
            while !Task.isCancelled {
                if model.hasHetzner { await model.refreshHetzner() }
                try? await Task.sleep(for: .seconds(model.hServer == nil ? 60 : 20))
            }
        }
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .bottom) {
                QRScanner { code in
                    scanning = false
                    Task { await model.pair(code) }
                }
                .ignoresSafeArea()
                Button("Cancel") { scanning = false }
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 40)
            }
        }
        .alert("Hetzner API key", isPresented: $keyEntry) {
            SecureField("API key", text: $token)
            Button("Save") { let t = token; token = ""; Task { await model.setUpWithoutPC(token: t) } }
            Button("Cancel", role: .cancel) { token = "" }
        } message: {
            Text("Only if you have no PC set up: the phone then makes the chat disk's key itself. Hetzner console → your project → Security → API tokens → Read & Write.")
        }
        .confirmationDialog("Start the Qwen server?", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("Start") { model.startServer() }
        } message: {
            Text(priceText + " Hetzner bills every hour you start, even if you stop after five minutes. Ready in about 5 minutes (longer the first time, while the model downloads).")
        }
        .confirmationDialog("Stop the server?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { Task { await model.stopServer(force: false) } }
        } message: {
            Text("Your chats are saved and the chat disk is locked, then the server is deleted and billing stops. " + model.hRunning + ".")
        }
        .confirmationDialog("Delete the server now?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete now", role: .destructive) { Task { await model.stopServer(force: true) } }
        } message: {
            Text("Deletes it straight through Hetzner, without the server locking the chat disk first. Chats already saved stay on the disk.")
        }
        .confirmationDialog("Remove the Hetzner keys from this phone?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { model.removeHetzner() }
        } message: {
            Text("The phone can then no longer start or stop servers. Nothing changes at Hetzner or on your PC.")
        }
    }

    private var priceText: String {
        model.hPrice.map { String(format: "%@ in Helsinki: €%.2f per started hour.", Q.serverType, $0) } ?? ""
    }

    private var hetzner: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if !model.hasHetzner {
                    Text("Start and stop your Qwen server from here. On your PC run **qwen-web phone-setup** and scan the QR it shows.")
                        .foregroundStyle(.secondary)
                    Button { scanning = true } label: {
                        Label("Scan setup QR", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("No PC? Use a Hetzner key") { keyEntry = true }.font(.footnote)
                } else if let step = model.startStep {
                    HStack(spacing: 10) { ProgressView(); Text(step) }
                    if model.hServer != nil {
                        Text(model.hRunning).font(.footnote).foregroundStyle(.secondary)
                        if step != "Stopping…" {
                            Button(role: .destructive) { confirmDelete = true } label: {
                                Label("Stop and delete server", systemImage: "stop.circle").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } else if model.hServer != nil {
                    Text(model.hRunning).font(.headline)
                    Button { model.openRunning() } label: {
                        Label(model.startUnfinished ? "Finish starting" : "Open chat", systemImage: "bubble.left.and.bubble.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button(role: .destructive) { confirmStop = true } label: {
                        Label("Stop server", systemImage: "stop.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text("No server running. Nothing is billed.").font(.headline)
                    if !priceText.isEmpty { Text(priceText).font(.footnote).foregroundStyle(.secondary) }
                    Button { confirmStart = true } label: {
                        Label("Start server", systemImage: "play.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if !model.hError.isEmpty {
                    Text(model.hError).font(.callout).foregroundStyle(.orange)
                    if model.hServer != nil && model.startStep == nil {
                        Button("Delete now (skip locking the disk)", role: .destructive) { confirmDelete = true }.font(.footnote)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text("Hetzner")
                Spacer()
                if model.hasHetzner {
                    Menu {
                        Button("Remove Hetzner keys from this phone", role: .destructive) { confirmRemove = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private var other: some View {
        GroupBox("Other servers") {
            VStack(alignment: .leading, spacing: 12) {
                Text("A session your PC started, or Qwen on your own PC (qwen-local): scan the QR it shows.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button { scanning = true } label: { Label("Scan QR", systemImage: "qrcode.viewfinder") }
                    Button { Task { await model.pair(UIPasteboard.general.string ?? "") } } label: {
                        Label("Paste link", systemImage: "doc.on.clipboard")
                    }
                }
                .buttonStyle(.bordered)
                if let host = UserDefaults.standard.string(forKey: "host") {
                    Button("Reconnect to \(host)") { Task { await model.reconnect() } }.font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// ---------- chat ----------

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    @State private var confirmEnd = false
    @State private var naming = false
    @State private var newName = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.bill.isEmpty {
                Text(model.bill)
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(Color.orange.opacity(0.25))
            }
            messages
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 4)
            }
            footer
        }
        .alert("New chat", isPresented: $naming) {
            TextField("name", text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Create") { model.newChat(newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It starts empty, so Qwen answers fast. It is saved with your first message.")
        }
        .confirmationDialog("End the session now?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End session", role: .destructive) { Task { await model.endSession() } }
        } message: {
            Text("The server is deleted and billing stops. Your chats are saved. " + model.runtime +
                 (model.sending ? " Qwen is still answering; that reply may be cut off." : ""))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.goHome() } label: { Image(systemName: "house") }
            Menu {
                ForEach(model.chats) { c in
                    Button("\(c.name)  (\(c.messages))") { model.choose(c.name) }
                }
                Divider()
                Button { newName = ""; naming = true } label: { Label("New chat…", systemImage: "plus") }
            } label: {
                HStack(spacing: 4) {
                    Text(model.current.isEmpty ? "chat" : model.current).bold()
                    Image(systemName: "chevron.down").font(.caption)
                }
            }
            Spacer()
            Button(model.lang == "no" ? "NO" : "EN") { model.lang = model.lang == "no" ? "en" : "no" }
                .buttonStyle(.bordered)
            Button {
                model.speak.toggle()
            } label: {
                Image(systemName: model.speak ? "speaker.wave.2.fill" : "speaker.slash")
            }
            .buttonStyle(.bordered)
            Menu {
                Picker("Reply after quiet", selection: $model.pause) {
                    Text("1 s quiet").tag(1.0)
                    Text("1.5 s quiet").tag(1.5)
                    Text("2.5 s quiet").tag(2.5)
                    Text("4 s quiet").tag(4.0)
                }
                Button("Forget this server", role: .destructive) { model.forget() }
            } label: {
                Image(systemName: "ellipsis.circle").imageScale(.large)
            }
            if !model.isLocal {
                Button("End") { confirmEnd = true }
                    .buttonStyle(.bordered)
                    .tint(.red)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.messages) { m in
                        Bubble(message: m).id(m.id)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages) { _, m in
                if let last = m.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onAppear {
                if let last = model.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Type, or tap the mic", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
            Button("Send") {
                let t = text
                text = ""
                Task { await model.send(t) }
            }
            .disabled(model.sending || text.trimmingCharacters(in: .whitespaces).isEmpty)
            MicButton()
        }
        .padding()
    }
}

struct Bubble: View {
    let message: Message

    var body: some View {
        let user = message.role == "user"
        HStack {
            if user { Spacer(minLength: 40) }
            Text(message.content)
                .textSelection(.enabled)
                .padding(10)
                .foregroundStyle(user ? Color.white : qwenBlue)
                .background(user ? Color.blue.opacity(0.35) : Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            if !user { Spacer(minLength: 40) }
        }
    }
}

/// Tap to start or stop hands-free. The colour tells what it's doing.
struct MicButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button {
            model.toggleTalk()
        } label: {
            Image(systemName: model.talk ? "mic.fill" : "mic")
                .font(.title2)
                .frame(width: 54, height: 54)
                .background(Circle().fill(color))
                .foregroundStyle(.white)
        }
        .accessibilityLabel(model.talk ? "Stop hands-free" : "Start hands-free")
    }

    private var color: Color {
        guard model.talk else { return Color.gray.opacity(0.4) }
        switch model.phase {
        case .listening: return .green.opacity(0.6)
        case .heard: return .green
        case .thinking: return .orange
        case .speaking: return .blue
        case .idle: return .gray
        }
    }
}

// ---------- ended ----------

struct EndedView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Text("Session ended").font(.title.bold())
            Text("The server is being deleted and billing stops. Your chats are saved, locked on your chat disk. They come back to your PC the next time you run qwen-session start.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Back") { model.goHome() }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(28)
    }
}
