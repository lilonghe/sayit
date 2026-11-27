import XCTest
@testable import SayIt

final class TranslationTests: XCTestCase {
    /// 所有开关组合保持固定渠道顺序，关闭全部时没有请求渠道。
    func testChannelCombinations() {
        var settings = AppSettings()
        XCTAssertEqual(settings.enabledChannels, [.youdao, .languageModel])
        settings.appleEnabled = true
        XCTAssertEqual(settings.enabledChannels, [.youdao, .apple, .languageModel])
        settings.youdaoEnabled = false
        settings.languageModelEnabled = false
        XCTAssertEqual(settings.enabledChannels, [.apple])
        settings.appleEnabled = false
        settings.languageModelEnabled = true
        XCTAssertEqual(settings.enabledChannels, [.languageModel])
        settings.languageModelEnabled = false
        XCTAssertEqual(settings.enabledChannels, [])
        settings.youdaoEnabled = true
        XCTAssertEqual(settings.enabledChannels, [.youdao])
    }

    /// 旧版设置没有 Apple 字段时仍能读取，并将新增渠道默认关闭。
    func testLegacySettingsDecode() throws {
        let data = Data(#"{"youdaoEnabled":false,"languageModelEnabled":true,"youdaoAppID":"","baseURL":"http://localhost:3425/v1","model":"group/fast"}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(settings.youdaoEnabled)
        XCTAssertFalse(settings.appleEnabled)
        XCTAssertTrue(settings.languageModelEnabled)
        XCTAssertEqual(settings.model, "group/fast")
    }

    /// 根地址、版本前缀与完整端点都生成确定的 Chat Completions URL。
    func testModelEndpointNormalization() throws {
        for input in ["https://example.com", "https://example.com/", "https://example.com/v1/",
                      "https://example.com/v1/chat/completions", "https://example.com/v1/chat/completions/"] {
            XCTAssertEqual(try TranslationService.modelEndpoint(input).absoluteString, "https://example.com/v1/chat/completions")
        }
        XCTAssertEqual(try TranslationService.modelEndpoint("https://example.com/api/v2").path, "/api/v2/chat/completions")
        XCTAssertEqual(try TranslationService.modelEndpoint("http://localhost:8080/v1").absoluteString,
                       "http://localhost:8080/v1/chat/completions")
        XCTAssertEqual(try TranslationService.modelEndpoint("http://192.168.1.10:3000").absoluteString,
                       "http://192.168.1.10:3000/v1/chat/completions")
        XCTAssertEqual(try TranslationService.modelEndpoint("http://example.com/v1").scheme, "http")
    }

    /// 拒绝缺少协议、非 HTTP 协议及 URL 内嵌凭证，并展示对应的错误原因。
    func testInvalidEndpoints() {
        for input in ["", "example.com", "localhost:8080/v1", "file:///tmp/model", "https://bad host/v1", "https://user:secret@example.com",
                      "https://example.com?key=secret", "https://example.com/#key"] {
            XCTAssertThrowsError(try TranslationService.modelEndpoint(input), input)
        }
        XCTAssertThrowsError(try TranslationService.modelEndpoint("example.com")) {
            XCTAssertTrue($0.localizedDescription.contains("http:// 或 https://"))
        }
        XCTAssertThrowsError(try TranslationService.modelEndpoint("https://example.com?key=secret")) {
            XCTAssertTrue($0.localizedDescription.contains("查询参数"))
        }
    }

    /// 空原文与过长原文在发起网络请求前被拒绝。
    func testTextValidation() throws {
        XCTAssertEqual(try TranslationService.validatedText("  你好\n"), "你好")
        XCTAssertThrowsError(try TranslationService.validatedText(" \n"))
        XCTAssertThrowsError(try TranslationService.validatedText(String(repeating: "中", count: 5_001)))
    }

    /// 固定签名用预先算出的 SHA-256 校验，覆盖短文本与长文本截断协议。
    func testYoudaoSignatures() {
        XCTAssertEqual(TranslationService.youdaoSignature(text: "hello", appID: "app", secret: "secret", salt: "salt", time: "123"),
                       "6fbee10ee91061a6cfbdb18887e4991fbe3994308f6661cc71b58f06fc3a2d7c")
        XCTAssertEqual(TranslationService.youdaoSignature(text: "abcdefghijklmnopqrstuvwxyz", appID: "app", secret: "secret", salt: "salt", time: "123"),
                       "c79df9a588b2c97d5cc31d9d9464f35eee3724cb284e3ca07af62383d1996d2b")
    }

    /// 组合重音和代理对都按官方 JavaScript 示例的 UTF-16 单位计数。
    func testYoudaoUnicodeSignatures() {
        XCTAssertEqual(TranslationService.youdaoSignature(
            text: String(repeating: "e\u{301}", count: 21), appID: "app", secret: "secret", salt: "salt", time: "123"
        ), "dadb9b0ea09a944a413207ab951a71c44fb3a590b79ef0b64fc7c14a4fc8b125")
        XCTAssertEqual(TranslationService.youdaoSignature(
            text: String(repeating: "😀", count: 12), appID: "app", secret: "secret", salt: "salt", time: "123"
        ), "e567ddc1f5c620fc05dc27affd2e3b8ef7baf696beb7c2fdbd51038502b36b72")
    }

    /// 鼠标后的多次 AX 通知保留锚点，新交互清除锚点并让旧请求失效。
    func testSelectionReadState() {
        var state = SelectionReadState()
        let point = CGPoint(x: 120, y: 240)
        state.prepare(mousePoint: point)
        let mouseRequest = state.requestID
        state.prepare(mousePoint: nil)
        XCTAssertEqual(state.mousePoint, point)
        XCTAssertNotEqual(state.requestID, mouseRequest)
        let notificationRequest = state.requestID
        state.invalidate()
        XCTAssertNotEqual(state.requestID, notificationRequest)
        XCTAssertEqual(state.mousePoint, point)
        state.invalidate(clearMousePoint: true)
        state.prepare(mousePoint: nil)
        XCTAssertNil(state.mousePoint)
    }

    /// 未变更凭证不写钥匙串，读取与保存失败均能重试且不会误覆盖。
    func testSecretDraftFailuresAndRetry() throws {
        var draft = SecretDraft()
        var writes: [String] = []
        XCTAssertThrowsError(try draft.load { throw TranslationError.message("读取失败") })
        XCTAssertThrowsError(try draft.save { writes.append($0) })
        XCTAssertTrue(writes.isEmpty)
        try draft.load { "old-key" }
        try draft.save { writes.append($0) }
        XCTAssertTrue(writes.isEmpty)
        draft.value = " new-key "
        XCTAssertThrowsError(try draft.save { _ in throw TranslationError.message("保存失败") })
        XCTAssertEqual(draft.savedValue, "old-key")
        XCTAssertEqual(draft.value, " new-key ")
        try draft.save { writes.append($0) }
        try draft.save { writes.append($0) }
        XCTAssertEqual(writes, ["new-key"])
        try draft.load { throw TranslationError.message("不应重复读取") }
        XCTAssertEqual(draft.value, " new-key ")
    }

    /// 多段译文在单行面板中用空格连接，避免换行后的内容被截断。
    func testTranslationDisplaySingleLine() {
        XCTAssertEqual(TranslationResultView.singleLine("First line\nSecond line\r\nThird line"),
                       "First line Second line Third line")
        XCTAssertEqual(TranslationResultView.singleLine(""), "")
    }

    /// 表单中加号、等号与中文必须原样传递给有道。
    func testYoudaoFormEncoding() throws {
        let request = try TranslationService.youdaoRequest(text: "你好 + A&B=1", appID: "app", secret: "secret")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("%2B"))
        var components = URLComponents()
        components.percentEncodedQuery = body
        XCTAssertEqual(components.queryItems?.first { $0.name == "q" }?.value, "你好 + A&B=1")
        XCTAssertEqual(components.queryItems?.first { $0.name == "signType" }?.value, "v3")
        XCTAssertEqual(request.url?.host, "openapi.youdao.com")
    }

    /// 大模型请求将原文放入用户消息，且不依赖特定厂商采样参数。
    func testModelRequest() throws {
        let request = try TranslationService.modelRequest(text: "你好", baseURL: "https://example.com", model: "my-model", apiKey: "test-key")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(json["model"] as? String, "my-model")
        XCTAssertEqual(messages.last, ["role": "user", "content": "你好"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(json["stream"] as? Bool, false)
    }

    /// 两种协议成功响应各自解析，保持服务返回的文本内容。
    func testResponseParsing() throws {
        let youdao = Data(#"{"errorCode":"0","translation":["Hello."]}"#.utf8)
        let model = Data(#"{"choices":[{"message":{"content":" Hi.\n "}}]}"#.utf8)
        XCTAssertEqual(try TranslationService.parseResponse(youdao, channel: .youdao), "Hello.")
        XCTAssertEqual(try TranslationService.parseResponse(model, channel: .languageModel), "Hi.")
    }

    /// 业务错误、无效 JSON 与空回复均不能被展示为成功。
    func testResponseFailures() {
        for (body, channel): (String, TranslationChannel) in [
            (#"{"errorCode":"202"}"#, .youdao),
            (#"{"errorCode":"0","translation":[]}"#, .youdao),
            (#"{"choices":[]}"#, .languageModel),
            (#"{"choices":[{"message":{"content":null}}]}"#, .languageModel),
            ("bad json", .languageModel)
        ] {
            XCTAssertThrowsError(try TranslationService.parseResponse(Data(body.utf8), channel: channel))
        }
    }

    /// AX 坐标在主屏与位于上方的副屏上转换正确。
    func testSelectionCoordinates() {
        XCTAssertEqual(SelectionGeometry.appKitRect(CGRect(x: 20, y: 100, width: 80, height: 20), primaryTop: 900),
                       CGRect(x: 20, y: 780, width: 80, height: 20))
        XCTAssertEqual(SelectionGeometry.appKitRect(CGRect(x: 20, y: -100, width: 80, height: 20), primaryTop: 900),
                       CGRect(x: 20, y: 980, width: 80, height: 20))
        XCTAssertNil(SelectionGeometry.appKitRect(.zero, primaryTop: 900))
    }

    /// 选区靠近屏幕右上角时面板向下并向左移动，避免超出屏幕。
    func testPanelStaysInsideScreen() {
        let origin = SelectionGeometry.panelOrigin(size: CGSize(width: 440, height: 390),
                                                   selection: CGRect(x: 950, y: 850, width: 30, height: 20),
                                                   visibleFrame: CGRect(x: 0, y: 0, width: 1_000, height: 900))
        XCTAssertEqual(origin, CGPoint(x: 552, y: 452))
    }

    /// 使用模拟 HTTP 会话验证成功请求与认证失败，无需实际服务凭证。
    func testHTTPTransport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var settings = AppSettings()
        settings.baseURL = "https://success.example/v1"
        settings.model = "test-model"
        let result = try await TranslationService.translate("你好", channel: .languageModel, settings: settings, secret: "test", session: session)
        XCTAssertEqual(result, "Hello.")
        settings.baseURL = "https://failure.example/v1"
        do {
            _ = try await TranslationService.translate("你好", channel: .languageModel, settings: settings, secret: "test", session: session)
            XCTFail("认证失败不应返回成功")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("401"))
            XCTAssertFalse(error.localizedDescription.contains("server-secret"))
        }
    }
}

private final class StubURLProtocol: URLProtocol {
    /// 只拦截本测试会话的请求。
    override class func canInit(with request: URLRequest) -> Bool { true }

    /// 保留原请求用于协议验证。
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// 根据测试域名返回固定响应，失败正文特意包含不可回显的敏感内容。
    override func startLoading() {
        guard let url = request.url else { return }
        let success = url.host == "success.example"
        let response = HTTPURLResponse(url: url, statusCode: success ? 200 : 401, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = success ? #"{"choices":[{"message":{"content":"Hello."}}]}"# : "server-secret"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// 固定响应同步完成，没有需要停止的后台任务。
    override func stopLoading() {}
}
