import SwiftUI
import UIKit

enum StudySubpage: String, CaseIterable, Identifiable {
    case dashboard = "看板"
    case timetable = "课表"
    case notices = "通知"
    case courses = "课程"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard: return "checklist"
        case .timetable: return "calendar"
        case .notices: return "bell.badge.fill"
        case .courses: return "books.vertical.fill"
        }
    }
}

struct StudyTabView: View {
    @Binding var selectedTab: AppTabSelection

    @Environment(StudyController.self) private var study

    @State private var subpage: StudySubpage = .dashboard
    @State private var onlyUnfinished = true
    @State private var expandedNoticeIDs: Set<String> = []
    @State private var codeInputActivity: ChaoxingActiveActivity?
    @State private var signCodeDraft = ""
    @State private var copiedLinkHint: String?

    @Namespace private var glassNS

    private var visibleDDLs: [ChaoxingDDLItem] {
        if onlyUnfinished {
            return study.ddlItems.filter { !$0.isCompleted }
        }
        return study.ddlItems
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackdrop(style: .study)

                ScrollView {
                    VStack(spacing: 16) {
                        if !study.isLoggedIn {
                            loginPromptCard
                        } else {
                            if let err = study.lastError {
                                bannerCard(text: err, isError: true)
                            } else if let info = study.infoBanner {
                                bannerCard(text: info, isError: false)
                            } else if let copied = copiedLinkHint {
                                bannerCard(text: copied, isError: false)
                            }

                            subpageSwitcher

                            switch subpage {
                            case .dashboard:
                                dashboardContent
                            case .timetable:
                                timetableContent
                            case .notices:
                                noticesContent
                            case .courses:
                                coursesContent
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await study.refreshAll()
                }
            }
            .navigationTitle("学习通")
            .toolbar {
                if study.isLoggedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            selectedTab = .scan
                        } label: {
                            Image(systemName: "qrcode.viewfinder")
                        }
                        .accessibilityLabel("扫课堂签到码")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await study.refreshAll() }
                        } label: {
                            if study.isRefreshing {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                }
            }
            .task {
                if study.isLoggedIn && study.courses.isEmpty && study.ddlItems.isEmpty {
                    await study.refreshAll()
                }
            }
            .alert(
                "输入签到码 / 手势序列",
                isPresented: Binding(
                    get: { codeInputActivity != nil },
                    set: { if !$0 { codeInputActivity = nil } }
                ),
                presenting: codeInputActivity
            ) { activity in
                TextField("请输入老师公布的签到码", text: $signCodeDraft)
                    .keyboardType(.asciiCapable)
                Button("取消", role: .cancel) {
                    signCodeDraft = ""
                    codeInputActivity = nil
                }
                Button("提交签到") {
                    let code = signCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    signCodeDraft = ""
                    codeInputActivity = nil
                    Task {
                        _ = await study.signInActivity(activity, signCode: code)
                    }
                }
            } message: { activity in
                Text("将为「\(activity.courseName)」提交\(activity.signKindLabel)。")
            }
        }
    }

    // MARK: - Subpage Switcher

    private var subpageSwitcher: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(StudySubpage.allCases) { page in
                    let selected = subpage == page
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            subpage = page
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: page.icon)
                                .font(.caption.weight(.semibold))
                            Text(page.rawValue)
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        selected ? .regular.tint(.mint).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                    .glassEffectID("study-tab-\(page.rawValue)", in: glassNS)
                }
            }
        }
    }

    // MARK: - Dashboard (Activities + Metrics + DDL)

    @ViewBuilder
    private var dashboardContent: some View {
        if !study.activeActivities.isEmpty {
            ongoingActivitiesSection
        }

        metricsRow

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("作业与考试 DDL (\(visibleDDLs.count))")
                    .font(.headline)
                Spacer()
                Button {
                    withAnimation { onlyUnfinished.toggle() }
                } label: {
                    Label(onlyUnfinished ? "仅未完成" : "全部记录", systemImage: onlyUnfinished ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .glassEffect(
                    onlyUnfinished ? .regular.tint(.mint).interactive() : .regular.interactive(),
                    in: .capsule
                )
            }

            if visibleDDLs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title)
                        .foregroundStyle(.mint)
                    Text(study.isRefreshing ? "正在拉取作业与考试列表…" : (onlyUnfinished ? "太棒了，当前没有待完成的作业或考试" : "暂无作业与考试记录"))
                        .font(.subheadline.weight(.semibold))
                    if let synced = study.lastSyncedAt {
                        Text("上次同步：\(formatShortClock(synced)) · 下拉可刷新")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(22)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    LazyVStack(spacing: 10) {
                        ForEach(visibleDDLs) { item in
                            ddlCard(item: item, now: context.date)
                        }
                    }
                }
            }
        }
    }

    private var ongoingActivitiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("正在进行的课堂活动 (\(study.activeActivities.count))", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(.mint)
                Spacer()
            }

            ForEach(study.activeActivities) { activity in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(activity.courseName)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.mint)
                            Text(activity.name)
                                .font(.headline)
                        }
                        Spacer()
                        Text(activity.signKindLabel)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.mint.opacity(0.20), in: Capsule())
                            .foregroundStyle(.mint)
                    }

                    if activity.needsQRScan {
                        Button {
                            selectedTab = .scan
                        } label: {
                            Label("用统一扫码器直接签到（免跳 App）", systemImage: "qrcode.viewfinder")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.mint)
                    } else if activity.needsCodeInput {
                        Button {
                            signCodeDraft = ""
                            codeInputActivity = activity
                        } label: {
                            Label("输入签到码一键签到", systemImage: "keyboard")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.mint)
                        .disabled(study.isSigningIn)
                    } else if activity.isSignIn {
                        Button {
                            Task { _ = await study.signInActivity(activity) }
                        } label: {
                            Label(study.isSigningIn ? "正在提交签到…" : "一键完成签到", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.mint)
                        .disabled(study.isSigningIn)
                    } else {
                        Button {
                            openOfficialChaoxing(fallbackURL: "https://i.chaoxing.com")
                        } label: {
                            Label("前往学习通参与", systemImage: "arrow.up.forward.app")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(16)
                .glassEffect(.regular.tint(.mint), in: .rect(cornerRadius: 24))
            }
        }
    }

    private var metricsRow: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                metricTile(
                    title: "待交作业",
                    value: "\(study.unfinishedHomeworkCount)",
                    tint: study.unfinishedHomeworkCount > 0 ? .orange : .mint
                )
                metricTile(
                    title: "待考考试",
                    value: "\(study.unfinishedExamCount)",
                    tint: study.unfinishedExamCount > 0 ? .red : .mint
                )
                metricTile(
                    title: "课程通知",
                    value: "\(study.notices.count)",
                    tint: .teal
                )
            }
        }
    }

    private func metricTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.monospacedDigit().weight(.bold))
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private func ddlCard(item: ChaoxingDDLItem, now: Date) -> some View {
        let urgency = item.urgency(at: now)
        let color: Color = {
            switch urgency {
            case .urgent: return .red
            case .soon: return .orange
            case .upcoming: return .mint
            case .normal: return .teal
            case .done: return .secondary
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.kind.label)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(color.opacity(0.18), in: Capsule())
                            .foregroundStyle(color)

                        if !item.courseName.isEmpty {
                            Text(item.courseName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(item.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(item.isCompleted ? .secondary : .primary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Text(item.countdownLabel(at: now))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(color.opacity(0.14), in: Capsule())
            }

            HStack(spacing: 8) {
                Text(item.statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    UIPasteboard.general.string = item.detailURL
                    copiedLinkHint = "已复制「\(item.title)」链接"
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button {
                    openOfficialChaoxing(fallbackURL: item.detailURL)
                } label: {
                    Label(item.isCompleted ? "查看" : "去提交", systemImage: "arrow.up.forward.app")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(14)
        .glassEffect(
            urgency == .urgent ? .regular.tint(.red) : (urgency == .soon ? .regular.tint(.orange) : .regular),
            in: .rect(cornerRadius: 22)
        )
    }

    // MARK: - Timetable (`kb.chaoxing.com`)

    @ViewBuilder
    private var timetableContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Week switcher
            HStack(spacing: 10) {
                Button {
                    Task { await study.loadTimetableWeek(study.selectedWeek - 1) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .disabled(study.selectedWeek <= 1 || study.isRefreshingTimetable)

                VStack(spacing: 1) {
                    Text("第 \(study.selectedWeek) 周")
                        .font(.headline.monospacedDigit())
                    Text("数据源：kb.chaoxing.com")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)

                Button {
                    Task { await study.loadTimetableWeek(study.selectedWeek + 1) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .disabled(study.selectedWeek >= (study.timetable?.maxWeek ?? 25) || study.isRefreshingTimetable)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))

            if let tt = study.timetable, !tt.lessons.isEmpty {
                let todayWeekday = currentMondayBasedWeekday()
                let grouped = Dictionary(grouping: tt.lessons, by: \.dayOfWeek)
                let orderedDays = (1...7).filter { !(grouped[$0]?.isEmpty ?? true) }

                ForEach(orderedDays, id: \.self) { day in
                    let isToday = (day == todayWeekday)
                    let dayLessons = grouped[day] ?? []

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(weekdayName(day))
                                .font(.subheadline.weight(.bold))
                            if isToday {
                                Text("今天")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.mint.opacity(0.24), in: Capsule())
                                    .foregroundStyle(.mint)
                            }
                            Spacer()
                            Text("\(dayLessons.count) 节")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(dayLessons) { lesson in
                            HStack(spacing: 12) {
                                VStack(alignment: .center, spacing: 2) {
                                    Text(lesson.sectionRangeText)
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(.mint)
                                    if let timeLabel = lessonTimeRange(lesson: lesson, times: tt.lessonTimes) {
                                        Text(timeLabel)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 74)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(lesson.name)
                                        .font(.subheadline.weight(.bold))
                                    let meta = [lesson.location, lesson.teacherName].filter { !$0.isEmpty }.joined(separator: " · ")
                                    if !meta.isEmpty {
                                        Text(meta)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(12)
                            .glassEffect(isToday ? .regular.tint(.mint) : .regular, in: .rect(cornerRadius: 18))
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.title)
                        .foregroundStyle(.mint)
                    Text("学习通课表接口暂未返回本周课程")
                        .font(.subheadline.weight(.semibold))
                    Text("已自动探测 kb.chaoxing.com/pc/curriculum/getMyLessons。如果你们学校未自动同步教务课表，可在学习通 App 首页「课程表」导入一次后下拉刷新；原始返回已记入「我的 → 运行日志」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重新探测课表") {
                        Task { await study.loadTimetableWeek(study.selectedWeek) }
                    }
                    .buttonStyle(.glass)
                    .disabled(study.isRefreshingTimetable)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
            }
        }
    }

    // MARK: - Notices

    @ViewBuilder
    private var noticesContent: some View {
        if study.notices.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "bell.slash")
                    .font(.title)
                    .foregroundStyle(.secondary)
                Text(study.isRefreshing ? "正在拉取课程通知…" : "暂无学习通通知")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(study.notices) { notice in
                    let expanded = expandedNoticeIDs.contains(notice.id)
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            if expanded {
                                expandedNoticeIDs.remove(notice.id)
                            } else {
                                expandedNoticeIDs.insert(notice.id)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if !notice.isRead {
                                    Circle().fill(Color.mint).frame(width: 7, height: 7)
                                }
                                Text(notice.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(expanded ? nil : 2)
                                Spacer(minLength: 4)
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if !notice.content.isEmpty {
                                Text(notice.content)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(expanded ? nil : 2)
                            }

                            HStack {
                                Text(notice.senderName)
                                Spacer()
                                Text(notice.timeText)
                            }
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                }
            }
        }
    }

    // MARK: - Courses

    @ViewBuilder
    private var coursesContent: some View {
        if study.courses.isEmpty {
            VStack(spacing: 10) {
                Text(study.isRefreshing ? "正在拉取课程列表…" : "暂无在修课程")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(study.courses) { course in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "book.closed.fill")
                                .font(.caption)
                                .foregroundStyle(.mint)
                            Spacer()
                            if course.state == 1 {
                                Text("已结课")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text(course.name)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !course.teacherName.isEmpty {
                            Text(course.teacherName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                }
            }
        }
    }

    // MARK: - Prompt & Banners

    private var loginPromptCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "graduationcap.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.mint)
            Text("登录学习通以启用 DDL 看板与扫码签到")
                .font(.headline)
            Text("自动聚合全部课程的待交作业、待考考试与老师通知，支持课堂二维码原生签到（免跳 App），并自动探测超星课表。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                selectedTab = .accounts
            } label: {
                Label("前往「我的」登录学习通", systemImage: "person.badge.key.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.mint)
            .controlSize(.large)
        }
        .padding(22)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    private func bannerCard(text: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .mint)
            Text(text)
                .font(.footnote.weight(.medium))
            Spacer()
            Button {
                study.lastError = nil
                study.infoBanner = nil
                copiedLinkHint = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .glassEffect(.regular.tint(isError ? .orange : .mint), in: .rect(cornerRadius: 20))
    }

    // MARK: - Helpers

    private func openOfficialChaoxing(fallbackURL: String) {
        if let appURL = URL(string: "cxstudy://"), UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = URL(string: fallbackURL) {
            UIApplication.shared.open(webURL)
        }
    }

    private func currentMondayBasedWeekday() -> Int {
        let calWeekday = Calendar.current.component(.weekday, from: Date()) // 1=Sun, 2=Mon...
        return calWeekday == 1 ? 7 : calWeekday - 1
    }

    private func weekdayName(_ day: Int) -> String {
        switch day {
        case 1: return "周一"
        case 2: return "周二"
        case 3: return "周三"
        case 4: return "周四"
        case 5: return "周五"
        case 6: return "周六"
        case 7: return "周日"
        default: return "周\(day)"
        }
    }

    private func lessonTimeRange(lesson: ChaoxingLesson, times: [String]) -> String? {
        let startIdx = lesson.beginNumber - 1
        let endIdx = lesson.endNumber - 1
        guard startIdx >= 0, startIdx < times.count else { return nil }
        let startPart = times[startIdx].split(separator: "-").first.map(String.init) ?? times[startIdx]
        if endIdx >= 0, endIdx < times.count {
            let endPart = times[endIdx].split(separator: "-").last.map(String.init) ?? times[endIdx]
            return "\(startPart)-\(endPart)"
        }
        return times[startIdx]
    }

    private func formatShortClock(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }
}
