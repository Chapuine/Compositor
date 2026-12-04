import SwiftUI

/// A canvas overlay where the person describes the edit they want. The assistant turns it into Compositor
/// operations and runs them in the active project.
struct AIChatPanel: View {
    @Bindable var store: AIChatStore
    @AppStorage(AISettings.panelVisibleKey) private var visible = false
    @FocusState private var inputFocused: Bool
    private let width: CGFloat = 340

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text("AI 助手").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    store.clear()
                } label: {
                    Image(systemName: "trash").help("清空对话")
                }
                .buttonStyle(.plain)
                .disabled(store.messages.isEmpty || store.isWorking)
                Button {
                    visible = false
                } label: {
                    Image(systemName: "xmark.circle.fill").help("关闭")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: PanelTitleBar.headerColor))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if store.messages.isEmpty {
                            Text(AIChatStore.greeting)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 8)
                        }
                        ForEach(store.messages) { message in
                            HStack {
                                if message.role == .user { Spacer(minLength: 24) }
                                VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 2) {
                                    Text(message.role == .user ? "你" : "AI")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    if message.text.isEmpty {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(message.text)
                                            .font(.system(size: 12))
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(8)
                                .background(message.role == .user ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 8))
                                if message.role == .assistant { Spacer(minLength: 24) }
                            }
                            .id(message.id)
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: store.messages.count) { _ in
                    if let last = store.messages.last?.id {
                        withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }

            Divider()

            VStack(spacing: 6) {
                TextField("描述你想要的编辑…", text: $store.input, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($inputFocused)
                    .onSubmit { if !store.isWorking { store.send() } }
                    .padding(7)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                HStack {
                    Text("⌘K 可随时打开").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    if store.isWorking {
                        Button("停止") { store.stop() }.controlSize(.small)
                    } else {
                        Button("发送") { store.send() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .disabled(store.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(10)
        }
        .frame(width: width, height: 420)
        .panelSurface()
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12))
        }
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        .onAppear { inputFocused = true }
    }
}
