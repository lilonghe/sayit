import AppKit
import SwiftUI
import Translation

enum TranslationState: Equatable {
    case loading
    case success(String)
    case failure(String)
}

@MainActor
final class TranslationModel: ObservableObject {
    @Published private(set) var source = ""
    @Published private(set) var channels: [TranslationChannel] = []
    @Published private(set) var results: [TranslationChannel: TranslationState] = [:]
    @Published private(set) var inputError: String?
    @Published private(set) var appleRequest: AppleTranslationRequest?
    private var tasks: [Task<Void, Never>] = []
    private var requestID = UUID()

    /// 每次点击使用配置快照，独立发起已启用渠道，旧任务不能覆盖本次结果。
    func translate(_ text: String, settings: AppSettings) {
        cancel()
        source = text
        inputError = nil
        results = [:]
        channels = settings.enabledChannels
        appleRequest = nil
        do {
            source = try TranslationService.validatedText(text)
        } catch {
            inputError = error.localizedDescription
            return
        }
        let currentID = requestID
        for channel in channels {
            results[channel] = .loading
            if channel == .apple {
                tasks.append(Task { [weak self] in
                    let status = await LanguageAvailability().status(
                        from: AppleTranslationRequest.sourceLanguage, to: AppleTranslationRequest.targetLanguage
                    )
                    guard !Task.isCancelled, self?.requestID == currentID else { return }
                    guard status == .installed else {
                        self?.results[.apple] = .failure(status == .supported
                            ? "请在设置 → Apple 翻译中准备中英翻译语言包。"
                            : "当前系统不支持中英翻译。")
                        return
                    }
                    if #available(macOS 26.0, *) {
                        do {
                            let session = TranslationSession(
                                installedSource: AppleTranslationRequest.sourceLanguage,
                                target: AppleTranslationRequest.targetLanguage
                            )
                            let result = try await session.translate(text).targetText
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !Task.isCancelled, self?.requestID == currentID else { return }
                            self?.results[.apple] = result.isEmpty
                                ? .failure("Apple 翻译返回了空结果。") : .success(result)
                        } catch {
                            guard !Task.isCancelled, self?.requestID == currentID else { return }
                            self?.results[.apple] = .failure("Apple 翻译失败：\(error.localizedDescription)")
                        }
                    } else {
                        self?.appleRequest = AppleTranslationRequest(text: text)
                    }
                })
                continue
            }
            tasks.append(Task { [weak self] in
                do {
                    guard !Task.isCancelled, self?.requestID == currentID else { return }
                    let secret = try await KeychainStore.cached(
                        channel == .youdao ? .youdaoSecret : .modelAPIKey
                    )
                    try Task.checkCancellation()
                    guard self?.requestID == currentID else { return }
                    let result = try await TranslationService.translate(text, channel: channel, settings: settings, secret: secret)
                    guard !Task.isCancelled, self?.requestID == currentID else { return }
                    self?.results[channel] = .success(result)
                } catch {
                    guard !Task.isCancelled, self?.requestID == currentID else { return }
                    let message = (error as? URLError)?.code == .timedOut
                        ? "请求超时，请检查网络和服务地址后重试。" : error.localizedDescription
                    self?.results[channel] = .failure(message)
                }
            })
        }
    }

    /// 接收 SwiftUI Translation 会话返回的本机译文，旧请求不会覆盖新选区。
    func translateWithApple(using session: TranslationSession, request: AppleTranslationRequest) async {
        guard appleRequest?.id == request.id else { return }
        let currentID = requestID
        do {
            let result = try await session.translate(request.text).targetText
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled, requestID == currentID, appleRequest?.id == request.id else { return }
            guard !result.isEmpty else {
                results[.apple] = .failure("Apple 翻译返回了空结果。")
                return
            }
            results[.apple] = .success(result)
        } catch {
            guard !Task.isCancelled, requestID == currentID, appleRequest?.id == request.id else { return }
            results[.apple] = .failure("Apple 翻译失败：\(error.localizedDescription)")
        }
    }

    /// 关闭面板或开始下一次翻译时取消请求，防止后台继续更新旧面板。
    func cancel() {
        requestID = UUID()
        tasks.forEach { $0.cancel() }
        tasks = []
        appleRequest = nil
    }
}

struct AppleTranslationRequest: Identifiable {
    static let sourceLanguage = Locale.Language(identifier: "zh-Hans")
    static let targetLanguage = Locale.Language(identifier: "en")
    let id = UUID()
    let text: String
    var configuration: TranslationSession.Configuration {
        .init(source: Self.sourceLanguage, target: Self.targetLanguage)
    }
}
