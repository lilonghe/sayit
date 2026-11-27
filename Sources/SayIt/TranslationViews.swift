import SwiftUI
import AppKit
import Translation

struct SelectionButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "character.bubble")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(white: 0.15))
        .background(.white, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.88)))
        .help("用英文怎么说？")
        .accessibilityLabel("翻译选中文字")
    }
}

struct TranslationPanel: View {
    @ObservedObject var model: TranslationModel
    let openSettings: () -> Void
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.inputError {
                Text(error).font(.system(size: 13)).foregroundStyle(.red)
                    .lineLimit(1).help(error).frame(height: 22)
            } else if model.channels.isEmpty {
                Button("开启翻译渠道", action: openSettings).frame(height: 22)
            } else {
                ForEach(model.channels) { channel in
                    TranslationResultView(channel: channel, state: model.results[channel] ?? .loading)
                    if channel != model.channels.last { Divider() }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: 320)
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
        .preferredColorScheme(.light)
        .background {
            if let request = model.appleRequest {
                Color.clear
                    .translationTask(request.configuration) { session in
                        await model.translateWithApple(using: session, request: request)
                    }
                    .id(request.id)
            }
        }
        .contextMenu {
            Button("重新翻译", action: retry)
            Button("翻译设置", action: openSettings)
            Button("关闭", action: close)
        }
    }
}

struct TranslationResultView: View {
    let channel: TranslationChannel
    let state: TranslationState
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: channelSymbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .help(channel.title)
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            case .success(let text):
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(TranslationResultView.singleLine(text))
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .fixedSize()
                        .textSelection(.enabled)
                }
                Button { copy(text) } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(copied ? "已复制" : "复制译文")
                .accessibilityLabel(copied ? "已复制" : "复制译文")
            case .failure(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(message)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 22)
        .onChange(of: state) { _ in copied = false }
    }

    /// 紧凑面板只展示一行，分段结果用空格连接；复制仍保留完整换行。
    static func singleLine(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// 只有用户点击复制时写剪贴板，选区读取与翻译本身不触碰剪贴板。
    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(text, forType: .string)
    }

    /// 三个渠道使用不同系统图标，保持结果行紧凑并可快速区分来源。
    private var channelSymbol: String {
        switch channel {
        case .youdao: return "character.book.closed"
        case .apple: return "apple.logo"
        case .languageModel: return "sparkles"
        }
    }
}
