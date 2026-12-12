import Foundation

/// 外部服务的凭据校验。**只做一件事**：拿候选凭据打一个最便宜的公开端点，判断是否有效。
///
/// 三种结果要分开：
///   · valid       —— 服务明确接受（200）
///   · invalid     —— 服务明确拒绝（401 / 403）
///   · unreachable —— 网络层失败（超时 / DNS / TLS），**不能据此判定凭据好坏**
///
/// ★为什么必须区分：TMDB 在国内网络经常整体不可达，若把超时当“无效”，
///   用户会被迫反复重填一个其实正确的令牌。
enum CredentialCheck: Equatable, Sendable {
    case valid
    case invalid(String)
    case unreachable(String)

    var isAccepted: Bool {
        if case .valid = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .valid: return "已验证"
        case .invalid(let detail): return detail.isEmpty ? "凭据无效" : detail
        case .unreachable(let detail): return detail.isEmpty ? "无法连接服务" : detail
        }
    }
}

enum CredentialValidator {

    // MARK: - TMDB

    /// 用 `/3/configuration` 校验：它是最便宜的端点（返回图片配置，不消耗发现配额）。
    /// Bearer 与 v3 key 两种形态都支持，由 `TMDBProvider.Credentials` 识别。
    static func tmdb(_ credential: TMDBProvider.Credential) async -> CredentialCheck {
        var request = URLRequest(url: URL(string: "https://api.themoviedb.org/3/configuration")!)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch credential.kind {
        case .bearer:
            request.setValue("Bearer \(credential.value)", forHTTPHeaderField: "Authorization")
        case .apiKey:
            var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "api_key", value: credential.value)]
            request.url = components?.url
        }
        return await send(request, invalidStatuses: [401, 403],
                          invalidHint: "TMDB 拒绝了这组凭据（401/403）")
    }

    // MARK: - Trakt

    /// Trakt 公开接口只认 Client ID（`trakt-api-key` 头），不需要 OAuth。
    /// `/movies/trending?limit=1` 在 key 无效时返回 403，有效时 200。
    static func trakt(clientID: String) async -> CredentialCheck {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid("Client ID 为空") }
        var request = URLRequest(url: URL(string: "https://api.trakt.tv/movies/trending?limit=1")!)
        request.timeoutInterval = 12
        request.setValue(trimmed, forHTTPHeaderField: "trakt-api-key")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return await send(request, invalidStatuses: [401, 403],
                          invalidHint: "Trakt 拒绝了这组 Client ID（401/403）")
    }

    // MARK: - 公共

    private static func send(_ request: URLRequest, invalidStatuses: Set<Int>,
                             invalidHint: String) async -> CredentialCheck {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status), !data.isEmpty {
                return .valid
            }
            if invalidStatuses.contains(status) {
                return .invalid(invalidHint)
            }
            if status == 429 {
                return .unreachable("服务正在限流，稍后再试")
            }
            return .invalid("服务返回 HTTP \(status)")
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                return .unreachable("连接超时，请检查网络后重试")
            case .notConnectedToInternet, .networkConnectionLost:
                return .unreachable("当前没有网络连接")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .unreachable("无法连接服务（DNS/连接失败）")
            case .secureConnectionFailed, .serverCertificateUntrusted:
                return .unreachable("TLS 连接失败")
            default:
                return .unreachable(error.localizedDescription)
            }
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }
}
