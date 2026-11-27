import SwiftUI
import Translation

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var permission: PermissionStatus
    let requestPermission: () -> Void
    let checkPermission: () -> Void
    let translate: (String) -> Void
    @State private var youdaoSecret = SecretDraft()
    @State private var modelAPIKey = SecretDraft()
    @State private var message = ""
    @State private var hasError = false
    @State private var sample = "我不是不想去，只是最近有点忙。"
    @State private var appleAvailability: LanguageAvailability.Status?
    @State private var appleResourceStatus = "检查中英翻译资源…"
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "character.bubble.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text("SayIt").font(.system(size: 18, weight: .semibold))
                    Text("中文想法，英文表达").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("划词翻译").font(.system(size: 12, weight: .medium))
                    Text(permission.granted ? "辅助功能已授权" : "需要辅助功能权限")
                        .font(.caption)
                        .foregroundStyle(permission.granted ? Color.green : Color.orange)
                }
                .help(permission.selectionStatus)
                Button(permission.granted ? "检查权限" : "去授权",
                       action: permission.granted ? checkPermission : requestPermission)
                    .buttonStyle(CompactButtonStyle(prominent: false))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    SettingsCard {
                        channelHeader(
                            symbol: "character.book.closed.fill", title: "忠实翻译",
                            detail: "有道智云", isOn: $store.settings.youdaoEnabled
                        )
                        if store.settings.youdaoEnabled {
                            Divider()
                            SettingsFieldRow("应用 ID") {
                                SettingsTextField("应用 ID", text: $store.settings.youdaoAppID)
                            }
                            SettingsFieldRow("应用密钥") {
                                SettingsSecureField("应用密钥", text: $youdaoSecret.value)
                                    .disabled(isSaving || youdaoSecret.savedValue == nil)
                            }
                            Link("获取有道智云凭证 ↗", destination: URL(string: "https://ai.youdao.com/")!)
                                .font(.system(size: 10))
                                .padding(.leading, 84)
                        }
                    }

                    SettingsCard {
                        channelHeader(
                            symbol: "apple.logo", title: "Apple 翻译",
                            detail: "系统本地翻译", isOn: $store.settings.appleEnabled
                        )
                        if store.settings.appleEnabled {
                            Divider()
                            HStack {
                                Text(appleResourceStatus)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if appleAvailability == .supported {
                                    Button("前往系统设置", action: openTranslationSettings)
                                        .buttonStyle(CompactButtonStyle(prominent: false))
                                }
                            }
                        }
                    }

                    SettingsCard {
                        channelHeader(
                            symbol: "sparkles", title: "自然表达",
                            detail: "OpenAI 兼容接口", isOn: $store.settings.languageModelEnabled
                        )
                        if store.settings.languageModelEnabled {
                            Divider()
                            SettingsFieldRow("接口地址") {
                                SettingsTextField(
                                    "接口地址", text: $store.settings.baseURL,
                                    prompt: "https://服务地址/v1"
                                )
                            }
                            SettingsFieldRow("模型名称") {
                                SettingsTextField("模型名称", text: $store.settings.model, prompt: "模型 ID")
                            }
                            SettingsFieldRow("API Key") {
                                SettingsSecureField("API Key", text: $modelAPIKey.value)
                                    .disabled(isSaving || modelAPIKey.savedValue == nil)
                            }
                        }
                    }

                    SettingsCard {
                        HStack {
                            Text("试译").font(.system(size: 13, weight: .semibold))
                            Text("不需要划词权限").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                        SettingsFieldRow("中文原文") {
                            SettingsTextField("中文原文", text: $sample)
                        }
                        HStack(spacing: 10) {
                            Text(message.isEmpty ? "密钥将在保存时存入 macOS 钥匙串。" : message)
                                .foregroundStyle(hasError ? Color.red : Color.secondary)
                                .font(.system(size: 10))
                                .lineLimit(2)
                            Spacer()
                            Button("保存并试译") {
                                Task {
                                    guard await saveSecrets() else { return }
                                    translate(sample)
                                }
                            }
                            .buttonStyle(CompactButtonStyle(prominent: true))
                            .disabled(isSaving
                                || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .padding(14)
            }
            .controlSize(.small)
        }
        .frame(width: 520)
        .frame(minHeight: 420, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: loadSecrets)
        .onChange(of: store.settings.enabledChannels) { _, _ in loadSecrets() }
        .task(id: store.settings.appleEnabled) { await checkAppleResources() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkAppleResources() }
        }
    }

    /// 从系统翻译 API 检查中英资源，避免将朗读语音包误当成翻译语言包。
    @MainActor private func checkAppleResources() async {
        let status = await LanguageAvailability().status(
            from: AppleTranslationRequest.sourceLanguage, to: AppleTranslationRequest.targetLanguage
        )
        appleAvailability = status
        switch status {
        case .installed: appleResourceStatus = "中英翻译语言包已安装"
        case .supported: appleResourceStatus = "未安装，请在「语言与地区 → 翻译语言」下载"
        case .unsupported: appleResourceStatus = "当前系统不支持中英翻译"
        @unknown default: appleResourceStatus = "暂时无法确认翻译资源状态"
        }
    }

    /// 打开系统语言与地区页面，翻译语言包由该页面的「翻译语言」入口管理。
    private func openTranslationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 翻译渠道共用图标、名称、说明和开关，启用后才展开当前渠道字段。
    private func channelHeader(
        symbol: String, title: String, detail: String, isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            statusIcon(symbol, color: .accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    /// 统一设置行图标尺寸和柔和底色，避免各分组视觉不一致。
    private func statusIcon(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 26, height: 26)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
    }

    /// 只读取已开启渠道，钥匙串在后台访问，关闭问题渠道后可继续试译。
    private func loadSecrets() {
        hasError = false
        message = ""
        let channels = store.settings.enabledChannels
        Task {
            for channel in channels where channel != .apple {
                do {
                    if channel == .youdao {
                        let secret = try await KeychainStore.cached(.youdaoSecret)
                        try youdaoSecret.load { secret }
                    } else {
                        let secret = try await KeychainStore.cached(.modelAPIKey)
                        try modelAPIKey.load { secret }
                    }
                } catch {
                    hasError = true
                    message = "\(channel.title)：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 保存前仅验证已开启渠道，关闭渠道的未完成配置不会阻止另一种翻译。
    @discardableResult
    private func saveSecrets() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            if store.settings.youdaoEnabled {
                let secret = try await KeychainStore.cached(.youdaoSecret)
                try youdaoSecret.load { secret }
                guard !store.settings.youdaoAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !youdaoSecret.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw TranslationError.message("有道翻译已开启，请填写应用 ID 和应用密钥，或关闭该渠道。")
                }
            }
            if store.settings.languageModelEnabled {
                let secret = try await KeychainStore.cached(.modelAPIKey)
                try modelAPIKey.load { secret }
                _ = try TranslationService.modelEndpoint(store.settings.baseURL)
                guard !store.settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !modelAPIKey.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw TranslationError.message("大模型已开启，请填写模型名称和 API Key，或关闭该渠道。")
                }
            }
            try await saveChangedSecrets()
            hasError = false
            message = "密钥已保存，可以开始翻译。"
            return true
        } catch {
            hasError = true
            message = error.localizedDescription
            return false
        }
    }

    /// 每个渠道独立保存变更，成功后将草稿更新为最新已保存值。
    private func saveChangedSecrets() async throws {
        if store.settings.youdaoEnabled, hasSecretChanges(youdaoSecret) {
            let cleaned = youdaoSecret.value.trimmingCharacters(in: .whitespacesAndNewlines)
            try await KeychainStore.saveInBackground(cleaned, as: .youdaoSecret)
            youdaoSecret = SecretDraft.fromLoaded(cleaned)
        }
        if store.settings.languageModelEnabled, hasSecretChanges(modelAPIKey) {
            let cleaned = modelAPIKey.value.trimmingCharacters(in: .whitespacesAndNewlines)
            try await KeychainStore.saveInBackground(cleaned, as: .modelAPIKey)
            modelAPIKey = SecretDraft.fromLoaded(cleaned)
        }
    }

    /// 比较去除首尾空白后的草稿和已保存值，判断是否需要访问钥匙串。
    private func hasSecretChanges(_ draft: SecretDraft) -> Bool {
        draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
            != draft.savedValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
    }
}

private struct SettingsFieldRow<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            content
        }
    }
}

private struct SettingsTextField: View {
    private let title: String
    @Binding private var text: String
    private let prompt: String

    init(_ title: String, text: Binding<String>, prompt: String = "") {
        self.title = title
        _text = text
        self.prompt = prompt
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

private struct SettingsSecureField: View {
    private let title: String
    @Binding private var text: String

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        SecureField(title, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

private struct CompactButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    /// 次级按钮使用淡色底，主按钮使用强调色，并从系统禁用状态统一降低透明度。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(prominent ? Color(nsColor: .alternateSelectedControlTextColor) : Color.accentColor)
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(
                prominent ? Color.accentColor.opacity(configuration.isPressed ? 0.82 : 1)
                    : Color.accentColor.opacity(configuration.isPressed ? 0.16 : 0.09),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay {
                if !prominent {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 0.5)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
    }
}
