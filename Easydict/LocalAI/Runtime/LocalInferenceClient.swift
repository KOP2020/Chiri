import Foundation

/// Sends inference requests only to the private worker on loopback. No prompts or images go to disk.
struct LocalInferenceClient: Sendable {
    // MARK: Lifecycle

    init(port: UInt16, key: String, alias: String) {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)/v1/")!
        self.key = key
        self.alias = alias
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [
            "HTTPEnable": false,
            "HTTPSEnable": false,
            "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false,
            "ProxyAutoDiscoveryEnable": false,
            "ExceptionsList": ["127.0.0.1"],
        ]
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 240
        self.session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    // MARK: Internal

    typealias Failure = LocalInference.Failure

    enum Input: Sendable {
        case translation(text: String, target: String)
        case ocr(png: Data, prompt: String)

        // MARK: Internal

        var model: LocalInference.Model {
            switch self {
            case .translation: .translation
            case .ocr: .ocr
            }
        }

        func encoded() throws -> Data {
            let content: Any
            switch self {
            case let .translation(text, target):
                content = "将以下文本翻译为\(target)，注意只需要输出翻译后的结果，不要额外解释：\n\n\(text)"
            case let .ocr(png, prompt):
                let image = "data:image/png;base64," + png.base64EncodedString()
                content = [
                    ["type": "image_url", "image_url": ["url": image]],
                    ["type": "text", "text": prompt],
                ] as [[String: Any]]
            }
            return try JSONSerialization.data(withJSONObject: [
                "messages": [["role": "user", "content": content]],
                "stream": true,
                "cache_prompt": false,
                "temperature": 0,
                "max_tokens": 4096,
            ])
        }
    }

    /// A partial answer must never be saved as a completed translation or OCR result.
    struct Stream {
        // MARK: Internal

        static func failure(for body: Data) -> Failure? {
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let error = json["error"] as? [String: Any],
                  error["type"] as? String == "exceed_context_size_error" else { return nil }
            return .contextLengthExceeded
        }

        mutating func consume(_ line: String, onUpdate: (@Sendable (String) -> ())? = nil) throws -> String? {
            guard line.hasPrefix("data:") else { return nil }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                guard didFinish else { throw Failure.interrupted }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let data = Data(payload.utf8)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let choice = choices.first else {
                throw Self.failure(for: data) ?? Failure.interrupted
            }
            if let reason = choice["finish_reason"] as? String {
                if reason == "length" { throw Failure.contextLengthExceeded }
                guard reason == "stop" else { throw Failure.interrupted }
                didFinish = true
            }
            if let delta = choice["delta"] as? [String: Any],
               let content = delta["content"] as? String, !content.isEmpty {
                text.append(content)
                onUpdate?(text)
            }
            return nil
        }

        // MARK: Private

        private var text = ""
        private var didFinish = false
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    /// llama.cpp exposes this read-only endpoint without authentication, even with an API key.
    /// Verify a per-launch alias before sending the key, text or image to a newly bound ephemeral port.
    func isReady() async throws -> Bool {
        let request = URLRequest(url: baseURL.appendingPathComponent("models"), timeoutInterval: 1)
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.launchFailed }
        if status == 503 { return false }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]],
              models.first?["id"] as? String == alias else {
            throw Failure.launchFailed
        }
        return true
    }

    func generate(_ input: Input, onUpdate: (@Sendable (String) -> ())?) async throws -> String {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try input.encoded()
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        let task = bytes.task
        return try await withTaskCancellationHandler {
            defer { task.cancel() }
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.interrupted }
            guard status == 200 else {
                var error = Data()
                for try await byte in bytes.prefix(4096) {
                    error.append(byte)
                }
                throw Stream.failure(for: error) ?? (status >= 500 ? Failure.interrupted : Failure.rejected)
            }
            var stream = Stream()
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if let answer = try stream.consume(line, onUpdate: onUpdate) {
                    return answer
                }
            }
            throw Failure.interrupted
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Private

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> ()
        ) {
            completionHandler(nil)
        }
    }

    private let baseURL: URL
    private let key: String
    private let alias: String
    private let session: URLSession
}
