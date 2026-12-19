import SwiftUI

private let qwenBlue = Color(red: 0.55, green: 0.80, blue: 1.0)

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.screen {
        case .pair: PairView()
        case .chat: ChatView()
        case .ended: EndedView()
        }
    }
}

// ---------- pairing ----------

struct PairView: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Text("Qwenzy").font(.largeTitle.bold()).foregroundStyle(qwenBlue)
            Text("On your PC, run **qwen-session web** and scan the QR it shows. Only the first device that uses a link gets in.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button {
                scanning = true
            } label: {
                Label("Scan QR", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button {
                Task { await model.pair(UIPasteboard.general.string ?? "") }
            } label: {
                Label("Paste link", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            if model.busy { ProgressView() }
            if !model.status.isEmpty {
                Text(model.status).font(.callout).multilineTextAlignment(.center).foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding(28)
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
    }
}

// ---------- chat ----------

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    @State private var confirmEnd = false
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
        .confirmationDialog("End the session now?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End session", role: .destructive) { Task { await model.endSession() } }
        } message: {
            Text("The server is deleted and billing stops. Your chats are saved. " + model.runtime +
                 (model.sending ? " Qwen is still answering; that reply may be cut off." : ""))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(model.chats) { c in
                    Button("\(c.name)  (\(c.messages))") { model.choose(c.name) }
                }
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
            Button("Connect to a new session") { model.forget() }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(28)
    }
}
