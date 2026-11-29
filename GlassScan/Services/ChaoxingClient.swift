import CommonCrypto
import Foundation

struct ChaoxingClientError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

actor ChaoxingClient {
    static let shared = ChaoxingClient()

    private let transferKey = "u2oh6Vu^HWe4_AES"
    private let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 com.ssreader.ChaoXingStudy/ChaoXingStudy_3_6.5.1_ios_phone_202411221430_258"
    private let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 28
        self.session = URLSession(configuration: config)
    }

    // MARK: - Auth (AES-128-CBC Login)

    func login(phone: String, password: String) async throws -> ChaoxingLoginResult {
        let cleanPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPhone.isEmpty, !password.isEmpty else {
            throw ChaoxingClientError(message: "请输入学习通手机号与密码")
        }
        guard let encUname = aesEncryptBase64(cleanPhone, key: transferKey),
              let encPassword = aesEncryptBase64(password, key: transferKey) else {
            throw ChaoxingClientError(message: "账号加密失败")
        }

        guard let url = URL(string: "https://passport2.chaoxing.com/fanyalogin") else {
            throw ChaoxingClientError(message: "登录地址无效")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://passport2.chaoxing.com", forHTTPHeaderField: "Origin")
        request.setValue("https://passport2.chaoxing.com/login?fid=&newversion=true&refer=https%3A%2F%2Fi.chaoxing.com", forHTTPHeaderField: "Referer")

        let form: [(String, String)] = [
            ("fid", "-1"),
            ("uname", encUname),
            ("password", encPassword),
            ("refer", "https://i.chaoxing.com"),
            ("t", "true"),
            ("forbidotherlogin", "0"),
            ("validate", ""),
            ("doubleFactorLogin", "0"),
            ("independentId", "0"),
            ("independentNameId", "0")
        ]
        request.httpBody = formURLEncoded(form).data(using: .utf8)

        let started = Date()
        let (data, response) = try await session.data(for: request)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)

        guard let http = response as? HTTPURLResponse else {
            throw ChaoxingClientError(message: "未收到有效 HTTP 响应")
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let ok = (json?["status"] as? Bool == true) || ((json?["result"] as? Int) == 1)
        if !ok {
            let msg = (json?["msg2"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (json?["msg"] as? String)
                ?? (json?["mes"] as? String)
                ?? "登录失败（HTTP \(http.statusCode)）"
            AppLog.log(.warn, module: .auth, "学习通登录失败 (\(elapsed)ms)：\(msg)")
            throw ChaoxingClientError(message: msg)
        }

        let headerFields = http.allHeaderFields.reduce(into: [String: String]()) { acc, pair in
            if let k = pair.key as? String, let v = pair.value as? String {
                acc[k] = v
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        var cookieMap: [String: String] = [:]
        for c in cookies {
            cookieMap[c.name] = c.value
        }

        let uid = cookieMap["UID"] ?? cookieMap["_uid"] ?? ""
        let fid = cookieMap["fid"] ?? ""
        let cookieHeader = cookieMap.keys.sorted().map { "\($0)=\(cookieMap[$0] ?? "")" }.joined(separator: "; ")

        guard !cookieHeader.isEmpty, !uid.isEmpty else {
            throw ChaoxingClientError(message: "登录响应未返回完整 Cookie，可尝试手动粘贴 Cookie")
        }

        let name = await fetchDisplayName(cookieHeader: cookieHeader) ?? ""
        AppLog.log(.info, module: .auth, "学习通登录成功 (\(elapsed)ms)：UID=\(uid) fid=\(fid) cookies=\(cookieMap.count)")
        return ChaoxingLoginResult(uid: uid, fid: fid, name: name, cookieHeader: cookieHeader)
    }

    func extractUID(from cookieHeader: String) -> String {
        for part in cookieHeader.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2 {
                let key = String(kv[0])
                if key == "UID" || key == "_uid" {
                    return String(kv[1])
                }
            }
        }
        return ""
    }

    func fetchDisplayName(cookieHeader: String) async -> String? {
        guard let url = URL(string: "https://sso.chaoxing.com/apis/login/userLogin4Uname.do") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        guard let (data, _) = try? await session.data(for: req),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let msg = json["msg"] as? [String: Any],
              let name = msg["name"] as? String, !name.isEmpty else {
            return nil
        }
        return name
    }

    // MARK: - Courses

    func fetchCourses(cookieHeader: String) async throws -> [ChaoxingCourse] {
        guard let url = URL(string: "https://mooc1-api.chaoxing.com/mycourse/backclazzdata?view=json&rss=1") else {
            return []
        }
        let started = Date()
        var req = URLRequest(url: url)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: req)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            AppLog.log(.warn, module: .study, "获取课程列表失败 HTTP \(status) (\(elapsed)ms)：响应非 JSON（可能登录已过期）")
            throw ChaoxingClientError(message: "学习通登录态可能已失效，请前往「我的」重新登录")
        }

        let channelList = json["channelList"] as? [[String: Any]] ?? []
        var courses: [ChaoxingCourse] = []
        var seen: Set<String> = []

        for ch in channelList {
            guard let content = ch["content"] as? [String: Any] else { continue }
            let classId = stringValue(content["id"]) ?? stringValue(ch["key"]) ?? ""
            let state = intValue(content["state"]) ?? 0
            let cpi = stringValue(ch["cpi"]) ?? stringValue(content["cpi"]) ?? ""
            guard let courseWrapper = content["course"] as? [String: Any],
                  let dataArr = courseWrapper["data"] as? [[String: Any]],
                  let first = dataArr.first else {
                continue
            }
            let courseId = stringValue(first["id"]) ?? ""
            let name = (stringValue(first["name"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !courseId.isEmpty, !name.isEmpty else { continue }
            let key = "\(courseId)_\(classId)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            courses.append(
                ChaoxingCourse(
                    courseId: courseId,
                    classId: classId,
                    name: name,
                    teacherName: stringValue(first["teacherfactor"]) ?? "",
                    schools: stringValue(first["schools"]) ?? "",
                    imageURL: stringValue(first["imageurl"]) ?? "",
                    cpi: cpi,
                    state: state
                )
            )
        }

        AppLog.log(.net, module: .study, "GET /mycourse/backclazzdata → HTTP \(status) · 课程 \(courses.count) 门 (\(elapsed)ms)")
        return courses
    }

    // MARK: - Homeworks & Exams (DDL)

    func fetchHomeworks(cookieHeader: String) async -> [ChaoxingDDLItem] {
        guard let url = URL(string: "https://mooc1-api.chaoxing.com/work/stu-work") else { return [] }
        let started = Date()
        var req = URLRequest(url: url)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        guard let (data, response) = try? await session.data(for: req),
              let html = String(data: data, encoding: .utf8) else {
            AppLog.log(.warn, module: .study, "GET /work/stu-work 网络失败")
            return []
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        let items = parseHomeworkHTML(html)
        let unfinished = items.filter { !$0.isCompleted }.count
        AppLog.log(
            .net,
            module: .study,
            "GET /work/stu-work → HTTP \(status) · 作业 \(items.count) 项（未完成 \(unfinished)）(\(elapsed)ms)",
            detail: items.isEmpty ? "HTML片段：\(String(html.prefix(600)))" : ""
        )
        return items
    }

    func fetchExams(cookieHeader: String) async -> [ChaoxingDDLItem] {
        guard let url = URL(string: "https://mooc1-api.chaoxing.com/exam-ans/exam/test/examcode/examlist") else { return [] }
        let started = Date()
        var req = URLRequest(url: url)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        guard let (data, response) = try? await session.data(for: req),
              let html = String(data: data, encoding: .utf8) else {
            AppLog.log(.warn, module: .study, "GET /exam-ans/examlist 网络失败")
            return []
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        let items = parseExamHTML(html)
        let unfinished = items.filter { !$0.isCompleted }.count
        AppLog.log(
            .net,
            module: .study,
            "GET /exam-ans/examlist → HTTP \(status) · 考试 \(items.count) 项（未完成 \(unfinished)）(\(elapsed)ms)",
            detail: items.isEmpty ? "HTML片段：\(String(html.prefix(600)))" : ""
        )
        return items
    }

    // MARK: - Notices

    func fetchNotices(cookieHeader: String) async -> [ChaoxingNotice] {
        guard let url = URL(string: "https://notice.chaoxing.com/pc/notice/getNoticeList") else { return [] }
        let started = Date()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("https://notice.chaoxing.com/pc/notice/myNotice", forHTTPHeaderField: "Referer")
        req.httpBody = "type=2&notice_type=&lastValue=&sort=".data(using: .utf8)

        guard let (data, response) = try? await session.data(for: req) else {
            AppLog.log(.warn, module: .study, "POST /pc/notice/getNoticeList 网络失败")
            return []
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        var rawList: [[String: Any]] = []
        if let noticesObj = json?["notices"] as? [String: Any],
           let list = noticesObj["list"] as? [[String: Any]] {
            rawList = list
        } else if let dataObj = json?["data"] as? [String: Any],
                  let list = dataObj["list"] as? [[String: Any]] {
            rawList = list
        } else if let list = json?["list"] as? [[String: Any]] {
            rawList = list
        }

        let results: [ChaoxingNotice] = rawList.prefix(40).enumerated().compactMap { idx, item in
            let title = decodeHTMLEntities(stripHTML(stringValue(item["title"]) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            let content = decodeHTMLEntities(stripHTML(stringValue(item["content"]) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty || !content.isEmpty else { return nil }
            let id = stringValue(item["id"]) ?? stringValue(item["uuid"]) ?? "notice_\(idx)_\(title.prefix(12))"
            let sender = stringValue(item["createrName"]) ?? stringValue(item["creatorName"]) ?? "课程通知"
            let time = stringValue(item["completeTime"]) ?? stringValue(item["sendTime"]) ?? stringValue(item["createTime"]) ?? ""
            let isReadVal = intValue(item["isread"]) ?? intValue(item["isRead"]) ?? 1
            return ChaoxingNotice(
                id: id,
                title: title.isEmpty ? String(content.prefix(24)) : title,
                content: content,
                senderName: sender,
                timeText: time,
                isRead: isReadVal != 0
            )
        }

        AppLog.log(.net, module: .study, "POST /pc/notice/getNoticeList → HTTP \(status) · 通知 \(results.count) 条 (\(elapsed)ms)")
        return results
    }

    // MARK: - Ongoing Classroom Activities & Native Sign-In

    func fetchOngoingActivities(cookieHeader: String, courses: [ChaoxingCourse]) async -> [ChaoxingActiveActivity] {
        let targets = courses.filter { $0.state == 0 }.prefix(14)
        let activeTargets = targets.isEmpty ? Array(courses.prefix(10)) : Array(targets)
        guard !activeTargets.isEmpty else { return [] }

        let started = Date()
        var found: [ChaoxingActiveActivity] = []

        await withTaskGroup(of: [ChaoxingActiveActivity].self) { group in
            for course in activeTargets {
                group.addTask {
                    await self.fetchCourseOngoingActivities(cookieHeader: cookieHeader, course: course)
                }
            }
            for await batch in group {
                found.append(contentsOf: batch)
            }
        }

        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        AppLog.log(.net, module: .study, "课堂活动雷达扫描 \(activeTargets.count) 门课 → 进行中 \(found.count) 项 (\(elapsed)ms)")
        return found.sorted { $0.activeId > $1.activeId }
    }

    private func fetchCourseOngoingActivities(cookieHeader: String, course: ChaoxingCourse) async -> [ChaoxingActiveActivity] {
        var comps = URLComponents(string: "https://mobilelearn.chaoxing.com/v2/apis/active/student/activelist")
        comps?.queryItems = [
            URLQueryItem(name: "fid", value: "0"),
            URLQueryItem(name: "courseId", value: course.courseId),
            URLQueryItem(name: "classId", value: course.classId),
            URLQueryItem(name: "showNotStartedActive", value: "0")
        ]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        guard let (data, _) = try? await session.data(for: req),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dataObj = json["data"] as? [String: Any],
              let list = dataObj["activeList"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item in
            let status = intValue(item["status"]) ?? 0
            guard status == 1 else { return nil }
            guard let activeId = stringValue(item["id"]), !activeId.isEmpty else { return nil }
            let name = (stringValue(item["nameOne"]) ?? stringValue(item["name"]) ?? "课堂签到").trimmingCharacters(in: .whitespacesAndNewlines)
            let activeType = intValue(item["activeType"]) ?? 0
            let otherId = intValue(item["otherId"]) ?? -1
            let startTxt = stringValue(item["nameFour"]) ?? ""
            let endTxt = stringValue(item["endTime"]) ?? ""
            return ChaoxingActiveActivity(
                activeId: activeId,
                courseId: course.courseId,
                classId: course.classId,
                courseName: course.name,
                name: name.isEmpty ? "课堂签到" : name,
                activeType: activeType,
                otherId: otherId,
                status: status,
                startTimeText: startTxt,
                endTimeText: endTxt
            )
        }
    }

    func performSignIn(
        cookieHeader: String,
        uid: String,
        activeId: String,
        courseId: String = "",
        classId: String = "",
        enc: String = "",
        signCode: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        address: String = ""
    ) async -> ChaoxingSignOutcome {
        let started = Date()

        // Step 1: Pre-sign handshake (required by Chaoxing for QR & general sign-in)
        var preComps = URLComponents(string: "https://mobilelearn.chaoxing.com/newsign/preSign")
        preComps?.queryItems = [
            URLQueryItem(name: "courseId", value: courseId),
            URLQueryItem(name: "classId", value: classId),
            URLQueryItem(name: "activePrimaryId", value: activeId),
            URLQueryItem(name: "general", value: "1"),
            URLQueryItem(name: "sys", value: "1"),
            URLQueryItem(name: "ls", value: "1"),
            URLQueryItem(name: "appType", value: "15"),
            URLQueryItem(name: "uid", value: uid),
            URLQueryItem(name: "isTeacherViewOpen", value: "0")
        ]
        if let preURL = preComps?.url {
            var preReq = URLRequest(url: preURL)
            preReq.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            preReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            _ = try? await session.data(for: preReq)
        }

        // Step 2: Submit sign-in via stuSignajax
        var signComps = URLComponents(string: "https://mobilelearn.chaoxing.com/pptSign/stuSignajax")
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "activeId", value: activeId),
            URLQueryItem(name: "uid", value: uid),
            URLQueryItem(name: "clientip", value: ""),
            URLQueryItem(name: "latitude", value: latitude.map { String(format: "%.6f", $0) } ?? "-1"),
            URLQueryItem(name: "longitude", value: longitude.map { String(format: "%.6f", $0) } ?? "-1"),
            URLQueryItem(name: "appType", value: "15"),
            URLQueryItem(name: "fid", value: "0"),
            URLQueryItem(name: "ifTiJiao", value: "1")
        ]
        if !enc.isEmpty {
            queryItems.append(URLQueryItem(name: "enc", value: enc))
        }
        if !signCode.isEmpty {
            queryItems.append(URLQueryItem(name: "signCode", value: signCode))
        }
        if !address.isEmpty {
            queryItems.append(URLQueryItem(name: "address", value: address))
        }
        signComps?.queryItems = queryItems

        guard let signURL = signComps?.url else {
            return ChaoxingSignOutcome(success: false, message: "签到请求 URL 构造失败", needsOfficialFallback: false)
        }

        var signReq = URLRequest(url: signURL)
        signReq.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        signReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        do {
            let (data, response) = try await session.data(for: signReq)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            AppLog.log(.net, module: .study, "GET /pptSign/stuSignajax (aid=\(activeId)) → HTTP \(status) (\(elapsed)ms)", detail: body)

            let lower = body.lowercased()
            if lower == "success" || body.contains("签到成功") || body.contains("您已签到过了") {
                let text = body.contains("您已签到过了") ? "你已经签到过了" : "学习通签到成功！"
                return ChaoxingSignOutcome(success: true, message: text, needsOfficialFallback: false)
            }

            let needsFallback = body.contains("人脸") || body.contains("拍照") || body.contains("验证") || body.contains("validate") || status == 302
            let cleanMsg = stripHTML(body).trimmingCharacters(in: .whitespacesAndNewlines)
            let finalMsg = cleanMsg.isEmpty ? "签到未通过（HTTP \(status)）" : String(cleanMsg.prefix(120))
            return ChaoxingSignOutcome(success: false, message: finalMsg, needsOfficialFallback: needsFallback)
        } catch {
            AppLog.log(.error, module: .study, "学习通签到网络错误：\(error.localizedDescription)")
            return ChaoxingSignOutcome(success: false, message: "网络错误：\(error.localizedDescription)", needsOfficialFallback: false)
        }
    }

    // MARK: - Timetable (`kb.chaoxing.com`)

    func fetchTimetable(cookieHeader: String, week: Int? = nil) async -> ChaoxingTimetable? {
        var comps = URLComponents(string: "https://kb.chaoxing.com/pc/curriculum/getMyLessons")
        if let week, week > 0 {
            comps?.queryItems = [URLQueryItem(name: "week", value: String(week))]
        }
        guard let url = comps?.url else { return nil }

        let started = Date()
        var req = URLRequest(url: url)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("https://kb.chaoxing.com/pc/curriculum/index", forHTTPHeaderField: "Referer")

        guard let (data, response) = try? await session.data(for: req) else {
            AppLog.log(.warn, module: .study, "GET kb.chaoxing.com/pc/curriculum/getMyLessons 网络失败")
            return nil
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let preview = Sanitizer.prettyJSONString(from: data, maxBytes: 4000)

        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dataObj = json["data"] as? [String: Any] else {
            AppLog.log(.warn, module: .study, "学习通课表接口返回非预期结构 HTTP \(status) (\(elapsed)ms)", detail: preview)
            return nil
        }

        let curriculum = dataObj["curriculum"] as? [String: Any]
        let maxWeek = intValue(curriculum?["maxWeek"]) ?? 20
        let firstWeekMs = doubleValue(curriculum?["firstWeekDate"])
        let firstWeekDate = firstWeekMs.map { Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1000.0 : $0) }
        let currentWeek: Int = {
            if let w = week, w > 0 { return w }
            if let cur = intValue(dataObj["currentWeek"]) ?? intValue(curriculum?["currentWeek"]), cur > 0 {
                return cur
            }
            if let start = firstWeekDate {
                let diffDays = Int(Date().timeIntervalSince(start) / 86400)
                if diffDays >= 0 {
                    return min(maxWeek, max(1, diffDays / 7 + 1))
                }
            }
            return 1
        }()

        let rawTimes = dataObj["lessonTimeConfigArray"] as? [Any] ?? []
        let lessonTimes: [String] = rawTimes.compactMap { item in
            if let s = item as? String { return s }
            if let d = item as? [String: Any] {
                let start = stringValue(d["startTime"]) ?? ""
                let end = stringValue(d["endTime"]) ?? ""
                if !start.isEmpty && !end.isEmpty { return "\(start)-\(end)" }
            }
            return nil
        }

        let rawLessons = dataObj["lessonArray"] as? [[String: Any]] ?? []
        let lessons: [ChaoxingLesson] = rawLessons.enumerated().compactMap { idx, item in
            let name = (stringValue(item["name"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let day = intValue(item["dayOfWeek"]) ?? 1
            let begin = intValue(item["beginNumber"]) ?? 1
            let length = max(1, intValue(item["length"]) ?? 2)
            return ChaoxingLesson(
                id: stringValue(item["id"]) ?? "lesson_\(currentWeek)_\(day)_\(begin)_\(idx)",
                name: name,
                location: stringValue(item["location"]) ?? "",
                teacherName: stringValue(item["teacherName"]) ?? "",
                dayOfWeek: min(7, max(1, day)),
                beginNumber: begin,
                length: length,
                week: currentWeek
            )
        }

        AppLog.log(
            .net,
            module: .study,
            "GET kb.chaoxing.com/getMyLessons(week=\(currentWeek)) → HTTP \(status) · 课程 \(lessons.count) 节 (\(elapsed)ms)",
            detail: lessons.isEmpty ? preview : ""
        )

        return ChaoxingTimetable(
            currentWeek: currentWeek,
            maxWeek: max(1, maxWeek),
            firstWeekDate: firstWeekDate,
            lessonTimes: lessonTimes,
            lessons: lessons.sorted { ($0.dayOfWeek, $0.beginNumber) < ($1.dayOfWeek, $1.beginNumber) },
            fetchedAt: Date()
        )
    }

    // MARK: - HTML Parsers (Zero Third-Party Dependencies)

    private func parseHomeworkHTML(_ html: String) -> [ChaoxingDDLItem] {
        guard let liRegex = try? NSRegularExpression(pattern: #"<li[^>]*\bdata\s*=\s*"([^"]+)"[^>]*>([\s\S]*?)</li>"#, options: [.caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(html.startIndex..., in: html)
        let matches = liRegex.matches(in: html, range: nsRange)
        let now = Date()
        var items: [ChaoxingDDLItem] = []

        for (idx, match) in matches.enumerated() {
            guard let urlRange = Range(match.range(at: 1), in: html),
                  let bodyRange = Range(match.range(at: 2), in: html) else { continue }
            let rawLink = decodeHTMLEntities(String(html[urlRange]))
            let fullURL = rawLink.hasPrefix("http") ? rawLink : "https://mooc1-api.chaoxing.com\(rawLink.hasPrefix("/") ? "" : "/")\(rawLink)"
            let body = String(html[bodyRange])

            let title = decodeHTMLEntities(firstCapture(in: body, pattern: #"<p[^>]*>([\s\S]*?)</p>"#) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = stripHTML(title).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }

            let spanMatches = allMatches(in: body, pattern: #"<span([^>]*)>([\s\S]*?)</span>"#)
            var statusText = ""
            var remainingText = ""
            var courseName = ""

            for (sIdx, span) in spanMatches.enumerated() {
                let attrs = span.0.lowercased()
                let text = decodeHTMLEntities(stripHTML(span.1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                if attrs.contains("status") || text.contains("未交") || text.contains("待做") || text.contains("已交") || text.contains("已完成") || text.contains("待批阅") || text.contains("已过期") || text.contains("待重做") {
                    if statusText.isEmpty { statusText = text }
                } else if text.contains("剩余") || attrs.contains("fr") || text.contains("截止") {
                    if remainingText.isEmpty { remainingText = text }
                } else if courseName.isEmpty && sIdx > 0 {
                    courseName = text
                }
            }

            // Fallback: check aria-label or plain text inside li for course / remaining
            if remainingText.isEmpty {
                let fullPlain = decodeHTMLEntities(stripHTML(body))
                if let rem = firstCapture(in: fullPlain, pattern: #"(剩余[^\n\r]{1,20})"#) {
                    remainingText = rem.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            let completed = isCompletedStatus(statusText)
            let deadline = parseDeadlineDate(from: remainingText, now: now)
            let itemId = "hw_\(idx)_\(cleanTitle.hashValue)"

            items.append(
                ChaoxingDDLItem(
                    id: itemId,
                    title: cleanTitle,
                    courseName: courseName,
                    kind: .homework,
                    statusText: statusText.isEmpty ? (completed ? "已提交" : "待完成") : statusText,
                    remainingText: remainingText,
                    deadlineDate: deadline,
                    isCompleted: completed,
                    detailURL: fullURL
                )
            )
        }
        return items
    }

    private func parseExamHTML(_ html: String) -> [ChaoxingDDLItem] {
        let now = Date()
        var items: [ChaoxingDDLItem] = []

        // Pattern A: mobile <li> cards with data attribute
        if let liRegex = try? NSRegularExpression(pattern: #"<li[^>]*\bdata\s*=\s*"([^"]+)"[^>]*>([\s\S]*?)</li>"#, options: [.caseInsensitive]) {
            let matches = liRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
            for (idx, match) in matches.enumerated() {
                guard let urlRange = Range(match.range(at: 1), in: html),
                      let bodyRange = Range(match.range(at: 2), in: html) else { continue }
                let rawLink = decodeHTMLEntities(String(html[urlRange]))
                let fullURL = rawLink.hasPrefix("http") ? rawLink : "https://mooc1-api.chaoxing.com\(rawLink.hasPrefix("/") ? "" : "/")\(rawLink)"
                let body = String(html[bodyRange])
                let plain = decodeHTMLEntities(stripHTML(body))
                let title = decodeHTMLEntities(stripHTML(firstCapture(in: body, pattern: #"<p[^>]*>([\s\S]*?)</p>"#) ?? ""))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }

                let statusText = firstCapture(in: plain, pattern: #"(未开始|进行中|待考|已完成|已提交|已结束|待批阅|已过期)"#) ?? "考试"
                let remText = firstCapture(in: plain, pattern: #"(剩余[^\n\r]{1,20}|\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})"#) ?? ""
                let completed = isCompletedStatus(statusText)

                items.append(
                    ChaoxingDDLItem(
                        id: "exam_li_\(idx)_\(title.hashValue)",
                        title: title,
                        courseName: "",
                        kind: .exam,
                        statusText: statusText,
                        remainingText: remText,
                        deadlineDate: parseDeadlineDate(from: remText, now: now),
                        isCompleted: completed,
                        detailURL: fullURL
                    )
                )
            }
        }

        // Pattern B: desktop <tr class="dataTr"> rows
        if items.isEmpty,
           let trRegex = try? NSRegularExpression(pattern: #"<tr[^>]*class\s*=\s*"[^"]*dataTr[^"]*"[^>]*>([\s\S]*?)</tr>"#, options: [.caseInsensitive]) {
            let matches = trRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
            for (idx, match) in matches.enumerated() {
                guard let rowRange = Range(match.range(at: 1), in: html) else { continue }
                let rowHTML = String(html[rowRange])
                let tds = allMatches(in: rowHTML, pattern: #"<td[^>]*>([\s\S]*?)</td>"#)
                    .map { decodeHTMLEntities(stripHTML($0.0)).trimmingCharacters(in: .whitespacesAndNewlines) }
                guard tds.count >= 3 else { continue }
                let title = tds[1].isEmpty ? tds[0] : tds[1]
                let timeCol = tds.first(where: { $0.contains("202") || $0.contains(":") }) ?? ""
                let statusCol = tds.first(where: { $0.contains("已") || $0.contains("未") || $0.contains("待") || $0.contains("进行") }) ?? "考试"
                let link = firstCapture(in: rowHTML, pattern: #"href\s*=\s*"([^"]+)""#) ?? "https://mooc1-api.chaoxing.com/exam-ans/exam/test/examcode/examlist"
                let fullURL = link.hasPrefix("http") ? link : "https://mooc1-api.chaoxing.com\(link.hasPrefix("/") ? "" : "/")\(link)"

                items.append(
                    ChaoxingDDLItem(
                        id: "exam_tr_\(idx)_\(title.hashValue)",
                        title: title,
                        courseName: "",
                        kind: .exam,
                        statusText: statusCol,
                        remainingText: timeCol,
                        deadlineDate: parseDeadlineDate(from: timeCol, now: now),
                        isCompleted: isCompletedStatus(statusCol),
                        detailURL: fullURL
                    )
                )
            }
        }

        return items
    }

    private func isCompletedStatus(_ status: String) -> Bool {
        let doneKeywords = ["已完成", "已交", "已提交", "待批阅", "已批阅", "已结束", "已过期", "及格", "分"]
        if status.contains("未交") || status.contains("待做") || status.contains("待完成") || status.contains("待重做") || status.contains("未开始") || status.contains("进行中") || status.contains("待考") {
            return false
        }
        return doneKeywords.contains { status.contains($0) }
    }

    private func parseDeadlineDate(from text: String, now: Date) -> Date? {
        guard !text.isEmpty else { return nil }
        // Case 1: relative Chinese duration ("剩余 2天3小时", "剩余 4小时12分钟", "剩余 35分钟")
        var totalSeconds = 0
        if let d = firstCapture(in: text, pattern: #"(\d+)\s*天"#).flatMap(Int.init) {
            totalSeconds += d * 86400
        }
        if let h = firstCapture(in: text, pattern: #"(\d+)\s*小时"#).flatMap(Int.init) {
            totalSeconds += h * 3600
        }
        if let m = firstCapture(in: text, pattern: #"(\d+)\s*分"#).flatMap(Int.init) {
            totalSeconds += m * 60
        }
        if totalSeconds > 0 {
            return now.addingTimeInterval(TimeInterval(totalSeconds))
        }

        // Case 2: absolute date ("2026-12-01 23:59" — pick the LAST timestamp in a range like "start ~ end")
        if let regex = try? NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}"#) {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if let last = matches.last, let range = Range(last.range, in: text) {
                let df = DateFormatter()
                df.dateFormat = "yyyy-MM-dd HH:mm"
                df.locale = Locale(identifier: "zh_CN")
                if let date = df.date(from: String(text[range])) {
                    return date
                }
            }
        }
        return nil
    }

    // MARK: - Crypto & Helpers

    private func aesEncryptBase64(_ plaintext: String, key: String) -> String? {
        guard let data = plaintext.data(using: .utf8),
              let keyData = key.data(using: .utf8),
              keyData.count == kCCKeySizeAES128 else {
            return nil
        }

        let bufferSize = data.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: bufferSize)
        var outLength: size_t = 0

        let status = keyData.withUnsafeBytes { keyPtr in
            data.withUnsafeBytes { dataPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    keyPtr.baseAddress, kCCKeySizeAES128,
                    keyPtr.baseAddress, // IV == key in Chaoxing login
                    dataPtr.baseAddress, data.count,
                    &outBytes, bufferSize,
                    &outLength
                )
            }
        }

        guard status == kCCSuccess else { return nil }
        return Data(bytes: outBytes, count: outLength).base64EncodedString()
    }

    private func formURLEncoded(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        return pairs.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func stripHTML(_ input: String) -> String {
        input.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private func decodeHTMLEntities(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private func allMatches(in text: String, pattern: String) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            if m.numberOfRanges >= 3,
               let r1 = Range(m.range(at: 1), in: text),
               let r2 = Range(m.range(at: 2), in: text) {
                return (String(text[r1]), String(text[r2]))
            } else if m.numberOfRanges >= 2,
                      let r1 = Range(m.range(at: 1), in: text) {
                return (String(text[r1]), "")
            }
            return nil
        }
    }

    private func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }
}
