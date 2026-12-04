import Foundation
import SwiftUI

struct AIMessage: Identifiable {
    enum Role: String { case user, assistant }

    let id: UUID
    let role: Role
    var text: String
    var isBusy = false
}

private struct AIOperation {
    let tool: String
    let arguments: [String: Any]
}

private struct AIParsedResponse {
    var message: String?
    var operations: [AIOperation] = []
}

/// The in-app AI assistant. It talks to any OpenAI-compatible chat endpoint, then runs the reply's Compositor
/// operations through the same in-process path the MCP companion uses, so edits stay undoable and on the main actor.
@MainActor
@Observable
final class AIChatStore {
    static let greeting = "告诉我你想对当前画布做什么，例如“新建一个 800×600 的画布并加一行标题”。"

    var messages: [AIMessage] = []
    var input = ""
    var isWorking = false
    var workspace: ProjectWorkspace?
    private let automation = EditorAutomation()
    private var currentTask: Task<Void, Never>?

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        input = ""
        messages.append(AIMessage(id: UUID(), role: .user, text: text))
        let replyID = UUID()
        messages.append(AIMessage(id: replyID, role: .assistant, text: "", isBusy: true))
        isWorking = true
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let answer = try await self.ask(text)
                self.replace(replyID, with: answer)
            } catch {
                self.replace(replyID, with: "操作失败：\(Self.friendliestError(error))")
            }
            self.isWorking = false
            self.currentTask = nil
        }
    }

    func stop() {
        currentTask?.cancel()
        currentTask = nil
        isWorking = false
        if let index = messages.lastIndex(where: { $0.isBusy }) {
            if messages[index].text.isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].isBusy = false
            }
        }
    }

    func clear() {
        stop()
        messages = []
    }

    private func replace(_ id: UUID, with text: String) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text = text
        messages[index].isBusy = false
    }

    private func ask(_ request: String) async throws -> String {
        guard let workspace else { throw EditorAutomation.Failure("没有打开的项目工作区。") }
        guard let token = AIKeychain.token(), !token.isEmpty else {
            throw EditorAutomation.Failure("请先在设置 › AI 中填写 API Token。")
        }
        let endpoint = AISettings.endpoint
        guard let url = URL(string: endpoint), let scheme = url.scheme, ["http", "https"].contains(scheme) else {
            throw EditorAutomation.Failure("API 地址无效。")
        }

        let context = await projectContext(in: workspace)
        let body: [String: Any] = [
            "model": AISettings.model,
            "messages": [
                ["role": "system", "content": Self.systemPrompt(context: context)],
                ["role": "user", "content": request]
            ],
            "temperature": 0.2,
            "stream": false
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 120

        let (responseData, response) = try await URLSession.shared.upload(for: urlRequest, from: data)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let detail = String(data: responseData, encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(240) ?? ""
            throw EditorAutomation.Failure("API 返回 \(http.statusCode)：\(detail)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw EditorAutomation.Failure("AI 没有返回可用内容。")
        }
        try Task.checkCancellation()

        let parsed = Self.parse(content)
        var notes: [String] = []
        for operation in parsed.operations {
            try Task.checkCancellation()
            let result = try await automation.execute(operation.tool, operation.arguments, workspace: workspace)
            if let name = result["command"] as? String {
                notes.append("已执行：\(name)")
            }
        }
        if !notes.isEmpty { notes.append("已完成 \(parsed.operations.count) 项操作，可用 ⌘Z 撤销。") }
        let parts = [parsed.message, notes.joined(separator: "\n")].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "（AI 没有给出内容）" : parts.joined(separator: "\n\n")
    }

    private func projectContext(in workspace: ProjectWorkspace) async -> String {
        var parts: [String] = []
        if let projects = try? await automation.execute("list_projects", workspace: workspace),
           let tabs = projects["projects"] as? [[String: Any]],
           let active = tabs.first(where: { $0["active"] as? Bool == true }),
           let id = active["id"] as? String {
            parts.append("Active project_id: \(id)")
            if let project = try? await automation.execute("get_project", ["project_id": id], workspace: workspace),
               let json = try? JSONSerialization.data(withJSONObject: project, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: json, encoding: .utf8) {
                parts.append("Project state:\n\(text)")
            }
        } else {
            parts.append("No project is open.")
        }
        let available = automation.commands(workspace.current.session).filter(\.isEnabled).map(\.id)
        if !available.isEmpty {
            parts.append("Available run_command IDs (first \(min(available.count, 80))): \(available.prefix(80).joined(separator: ", "))")
        }
        let combined = parts.joined(separator: "\n\n")
        return combined.count > 18_000 ? String(combined.prefix(18_000)) : combined
    }

    nonisolated static func testConnection(endpoint: String, model: String, token: String) async throws -> String {
        guard let url = URL(string: endpoint), let scheme = url.scheme, ["http", "https"].contains(scheme) else {
            throw EditorAutomation.Failure("API 地址无效。")
        }
        guard !token.isEmpty else { throw EditorAutomation.Failure("请先填写 API Token。") }
        let body: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": "Reply with OK only."]],
            "max_tokens": 16,
            "stream": false
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let (responseData, response) = try await URLSession.shared.upload(for: request, from: data)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let detail = String(data: responseData, encoding: .utf8)?.prefix(200) ?? ""
            throw EditorAutomation.Failure("API 返回 \(http.statusCode)：\(detail)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw EditorAutomation.Failure("连接成功，但响应格式无法识别。")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func systemPrompt(context: String) -> String {
        let instructions = #"""
You are the assistant inside Compositor, a macOS image editor. The user asks in Chinese; answer in Chinese.
You can inspect and change the open projects. Reply with STRICT JSON only, no markdown fence, in this shape:
{"message":"a short Chinese summary for the user","operations":[{"tool":"tool_name","arguments":{...}}]}
Use "operations":[] when the user only asks a question or no change is needed. Use at most 12 operations per reply.
Never invent IDs or settings. Use IDs from the project state below. Editing tools take the active project_id.

Tool names and arguments (all arguments are JSON values):
- list_projects: no arguments
- new_project: width, height (integer pixels)
- select_project: project_id
- get_project: project_id
- list_commands: project_id
- run_command: project_id, command_id (an ID from the available list)
- add_layer: project_id, kind ("pixel" or "group"), optional name
- add_text: project_id, text, x, y, font_size, color ("#RRGGBB"), optional font
- add_shape: project_id, kind ("rectangle" or "ellipse"), x, y, width, height, color
- select_layer: project_id, layer_id
- edit_layer: project_id, layer_id, optional name, visible, opacity (0...1), blend_mode, transform {x,y,width,height,rotation,flip_x,flip_y}
- duplicate_layer: project_id, layer_id
- move_layer: project_id, layer_id, direction ("up" or "down")
- delete_layer: project_id, layer_id
- add_adjustment: project_id, kind (from adjustment_kinds in project state)
- set_adjustment: project_id, layer_id, settings (an object; read current values with get_project first)
- add_mask: project_id, optional reveal (bool)
- set_selection: project_id, mode ("all", "none", "rectangle"), optional x, y, width, height
- invert_pixels: project_id
- brush_stroke: project_id, points [{x,y}...], diameter, hardness, opacity, color
- undo / redo: project_id
- select_gif_frame: project_id, frame (1-based)
- set_gif_delay: project_id, milliseconds (20...655350)

Coordinates are canvas pixels from the top-left. Colors must be #RRGGBB. Prefer native tools over run_command.
When a request is ambiguous, make the smallest sensible change and say what you did in "message".

Current Compositor state:
"""#
        return instructions + context
    }

    private static func parse(_ content: String) -> AIParsedResponse {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard let start = chars.firstIndex(where: { $0 == "{" || $0 == "[" }),
              let end = chars.lastIndex(where: { $0 == "}" || $0 == "]" }), start <= end else {
            return AIParsedResponse(message: trimmed)
        }
        let candidate = String(chars[start...end])
        guard let json = try? JSONSerialization.jsonObject(with: Data(candidate.utf8), options: .fragmentsAllowed) else {
            return AIParsedResponse(message: trimmed)
        }
        if let array = json as? [[String: Any]] {
            return AIParsedResponse(operations: array.map { AIOperation(tool: $0["tool"] as? String ?? "",
                                                                        arguments: $0["arguments"] as? [String: Any] ?? [:]) }
                .filter { !$0.tool.isEmpty })
        }
        guard let object = json as? [String: Any] else { return AIParsedResponse(message: trimmed) }
        var result = AIParsedResponse(message: object["message"] as? String)
        if let operations = object["operations"] as? [[String: Any]] {
            result.operations = operations.map { AIOperation(tool: $0["tool"] as? String ?? "",
                                                             arguments: $0["arguments"] as? [String: Any] ?? [:]) }
                .filter { !$0.tool.isEmpty }
        } else if let tool = object["tool"] as? String, !tool.isEmpty {
            result.operations = [AIOperation(tool: tool, arguments: object["arguments"] as? [String: Any] ?? [:])]
        } else if result.message == nil {
            result.message = trimmed
        }
        return result
    }

    private static func friendliestError(_ error: Error) -> String {
        if let failure = error as? EditorAutomation.Failure { return failure.errorDescription ?? "未知错误。" }
        return error.localizedDescription
    }
}
