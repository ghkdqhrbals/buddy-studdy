import SwiftUI
#if os(iOS)
import MarkdownUI
#endif

/// Server-owned relative wording, with a date-only fallback for legacy or
/// differently localized records. No client clock computes relative labels.
struct StudyTimeDisplayText: View {
    var timeDisplay: StudyTimeDisplay?
    var timestamp: Date
    var language: AppLanguage?

    var body: some View {
        if let text = timeDisplay?.matchingText(timestamp: timestamp, language: language) {
            Text(verbatim: text)
        } else {
            Text(timestamp, format: Date.FormatStyle(date: .numeric, time: .omitted)
                .locale(language?.locale ?? .autoupdatingCurrent))
        }
    }
}

struct CommunityQuestionTopMeta: View {
    var question: CommunityQuestion
    var language: AppLanguage? = nil

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: question.recordType.symbolName)
                .accessibilityHidden(true)
            Text(question.topic.isEmpty ? "Swift" : question.topic)
                .lineLimit(1)
                .truncationMode(.tail)

            if let author = question.author, !author.displayName.isEmpty {
                HStack(spacing: 4) {
                    #if os(iOS)
                    HomeProfileAvatar(
                        symbolName: author.avatarSymbolName,
                        displayName: author.displayName,
                        colorSeed: author.avatarColorSeed,
                        size: 20
                    )
                    #else
                    Circle()
                        .fill(Color.secondary.opacity(0.35))
                        .frame(width: 20, height: 20)
                    #endif

                    Text(author.displayName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.caption.weight(.semibold))
                .accessibilityElement(children: .combine)
            }

            StudyTimeDisplayText(
                timeDisplay: question.timeDisplay,
                timestamp: question.answeredAt ?? question.createdAt,
                language: language
            )
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

struct CommunityQuestionStatsMeta: View {
    var question: CommunityQuestion
    var strings: AppStrings

    var body: some View {
        let badge = resultLabel.map { label in
            Text(label.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.1), in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label.accessibilityLabel)
        }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if let badge {
                    badge.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                }
                engagementMetrics
            }

            VStack(alignment: .leading, spacing: 9) {
                badge?.fixedSize(horizontal: false, vertical: true)
                engagementMetrics
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var resultLabel: (text: String, accessibilityLabel: String)? {
        #if os(iOS)
        if question.isCustomQuestion {
            let label = strings.communityUserGeneratedQuestion
            return (label, label)
        }
        #endif
        guard let result = CommunityQuestionResultPresentation(question: question) else { return nil }
        return (
            strings.communityQuestionResult(score: result.score, difficulty: result.difficulty),
            "\(strings.answerScore) \(result.score), \(strings.questionDifficulty) \(result.difficulty)"
        )
    }

    private var engagementMetrics: some View {
        HStack(spacing: 9) {
            metric(systemImage: question.isLikedByMe ? "heart.fill" : "heart", value: question.likeCount)
                .foregroundStyle(question.isLikedByMe ? .red : .secondary)
                .transaction { transaction in
                    transaction.animation = nil
                }
            metric(systemImage: "bubble.right", value: question.commentCount)
            metric(systemImage: "eye", value: question.viewCount)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func metric(systemImage: String, value: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
            Text(Self.abbreviatedCount(value))
                .monospacedDigit()
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private static func abbreviatedCount(_ value: Int) -> String {
        let absoluteValue = abs(value)

        if absoluteValue >= 999_500 {
            return compact(value, divisor: 1_000_000, suffix: "M")
        }

        if absoluteValue >= 1_000 {
            return compact(value, divisor: 1_000, suffix: "k")
        }

        return "\(value)"
    }

    private static func compact(_ value: Int, divisor: Int, suffix: String) -> String {
        let scaled = Double(value) / Double(divisor)
        let rounded = (scaled * 10).rounded() / 10

        if rounded.rounded() == rounded {
            return "\(Int(rounded))\(suffix)"
        }

        return String(format: "%.1f%@", rounded, suffix)
    }
}

struct CommunityQuestionDifficultyScale: View {
    var difficulty: Int
    var dotSize: CGFloat = 6
    var spacing: CGFloat = 4

    private var clampedDifficulty: Int {
        min(max(difficulty, 1), 10)
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(1...10, id: \.self) { level in
                Circle()
                    .fill(
                        level == clampedDifficulty
                            ? Color.primary
                            : Color.secondary.opacity(0.22)
                    )
                    .frame(width: dotSize, height: dotSize)
            }
        }
        .accessibilityHidden(true)
    }
}

struct CommunityQuestionResultPresentation: Equatable {
    let score: Int
    let difficulty: Int

    init?(question: CommunityQuestion) {
        guard !question.isCustomQuestion,
              question.questionFormat != .multipleChoice || question.multipleChoice?.hasAnswered == true,
              let score = question.displayScore else { return nil }
        self.init(score: score, difficulty: question.difficultyLevel)
    }

    init(score: Int, difficulty: Int) {
        self.score = min(max(score, 0), 100)
        self.difficulty = min(max(difficulty, 1), 10)
    }
}

struct CommunityQuestionActionPolicy: Equatable {
    let canManage: Bool
    let canReport: Bool
    let canBlock: Bool

    var hasActions: Bool { canManage || canReport || canBlock }

    init(isSignedIn: Bool, isOwner: Bool?) {
        canManage = isSignedIn && isOwner == true
        canReport = isSignedIn && isOwner == false
        canBlock = isSignedIn && isOwner == false
    }

    init(isSignedIn: Bool, isOwnedByMe: Bool?, authorID: Int?, viewerIDs: Set<Int>) {
        let knownViewerIDs = viewerIDs.filter { $0 > 0 }
        let legacyOwnership: Bool?
        if knownViewerIDs.count == 1, let authorID, authorID > 0 {
            legacyOwnership = knownViewerIDs.contains(authorID)
        } else {
            legacyOwnership = nil
        }
        // Authenticated server ownership is available before /profile finishes.
        // A missing legacy identity is unknown, never evidence of another author.
        self.init(isSignedIn: isSignedIn, isOwner: isOwnedByMe ?? legacyOwnership)
    }
}

/// Wrap code within the quiz column so even a long snippet stays readable inside a tappable row.
struct QuizMarkdownText: View {
    let markdown: String

    var body: some View {
        MarkdownMessageText(markdown: markdown)
            #if os(iOS)
            .markdownInlineImageProvider(.asset)
            .markdownBlockStyle(\.codeBlock) { code in
                code.label
                    .markdownTextStyle { FontFamilyVariant(.monospaced) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            #endif
            .multilineTextAlignment(.leading)
    }
}

extension EnvironmentValues {
    @Entry var quizAnswerKeyTint: Color? = nil
}

/// Shared by owned study questions and public feed cards; results appear only after an accepted answer.
struct MultipleChoiceOptionsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.quizAnswerKeyTint) private var quizAnswerKeyTint
    @ScaledMetric(relativeTo: .body) private var reviewFontSize: CGFloat = 16
    @State private var draftOptionID: String?
    @State var showsAnswer = false
    var choice: MultipleChoiceQuestion
    var strings: AppStrings
    var gradingExplanation: String? = nil
    var isPending = false
    var intent: String? = nil
    var errorMessage: String? = nil
    var savedDraftID: String? = nil
    var onDraftChange: ((String) -> Void)? = nil
    var onSubmit: (String) -> Void

    private var selectedID: String? { choice.selectedOptionId ?? intent ?? draftOptionID ?? savedDraftID }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if choice.hasValidOptions {
                ForEach(choice.options) { option in
                    Group {
                        if choice.hasAnswered || isPending || intent != nil {
                            optionLabel(option)
                                .accessibilityElement(children: .ignore)
                                .accessibilityIdentifier("quiz-readonly-option-\(option.id)")
                        } else {
                            Button {
                                draftOptionID = option.id
                                onDraftChange?(option.id)
                            } label: {
                                optionLabel(option)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .accessibilityLabel(accessibilityLabel(for: option))
                    .accessibilityAddTraits(selectedID == option.id ? .isSelected : [])
                }
                if choice.hasAnswered {
                    if let selected = choice.submittedOption {
                        answerDisclosure(for: selected)
                    } else {
                        Text(strings.choiceUnavailable).font(.caption).foregroundStyle(.secondary)
                    }
                } else if !isPending {
                    if let message = errorMessage ?? (intent == nil ? nil : strings.choiceSubmissionFailed) {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    let canSubmit = choice.options.contains { $0.id == selectedID }
                    Button {
                        if canSubmit, let selectedID { onSubmit(selectedID) }
                    } label: {
                        Text(intent == nil ? strings.submitChoice : strings.retry)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(canSubmit ? colorScheme.contrastInk : Color.secondary)
                            .background(canSubmit ? colorScheme.contrastFill : Color.secondary.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                }
            } else {
                Text(strings.choiceUnavailable).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func answerDisclosure(for selected: MultipleChoiceOption) -> some View {
        let correct = choice.options.first { $0.id == choice.correctOptionId }
        let explanation = [choice.explanation, gradingExplanation]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if correct != nil || explanation != nil {
                Button {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { showsAnswer.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text(strings.correctAnswer)
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: showsAnswer ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsAnswer ? strings.answerExpanded : strings.answerCollapsed)
            }
            if let total = choice.totalParticipants {
                Text(strings.quizParticipants(total))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if showsAnswer {
            VStack(alignment: .leading, spacing: 12) {
                if let correct {
                    let tint = quizAnswerKeyTint ?? (colorScheme == .dark ? Color.green : Color(red: 0.06, green: 0.43, blue: 0.20))
                    if correct.id == selected.id {
                        Text(strings.selectedAnswerIsCorrect)
                            .font(.body.weight(.medium))
                            .foregroundStyle(tint)
                    } else {
                        QuizMarkdownText(markdown: correct.text)
                            #if os(iOS)
                            .markdownTextStyle {
                                ForegroundColor(tint)
                                FontSize(reviewFontSize)
                            }
                            #endif
                            .foregroundStyle(tint)
                            .tint(tint)
                    }
                }
                if let explanation {
                    VStack(alignment: .leading, spacing: 4) {
                        if correct != nil {
                            Text(strings.explanation)
                                .font(.subheadline.weight(.semibold))
                        }
                        QuizMarkdownText(markdown: explanation)
                            #if os(iOS)
                            .markdownTextStyle {
                                ForegroundColor(.primary)
                                FontSize(reviewFontSize)
                            }
                            #endif
                            .foregroundStyle(.primary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func optionLabel(_ option: MultipleChoiceOption) -> some View {
        let selected = selectedID == option.id
        let ink: Color = selected ? colorScheme.contrastInk : .primary
        let fill = selected ? colorScheme.contrastFill : Color(white: colorScheme == .dark ? 0.24 : 0.88)

        return HStack(alignment: .center, spacing: 9) {
            QuizMarkdownText(markdown: option.text)
                .allowsHitTesting(false)
                #if os(iOS)
                .markdownTextStyle {
                    ForegroundColor(ink)
                    FontSize(15)
                }
                #endif
            if choice.hasAnswered, let percentage = option.percentage, let count = option.count {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(percentage.rounded()))%")
                        .font(.subheadline.weight(.semibold))
                    Text(strings.quizOptionCount(count))
                        .font(.caption2)
                }
                .monospacedDigit()
            } else if isPending && selected {
                ProgressView().controlSize(.small)
            }
        }
        .foregroundStyle(ink)
        .tint(ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private func accessibilityLabel(for option: MultipleChoiceOption) -> String {
        var label = MarkdownContent.plainText(option.text)
        if choice.hasAnswered, let count = option.count, let percentage = option.percentage {
            label += ", \(Int(percentage.rounded()))%, " + strings.quizOptionCount(count)
        }
        return label
    }
}
