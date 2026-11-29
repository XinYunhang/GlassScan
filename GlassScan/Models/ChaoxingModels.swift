import Foundation

// MARK: - Chaoxing (超星学习通) Domain Models

struct ChaoxingLoginResult: Equatable, Sendable {
    let uid: String
    let fid: String
    let name: String
    let cookieHeader: String
}

struct ChaoxingCourse: Codable, Equatable, Identifiable, Sendable {
    let courseId: String
    let classId: String
    let name: String
    let teacherName: String
    let schools: String
    let imageURL: String
    let cpi: String
    let state: Int

    var id: String { "\(courseId)_\(classId)" }
}

enum ChaoxingDDLKind: String, Codable, Equatable, Sendable {
    case homework
    case exam

    var label: String {
        switch self {
        case .homework: return "作业"
        case .exam: return "考试"
        }
    }
}

enum ChaoxingUrgency: Int, Equatable, Sendable {
    case urgent = 0    // <= 6h
    case soon = 1      // <= 24h
    case upcoming = 2  // <= 72h
    case normal = 3
    case done = 4
}

struct ChaoxingDDLItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let courseName: String
    let kind: ChaoxingDDLKind
    let statusText: String
    let remainingText: String
    let deadlineDate: Date?
    let isCompleted: Bool
    let detailURL: String

    func urgency(at now: Date) -> ChaoxingUrgency {
        if isCompleted { return .done }
        guard let deadlineDate else { return .normal }
        let rem = deadlineDate.timeIntervalSince(now)
        if rem <= 6 * 3600 { return .urgent }
        if rem <= 24 * 3600 { return .soon }
        if rem <= 72 * 3600 { return .upcoming }
        return .normal
    }

    func countdownLabel(at now: Date) -> String {
        if isCompleted {
            return statusText.isEmpty ? "已完成" : statusText
        }
        if let deadlineDate {
            let diff = Int(deadlineDate.timeIntervalSince(now))
            if diff <= 0 { return "已截止" }
            let days = diff / 86400
            let hours = (diff % 86400) / 3600
            let mins = (diff % 3600) / 60
            if days > 0 {
                return "剩 \(days)天\(hours)小时"
            } else if hours > 0 {
                return "剩 \(hours)小时\(mins)分"
            } else {
                return "剩 \(max(1, mins))分钟"
            }
        }
        return remainingText.isEmpty ? (statusText.isEmpty ? "待完成" : statusText) : remainingText
    }
}

struct ChaoxingNotice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let content: String
    let senderName: String
    let timeText: String
    let isRead: Bool
}

struct ChaoxingActiveActivity: Codable, Equatable, Identifiable, Sendable {
    let activeId: String
    let courseId: String
    let classId: String
    let courseName: String
    let name: String
    let activeType: Int
    let otherId: Int
    let status: Int
    let startTimeText: String
    let endTimeText: String

    var id: String { activeId }

    var isSignIn: Bool {
        activeType == 2
    }

    var signKindLabel: String {
        guard isSignIn else {
            switch activeType {
            case 4: return "抢答"
            case 5: return "主题讨论"
            case 14: return "问卷"
            case 42: return "随堂测验"
            default: return "课堂活动"
            }
        }
        switch otherId {
        case 0: return "普通/拍照签到"
        case 2: return "二维码签到"
        case 3: return "手势签到"
        case 4: return "位置签到"
        case 5: return "签到码签到"
        default: return "课堂签到"
        }
    }

    var needsCodeInput: Bool {
        isSignIn && (otherId == 3 || otherId == 5)
    }

    var needsQRScan: Bool {
        isSignIn && otherId == 2
    }

    var needsLocation: Bool {
        isSignIn && otherId == 4
    }
}

struct ChaoxingLesson: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let location: String
    let teacherName: String
    let dayOfWeek: Int   // 1 = Monday ... 7 = Sunday
    let beginNumber: Int
    let length: Int
    let week: Int

    var endNumber: Int {
        beginNumber + max(1, length) - 1
    }

    var sectionRangeText: String {
        if length <= 1 {
            return "第 \(beginNumber) 节"
        }
        return "第 \(beginNumber)-\(endNumber) 节"
    }
}

struct ChaoxingTimetable: Codable, Equatable, Sendable {
    let currentWeek: Int
    let maxWeek: Int
    let firstWeekDate: Date?
    let lessonTimes: [String]
    let lessons: [ChaoxingLesson]
    let fetchedAt: Date
}

struct ChaoxingQRSignPayload: Equatable, Sendable {
    let activeId: String
    let enc: String
    let code: String
    let courseId: String
    let classId: String
    let rawText: String

    static func parse(from rawText: String) -> ChaoxingQRSignPayload? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [String: String] = [:]

        if trimmed.uppercased().hasPrefix("SIGNIN:") {
            let body = String(trimmed.dropFirst("SIGNIN:".count))
            for pair in body.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    let k = String(parts[0]).lowercased()
                    let v = String(parts[1]).removingPercentEncoding ?? String(parts[1])
                    params[k] = v
                }
            }
        } else if let comps = URLComponents(string: trimmed), let items = comps.queryItems {
            for item in items {
                params[item.name.lowercased()] = item.value ?? ""
            }
        }

        let aid = params["aid"] ?? params["activeid"] ?? params["activeprimaryid"] ?? params["id"] ?? ""
        guard !aid.isEmpty else { return nil }
        return ChaoxingQRSignPayload(
            activeId: aid,
            enc: params["enc"] ?? "",
            code: params["code"] ?? params["c"] ?? "",
            courseId: params["courseid"] ?? "",
            classId: params["classid"] ?? "",
            rawText: trimmed
        )
    }
}

struct ChaoxingSignOutcome: Equatable, Sendable {
    let success: Bool
    let message: String
    let needsOfficialFallback: Bool
}
