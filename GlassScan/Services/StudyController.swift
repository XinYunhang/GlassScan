import CoreLocation
import Foundation
import Observation

@MainActor
@Observable
final class StudyController {
    var courses: [ChaoxingCourse] = []
    var ddlItems: [ChaoxingDDLItem] = []
    var notices: [ChaoxingNotice] = []
    var activeActivities: [ChaoxingActiveActivity] = []
    var timetable: ChaoxingTimetable?
    var selectedWeek: Int = 1

    var isRefreshing = false
    var isRefreshingTimetable = false
    var isSigningIn = false
    var infoBanner: String?
    var lastError: String?
    var lastSyncedAt: Date?

    private static let cacheKey = "chaoxing_study_cache_v1"

    private struct CacheSnapshot: Codable {
        let courses: [ChaoxingCourse]
        let ddlItems: [ChaoxingDDLItem]
        let notices: [ChaoxingNotice]
        let timetable: ChaoxingTimetable?
        let lastSyncedAt: Date?
    }

    var isLoggedIn: Bool {
        !KeychainStore.read(.chaoxingCookie).isEmpty
    }

    var accountName: String {
        KeychainStore.read(.chaoxingName)
    }

    var unfinishedHomeworkCount: Int {
        ddlItems.filter { $0.kind == .homework && !$0.isCompleted }.count
    }

    var unfinishedExamCount: Int {
        ddlItems.filter { $0.kind == .exam && !$0.isCompleted }.count
    }

    var unreadNoticeCount: Int {
        notices.filter { !$0.isRead }.count
    }

    var badgeCount: Int {
        let ongoingSignIns = activeActivities.filter(\.isSignIn).count
        let urgentDDLs = ddlItems.filter { !$0.isCompleted && $0.urgency(at: Date()).rawValue <= ChaoxingUrgency.soon.rawValue }.count
        return ongoingSignIns + urgentDDLs
    }

    init() {
        loadCache()
    }

    func refreshAll() async {
        guard !isRefreshing else { return }
        let cookie = KeychainStore.read(.chaoxingCookie)
        guard !cookie.isEmpty else { return }

        isRefreshing = true
        lastError = nil
        defer { isRefreshing = false }

        do {
            async let coursesTask = ChaoxingClient.shared.fetchCourses(cookieHeader: cookie)
            async let hwTask = ChaoxingClient.shared.fetchHomeworks(cookieHeader: cookie)
            async let examTask = ChaoxingClient.shared.fetchExams(cookieHeader: cookie)
            async let noticeTask = ChaoxingClient.shared.fetchNotices(cookieHeader: cookie)
            async let timetableTask = ChaoxingClient.shared.fetchTimetable(cookieHeader: cookie, week: nil)

            let fetchedCourses = try await coursesTask
            let hws = await hwTask
            let exams = await examTask
            let fetchedNotices = await noticeTask
            let fetchedTimetable = await timetableTask

            self.courses = fetchedCourses
            self.notices = fetchedNotices
            if let fetchedTimetable {
                self.timetable = fetchedTimetable
                self.selectedWeek = fetchedTimetable.currentWeek
            }

            let mergedDDL = (hws + exams).sorted { a, b in
                if a.isCompleted != b.isCompleted { return !a.isCompleted }
                let da = a.deadlineDate ?? .distantFuture
                let db = b.deadlineDate ?? .distantFuture
                if da != db { return da < db }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            self.ddlItems = mergedDDL
            self.lastSyncedAt = Date()
            saveCache()

            NotificationHelper.syncStudyDDLNotifications(items: mergedDDL)

            // Scan ongoing classroom activities (sign-ins, quizzes, etc.)
            let ongoing = await ChaoxingClient.shared.fetchOngoingActivities(
                cookieHeader: cookie,
                courses: fetchedCourses
            )
            self.activeActivities = ongoing
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    func loadTimetableWeek(_ week: Int) async {
        let cookie = KeychainStore.read(.chaoxingCookie)
        guard !cookie.isEmpty, !isRefreshingTimetable else { return }
        let clamped = max(1, min(timetable?.maxWeek ?? 25, week))
        selectedWeek = clamped
        isRefreshingTimetable = true
        defer { isRefreshingTimetable = false }

        if let fetched = await ChaoxingClient.shared.fetchTimetable(cookieHeader: cookie, week: clamped) {
            self.timetable = fetched
            saveCache()
        }
    }

    func signInFromQRCode(_ rawText: String) async -> ChaoxingSignOutcome {
        let cookie = KeychainStore.read(.chaoxingCookie)
        guard !cookie.isEmpty else {
            return ChaoxingSignOutcome(
                success: false,
                message: "请先前往「我的」页登录学习通后再扫码签到",
                needsOfficialFallback: true
            )
        }
        guard let payload = ChaoxingQRSignPayload.parse(from: rawText) else {
            return ChaoxingSignOutcome(
                success: false,
                message: "未在该学习通二维码中找到签到参数（activeId），可点下方在学习通中打开",
                needsOfficialFallback: true
            )
        }

        isSigningIn = true
        defer { isSigningIn = false }

        var uid = KeychainStore.read(.chaoxingUID)
        if uid.isEmpty {
            uid = await ChaoxingClient.shared.extractUID(from: cookie)
            if !uid.isEmpty { KeychainStore.save(uid, for: .chaoxingUID) }
        }

        // Attach current real on-site coordinate if available (for QR codes requiring GPS check)
        let coord = await LocationHelper.shared.requestCurrentCoordinate()
        let outcome = await ChaoxingClient.shared.performSignIn(
            cookieHeader: cookie,
            uid: uid,
            activeId: payload.activeId,
            courseId: payload.courseId,
            classId: payload.classId,
            enc: payload.enc,
            signCode: payload.code,
            latitude: coord?.latitude,
            longitude: coord?.longitude
        )

        if outcome.success {
            infoBanner = outcome.message
            lastError = nil
        } else {
            lastError = outcome.message
        }
        return outcome
    }

    func signInActivity(_ activity: ChaoxingActiveActivity, signCode: String = "") async -> ChaoxingSignOutcome {
        let cookie = KeychainStore.read(.chaoxingCookie)
        guard !cookie.isEmpty else {
            return ChaoxingSignOutcome(success: false, message: "请先登录学习通", needsOfficialFallback: false)
        }

        isSigningIn = true
        defer { isSigningIn = false }

        var uid = KeychainStore.read(.chaoxingUID)
        if uid.isEmpty {
            uid = await ChaoxingClient.shared.extractUID(from: cookie)
            if !uid.isEmpty { KeychainStore.save(uid, for: .chaoxingUID) }
        }

        let coord: CLLocationCoordinate2D? = activity.needsLocation
            ? await LocationHelper.shared.requestCurrentCoordinate()
            : nil

        let outcome = await ChaoxingClient.shared.performSignIn(
            cookieHeader: cookie,
            uid: uid,
            activeId: activity.activeId,
            courseId: activity.courseId,
            classId: activity.classId,
            signCode: signCode,
            latitude: coord?.latitude,
            longitude: coord?.longitude
        )

        if outcome.success {
            infoBanner = "【\(activity.courseName)】\(outcome.message)"
            lastError = nil
            activeActivities.removeAll { $0.activeId == activity.activeId }
        } else {
            lastError = "【\(activity.courseName)】\(outcome.message)"
        }
        return outcome
    }

    func clearAccountData() {
        courses = []
        ddlItems = []
        notices = []
        activeActivities = []
        timetable = nil
        lastSyncedAt = nil
        infoBanner = nil
        lastError = nil
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
    }

    private func saveCache() {
        let snap = CacheSnapshot(
            courses: courses,
            ddlItems: ddlItems,
            notices: notices,
            timetable: timetable,
            lastSyncedAt: lastSyncedAt
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    private func loadCache() {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let snap = try? JSONDecoder().decode(CacheSnapshot.self, from: data) else {
            return
        }
        self.courses = snap.courses
        self.ddlItems = snap.ddlItems
        self.notices = snap.notices
        self.timetable = snap.timetable
        if let tt = snap.timetable {
            self.selectedWeek = tt.currentWeek
        }
        self.lastSyncedAt = snap.lastSyncedAt
    }
}
