import Foundation

public struct Envelope: Decodable, Sendable {
    public let kind: String            // "hook" | "status" | "notice"
    public let claudePid: Int32?
    public let tty: String?
    public let termProgram: String?
    public let itermSessionId: String?
    public let payload: EnvelopePayload
    public let notice: NoticePayload?  // 仅 kind == "notice" 时有（此时 payload 是空对象）
}

/// 通用通知：`cc-hud-emit notice` 的标准输入原样放进信封的 notice 字段。
/// 动画上显示什么字、走不走紧急版，都由发送方决定，cc-hud 里不写死。
public struct NoticePayload: Decodable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let from: String?
    public let due: String?
    public let label: String?          // 动画信头的那几个字，如「新消息」
    public let urgent: Bool?           // 为真时播紧急版（鸡毛信）
    public let tag: String?            // 紧急版红标签上的字，如「要回复」

    public init(id: String, title: String, from: String?, due: String?,
                label: String?, urgent: Bool?, tag: String?) {
        self.id = id
        self.title = title
        self.from = from
        self.due = due
        self.label = label
        self.urgent = urgent
        self.tag = tag
    }
}

public struct EnvelopePayload: Decodable, Sendable {
    public let hookEventName: String?
    public let sessionId: String?
    public let cwd: String?
    public let transcriptPath: String?
    public let toolName: String?
    public let toolInput: JSONValue?
    public let source: String?         // SessionStart: startup|resume|clear|compact
    public let trigger: String?        // PreCompact: manual|auto
    public let model: ModelInfo?
    public let contextWindow: ContextWindowInfo?
    public let rateLimits: RateLimitsInfo?

    enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionId = "session_id"
        case cwd
        case transcriptPath = "transcript_path"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case source
        case trigger
        case model
        case contextWindow = "context_window"
        case rateLimits = "rate_limits"
    }
}

public struct ModelInfo: Decodable, Sendable {
    public let displayName: String?
    enum CodingKeys: String, CodingKey { case displayName = "display_name" }

    /// model 字段有两种形态：statusline 是对象 {"display_name": …}；
    /// SessionStart hook 是纯字符串（model id，如 "claude-opus-4-8[1m]"）。
    /// 字符串形态不含显示名 → displayName = nil（显示名由 statusline 持续刷新），
    /// 但解码不能失败——否则每次启动/resume/compact 都误报一次"解析失败"。
    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            displayName = try? container.decodeIfPresent(String.self, forKey: .displayName)
        } else {
            displayName = nil
        }
    }
}

public struct ContextWindowInfo: Decodable, Sendable {
    public let usedPercentage: Double?
    enum CodingKeys: String, CodingKey { case usedPercentage = "used_percentage" }
}

public struct RateLimitsInfo: Decodable, Sendable {
    public let fiveHour: RateWindow?
    public let sevenDay: RateWindow?
    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }
}

public struct RateWindow: Decodable, Sendable {
    public let usedPercentage: Double?
    public let resetsAt: Double?       // epoch 秒
    enum CodingKeys: String, CodingKey {
        case usedPercentage = "used_percentage"
        case resetsAt = "resets_at"
    }
}
