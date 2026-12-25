// The online AIs: Claude, ChatGPT (your plan), OpenAI (a key) and Gemini. Each uses the person's own account.
// All three companies get the same prompt and tools; only the wire format differs.
import Foundation

struct CloudError: LocalizedError {
    var provider: Provider
    var status: Int
    var code = ""
    var detail = ""

    var errorDescription: String? {
        let name = provider.label
        if code == "subscription_sharing_usage_limit_exceeded" {
            return "You've reached a ChatGPT usage limit. See ChatGPT Settings > Usage."
        }
        if code == "subscription_sharing_user_not_eligible" { return "This ChatGPT account can't share its plan with apps." }
        if badKey {
            return provider == .chatGPT ? "ChatGPT didn't accept the sign-in. Sign in again in Settings." : "\(name) didn't accept the API key. Check it in Settings."
        }
        switch status {
        case 0: return "\(name) couldn't answer\(detail.isEmpty ? "." : ": " + String(detail.prefix(200)))"
        case 429: return "\(name) says your limit or credit has run out for now."
        case 500...: return "\(name) is busy. Try again soon."
        default: return "\(name) error \(status): \(detail.isEmpty ? "no details" : String(detail.prefix(200)))"
        }
    }

    var badKey: Bool { status == 401 || code == "API_KEY_INVALID" }

    /// Gemini's free tier and some ChatGPT plans refuse web search. Those requests are worth one try without it.
    var mayBeWebSearch: Bool {
        guard provider == .gemini || provider == .chatGPT, !badKey else { return false }
        if code == "subscription_sharing_unsupported_capability" { return true }
        return [400, 403, 429].contains(status) && !code.hasPrefix("subscription_sharing")
    }

    static func from(_ data: Data, status: Int, provider: Provider) -> CloudError {
        let any = try? JSONSerialization.jsonObject(with: data)
        // Gemini wraps its errors in a list.
        let json = any as? [String: Any] ?? (any as? [[String: Any]])?.first ?? [:]
        let error = json["error"] as? [String: Any] ?? [:]
        let reasons = (error["details"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String }
        return CloudError(provider: provider, status: status, code: reasons.first ?? error["code"] as? String ?? "",
                          detail: error["message"] as? String ?? json["detail"] as? String ?? "")
    }
}

/// One question, ready to send.
struct CloudJob {
    var provider: Provider
    var model: String
    var secret: String
    var system: String
    var prompt: String
    var specs: [ToolSpec]
    var web: Bool
}

@MainActor
enum CloudBrain {
    static let maxSteps = 10

    static func isConnected(_ provider: Provider) -> Bool {
        provider == .chatGPT ? ChatGPTAccount.shared.mayUsePlan : Keychain.key(for: provider) != nil
    }

    private static func secret(_ provider: Provider) async throws -> String {
        if provider == .chatGPT { return try await ChatGPTAccount.shared.accessToken() }
        guard let key = Keychain.key(for: provider) else { throw BrainError.message("Connect \(provider.label) in Settings first.") }
        return key
    }

    /// Writes from the prompt alone, with no tools and no web.
    static func plain(_ system: String, _ prompt: String, with provider: Provider) async throws -> String {
        try await run(CloudJob(provider: provider, model: Store.shared.state.settings.model(for: provider), secret: try await secret(provider),
                               system: system, prompt: prompt, specs: [], web: false))
    }

    static func answer(_ question: String, untrusted: String?, with provider: Provider) async throws -> String {
        let settings = Store.shared.state.settings
        let key = try await secret(provider)
        // A request gets either the web or other people's messages, never both: words in a message can't leave in a search.
        let isPrivate = untrusted != nil || Route.isPrivate(question)
        let shopping = !isPrivate && Route.fillsBasket(question)
        let specs = Toolkit.specs.filter { spec in
            if untrusted != nil { return Toolkit.withCapturedText.contains(spec.name) }
            if spec.localOnly || (spec.name == "fill_basket" && !shopping) { return false }
            return !spec.isPrivate || (isPrivate && settings.mayReadPrivate.contains(provider))
        }
        var job = CloudJob(provider: provider, model: settings.model(for: provider), secret: key,
                           system: Brain.instructions(web: !isPrivate && !shopping),
                           prompt: Brain.prompt(question, untrusted: untrusted, for: provider, history: 12),
                           specs: specs, web: !isPrivate && !shopping)
        do {
            return try await run(job)
        } catch let error as CloudError where job.web && error.mayBeWebSearch {
            job.web = false
            job.system = Brain.instructions(web: false)
            return try await run(job)
        }
    }

    private static func run(_ job: CloudJob) async throws -> String {
        switch job.provider {
        case .claude: return try await ClaudeAPI.run(job)
        case .chatGPT, .openAI: return try await OpenAIAPI.run(job)
        case .gemini: return try await GeminiAPI.run(job)
        }
    }

    // MARK: Shared pieces

    static func schema(_ spec: ToolSpec) -> [String: Any] {
        var properties: [String: Any] = [:]
        for param in spec.params { properties[param.name] = ["type": "string", "description": param.about] }
        return ["type": "object", "properties": properties,
                "required": spec.params.filter(\.required).map(\.name), "additionalProperties": false]
    }

    static func call(_ name: String, _ input: [String: Any], _ job: CloudJob) async -> String {
        // Only what was offered in this request may run.
        guard job.specs.contains(where: { $0.name == name }) else { return "There is no such tool here." }
        return await Toolkit.run(name, input.filter { !($0.value is NSNull) }.mapValues { "\($0)" }, reader: job.provider)
    }

    static func request(_ address: String, _ body: [String: Any], headers: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func send(_ request: URLRequest, _ provider: Provider) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CloudError.from(data, status: status, provider: provider) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func finished(_ text: String, _ provider: Provider) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BrainError.message("\(provider.label) sent an empty reply.") }
        return clean
    }

    static let tooLong = BrainError.message("That took too many steps, so I stopped.")
}

// MARK: - Claude (Messages API)

@MainActor
private enum ClaudeAPI {
    static func run(_ job: CloudJob) async throws -> String {
        var tools: [[String: Any]] = job.specs.map {
            ["name": $0.name, "description": $0.about, "input_schema": CloudBrain.schema($0)]
        }
        if job.web { tools.append(["type": "web_search_20260318", "name": "web_search", "max_uses": 4]) }
        var messages: [[String: Any]] = [["role": "user", "content": job.prompt]]
        for _ in 0..<CloudBrain.maxSteps {
            var body: [String: Any] = [
                "model": job.model, "max_tokens": 16000, "system": job.system,
                "output_config": ["effort": "medium"], "messages": messages,
            ]
            if !tools.isEmpty { body["tools"] = tools }
            // If a safety check declines the request, the API retries it on another model. Haiku has no such fallback.
            if !job.model.contains("haiku") { body["fallbacks"] = "default" }
            let reply = try await CloudBrain.send(try CloudBrain.request("https://api.anthropic.com/v1/messages", body, headers: [
                "x-api-key": job.secret, "anthropic-version": "2026-10-21", "anthropic-beta": "server-side-fallback-2026-07-01",
            ]), .claude)
            let content = reply["content"] as? [[String: Any]] ?? []
            // Everything goes back unchanged, thinking blocks included, or the next request is rejected.
            messages.append(["role": "assistant", "content": content])
            switch reply["stop_reason"] as? String ?? "" {
            case "tool_use":
                var results: [[String: Any]] = []
                for block in content where block["type"] as? String == "tool_use" {
                    let output = await CloudBrain.call(block["name"] as? String ?? "", block["input"] as? [String: Any] ?? [:], job)
                    results.append(["type": "tool_result", "tool_use_id": block["id"] as? String ?? "", "content": output])
                }
                messages.append(["role": "user", "content": results])
            case "pause_turn":
                continue
            case "refusal":
                throw BrainError.message("Claude declined that request.")
            default:
                let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
                return try CloudBrain.finished(text, .claude)
            }
        }
        throw CloudBrain.tooLong
    }
}

// MARK: - ChatGPT plan and OpenAI key (Responses API)

@MainActor
private enum OpenAIAPI {
    static func run(_ job: CloudJob) async throws -> String {
        let functions: [[String: Any]] = job.specs.map {
            ["type": "function", "name": $0.name, "description": $0.about, "parameters": CloudBrain.schema($0), "strict": false]
        }
        // The ChatGPT plan route only takes tools that are grouped like this.
        var tools: [[String: Any]] = functions.isEmpty ? [] : [["type": "namespace", "name": "roamie", "description": "The user's reminders, calendar, people and phone.", "tools": functions]]
        if job.web { tools.append(["type": "web_search"]) }
        var input: [[String: Any]] = [["role": "user", "content": job.prompt]]
        for _ in 0..<CloudBrain.maxSteps {
            var body: [String: Any] = ["model": job.model, "instructions": job.system, "input": input, "store": false, "stream": true]
            if !tools.isEmpty { body["tools"] = tools }
            let items = try await stream(body, job)
            // Nothing is stored at OpenAI, so everything it produced goes back unchanged, reasoning included.
            input += items
            let calls = items.filter { $0["type"] as? String == "function_call" }
            if calls.isEmpty {
                let parts = items.filter { $0["type"] as? String == "message" }.flatMap { $0["content"] as? [[String: Any]] ?? [] }
                let text = parts.compactMap { $0["text"] as? String ?? $0["refusal"] as? String }.joined()
                return try CloudBrain.finished(text, job.provider)
            }
            for call in calls {
                let raw = Data((call["arguments"] as? String ?? "").utf8)
                let arguments = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
                let output = await CloudBrain.call(call["name"] as? String ?? "", arguments, job)
                input.append(["type": "function_call_output", "call_id": call["call_id"] as? String ?? "", "output": output])
            }
        }
        throw CloudBrain.tooLong
    }

    /// Reads the event stream to its end. Only `response.completed` counts as an answer.
    private static func stream(_ body: [String: Any], _ job: CloudJob) async throws -> [[String: Any]] {
        let request = try CloudBrain.request("https://api.openai.com/v1/responses", body, headers: ["Authorization": "Bearer \(job.secret)"])
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var text = ""
            for try await line in bytes.lines { text += line + "\n" }
            throw CloudError.from(Data(text.utf8), status: status, provider: job.provider)
        }
        var items: [[String: Any]] = []
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
            guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let whole = event["response"] as? [String: Any] ?? [:]
            switch event["type"] as? String ?? "" {
            case "response.output_item.done":
                if let item = event["item"] as? [String: Any] { items.append(item) }
            case "response.completed":
                let output = whole["output"] as? [[String: Any]] ?? []
                return output.isEmpty ? items : output
            case "response.failed", "error":
                let error = whole["error"] as? [String: Any] ?? event["error"] as? [String: Any] ?? event
                throw CloudError(provider: job.provider, status: 0, code: error["code"] as? String ?? "", detail: error["message"] as? String ?? "")
            case "response.incomplete":
                throw BrainError.message("\(job.provider.label) stopped before finishing.")
            default: continue
            }
        }
        throw BrainError.message("The connection to \(job.provider.label) dropped before the answer finished.")
    }
}

// MARK: - Gemini (Interactions API)

@MainActor
private enum GeminiAPI {
    static func run(_ job: CloudJob) async throws -> String {
        var tools: [[String: Any]] = job.specs.map { spec in
            var schema = CloudBrain.schema(spec)
            schema["additionalProperties"] = nil
            return ["type": "function", "name": spec.name, "description": spec.about, "parameters": schema]
        }
        if job.web { tools.append(["type": "google_search"]) }
        var input: [[String: Any]] = [["type": "user_input", "content": job.prompt]]
        for _ in 0..<CloudBrain.maxSteps {
            var body: [String: Any] = ["model": job.model, "system_instruction": job.system, "input": input, "store": false]
            if !tools.isEmpty { body["tools"] = tools }
            let reply = try await CloudBrain.send(try CloudBrain.request("https://generativelanguage.googleapis.com/v1beta/interactions", body, headers: ["x-goog-api-key": job.secret]), .gemini)
            let steps = reply["steps"] as? [[String: Any]] ?? []
            input += steps // unchanged, signatures included
            let calls = steps.filter { $0["type"] as? String == "function_call" }
            if calls.isEmpty {
                let parts = steps.filter { $0["type"] as? String == "model_output" }.flatMap { $0["content"] as? [[String: Any]] ?? [] }
                return try CloudBrain.finished(parts.compactMap { $0["text"] as? String }.joined(), .gemini)
            }
            for call in calls {
                let name = call["name"] as? String ?? ""
                let output = await CloudBrain.call(name, call["arguments"] as? [String: Any] ?? [:], job)
                input.append(["type": "function_result", "name": name, "call_id": call["id"] as? String ?? "",
                              "result": [["type": "text", "text": output]]])
            }
        }
        throw CloudBrain.tooLong
    }
}
