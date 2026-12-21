import SwiftUI
#if os(iOS)
import UIKit
#endif

enum StatisticsAutoRefreshPolicy {
    static let minimumInterval: TimeInterval = 60

    static func shouldRefresh(lastRefreshAt: Date?, now: Date = Date()) -> Bool {
        guard let lastRefreshAt else {
            return true
        }
        return now.timeIntervalSince(lastRefreshAt) >= minimumInterval
    }
}

struct StatisticsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedActivityYear = Calendar.current.component(.year, from: Date())
    @State private var lastAutomaticRefreshAt: Date?

    private static let topicPageSize = 8

    private var totalTopicCount: Int {
        appState.backendStats?.totalTopics ?? topicStats.count
    }

    private var responseCount: Int {
        appState.backendStats?.totalResponses ?? 0
    }

    private var topicStats: [TopicStat] {
        (appState.backendStats?.topics ?? [])
            .compactMap(TopicStat.init(backend:))
    }

    private var topicPageCount: Int {
        max(1, (max(totalTopicCount, topicStats.count) + Self.topicPageSize - 1) / Self.topicPageSize)
    }

    private var topicPage: Int {
        (appState.backendStats?.offset ?? 0) / Self.topicPageSize
    }

    private var activityYearOptions: [Int] {
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: Date())
        let joinedYear = appState.backendAccessState.user.createdAt
            .map { calendar.component(.year, from: $0) } ?? currentYear
        return Array(Array(min(joinedYear, currentYear)...currentYear).reversed())
    }

    var body: some View {
        let strings = appState.strings
        VStack(spacing: 0) {
            MobileRootLargeTitle(strings.tabStatistics)
                .padding(.top, 6)
                .padding(.bottom, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    annualSection
                }
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .refreshable {
                await refreshStats()
            }
            .searchSafeRefreshControlOffset()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: selectedActivityYear) {
            loadStats(page: 0)
            loadActivity()
        }
        .onChange(of: appState.backendAccessState.user.createdAt) {
            let years = activityYearOptions
            if let newest = years.first, !years.contains(selectedActivityYear) {
                selectedActivityYear = newest
            }
        }
        .onAppear {
            if let newest = activityYearOptions.first, !activityYearOptions.contains(selectedActivityYear) {
                selectedActivityYear = newest
            }
            loadStatisticsIfNeeded()
        }
    }

    @ViewBuilder
    private var annualSection: some View {
        let strings = appState.strings
        HStack {
            Text(strings.annualSummary).font(.headline)
            Spacer()
            if activityYearOptions.count > 1 {
                Picker(strings.year, selection: $selectedActivityYear) {
                    ForEach(activityYearOptions, id: \.self) { year in
                        Text(String(year)).tag(year)
                    }
                }
                .pickerStyle(.menu)
                .tint(.primary)
            } else {
                Text(String(selectedActivityYear)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            if appState.backendStats != nil {
                StatisticsTotals(
                    answers: responseCount, topics: totalTopicCount,
                    days: appState.backendStatsActivity.map { $0.days.filter { $0.answerCount > 0 }.count },
                    strings: strings
                )
            } else if appState.backendStatsErrorMessage == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let error = appState.backendStatsErrorMessage {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }

            Divider()
            if let activity = appState.backendStatsActivity {
                ActivityHeatmap(activity: activity, selectedYear: selectedActivityYear, strings: strings)
                    .id(selectedActivityYear)
            } else if appState.backendStatsActivityErrorMessage == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 78)
            }
            if let error = appState.backendStatsActivityErrorMessage {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        if responseCount > 0 {
            Text(strings.statsByTopic).font(.headline)
            TopicBrowserSection(
                stats: topicStats, bounds: activityYearBounds(for: selectedActivityYear), currentPage: topicPage, pageCount: topicPageCount, strings: strings,
                onPreviousPage: { loadStats(page: max(0, topicPage - 1)) },
                onNextPage: { loadStats(page: min(topicPageCount - 1, topicPage + 1)) }
            )
        } else if appState.backendStats != nil && appState.backendStatsErrorMessage == nil {
            ContentUnavailableView(strings.noStatsRecords, systemImage: "chart.bar")
        }
    }

    private func loadStatisticsIfNeeded(now: Date = Date()) {
        guard StatisticsAutoRefreshPolicy.shouldRefresh(
            lastRefreshAt: lastAutomaticRefreshAt,
            now: now
        ) else {
            return
        }
        lastAutomaticRefreshAt = now
        loadStats()
        loadActivity()
    }

    private func loadStats(page: Int? = nil) {
        let bounds = activityYearBounds(for: selectedActivityYear)
        loadStats(
            startAt: bounds.startAt,
            endAt: bounds.endAt,
            limit: Self.topicPageSize,
            offset: (page ?? topicPage) * Self.topicPageSize
        )
    }

    private func loadActivity() {
        let bounds = activityYearBounds(for: selectedActivityYear)
        Task {
            await appState.fetchBackendStatsActivity(startAt: bounds.startAt, endAt: bounds.endAt)
        }
    }

    private func loadStats(
        startAt: Date? = nil,
        endAt: Date? = nil,
        limit: Int = Self.topicPageSize,
        offset: Int = 0
    ) {
        let requestOffset = max(offset, 0)
        Task {
            await appState.fetchBackendStats(
                period: .all,
                sort: .count,
                startAt: startAt,
                endAt: endAt,
                limit: limit,
                offset: requestOffset
            )
        }
    }

    @MainActor
    private func refreshStats() async {
        let bounds = activityYearBounds(for: selectedActivityYear)
        await appState.fetchBackendStats(
            period: .all,
            sort: .count,
            startAt: bounds.startAt,
            endAt: bounds.endAt,
            limit: Self.topicPageSize,
            offset: max(topicPage * Self.topicPageSize, 0)
        )
        await appState.fetchBackendStatsActivity(startAt: bounds.startAt, endAt: bounds.endAt)
    }

    private func activityYearBounds(for year: Int) -> (startAt: Date?, endAt: Date?) {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = 1
        components.day = 1
        let calendar = components.calendar ?? Calendar.current
        guard let startAt = calendar.date(from: components),
              let endAt = calendar.date(byAdding: .year, value: 1, to: startAt) else {
            return (nil, nil)
        }
        return (startAt, endAt)
    }

    private static func statsDate(for record: StudyRecord) -> Date {
        record.answeredAt ?? record.question.createdAt
    }
}

private extension View {
    @ViewBuilder
    func questionBrowseRecordPresentation(
        selectedRecord: Binding<StudyRecord?>,
        strings: AppStrings,
        author: CommunityUserProfile?
    ) -> some View {
        #if os(iOS)
        navigationDestination(
            isPresented: Binding(
                get: { selectedRecord.wrappedValue != nil },
                set: { isPresented in
                    if !isPresented {
                        selectedRecord.wrappedValue = nil
                    }
                }
            )
        ) {
            if let record = selectedRecord.wrappedValue {
                CommonStudyRecordDetailView(record: record)
            }
        }
        #else
        popover(item: selectedRecord, arrowEdge: .trailing) { record in
            StudyRecordDetailView(record: record)
                .frame(width: 420)
                .frame(minHeight: 360)
                .padding()
        }
        #endif
    }
}

struct StudyRecordDetailView: View {
    @EnvironmentObject private var appState: AppState
    var record: StudyRecord
    var refreshesRecordOnAppear: Bool
    var onSkip: (() -> Void)?
    @State private var draftAnswer: String
    @State private var detailRecord: StudyRecord
    @State private var isShowingOriginal = false
    @State private var originalAvailable: Bool
    @State private var showsHint = false
    @State private var choiceSubmissionError: String?
    @State private var answerSubmissionTask: Task<Void, Never>?
    @State private var answerGradingOwnerID: String?
    #if os(iOS)
    @FocusState private var isAnswerEditorFocused: Bool
    #endif

    init(
        record: StudyRecord,
        refreshesRecordOnAppear: Bool = true,
        onSkip: (() -> Void)? = nil
    ) {
        self.record = record
        self.refreshesRecordOnAppear = refreshesRecordOnAppear
        self.onSkip = onSkip
        _draftAnswer = State(initialValue: record.answer ?? "")
        _detailRecord = State(initialValue: record)
        _originalAvailable = State(
            initialValue: record.hasTranslatedContent || record.isVoiceRecord ||
                record.localization?.question.originalAvailable == true
        )
    }

    var body: some View {
        if latestRecord.isCustomQuestion {
            ScrollView {
                CustomQuestionConversation(record: latestRecord)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            assessedRecordBody
        }
    }

    @ViewBuilder private var assessedRecordBody: some View {
        let displayedRecord = latestRecord
        let isGradingAnswer = appState.isAnswerGradingInProgress(for: displayedRecord)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                RecordDetailHeader(record: displayedRecord, strings: appState.strings, language: appState.settings.appLanguage)

                localizationControl

                StudyThreadHistorySection(
                    records: appState.studyThread(containing: displayedRecord).filter { $0.followUpDepth < displayedRecord.followUpDepth },
                    strings: appState.strings
                )

                VStack(alignment: .leading, spacing: 12) {
                    RecordChatBubble(role: .question, fullWidth: displayedRecord.question.questionFormat == .multipleChoice) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 10) {
                                MarkdownMessageText(markdown: displayedRecord.question.question)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)

                                if canSkip(displayedRecord), let onSkip {
                                    Button {
                                        onSkip()
                                    } label: {
                                        Image(systemName: "forward.fill")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 30, height: 30)
                                            .background(Color.secondary.opacity(0.12), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(appState.strings.skipQuestion)
                                    .accessibilityHint(appState.strings.skipQuestionHelp)
                                }
                            }

                            hintView(for: displayedRecord)
                            if displayedRecord.question.questionFormat == .multipleChoice, let choice = displayedRecord.question.multipleChoice {
                                let draft = appState.studyChoiceDraft(for: displayedRecord)
                                MultipleChoiceOptionsView(choice: choice, strings: appState.strings,
                                    gradingExplanation: displayedRecord.gradingResult?.explanation,
                                    isPending: isGradingAnswer || answerSubmissionTask != nil,
                                    intent: draft?.selectedOptionId,
                                    errorMessage: choiceSubmissionError, savedDraftID: draft?.unsubmittedOptionID,
                                    onDraftChange: { appState.selectStudyChoice($0, for: displayedRecord) }) { optionID in
                                    submitChoice(for: displayedRecord, optionID: optionID)
                                }
                                .id(displayedRecord.id)
                            }
                        }
                    }

                    if !displayedRecord.question.displaysSelectedChoice,
                       let answer = submittedAnswer(for: displayedRecord),
                       displayedRecord.isCompleted || isGradingAnswer {
                        RecordChatBubble(role: .answer) {
                            MarkdownMessageText(markdown: answer, fillsWidth: false)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }
                    } else if displayedRecord.isPendingQuestion && displayedRecord.question.questionFormat == .freeText {
                        RecordChatBubble(role: .input) {
                            RecordAnswerInput(
                                strings: appState.strings,
                                draftAnswer: $draftAnswer,
                                isGradingAnswer: isGradingAnswer,
                                canSubmitAnswer: canSubmitAnswer,
                                onSubmit: {
                                    submitAnswer(for: displayedRecord)
                                }
                            )
                            #if os(iOS)
                            .focused($isAnswerEditorFocused)
                            #endif
                        }
                    }

                    if isGradingAnswer,
                       let gradingStatusMessage = appState.gradingPresentationMessage(for: displayedRecord) {
                        RecordChatBubble(role: .feedback) {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.small)

                                Text(gradingStatusMessage)
                                    .font(.subheadline.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(gradingStatusMessage)
                    }

                    if displayedRecord.hasFailedGrading {
                        Text(appState.strings.savedAnswerGradingFailed)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if displayedRecord.isFollowUp && displayedRecord.questionStatus == .skipped {
                        Label(appState.strings.skippedFollowUp, systemImage: "forward.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if !displayedRecord.question.displaysSelectedChoice, let result = displayedRecord.gradingResult {
                        RecordChatBubble(role: .feedback) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Label(result.gradeTitle(strings: appState.strings), systemImage: result.gradeIconName)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer(minLength: 12)
                                    Text("\(result.score)/100")
                                        .font(.headline)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }

                                MarkdownMessageText(markdown: result.feedback)
                                    .font(.body)
                                    .textSelection(.enabled)

                                MarkdownMessageText(markdown: result.explanation)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    #if os(iOS)
                    if let voice = displayedRecord.voiceRecord {
                        VoiceRecordFeedbackContent(content: voice, answer: displayedRecord.answer, strings: appState.strings)
                    }
                    #endif
                    StudyFollowUpActions(record: displayedRecord)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 22)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneToolbar(appState.strings.done)
        #endif
        .environment(\.quizAnswerKeyTint, .primary)
        .tint(.primary)
        .task(id: record.id) {
            await refreshLocalizedRecord()
            if record.isQuestion && !record.isCustomQuestion && !record.isDetachedLocalQuestion {
                await appState.loadStudyThread(containing: record)
            }
            draftAnswer = appState.answerDraft(for: latestRecord)
        }
        .task(id: latestRecord.gradingRequestID) {
            let current = latestRecord
            guard answerSubmissionTask == nil,
                  current.gradingResult == nil, current.gradingRequestID != nil else { return }
            let ownerID = UUID().uuidString
            answerGradingOwnerID = ownerID
            await appState.resumeStudyRoomAnswerGrading(current, pollingOwnerID: ownerID)
            if answerGradingOwnerID == ownerID { answerGradingOwnerID = nil }
        }
        .onChange(of: latestRecord.id) {
            appState.flushPendingAnswerDraftSave()
            draftAnswer = appState.answerDraft(for: latestRecord)
            showsHint = false
        }
        .onChange(of: draftAnswer) {
            if latestRecord.question.questionFormat == .freeText && StudyAnswerPresentationPolicy.shouldShowEditor(for: latestRecord) {
                appState.updateAnswer(draftAnswer, for: latestRecord)
            }
        }
        .onDisappear {
            appState.flushPendingAnswerDraftSave()
            if let answerGradingOwnerID {
                appState.cancelAnswerGradingPolling(
                    ownerID: answerGradingOwnerID,
                    reason: "record-detail-disappeared"
                )
                self.answerGradingOwnerID = nil
            }
        }
    }

    private func submitChoice(for record: StudyRecord, optionID: String) {
        guard answerSubmissionTask == nil, !appState.isAnswerGradingInProgress(for: record) else { return }
        choiceSubmissionError = nil
        let ownerID = UUID().uuidString
        answerGradingOwnerID = ownerID
        answerSubmissionTask = Task {
            await appState.submitStudyChoice(record, optionID: optionID, pollingOwnerID: ownerID)
            if let updated = appState.studyRecords.first(where: { $0.id == record.id }) { detailRecord = updated }
            choiceSubmissionError = appState.errorMessage
            answerSubmissionTask = nil
            if answerGradingOwnerID == ownerID { answerGradingOwnerID = nil }
        }
    }

    private var latestRecord: StudyRecord {
        if record.isCustomQuestion {
            return appState.studyRecords.first(where: { $0.id == record.id }) ?? record
        }
        guard !isShowingOriginal, detailRecord.isQuestion else { return detailRecord }
        guard let live = appState.studyThread(containing: detailRecord).last else { return detailRecord }
        if live.id != detailRecord.id { return live }
        if detailRecord.gradingResult == nil,
           live.gradingResult != nil || live.gradingRequestID != nil { return live }
        return detailRecord
    }

    @ViewBuilder
    private var localizationControl: some View {
        if originalAvailable || isShowingOriginal {
            HStack(spacing: 6) {
                if !isShowingOriginal {
                    Text(appState.strings.translatedIntoLanguage)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                }
                Button(isShowingOriginal ? appState.strings.showTranslation : appState.strings.showOriginal) {
                    Task { await switchContentView() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
            .font(.caption.weight(.medium))
            .accessibilityElement(children: .combine)
        }
    }

    private func refreshLocalizedRecord() async {
        if refreshesRecordOnAppear {
            guard let refreshed = await appState.loadStudyRecordDetail(recordID: record.id) else {
                return
            }
            applyRefreshedRecord(refreshed)
        }

        guard detailRecord.translationPending else {
            return
        }
        for delay in [1, 2, 4] {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled,
                  let retried = await appState.loadStudyRecordDetail(recordID: record.id) else {
                return
            }
            applyRefreshedRecord(retried)
            if !retried.translationPending {
                return
            }
        }
    }

    private func applyRefreshedRecord(_ refreshed: StudyRecord) {
        detailRecord = refreshed
        originalAvailable = originalAvailable ||
            refreshed.hasTranslatedContent ||
            refreshed.localization?.question.originalAvailable == true
    }

    private func switchContentView() async {
        let target: LocalizedContentView = isShowingOriginal ? .localized : .original
        guard let loaded = await appState.loadStudyRecordDetail(recordID: latestRecord.id, view: target) else {
            return
        }
        detailRecord = loaded
        isShowingOriginal = target == .original
        originalAvailable = true
    }

    private var canSubmitAnswer: Bool {
        StudyAnswerPresentationPolicy.shouldShowEditor(for: latestRecord) &&
            !appState.isAnswerGradingInProgress(for: latestRecord) &&
            !draftAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canSkip(_ record: StudyRecord) -> Bool {
        onSkip != nil &&
            record.isPendingQuestion &&
            record.gradingRequestID == nil &&
            !appState.isAnswerGradingInProgress(for: record)
    }

    private func submittedAnswer(for record: StudyRecord) -> String? {
        let answer = (record.answer ?? draftAnswer).trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? nil : answer
    }

    @ViewBuilder
    private func hintView(for record: StudyRecord) -> some View {
        if let hint = record.question.expectedAnswerHint,
           !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    showsHint.toggle()
                } label: {
                    Label(showsHint ? appState.strings.hideHint : appState.strings.showHint, systemImage: "lightbulb")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)

                if showsHint {
                    MarkdownMessageText(markdown: hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(nil)
                }
            }
            .padding(.top, 4)
        }
    }

    private func submitAnswer(for record: StudyRecord) {
        guard canSubmitAnswer,
              answerSubmissionTask == nil else {
            return
        }

        #if os(iOS)
        isAnswerEditorFocused = false
        #endif

        let ownerID = UUID().uuidString
        answerGradingOwnerID = ownerID
        answerSubmissionTask = Task {
            await appState.gradeRecord(
                record,
                answer: draftAnswer,
                pollingOwnerID: ownerID
            )
            answerSubmissionTask = nil
            guard answerGradingOwnerID == ownerID else {
                return
            }
            answerGradingOwnerID = nil
        }
    }
}

private struct RecordDetailHeader: View {
    var record: StudyRecord
    var strings: AppStrings
    var language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.topic.isEmpty ? strings.studyFallback : record.topic)
                    .font(.headline)
                    .lineLimit(2)

                Spacer(minLength: 8)

                if record.isFollowUp && record.questionStatus == .skipped {
                    Text(strings.skippedFollowUp)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else if let score = record.displayScore {
                    Text("\(score)/100")
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                } else if record.isPendingQuestion {
                    Text(strings.ungraded)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 6) {
                if let difficulty = record.difficulty {
                    Text(difficulty.displayName(language: language))
                    Text("·")
                }
                Text((record.answeredAt ?? record.question.createdAt).formatted(date: .abbreviated, time: .shortened))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            HStack(spacing: 12) {
                Label("\(record.viewCount)", systemImage: "eye")
                Label("\(record.commentCount)", systemImage: "bubble.right")
                Label("\(record.likeCount)", systemImage: "heart")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.055))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private enum RecordChatBubbleRole {
    case question
    case answer
    case feedback
    case input

    var alignment: Alignment {
        switch self {
        case .answer, .input:
            .trailing
        case .question, .feedback:
            .leading
        }
    }

    var fill: Color {
        switch self {
        case .question:
            ConversationBubblePalette.incomingBackground
        case .answer:
            ConversationBubblePalette.answerBackground
        case .feedback:
            ConversationBubblePalette.incomingBackground
        case .input:
            Color.clear
        }
    }

    var border: Color {
        switch self {
        case .question, .feedback:
            ConversationBubblePalette.incomingBorder
        default:
            Color.clear
        }
    }
}

private struct RecordChatBubble<Content: View>: View {
    var role: RecordChatBubbleRole
    var fullWidth = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if role == .answer || role == .input {
                Spacer(minLength: 34)
            }

            if role == .input {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if role == .answer {
                CompactMessageLayout {
                    content()
                        .padding(.vertical, 11)
                        .padding(.horizontal, 12)
                        .background(role.fill)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            } else {
                content()
                    .padding(.vertical, 11)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(role.fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(role.border, lineWidth: 1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }

            if !fullWidth && (role == .question || role == .feedback) {
                Spacer(minLength: 34)
            }
        }
        .frame(maxWidth: .infinity, alignment: role.alignment)
    }
}

private struct RecordAnswerInput: View {
    @Environment(\.colorScheme) private var colorScheme
    var strings: AppStrings
    @Binding var draftAnswer: String
    var isGradingAnswer: Bool
    var canSubmitAnswer: Bool
    var onSubmit: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(strings.answerPlaceholder, text: $draftAnswer, axis: .vertical)
                .font(.body)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .frame(minHeight: 32)

            Button {
                onSubmit()
            } label: {
                ZStack {
                    Circle()
                        .fill(canSubmitAnswer ? colorScheme.contrastFill : Color.secondary.opacity(0.18))

                    if isGradingAnswer {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.secondary)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(canSubmitAnswer ? colorScheme.contrastInk : .secondary)
                    }
                }
                .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitAnswer)
            .accessibilityLabel(strings.gradeAnswer)
        }
        .padding(.vertical, 6)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .background(inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var inputBackground: Color {
        #if os(iOS)
        Color(.secondarySystemBackground)
        #elseif os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color.secondary.opacity(0.08)
        #endif
    }
}

private struct DetailSection: View {
    var title: String
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(breakableText)
                .textSelection(.enabled)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var breakableText: String {
        text.breakingLongTokens()
    }
}

private extension String {
    func breakingLongTokens(every limit: Int = 28) -> String {
        var result = ""
        var token = ""

        func appendToken() {
            guard !token.isEmpty else {
                return
            }

            for (index, character) in token.enumerated() {
                if index > 0 && index % limit == 0 {
                    result.append("\u{200B}")
                }
                result.append(character)
            }
            token = ""
        }

        for character in self {
            if character.isWhitespace {
                appendToken()
                result.append(character)
            } else {
                token.append(character)
            }
        }

        appendToken()
        return result
    }
}

struct StatisticsTotals: View {
    var answers: Int
    var topics: Int
    var days: Int?
    var strings: AppStrings

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StatisticMetric(title: strings.totalAnswersLabel, value: String(answers))
            StatisticMetric(title: strings.guestStudyDays, value: days.map(String.init) ?? "—")
            StatisticMetric(title: strings.guestTopicCount, value: String(topics))
        }
    }
}

private struct StatisticMetric: View {
    var title: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title.weight(.bold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct TopicStat: Identifiable {
    var topicKey: String
    var topic: String
    var topicAliases: [String]
    var count: Int
    var average: Int
    var best: Int
    var levelRange: TopicLevelRange
    var records: [StudyRecord]
    var latestDate: Date

    var id: String { topicKey }
    var scoredLevel: Int? { levelRange.sampleCount > 0 ? levelRange.level.level : nil }
    var scoredAverage: Int? { levelRange.sampleCount > 0 ? average : nil }
}

private extension TopicStat {
    init?(backend: BackendTopicStats) {
        let levelRange = TopicLevelRange.from(backend.levelRange)

        self.init(
            topicKey: backend.topicKey,
            topic: backend.topic,
            topicAliases: backend.topicAliases,
            count: backend.count,
            average: backend.average,
            best: backend.best,
            levelRange: levelRange,
            records: backend.records,
            latestDate: backend.latestAt
        )
    }
}

struct TopicLevelRange: Equatable {
    var level: Difficulty
    var average: Int
    var sampleCount: Int
    var centerLevel: Double
    var lowerBound: Double
    var upperBound: Double

    var startDifficulty: Difficulty {
        difficulty(at: lowerBound)
    }

    var endDifficulty: Difficulty {
        difficulty(at: min(upperBound, 0.999_999))
    }

    var compactRangeText: String {
        "\(startDifficulty.level)-\(endDifficulty.level)"
    }

    var width: Double {
        upperBound - lowerBound
    }

    static func assessmentRecords(from records: [StudyRecord]) -> [StudyRecord] {
        records.filter { $0.isQuestion && !$0.isFollowUp && !$0.isCustomQuestion && $0.gradingResult != nil }
    }

    static func calculate(records: [StudyRecord]) -> TopicLevelRange? {
        let scoredRecords = assessmentRecords(from: records).compactMap { record -> (difficulty: Difficulty, score: Int)? in
            guard let difficulty = record.difficulty, !record.isFollowUp, !record.isCustomQuestion,
                  let score = record.gradingResult?.score else {
                return nil
            }

            return (difficulty, min(max(score, 0), 100))
        }
        guard !scoredRecords.isEmpty else {
            return nil
        }

        let estimates = scoredRecords.map { estimatedLevel(difficulty: $0.difficulty, score: $0.score) }
        let centerLevel = estimates.reduce(0, +) / Double(estimates.count)
        let variance: Double
        if estimates.count > 1 {
            let sumOfSquares = estimates.reduce(0) { partialResult, estimate in
                partialResult + pow(estimate - centerLevel, 2)
            }
            variance = sumOfSquares / Double(estimates.count - 1)
        } else {
            variance = 0
        }

        let averageScore = Int((Double(scoredRecords.map(\.score).reduce(0, +)) / Double(scoredRecords.count)).rounded())
        let evidenceSpread = sqrt(variance)
        let sampleUncertainty = 0.9 / sqrt(Double(scoredRecords.count))
        let conflictUncertainty = evidenceSpread * 0.55
        let minimumHalfWidth = minimumHalfWidth(sampleCount: scoredRecords.count)
        let halfWidth = min(4.0, max(minimumHalfWidth, sampleUncertainty + conflictUncertainty))

        return make(
            centerLevel: centerLevel,
            average: averageScore,
            sampleCount: scoredRecords.count,
            halfWidth: halfWidth
        )
    }

    static func calculate(level: Difficulty, average: Int, sampleCount: Int) -> TopicLevelRange {
        let clampedAverage = min(max(average, 0), 100)
        let centerLevel = estimatedLevel(difficulty: level, score: clampedAverage)
        let halfWidth = max(minimumHalfWidth(sampleCount: sampleCount), 0.9 / sqrt(Double(max(sampleCount, 1))))

        return make(
            centerLevel: centerLevel,
            average: clampedAverage,
            sampleCount: sampleCount,
            halfWidth: halfWidth
        )
    }

    private static func make(
        centerLevel: Double,
        average: Int,
        sampleCount: Int,
        halfWidth: Double
    ) -> TopicLevelRange {
        let clampedCenter = min(max(centerLevel, 1), 10)
        let lowerLevel = max(1, clampedCenter - halfWidth)
        let upperLevel = min(10, clampedCenter + halfWidth)
        let lowerBound = progress(forLevelValue: lowerLevel)
        let upperBound = max(lowerBound + 0.025, progress(forLevelValue: upperLevel))

        return TopicLevelRange(
            level: Difficulty(level: Int(clampedCenter.rounded())),
            average: average,
            sampleCount: sampleCount,
            centerLevel: clampedCenter,
            lowerBound: lowerBound,
            upperBound: min(1, upperBound)
        )
    }

    private static func estimatedLevel(difficulty: Difficulty, score: Int) -> Double {
        let clampedScore = min(max(score, 0), 100)
        // Product rule: 50 points stays at the current level, 80 points moves to +1 level.
        let levelValue = Double(difficulty.level) + (Double(clampedScore) - 50) / 30
        return min(max(levelValue, 1), 10)
    }

    private static func minimumHalfWidth(sampleCount: Int) -> Double {
        switch sampleCount {
        case 8...:
            0.3
        case 4...:
            0.45
        default:
            0.65
        }
    }

    private static func progress(forLevelValue levelValue: Double) -> Double {
        min(max((levelValue - 0.5) / Double(Difficulty.allCases.count), 0), 1)
    }

    private func difficulty(at progress: Double) -> Difficulty {
        let clampedProgress = min(max(progress, 0), 0.999_999)
        let index = Int((clampedProgress * Double(Difficulty.allCases.count)).rounded(.down))
        return Difficulty.allCases[min(max(index, 0), Difficulty.allCases.count - 1)]
    }
}

private extension TopicLevelRange {
    static func from(_ backendRange: BackendTopicLevelRange) -> TopicLevelRange {
        let average = min(max(backendRange.average, 0), 100)
        let centerLevel = min(max(backendRange.centerLevel, 1), 10)
        let lowerBound = normalizeProgress(backendRange.lowerBound)
        let upperBound = normalizeProgress(backendRange.upperBound)

        return TopicLevelRange(
            level: Difficulty(level: backendRange.level),
            average: average,
            sampleCount: max(backendRange.sampleCount, 0),
            centerLevel: centerLevel,
            lowerBound: lowerBound,
            upperBound: max(lowerBound + 0.025, upperBound)
        )
    }

    private static func normalizeProgress(_ value: Double) -> Double {
        if value >= 0 && value <= 1 {
            return value
        }

        let progress = (value - 0.5) / Double(Difficulty.allCases.count)
        return min(max(progress, 0), 1)
    }
}

struct ActivityHeatmapYear {
    struct Week: Identifiable {
        var id: Date
        var days: [Date?]
        var monthStart: Int?
    }

    let weeks: [Week]

    init(year: Int, calendar: Calendar, now: Date = .now) {
        guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let last = calendar.date(from: DateComponents(year: year, month: 12, day: 31)),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: first)?.start else {
            weeks = []
            return
        }
        let end = min(last, calendar.startOfDay(for: now))
        var result: [Week] = []
        var weekStart = firstWeek
        while first <= end && weekStart <= end {
            var days: [Date?] = []
            var monthStart: Int?
            for offset in 0..<7 {
                let date = calendar.date(byAdding: .day, value: offset, to: weekStart)
                if let date, (first...end).contains(date) {
                    days.append(date)
                    if calendar.component(.day, from: date) == 1 {
                        monthStart = calendar.component(.month, from: date)
                    }
                } else {
                    days.append(nil)
                }
            }
            result.append(Week(id: weekStart, days: days, monthStart: monthStart))
            guard let next = calendar.date(byAdding: .day, value: 7, to: weekStart) else { break }
            weekStart = next
        }
        weeks = result
    }
}

private struct ActivityHeatmap: View {
    var activity: BackendStatsActivity
    var selectedYear: Int
    var strings: AppStrings
    @State private var selectedDate: Date?
    @ScaledMetric(relativeTo: .caption) private var cell: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var monthHeight: CGFloat = 19
    private let gap: CGFloat = 4
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = strings.language.locale
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    var body: some View {
        let cal = calendar
        let year = ActivityHeatmapYear(year: selectedYear, calendar: cal)
        let active = activity.days.filter { $0.answerCount > 0 && cal.component(.year, from: $0.date) == selectedYear }
        let records = Dictionary(active.map { (cal.startOfDay(for: $0.date), $0) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .trailing, spacing: gap) {
                        Color.clear.frame(height: monthHeight)
                        ForEach(0..<7, id: \.self) { row in
                            let symbol = cal.shortStandaloneWeekdaySymbols[(row + cal.firstWeekday - 1) % 7]
                            Text(symbol).font(.caption2).foregroundStyle(.secondary)
                                .fixedSize().frame(height: cell)
                                .opacity(row == 0 || row == 2 || row == 4 ? 1 : 0)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: gap) {
                            ForEach(year.weeks) { week in
                                VStack(spacing: gap) {
                                    Color.clear.frame(width: cell, height: monthHeight)
                                        .overlay(alignment: week.id == year.weeks.last?.id ? .trailing : .leading) {
                                            if let month = week.monthStart {
                                                Text(cal.shortStandaloneMonthSymbols[month - 1])
                                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                                    .fixedSize()
                                            }
                                        }
                                    ForEach(week.days.indices, id: \.self) { row in
                                        if let date = week.days[row] {
                                            let count = records[date]?.answerCount ?? 0
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(activityColor(for: count))
                                                .frame(width: cell, height: cell)
                                                .overlay {
                                                    if selectedDate == date {
                                                        RoundedRectangle(cornerRadius: 4)
                                                            .strokeBorder(.primary, lineWidth: 1.5).padding(-2)
                                                    }
                                                }
                                                .padding(gap / 2)
                                                .contentShape(Rectangle())
                                                .onTapGesture { selectedDate = date }
                                                .padding(-gap / 2)
                                        } else {
                                            Color.clear.frame(width: cell, height: cell)
                                        }
                                    }
                                }
                                .id(week.id)
                            }
                        }
                        .padding(2)
                    }
                    .scrollIndicators(.hidden)
                    .defaultScrollAnchor(.trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.learningActivity)
                .accessibilityValue(selectedDate.map { detail(for: $0, record: records[$0]) } ?? strings.yearSummary(days: records.count))
                .accessibilityAdjustableAction { direction in
                    let dates = records.keys.sorted()
                    switch direction {
                    case .increment:
                        selectedDate = dates.first { $0 > (selectedDate ?? .distantPast) } ?? dates.last
                    case .decrement:
                        selectedDate = dates.last { $0 < (selectedDate ?? .distantFuture) } ?? dates.first
                    @unknown default: break
                    }
                    if let selectedDate, let week = cal.dateInterval(of: .weekOfYear, for: selectedDate) {
                        proxy.scrollTo(week.start, anchor: .center)
                    }
                }
            }
            if let selectedDate {
                Text(detail(for: selectedDate, record: records[selectedDate]))
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func activityColor(for count: Int) -> Color {
        guard count > 0 else { return .primary.opacity(0.09) }
        let green = colorScheme == .dark
            ? Color(red: 0.32, green: 0.86, blue: 0.49)
            : Color(red: 0.07, green: 0.44, blue: 0.21)
        switch count {
        case 1: return green.opacity(0.40)
        case 2...3: return green.opacity(0.60)
        case 4...5: return green.opacity(0.80)
        default: return green
        }
    }

    private func detail(for date: Date, record: BackendStatsActivityDay?) -> String {
        let format = Date.FormatStyle(locale: strings.language.locale, calendar: calendar, timeZone: .gmt)
        var parts = [date.formatted(format.month().day()), strings.growthAnswerCount(record?.answerCount ?? 0)]
        if let level = record?.bestLevel {
            parts.append("\(strings.level) \(String(format: "%.1f", level))")
        }
        if let topic = record?.topics.first { parts.append(topic) }
        return parts.joined(separator: " · ")
    }
}

enum LegacyStudyGrowthProjection {
    static func make(
        rooms: [BackendStudyRoom],
        records: [StudyRecord],
        startAt: Date,
        endAt: Date
    ) -> BackendStudyGrowth? {
        guard !rooms.isEmpty else {
            return nil
        }

        let roomsByID = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        let childrenByParent = Dictionary(grouping: rooms.filter { $0.parentStudyId != nil }) {
            $0.parentStudyId ?? -1
        }
        let originalRecords = records.filter { $0.isQuestion && !$0.isFollowUp && !$0.isCustomQuestion }
        let filteredRecords = originalRecords.filter { record in
            let date = record.answeredAt ?? record.question.createdAt
            return date >= startAt && date < endAt
        }
        let recordsByStudy = Dictionary(grouping: filteredRecords.compactMap { record -> (Int, StudyRecord)? in
            guard let studyID = record.studyID else {
                return nil
            }
            return (studyID, record)
        }, by: \.0).mapValues { pairs in
            pairs.map(\.1)
        }
        var subtreeMemo: [Int: Set<Int>] = [:]

        func subtreeIDs(_ studyID: Int, visiting: Set<Int> = []) -> Set<Int> {
            if let cached = subtreeMemo[studyID] {
                return cached
            }
            guard !visiting.contains(studyID) else {
                return [studyID]
            }
            var result: Set<Int> = [studyID]
            for child in childrenByParent[studyID] ?? [] {
                result.formUnion(subtreeIDs(child.id, visiting: visiting.union([studyID])))
            }
            subtreeMemo[studyID] = result
            return result
        }

        func rootID(_ room: BackendStudyRoom) -> Int {
            var current = room
            var visited = Set<Int>()
            while let parentID = current.parentStudyId,
                  let parent = roomsByID[parentID],
                  visited.insert(current.id).inserted {
                current = parent
            }
            return current.id
        }

        func depth(_ room: BackendStudyRoom) -> Int {
            var current = room
            var value = 0
            var visited = Set<Int>()
            while let parentID = current.parentStudyId,
                  let parent = roomsByID[parentID],
                  visited.insert(current.id).inserted {
                current = parent
                value += 1
            }
            return value
        }

        func metrics(_ room: BackendStudyRoom) -> LegacyGrowthMetrics {
            let subtree = subtreeIDs(room.id)
            let recordsForSubtree: [StudyRecord] = subtree.flatMap { studyID in
                recordsByStudy[studyID] ?? []
            }
            let gradedRecords = recordsForSubtree.filter { record in
                record.gradingResult != nil && record.answeredAt != nil
            }
            let subtreeRecords = gradedRecords.sorted { lhs, rhs in
                let lhsDate = lhs.answeredAt ?? lhs.question.createdAt
                let rhsDate = rhs.answeredAt ?? rhs.question.createdAt
                return lhsDate < rhsDate
            }
            let measuredCount = subtree.reduce(into: 0) { count, studyID in
                if (recordsByStudy[studyID] ?? []).count >= 6 {
                    count += 1
                }
            }
            return LegacyGrowthMetrics(
                records: subtreeRecords,
                measuredTopicCount: measuredCount,
                totalTopicCount: subtree.count
            )
        }

        func average(_ values: [Double]) -> Double? {
            guard !values.isEmpty else {
                return nil
            }
            return values.reduce(0, +) / Double(values.count)
        }

        func profile(_ room: BackendStudyRoom) -> BackendStudyGrowthProfile {
            let subtree = subtreeIDs(room.id)
            let generated = originalRecords.filter {
                guard let studyID = $0.studyID, subtree.contains(studyID) else {
                    return false
                }
                return $0.question.createdAt >= startAt && $0.question.createdAt < endAt
            }
            let answered = originalRecords.filter {
                guard let studyID = $0.studyID,
                      subtree.contains(studyID),
                      $0.gradingResult != nil,
                      let answeredAt = $0.answeredAt else {
                    return false
                }
                return answeredAt >= startAt && answeredAt < endAt
            }
            let rootDepth = depth(room)
            let deepestTreeLevel = subtree
                .compactMap { roomsByID[$0] }
                .map(depth)
                .max()
                .map { $0 - rootDepth + 1 } ?? 1
            let deepestAnsweredLevel = answered
                .compactMap(\.studyID)
                .compactMap { roomsByID[$0] }
                .map(depth)
                .max()
                .map { $0 - rootDepth + 1 }

            return BackendStudyGrowthProfile(
                achievement: average(
                    answered.compactMap(\.gradingResult?.score).map(Double.init)
                ).map { $0 / 100 },
                challenge: average(
                    answered.compactMap { $0.difficulty.map { Double($0.level) } }
                ).map { $0 / 10 },
                completion: generated.isEmpty
                    ? nil
                    : Double(generated.filter { $0.gradingResult != nil && $0.answeredAt != nil }.count)
                        / Double(generated.count),
                breadth: answered.isEmpty
                    ? nil
                    : Double(Set(answered.compactMap(\.studyID)).count) / Double(max(subtree.count, 1)),
                depth: deepestAnsweredLevel.map { Double($0) / Double(max(deepestTreeLevel, 1)) }
            )
        }

        let nodeResponses = rooms.map { room -> BackendStudyGrowthNode in
            let value = metrics(room)
            return BackendStudyGrowthNode(
                studyId: room.id,
                parentStudyId: room.parentStudyId.flatMap { roomsByID[$0]?.id },
                rootStudyId: rootID(room),
                topic: room.topic,
                sortOrder: room.sortOrder,
                depth: depth(room),
                childCount: childrenByParent[room.id]?.count ?? 0,
                activeForQuestions: room.activeForQuestions,
                currentLevel: value.currentLevel,
                previousLevel: value.previousLevel,
                growth: value.growth,
                answerCount: value.records.count,
                measuredTopicCount: value.measuredTopicCount,
                totalTopicCount: value.totalTopicCount,
                latestAt: value.records.last.map { $0.answeredAt ?? $0.question.createdAt },
                trend: value.trend
            )
        }
        let nodesByID = Dictionary(uniqueKeysWithValues: nodeResponses.map { ($0.studyId, $0) })
        let rootResponses = rooms
            .filter { $0.parentStudyId == nil || roomsByID[$0.parentStudyId ?? -1] == nil }
            .sorted {
                if $0.sortOrder != $1.sortOrder {
                    return $0.sortOrder < $1.sortOrder
                }
                return $0.id < $1.id
            }
            .compactMap { room -> BackendStudyGrowthRoot? in
                guard let node = nodesByID[room.id] else {
                    return nil
                }
                return BackendStudyGrowthRoot(
                    studyId: node.studyId,
                    topic: node.topic,
                    activeForQuestions: node.activeForQuestions,
                    currentLevel: node.currentLevel,
                    previousLevel: node.previousLevel,
                    growth: node.growth,
                    answerCount: node.answerCount,
                    measuredTopicCount: node.measuredTopicCount,
                    totalTopicCount: node.totalTopicCount,
                    trend: node.trend,
                    profile: profile(room)
                )
            }
        return BackendStudyGrowth(
            roots: rootResponses,
            nodes: nodeResponses,
            startAt: startAt,
            endAt: endAt,
            generatedAt: Date()
        )
    }

    private struct LegacyGrowthMetrics {
        var records: [StudyRecord]
        var measuredTopicCount: Int
        var totalTopicCount: Int

        var currentLevel: Double? {
            averageLevel(Array(records.suffix(min(records.count, 5))))
        }

        var previousLevel: Double? {
            guard let currentLevel, let growth else {
                return nil
            }
            return currentLevel - growth
        }

        var growth: Double? {
            guard records.count >= 6 else {
                return nil
            }
            let windowSize = min(5, records.count / 2)
            let previous = Array(records.dropLast(windowSize).suffix(windowSize))
            let recent = Array(records.suffix(windowSize))
            guard let previousLevel = averageLevel(previous),
                  let recentLevel = averageLevel(recent) else {
                return nil
            }
            return recentLevel - previousLevel
        }

        var trend: [Double] {
            guard !records.isEmpty else {
                return []
            }
            let chunkSize = max(1, Int(ceil(Double(records.count) / 6)))
            return stride(from: 0, to: records.count, by: chunkSize).compactMap { start in
                let end = min(start + chunkSize, records.count)
                return averageLevel(Array(records[start..<end]))
            }
        }

        private func averageLevel(_ values: [StudyRecord]) -> Double? {
            guard !values.isEmpty else {
                return nil
            }
            return values.map { record in
                let score = min(max(record.gradingResult?.score ?? 0, 0), 100)
                return min(
                    max(
                        Double(record.difficulty?.level ?? 5) + (Double(score) - 50) / 30,
                        1
                    ),
                    10
                )
            }.reduce(0, +) / Double(values.count)
        }
    }
}

private struct TopicBrowserSection: View {
    var stats: [TopicStat]
    var bounds: (startAt: Date?, endAt: Date?)
    var currentPage: Int
    var pageCount: Int
    var strings: AppStrings
    var onPreviousPage: () -> Void
    var onNextPage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if stats.isEmpty {
                ContentUnavailableView(
                    strings.noMatchingTopics,
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text(strings.noMatchingTopicsDescription)
                )
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                VStack(spacing: 0) {
                    let showsScores = stats.contains { $0.scoredAverage != nil }
                    StatsTopicTableHeader(strings: strings, showsScores: showsScores)
                    ForEach(stats) { stat in
                        NavigationLink {
                            ScrollView {
                                SelectedTopicSection(stat: stat, records: stat.records.filter { record in
                                    let date = record.answeredAt ?? record.question.createdAt
                                    return date >= (bounds.startAt ?? .distantPast) && date < (bounds.endAt ?? .distantFuture)
                                }, strings: strings)
                                    .padding()
                            }
                            .navigationTitle(stat.topic)
                        } label: {
                            StatsTopicSummaryRow(topic: stat.topic, count: stat.count, level: stat.scoredLevel,
                                                 average: stat.scoredAverage, showsScores: showsScores, strings: strings)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }

            if pageCount > 1 {
                HStack(spacing: 10) {
                    Spacer()

                    Button(action: onPreviousPage) {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .disabled(currentPage == 0)
                    .help(strings.previousPage)

                    Text("\(currentPage + 1)/\(pageCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Button(action: onNextPage) {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                    .disabled(currentPage >= pageCount - 1)
                    .help(strings.nextPage)
                }
                .padding(.top, 2)
                .padding(.trailing, 4)
            }
        }
    }
}

private struct TopicStatColumns: View {
    var topic: String
    var answers: String
    var level: String?
    var average: String?
    var showsScores: Bool
    var showsChevron: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(topic).frame(maxWidth: .infinity, alignment: .leading)
            Text(answers).frame(width: 48, alignment: .trailing)
            if showsScores {
                Text(level ?? "").frame(width: 40, alignment: .trailing)
                Text(average ?? "").frame(width: 65, alignment: .trailing)
            }
            if showsChevron {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .monospacedDigit()
    }
}

struct StatsTopicTableHeader: View {
    let strings: AppStrings
    var showsScores = true
    var showsChevron = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !typeSize.isAccessibilitySize {
            HStack(spacing: 8) {
                TopicStatColumns(topic: strings.topic, answers: strings.statsAnswerCount,
                                 level: strings.level, average: strings.statsAverageScore,
                                 showsScores: showsScores, showsChevron: false)
                if showsChevron { Image(systemName: "chevron.right").font(.caption2).hidden() }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.bottom, 6)
            .accessibilityHidden(true)
        }
    }
}

struct StatsTopicSummaryRow: View {
    var topic: String
    var count: Int
    var level: Int?
    var average: Int?
    var showsScores = true
    var showsChevron = true
    var strings: AppStrings
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let levelText = level.map(String.init)
        let scoreText = average.map(String.init)
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(topic).font(.headline)
                    LabeledContent(strings.statsAnswerCount, value: String(count))
                    if let levelText, let scoreText {
                        LabeledContent(strings.level, value: levelText)
                        LabeledContent(strings.statsAverageScore, value: scoreText)
                    }
                }
            } else {
                TopicStatColumns(topic: topic, answers: String(count), level: levelText,
                                 average: scoreText, showsScores: showsScores, showsChevron: showsChevron)
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(topic)
        .accessibilityValue([
            strings.growthAnswerCount(count),
            levelText.map { "\(strings.level) \($0)" },
            scoreText.map { "\(strings.statsAverageScore) \($0)" }
        ].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct SelectedTopicSection: View {
    var stat: TopicStat
    var records: [StudyRecord]
    var strings: AppStrings

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                StatisticMetric(title: strings.statsAnswerCount, value: String(stat.count))
                if let level = stat.scoredLevel, let average = stat.scoredAverage {
                    StatisticMetric(title: strings.level, value: String(level))
                    StatisticMetric(title: strings.statsAverageScore, value: String(average))
                }
            }
            let scored = records.filter { !$0.isFollowUp && !$0.isCustomQuestion && $0.gradingResult != nil }
            if scored.count > 1 {
                Text(strings.topicTrend).font(.headline)
                TopicLevelTrendChart(records: scored, strings: strings)
                    .frame(height: 150)
            }

            if stat.topicAliases.count > 1 {
                Text(strings.groupedTopics(stat.topicAliases.joined(separator: ", ")))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !records.isEmpty {
                Text(strings.recentLearningRecords).font(.headline)
                ForEach(records.sorted { ($0.answeredAt ?? $0.question.createdAt) > ($1.answeredAt ?? $1.question.createdAt) }) { record in
                    NavigationLink {
                        StudyRecordDetailView(record: record)
                            .padding(.horizontal, 16)
                            .navigationTitle(strings.recordDetail)
                    } label: {
                        HistoryRow(record: record, strings: strings)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct TopicLevelTrendChart: View {
    var records: [StudyRecord]
    var strings: AppStrings

    private var points: [LevelTrendPoint] {
        var accumulated: [StudyRecord] = []
        return TopicLevelRange.assessmentRecords(from: records)
            .sorted { Self.statsDate(for: $0) < Self.statsDate(for: $1) }
            .compactMap { record in
                accumulated.append(record)
                guard let range = TopicLevelRange.calculate(records: accumulated) else {
                    return nil
                }

                return LevelTrendPoint(
                    date: Self.statsDate(for: record),
                    progress: (range.lowerBound + range.upperBound) / 2
                )
            }
    }

    var body: some View {
        GeometryReader { proxy in
            let chartPoints = chartPoints(in: proxy.size)
            let axisWidth: CGFloat = 28

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.1), lineWidth: 1)
                    }

                Path { path in
                    guard let first = chartPoints.first else {
                        return
                    }

                    path.move(to: first)
                    for point in chartPoints.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(Color.primary.opacity(0.78), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(Array(chartPoints.enumerated()), id: \.offset) { _, point in
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 5, height: 5)
                        .position(point)
                }

                VStack {
                    HStack {
                        Text("10")
                            .frame(width: axisWidth, alignment: .leading)
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Text("1")
                            .frame(width: axisWidth, alignment: .leading)
                        Spacer()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(8)

                VStack {
                    Spacer()

                    HStack {
                        if let firstPoint = points.first {
                            Text(firstPoint.date, formatter: Self.axisDateFormatter)
                        }

                        Spacer()

                        if points.count > 1,
                           let latestPoint = points.last {
                            Text(latestPoint.date, formatter: Self.axisDateFormatter)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, axisWidth + 12)
                    .padding(.trailing, 8)
                    .padding(.bottom, 6)
                }
            }
        }
        .accessibilityLabel(strings.topicTrend)
    }

    private func chartPoints(in size: CGSize) -> [CGPoint] {
        guard !points.isEmpty else {
            return []
        }

        let leadingPadding: CGFloat = 42
        let trailingPadding: CGFloat = 14
        let topPadding: CGFloat = 18
        let bottomPadding: CGFloat = 34
        let width = max(size.width - leadingPadding - trailingPadding, 1)
        let height = max(size.height - topPadding - bottomPadding, 1)
        let denominator = max(points.count - 1, 1)

        return points.enumerated().map { index, point in
            let x = leadingPadding + width * CGFloat(index) / CGFloat(denominator)
            let y = topPadding + height * (1 - CGFloat(min(max(point.progress, 0), 1)))
            return CGPoint(x: x, y: y)
        }
    }

    private static let axisDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    private static func statsDate(for record: StudyRecord) -> Date {
        record.answeredAt ?? record.question.createdAt
    }
}

private struct LevelTrendPoint {
    var date: Date
    var progress: Double
}

private struct ScoreDistributionSection: View {
    var records: [StudyRecord]
    var strings: AppStrings

    private var assessedRecords: [StudyRecord] { TopicLevelRange.assessmentRecords(from: records) }

    private var buckets: [ScoreBucket] {
        [
            ScoreBucket(title: strings.excellentScores, count: count(in: 90...100)),
            ScoreBucket(title: strings.goodScores, count: count(in: 70...89)),
            ScoreBucket(title: strings.partialScores, count: count(in: 40...69)),
            ScoreBucket(title: strings.lowScores, count: count(in: 0...39))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.scoreDistribution)
                .font(.subheadline)
                .fontWeight(.semibold)

            VStack(spacing: 7) {
                ForEach(buckets) { bucket in
                    HStack(spacing: 8) {
                        Text(bucket.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 54, alignment: .leading)

                        ProgressView(value: Double(bucket.count), total: Double(max(assessedRecords.count, 1)))
                            .tint(Color.secondary.opacity(0.65))

                        Text("\(bucket.count)")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .frame(width: 24, alignment: .trailing)
                    }
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.045))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.1), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func count(in range: ClosedRange<Int>) -> Int {
        assessedRecords.filter { record in
            guard let score = record.gradingResult?.score else {
                return false
            }

            return range.contains(score)
        }.count
    }
}

private struct ScoreBucket: Identifiable {
    var title: String
    var count: Int

    var id: String { title }
}

private struct ScoreRecordRow: View {
    var index: Int
    var record: StudyRecord
    var strings: AppStrings

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(Self.statsDate(for: record), formatter: Self.dateFormatter)
                    Text("·")
                    Text(record.topic.isEmpty ? strings.studyFallback : record.topic)
                    if let difficulty = record.difficulty {
                        Text("·")
                        Text(difficulty.displayName(language: strings.language))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Text(MarkdownContent.previewText(record.question.question))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if !record.isCustomQuestion, let score = record.displayScore {
                Text("\(score)")
                    .font(.headline)
            }
        }
        .contentShape(Rectangle())
        .padding(9)
        .background(Color.secondary.opacity(0.04))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.1), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private static func statsDate(for record: StudyRecord) -> Date {
        record.answeredAt ?? record.question.createdAt
    }

}

private struct ScoreLineChart: View {
    var records: [StudyRecord]

    private var assessedRecords: [StudyRecord] { TopicLevelRange.assessmentRecords(from: records) }

    private var scores: [Int] {
        assessedRecords.compactMap { $0.gradingResult?.score }
    }

    var body: some View {
        GeometryReader { proxy in
            let points = chartPoints(in: proxy.size)
            let axisWidth: CGFloat = 28

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.1), lineWidth: 1)
                    }

                Path { path in
                    guard let first = points.first else {
                        return
                    }

                    path.move(to: first)
                    for point in points.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(Color.secondary.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 5, height: 5)
                        .position(point)
                }

                VStack {
                    HStack {
                        Text("100")
                            .frame(width: axisWidth, alignment: .leading)
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Text("0")
                            .frame(width: axisWidth, alignment: .leading)
                        Spacer()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(8)

                VStack {
                    Spacer()

                    HStack {
                        if let firstRecord = assessedRecords.first {
                            let first = Self.statsDate(for: firstRecord)
                            Text(first, formatter: Self.axisDateFormatter)
                        }

                        Spacer()

                        if assessedRecords.count > 1,
                           let latestRecord = assessedRecords.last {
                            let latest = Self.statsDate(for: latestRecord)
                            Text(latest, formatter: Self.axisDateFormatter)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, axisWidth + 12)
                    .padding(.trailing, 8)
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func chartPoints(in size: CGSize) -> [CGPoint] {
        guard !scores.isEmpty else {
            return []
        }

        let leadingPadding: CGFloat = 42
        let trailingPadding: CGFloat = 14
        let topPadding: CGFloat = 18
        let bottomPadding: CGFloat = 34
        let width = max(size.width - leadingPadding - trailingPadding, 1)
        let height = max(size.height - topPadding - bottomPadding, 1)
        let denominator = max(scores.count - 1, 1)

        return scores.enumerated().map { index, score in
            let x = leadingPadding + width * CGFloat(index) / CGFloat(denominator)
            let y = topPadding + height * (1 - CGFloat(min(max(score, 0), 100)) / 100)
            return CGPoint(x: x, y: y)
        }
    }

    private static let axisDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    private static func statsDate(for record: StudyRecord) -> Date {
        record.answeredAt ?? record.question.createdAt
    }
}
