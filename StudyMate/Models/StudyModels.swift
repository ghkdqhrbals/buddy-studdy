import Foundation

enum MarkdownContent {
    private static let parsingOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .full,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    static func attributedString(_ source: String) -> AttributedString {
        var value = (try? AttributedString(markdown: source, options: parsingOptions))
            ?? AttributedString(source)
        let blockedLinkRanges: [Range<AttributedString.Index>] = value.runs.compactMap { run in
            guard let link = run.link,
                  !allowedLinkSchemes.contains(link.scheme?.lowercased() ?? "") else {
                return nil
            }
            return run.range
        }

        for range in blockedLinkRanges {
            value[range].link = nil
        }
        return value
    }

    /// Keep inline formatting in compact navigation rows while the row owns the tap.
    static func previewText(_ source: String) -> AttributedString {
        var value = attributedString(source)
        value.link = nil
        return value
    }

    static func plainText(_ source: String) -> String {
        String(attributedString(source).characters)
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let allowedLinkSchemes = Set(["http", "https"])
}

struct StudyTreeNodeOffset: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
}

struct StudyTreeViewportState: Codable, Equatable {
    var zoomScale: CGFloat
    var contentOffsetX: CGFloat
    var contentOffsetY: CGFloat
    var canvasAlignmentX: CGFloat?
    var canvasAlignmentY: CGFloat?

    init(
        zoomScale: CGFloat,
        contentOffsetX: CGFloat,
        contentOffsetY: CGFloat,
        canvasAlignmentX: CGFloat? = nil,
        canvasAlignmentY: CGFloat? = nil
    ) {
        self.zoomScale = zoomScale
        self.contentOffsetX = contentOffsetX
        self.contentOffsetY = contentOffsetY
        self.canvasAlignmentX = canvasAlignmentX
        self.canvasAlignmentY = canvasAlignmentY
    }

    static let `default` = StudyTreeViewportState(
        zoomScale: 1,
        contentOffsetX: 0,
        contentOffsetY: 0
    )
}

struct StudyTreeCanvasLayout: Equatable {
    var size: CGSize
    var translation: CGSize
}

struct StudyTreeCanvasTranslationCompensation: Equatable {
    var viewportOffset: CGPoint
    var alignmentInset: CGSize
}

struct StudyTreeDirectionalEdgeGeometry: Equatable {
    var start: CGPoint
    var end: CGPoint
    var arrowLeft: CGPoint
    var arrowRight: CGPoint
}

enum StudyTreeNodeStylePolicy {
    static func levelFillFraction(_ difficultyLevel: Int) -> CGFloat {
        CGFloat(min(max(difficultyLevel, 1), 10)) / 10
    }

    static func levelText(_ difficultyLevel: Int) -> String {
        "\(min(max(difficultyLevel, 1), 10))/10"
    }
}

enum StudyOutlinePolicy {
    static let childPreviewLimit = 5

    static func visibleCount(totalTopicCount: Int) -> Int {
        min(max(totalTopicCount, 0), childPreviewLimit)
    }

    static func remainingCount(totalTopicCount: Int) -> Int {
        max(0, totalTopicCount - childPreviewLimit)
    }

    static func ancestorPath(
        rootID: Int,
        targetID: Int,
        parentByID: [Int: Int]
    ) -> [Int] {
        guard targetID != rootID else {
            return [rootID]
        }

        var reversedPath = [targetID]
        var visited = Set<Int>([targetID])
        var currentID = targetID

        while let parentID = parentByID[currentID],
              visited.insert(parentID).inserted {
            reversedPath.append(parentID)
            if parentID == rootID {
                return reversedPath.reversed()
            }
            currentID = parentID
        }

        return [rootID]
    }
}

enum StudyTreeEdgePolicy {
    static func directionalGeometry(
        parent: CGPoint,
        child: CGPoint,
        nodeRadius: CGFloat,
        arrowLength: CGFloat = 10,
        arrowHalfWidth: CGFloat = 5
    ) -> StudyTreeDirectionalEdgeGeometry? {
        let deltaX = child.x - parent.x
        let deltaY = child.y - parent.y
        let distance = hypot(deltaX, deltaY)
        guard distance.isFinite, distance > 0.5 else {
            return nil
        }

        let unitX = deltaX / distance
        let unitY = deltaY / distance
        let safeArrowLength = max(0, arrowLength)
        let safeArrowHalfWidth = max(0, arrowHalfWidth)
        let effectiveRadius = min(
            max(0, nodeRadius),
            max(0, (distance - safeArrowLength) / 2)
        )
        let start = CGPoint(
            x: parent.x + unitX * effectiveRadius,
            y: parent.y + unitY * effectiveRadius
        )
        let end = CGPoint(
            x: child.x - unitX * effectiveRadius,
            y: child.y - unitY * effectiveRadius
        )
        let arrowBase = CGPoint(
            x: end.x - unitX * safeArrowLength,
            y: end.y - unitY * safeArrowLength
        )
        let perpendicularX = -unitY * safeArrowHalfWidth
        let perpendicularY = unitX * safeArrowHalfWidth

        return StudyTreeDirectionalEdgeGeometry(
            start: start,
            end: end,
            arrowLeft: CGPoint(
                x: arrowBase.x + perpendicularX,
                y: arrowBase.y + perpendicularY
            ),
            arrowRight: CGPoint(
                x: arrowBase.x - perpendicularX,
                y: arrowBase.y - perpendicularY
            )
        )
    }
}

enum StudyTreeDeletionPolicy {
    static func subtreeIDs(
        rootIDs: Set<Int>,
        parentByRoomID: [Int: Int]
    ) -> Set<Int> {
        guard !rootIDs.isEmpty else {
            return []
        }
        let childrenByParent = Dictionary(grouping: parentByRoomID, by: \.value)
            .mapValues { entries in entries.map(\.key) }
        var result = rootIDs
        var pending = Array(rootIDs)
        while let parentID = pending.popLast() {
            for childID in childrenByParent[parentID, default: []]
            where result.insert(childID).inserted {
                pending.append(childID)
            }
        }
        return result
    }

    static func childFirstDeletionOrder(
        studyIDs: Set<Int>,
        parentByRoomID: [Int: Int]
    ) -> [Int] {
        var depths: [Int: Int] = [:]

        func depth(for roomID: Int, visiting: Set<Int>) -> Int {
            if let cached = depths[roomID] {
                return cached
            }
            guard let parentID = parentByRoomID[roomID],
                  studyIDs.contains(parentID),
                  !visiting.contains(parentID) else {
                depths[roomID] = 0
                return 0
            }
            let resolvedDepth = depth(
                for: parentID,
                visiting: visiting.union([roomID])
            ) + 1
            depths[roomID] = resolvedDepth
            return resolvedDepth
        }

        return studyIDs.sorted { lhs, rhs in
            let lhsDepth = depth(for: lhs, visiting: [])
            let rhsDepth = depth(for: rhs, visiting: [])
            if lhsDepth == rhsDepth {
                return lhs < rhs
            }
            return lhsDepth > rhsDepth
        }
    }
}

enum StudyTreeCanvasPolicy {
    static func sanitizedOffset(_ offset: CGSize) -> CGSize {
        CGSize(
            width: offset.width.isFinite ? offset.width : 0,
            height: offset.height.isFinite ? offset.height : 0
        )
    }

    static func offsetsPlacingNewNodesWithoutSameLevelOverlap(
        newRoomIDs: Set<Int>,
        baseCenters: [Int: CGPoint],
        nodeOffsets: [Int: CGSize],
        nodeSize: CGSize,
        spacing: CGFloat = 16
    ) -> [Int: CGSize] {
        var resolvedOffsets = nodeOffsets.mapValues(sanitizedOffset)
        let minimumHorizontalDistance = max(0, nodeSize.width + spacing)
        guard minimumHorizontalDistance > 0, !newRoomIDs.isEmpty else {
            return resolvedOffsets
        }

        let orderedNewRoomIDs = newRoomIDs.compactMap { roomID -> (Int, CGPoint)? in
            guard let center = baseCenters[roomID],
                  center.x.isFinite,
                  center.y.isFinite else {
                return nil
            }
            return (roomID, center)
        }
        .sorted { lhs, rhs in
            if lhs.1.y == rhs.1.y {
                if lhs.1.x == rhs.1.x {
                    return lhs.0 < rhs.0
                }
                return lhs.1.x < rhs.1.x
            }
            return lhs.1.y < rhs.1.y
        }

        var placedNewRoomIDs = Set<Int>()
        for (roomID, baseCenter) in orderedNewRoomIDs {
            let initialOffset = resolvedOffsets[roomID] ?? .zero
            var candidateX = baseCenter.x + initialOffset.width
            var attempts = 0

            while attempts < baseCenters.count {
                let occupiedCenters = baseCenters.compactMap { otherRoomID, otherBaseCenter -> CGFloat? in
                    guard otherRoomID != roomID,
                          abs(otherBaseCenter.y - baseCenter.y) < 0.5,
                          !newRoomIDs.contains(otherRoomID) || placedNewRoomIDs.contains(otherRoomID) else {
                        return nil
                    }
                    let otherOffset = resolvedOffsets[otherRoomID] ?? .zero
                    return otherBaseCenter.x + otherOffset.width
                }
                let collisions = occupiedCenters.filter {
                    abs(candidateX - $0) < minimumHorizontalDistance
                }
                guard !collisions.isEmpty else {
                    break
                }
                candidateX = collisions
                    .map { $0 + minimumHorizontalDistance }
                    .max() ?? candidateX
                attempts += 1
            }

            resolvedOffsets[roomID] = sanitizedOffset(
                CGSize(
                    width: candidateX - baseCenter.x,
                    height: initialOffset.height
                )
            )
            placedNewRoomIDs.insert(roomID)
        }
        return resolvedOffsets
    }

    static func expandedLayout(
        baseCenters: [Int: CGPoint],
        nodeOffsets: [Int: CGSize],
        baseCanvasSize: CGSize,
        nodeSize: CGSize,
        padding: CGFloat = 8
    ) -> StudyTreeCanvasLayout {
        let halfWidth = max(0, nodeSize.width / 2 + padding)
        let halfHeight = max(0, nodeSize.height / 2 + padding)
        var minimumX: CGFloat = 0
        var minimumY: CGFloat = 0
        var maximumX = max(0, baseCanvasSize.width)
        var maximumY = max(0, baseCanvasSize.height)

        for (roomID, baseCenter) in baseCenters {
            let offset = sanitizedOffset(nodeOffsets[roomID] ?? .zero)
            let centerX = baseCenter.x + offset.width
            let centerY = baseCenter.y + offset.height
            minimumX = min(minimumX, centerX - halfWidth)
            minimumY = min(minimumY, centerY - halfHeight)
            maximumX = max(maximumX, centerX + halfWidth)
            maximumY = max(maximumY, centerY + halfHeight)
        }

        return StudyTreeCanvasLayout(
            size: CGSize(
                width: maximumX - minimumX,
                height: maximumY - minimumY
            ),
            translation: CGSize(
                width: -minimumX,
                height: -minimumY
            )
        )
    }
}

enum StudyTreeViewportPolicy {
    static let minimumZoomScale: CGFloat = 0.02
    static let maximumZoomScale: CGFloat = 1.8

    static func normalizedContentOffset(
        rawContentOffset: CGPoint,
        leadingInset: CGSize
    ) -> CGPoint {
        CGPoint(
            x: max(0, rawContentOffset.x + max(0, leadingInset.width)),
            y: max(0, rawContentOffset.y + max(0, leadingInset.height))
        )
    }

    static func rawContentOffset(
        normalizedContentOffset: CGPoint,
        leadingInset: CGSize
    ) -> CGPoint {
        CGPoint(
            x: max(0, normalizedContentOffset.x) - max(0, leadingInset.width),
            y: max(0, normalizedContentOffset.y) - max(0, leadingInset.height)
        )
    }

    static func maximumNormalizedContentOffset(
        contentSize: CGSize,
        viewportSize: CGSize,
        totalInset: CGSize
    ) -> CGPoint {
        CGPoint(
            x: max(0, contentSize.width - viewportSize.width + totalInset.width),
            y: max(0, contentSize.height - viewportSize.height + totalInset.height)
        )
    }

    static func shouldApplyInitialFit(
        isRequested: Bool,
        hasApplied: Bool,
        hasUserInteracted: Bool,
        hasFinishedRefresh: Bool,
        viewportSize: CGSize
    ) -> Bool {
        isRequested
            && !hasApplied
            && !hasUserInteracted
            && hasFinishedRefresh
            && viewportSize.width > 0
            && viewportSize.height > 0
    }

    static func fittedZoomScale(
        canvasSize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 28
    ) -> CGFloat {
        guard canvasSize.width.isFinite,
              canvasSize.height.isFinite,
              viewportSize.width.isFinite,
              viewportSize.height.isFinite,
              canvasSize.width > 0,
              canvasSize.height > 0,
              viewportSize.width > 0,
              viewportSize.height > 0 else {
            return 1
        }

        let availableWidth = max(1, viewportSize.width - padding * 2)
        let availableHeight = max(1, viewportSize.height - padding * 2)
        let fittedScale = min(
            availableWidth / canvasSize.width,
            availableHeight / canvasSize.height,
            1
        )
        return min(max(fittedScale, minimumZoomScale), maximumZoomScale)
    }

    static func centeredCanvasAlignmentInset(
        canvasSize: CGSize,
        viewportSize: CGSize,
        zoomScale: CGFloat
    ) -> CGSize {
        let safeScale = max(
            zoomScale.isFinite ? zoomScale : 1,
            minimumZoomScale
        )
        guard canvasSize.width.isFinite,
              canvasSize.height.isFinite,
              viewportSize.width.isFinite,
              viewportSize.height.isFinite else {
            return .zero
        }
        return CGSize(
            width: max(0, (viewportSize.width - canvasSize.width * safeScale) / 2),
            height: max(0, (viewportSize.height - canvasSize.height * safeScale) / 2)
        )
    }

    static func compensationPreservingCanvasTranslation(
        startOffset: CGPoint,
        startAlignmentInset: CGSize,
        startCanvasTranslation: CGSize,
        targetCanvasTranslation: CGSize,
        zoomScale: CGFloat
    ) -> StudyTreeCanvasTranslationCompensation {
        let safeScale = max(
            zoomScale.isFinite ? zoomScale : 1,
            minimumZoomScale
        )
        let rawHorizontalOffset = startOffset.x
            + (targetCanvasTranslation.width - startCanvasTranslation.width)
                * safeScale
        let rawVerticalOffset = startOffset.y
            + (targetCanvasTranslation.height - startCanvasTranslation.height)
                * safeScale
        return StudyTreeCanvasTranslationCompensation(
            viewportOffset: CGPoint(
                x: max(0, rawHorizontalOffset),
                y: max(0, rawVerticalOffset)
            ),
            alignmentInset: CGSize(
                width: rawHorizontalOffset >= 0
                    ? max(0, startAlignmentInset.width)
                    : max(0, startAlignmentInset.width - rawHorizontalOffset),
                height: rawVerticalOffset >= 0
                    ? max(0, startAlignmentInset.height)
                    : max(0, startAlignmentInset.height - rawVerticalOffset)
            )
        )
    }

    static func contentOffsetPreservingAnchor(
        startOffset: CGPoint,
        anchor: CGPoint,
        canvasSize: CGSize,
        viewportSize: CGSize,
        startAlignmentInset: CGSize,
        targetAlignmentInset: CGSize,
        startScale: CGFloat,
        targetScale: CGFloat
    ) -> CGPoint {
        let safeStartScale = max(
            startScale.isFinite ? startScale : 1,
            minimumZoomScale
        )
        let safeTargetScale = max(
            targetScale.isFinite ? targetScale : safeStartScale,
            minimumZoomScale
        )
        let safeStartOffset = CGPoint(
            x: startOffset.x.isFinite ? max(0, startOffset.x) : 0,
            y: startOffset.y.isFinite ? max(0, startOffset.y) : 0
        )
        let canvasPoint = CGPoint(
            x: (
                safeStartOffset.x
                    + anchor.x
                    - max(0, startAlignmentInset.width)
            ) / safeStartScale,
            y: (
                safeStartOffset.y
                    + anchor.y
                    - max(0, startAlignmentInset.height)
            ) / safeStartScale
        )
        let targetOffset = CGPoint(
            x: max(0, targetAlignmentInset.width)
                + canvasPoint.x * safeTargetScale
                - anchor.x,
            y: max(0, targetAlignmentInset.height)
                + canvasPoint.y * safeTargetScale
                - anchor.y
        )
        let maximumTargetOffset = CGPoint(
            x: max(
                0,
                canvasSize.width * safeTargetScale
                    + max(0, targetAlignmentInset.width)
                    - viewportSize.width
            ),
            y: max(
                0,
                canvasSize.height * safeTargetScale
                    + max(0, targetAlignmentInset.height)
                    - viewportSize.height
            )
        )
        return CGPoint(
            x: min(max(0, targetOffset.x), maximumTargetOffset.x),
            y: min(max(0, targetOffset.y), maximumTargetOffset.y)
        )
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

enum Difficulty: Int, CaseIterable, Codable, Identifiable {
    case level1 = 1
    case level2 = 2
    case level3 = 3
    case level4 = 4
    case level5 = 5
    case level6 = 6
    case level7 = 7
    case level8 = 8
    case level9 = 9
    case level10 = 10

    var id: Int { rawValue }
    var level: Int { rawValue }

    init(level: Int) {
        self = Difficulty(rawValue: min(max(level, 1), 10)) ?? .level5
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let level = try? container.decode(Int.self) {
            self.init(level: level)
            return
        }

        let rawValue = try container.decode(String.self)
        if let level = Int(rawValue) {
            self.init(level: level)
            return
        }

        if let legacyDifficulty = Self.legacyMap[rawValue] {
            self = legacyDifficulty
            return
        }

        if rawValue.hasPrefix("level"),
           let level = Int(rawValue.dropFirst("level".count)) {
            self.init(level: level)
            return
        }

        self = .level5
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static var novice: Difficulty { .level1 }
    static var beginner: Difficulty { .level2 }
    static var elementary: Difficulty { .level4 }
    static var intermediate: Difficulty { .level5 }
    static var upperIntermediate: Difficulty { .level7 }
    static var advanced: Difficulty { .level9 }
    static var expert: Difficulty { .level10 }

    private static let legacyMap: [String: Difficulty] = [
        "novice": .novice,
        "beginner": .beginner,
        "elementary": .elementary,
        "intermediate": .intermediate,
        "upperIntermediate": .upperIntermediate,
        "upper-intermediate": .upperIntermediate,
        "advanced": .advanced,
        "expert": .expert
    ]

    var displayName: String {
        "레벨 \(level)/10"
    }

    var promptLabel: String {
        let descriptor: String
        switch level {
        case 1:
            descriptor = "absolute beginner"
        case 2:
            descriptor = "introductory"
        case 3:
            descriptor = "basic"
        case 4:
            descriptor = "elementary"
        case 5:
            descriptor = "intermediate"
        case 6:
            descriptor = "solid intermediate"
        case 7:
            descriptor = "upper-intermediate"
        case 8:
            descriptor = "advanced"
        case 9:
            descriptor = "very advanced"
        default:
            descriptor = "expert"
        }

        return "level \(level) out of 10 (\(descriptor))"
    }
}

enum StudyLanguage: String, CaseIterable, Codable, Identifiable {
    case korean
    case english
    case japanese

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = StudyLanguage(rawValue: rawValue) ?? .korean
    }

    var displayName: String {
        switch self {
        case .korean:
            "한국어"
        case .english:
            "English"
        case .japanese:
            "日本語"
        }
    }

    var promptLabel: String {
        switch self {
        case .korean:
            "Korean"
        case .english:
            "English"
        case .japanese:
            "Japanese"
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
}

enum AppLanguage: String, CaseIterable, Codable, Identifiable {
    case korean
    case english
    case japanese

    var id: String { rawValue }

    var locale: Locale {
        switch self {
        case .korean:
            Locale(identifier: "ko_KR")
        case .english:
            Locale(identifier: "en_US")
        case .japanese:
            Locale(identifier: "ja_JP")
        }
    }

    var displayName: String {
        switch self {
        case .korean:
            "한국어"
        case .english:
            "English"
        case .japanese:
            "日本語"
        }
    }

    static func preferred(from languageIdentifiers: [String]) -> AppLanguage {
        for identifier in languageIdentifiers {
            let languageCode = identifier
                .replacingOccurrences(of: "_", with: "-")
                .split(separator: "-", maxSplits: 1)
                .first?
                .lowercased()

            switch languageCode {
            case "ko":
                return .korean
            case "en":
                return .english
            case "ja":
                return .japanese
            default:
                continue
            }
        }

        return .english
    }

    static var systemPreferred: AppLanguage {
        preferred(from: Locale.preferredLanguages)
    }
}

enum NotificationSoundOption: String, CaseIterable, Codable, Identifiable {
    case defaultSound
    case softPing
    case chime
    case pop
    case bell
    case tap
    case none

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = NotificationSoundOption(rawValue: rawValue) ?? .defaultSound
    }

    var bundledFileName: String? {
        switch self {
        case .defaultSound, .none:
            nil
        case .softPing:
            "study_ping.wav"
        case .chime:
            "study_chime.wav"
        case .pop:
            "study_pop.wav"
        case .bell:
            "study_bell.wav"
        case .tap:
            "study_tap.wav"
        }
    }

    func displayName(language: AppLanguage) -> String {
        switch (self, language) {
        case (.defaultSound, .korean):
            "기본음"
        case (.defaultSound, .english):
            "Default"
        case (.defaultSound, .japanese):
            "デフォルト"
        case (.softPing, .korean):
            "부드러운 핑"
        case (.softPing, .english):
            "Soft Ping"
        case (.softPing, .japanese):
            "ソフトピング"
        case (.chime, .korean):
            "차임"
        case (.chime, .english):
            "Chime"
        case (.chime, .japanese):
            "チャイム"
        case (.pop, .korean):
            "팝"
        case (.pop, .english):
            "Pop"
        case (.pop, .japanese):
            "ポップ"
        case (.bell, .korean):
            "벨"
        case (.bell, .english):
            "Bell"
        case (.bell, .japanese):
            "ベル"
        case (.tap, .korean):
            "탭"
        case (.tap, .english):
            "Tap"
        case (.tap, .japanese):
            "タップ"
        case (.none, .korean):
            "없음"
        case (.none, .english):
            "None"
        case (.none, .japanese):
            "なし"
        }
    }
}

enum AppTab: Int, Hashable {
    case home
    case study
    case settings
    case records
    case statistics
    case notifications
}

struct HomeStudyRoute: Identifiable, Hashable {
    let id = UUID()
    var categoryID: String?
    var showsTree = false
    var isContentPrepared = false
}

struct HomeAnnouncement: Identifiable, Equatable {
    var notificationID: String?
    var title: String
    var message: String

    var id: String {
        notificationID ?? "\(title)|\(message)"
    }

    init(notificationID: String?, title: String, message: String) {
        self.notificationID = notificationID
        self.title = title
        self.message = message
    }

    init?(notification: BackendAppNotification) {
        let type = notification.type.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard ["ADMIN_MESSAGE", "MARKETING"].contains(type),
              Self.isMessageDeepLink(notification.deepLink) else {
            return nil
        }
        self.init(
            notificationID: notification.id,
            title: notification.title,
            message: notification.body
        )
    }

    static func isMessageDeepLink(_ value: String?) -> Bool {
        guard let value,
              let url = URL(string: value),
              url.scheme?.lowercased() == "buddystudy" else {
            return false
        }
        let components = [url.host, url.path]
            .compactMap { $0 }
            .flatMap { $0.split(separator: "/") }
            .map { $0.lowercased() }
        return components == ["home", "message"]
    }
}

struct ReferralLink: Equatable, Sendable {
    static let canonicalScheme = "https"
    static let canonicalHost = "api.ghkdqhrbals.org"
    static let customScheme = "buddystudy"
    static let pathComponent = "referrals"

    let code: String

    init?(code: String) {
        guard let normalizedCode = Self.normalizedCode(code) else {
            return nil
        }
        self.code = normalizedCode
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.query == nil,
              components.fragment == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              let percentEncodedHost = components.percentEncodedHost?.lowercased(),
              !percentEncodedHost.contains("%") else {
            return nil
        }

        let rawCode: String
        switch (scheme, host) {
        case (Self.canonicalScheme, Self.canonicalHost):
            guard percentEncodedHost == Self.canonicalHost else {
                return nil
            }
            let prefix = "/\(Self.pathComponent)/"
            guard components.percentEncodedPath.hasPrefix(prefix) else {
                return nil
            }
            rawCode = String(components.percentEncodedPath.dropFirst(prefix.count))
        case (Self.customScheme, Self.pathComponent):
            guard percentEncodedHost == Self.pathComponent else {
                return nil
            }
            guard components.percentEncodedPath.hasPrefix("/") else {
                return nil
            }
            rawCode = String(components.percentEncodedPath.dropFirst())
        default:
            return nil
        }

        guard !rawCode.isEmpty,
              !rawCode.contains("/"),
              !rawCode.contains("%"),
              let normalizedCode = Self.normalizedCode(rawCode) else {
            return nil
        }
        code = normalizedCode
    }

    static func normalizedCode(_ value: String) -> String? {
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard normalized.count == 11,
              normalized.hasPrefix("BS-") else {
            return nil
        }
        let suffix = normalized.dropFirst(3)
        let allowedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ23456789")
        guard suffix.unicodeScalars.allSatisfy(allowedCharacters.contains) else {
            return nil
        }
        return normalized
    }
}

enum PendingReferralSource: String, Codable, Equatable, Sendable {
    case authentication
    case requiredTerms
}

enum PendingReferralState: String, Codable, Equatable, Sendable {
    case captured
    case serverConfirmed
}

struct PendingReferralAttribution: Codable, Equatable, Sendable {
    var code: String
    var source: PendingReferralSource
    var capturedAt: Date
    var accountID: Int?
    var state: PendingReferralState

    init(
        code: String,
        source: PendingReferralSource,
        capturedAt: Date = Date(),
        accountID: Int? = nil,
        state: PendingReferralState = .captured
    ) {
        self.code = code
        self.source = source
        self.capturedAt = capturedAt
        self.accountID = accountID
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case code
        case source
        case capturedAt
        case accountID
        case state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(String.self, forKey: .code)
        source = try container.decode(PendingReferralSource.self, forKey: .source)
        capturedAt = try container.decodeIfPresent(Date.self, forKey: .capturedAt)
            ?? .distantPast
        accountID = try container.decodeIfPresent(Int.self, forKey: .accountID)
        state = try container.decodeIfPresent(PendingReferralState.self, forKey: .state)
            ?? .captured
    }
}

enum ReferralNotice: String, Identifiable, Equatable {
    case existingAccount
    case readyForSignUp
    case readyAfterTerms
    case attributionPendingTerms
    case attributionPending
    case rewardApplied
    case notEligible

    var id: String { rawValue }
}

struct PublicQuestionShareLink: Equatable {
    static let canonicalHost = "api.ghkdqhrbals.org"
    let questionID: String
    let languageCode: String?

    init?(questionID: String, language: AppLanguage) {
        guard Self.isValidQuestionID(questionID) else { return nil }
        self.questionID = questionID
        self.languageCode = language.backendCode
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == Self.canonicalHost,
              components.percentEncodedHost?.lowercased() == Self.canonicalHost,
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil,
              components.percentEncodedPath.hasPrefix("/questions/") else { return nil }
        let questionID = String(components.percentEncodedPath.dropFirst("/questions/".count))
        guard Self.isValidQuestionID(questionID) else { return nil }
        let queryItems = components.queryItems ?? []
        guard queryItems.count <= 1,
              queryItems.allSatisfy({ $0.name == "tl" && ["ko", "en", "ja"].contains($0.value ?? "") }) else { return nil }
        self.questionID = questionID
        self.languageCode = queryItems.first?.value
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.canonicalHost
        components.path = "/questions/\(questionID)"
        if let languageCode { components.queryItems = [URLQueryItem(name: "tl", value: languageCode)] }
        return components.url!
    }

    static func isProductionBackend(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https" &&
            components.host?.lowercased() == canonicalHost &&
            components.percentEncodedHost?.lowercased() == canonicalHost &&
            components.user == nil && components.password == nil && components.port == nil &&
            (components.path.isEmpty || components.path == "/") &&
            components.query == nil && components.fragment == nil
    }

    private static func isValidQuestionID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) } &&
            value.first != "0" && Int64(value).map { $0 > 0 } == true
    }
}

enum AppRoute: Equatable, Hashable {
    case home
    case studyList
    case studyRoom(categoryID: String?)
    case records
    case recordDetail(recordID: String)
    case statistics
    case settings
    case settingsOpenAI
    case profile
    case publicQuestions
    case publicQuestion(id: String)
    case feedback

    init?(url: URL) {
        if url.scheme?.lowercased() == "https" {
            guard let link = PublicQuestionShareLink(url: url) else { return nil }
            self = .publicQuestion(id: link.questionID)
            return
        }
        guard url.scheme?.lowercased() == "buddystudy" else {
            return nil
        }

        let queryParams = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .reduce(into: [String: String]()) { result, item in
                result[item.name] = item.value
            } ?? [:]
        func queryValue(_ keys: String...) -> String? {
            keys.lazy.compactMap { queryParams[$0] }.first
        }

        let components = [url.host, url.path]
            .compactMap { $0 }
            .flatMap { $0.split(separator: "/") }
            .map(String.init)

        guard !components.isEmpty else {
            self = .home
            return
        }

        let normalized = components.map { $0.lowercased() }
        if normalized == ["home"] || normalized == ["home", "message"] {
            self = .home
        } else if normalized == ["test-push"] {
            self = .home
        } else if normalized == ["study"] || normalized == ["studies"],
                  let categoryID = queryValue("categoryId", "studyId", "id") {
            self = .studyRoom(categoryID: categoryID)
        } else if normalized == ["study"] || normalized == ["studies"] {
            self = .studyList
        } else if normalized.count == 2,
                  normalized[0] == "study" || normalized[0] == "studies" {
            self = .studyRoom(categoryID: components[safe: 1])
        } else if normalized == ["records"] || normalized == ["history"] {
            if let recordID = queryValue("recordId", "recordID", "id") {
                self = .recordDetail(recordID: recordID)
            } else {
                self = .records
            }
        } else if normalized.count == 2,
                  normalized[0] == "record" || normalized[0] == "records" || normalized[0] == "history",
                  let recordID = components[safe: 1] {
            self = .recordDetail(recordID: recordID)
        } else if normalized == ["stats"] || normalized == ["statistics"] {
            self = .statistics
        } else if normalized == ["settings"] {
            self = .settings
        } else if normalized == ["settings", "openai"] || normalized == ["settings", "api-key"] {
            self = .settingsOpenAI
        } else if normalized == ["profile"] {
            self = .profile
        } else if normalized == ["feedback"] {
            self = .feedback
        } else if normalized == ["public"] || normalized == ["public", "questions"] {
            if let questionID = queryValue("questionId", "questionID", "id") {
                self = .publicQuestion(id: questionID)
            } else {
                self = .publicQuestions
            }
        } else if normalized.count == 3,
                  normalized[0] == "public",
                  normalized[1] == "question" || normalized[1] == "questions",
                  let questionID = components[safe: 2] {
            self = .publicQuestion(id: questionID)
        } else {
            return nil
        }
    }

    init?(route: String, params: [String: String] = [:]) {
        let normalized = route.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "home":
            self = .home
        case "study", "study.list", "studies":
            self = .studyList
        case "study.room", "study.detail":
            self = .studyRoom(categoryID: params["categoryId"] ?? params["studyId"])
        case "records", "record.list", "history":
            self = .records
        case "record.detail", "records.detail", "history.detail":
            guard let recordID = params["recordId"] ?? params["recordID"] ?? params["id"] else {
                return nil
            }
            self = .recordDetail(recordID: recordID)
        case "stats", "statistics":
            self = .statistics
        case "settings":
            self = .settings
        case "settings.openai", "settings.api-key":
            self = .settingsOpenAI
        case "profile":
            self = .profile
        case "feedback":
            self = .feedback
        case "public.questions", "community.questions":
            self = .publicQuestions
        case "public.question", "community.question":
            guard let questionID = params["questionId"] ?? params["questionID"] ?? params["id"] else {
                return nil
            }
            self = .publicQuestion(id: questionID)
        default:
            return nil
        }
    }
}

enum AppRoutePresentation: Equatable {
    case direct
    case notificationInbox
}

struct AppRouteRequest: Identifiable, Equatable {
    let id = UUID()
    var route: AppRoute
    var presentation: AppRoutePresentation = .direct
}

struct FocusedRecordRequest: Equatable {
    var token = UUID()
    var recordID: String
}

struct StudyCategory: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var difficulty: Difficulty
    var customPrompt: String
    var openAIModel: String
    var questionFormatPreference: QuestionFormatPreference
    var createdAt: Date

    init(
        id: String = UUID().uuidString,
        title: String,
        difficulty: Difficulty = .beginner,
        customPrompt: String = StudySettings.defaultCustomPrompt,
        openAIModel: String = StudySettings.defaultOpenAIModel,
        questionFormatPreference: QuestionFormatPreference = .mixed,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.difficulty = difficulty
        self.customPrompt = customPrompt
        self.openAIModel = openAIModel
        self.questionFormatPreference = questionFormatPreference
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case difficulty
        case customPrompt
        case openAIModel
        case questionFormatPreference
        case createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try container.decode(String.self, forKey: .title)
        difficulty = try container.decodeIfPresent(Difficulty.self, forKey: .difficulty) ?? .beginner
        customPrompt = try container.decodeIfPresent(String.self, forKey: .customPrompt) ?? StudySettings.defaultCustomPrompt
        openAIModel = try container.decodeIfPresent(String.self, forKey: .openAIModel) ?? StudySettings.defaultOpenAIModel
        questionFormatPreference = try container.decodeIfPresent(QuestionFormatPreference.self, forKey: .questionFormatPreference) ?? .mixed
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    var normalizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedCustomPrompt: String {
        let trimmed = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? StudySettings.defaultCustomPrompt : trimmed
    }

    var sanitizedOpenAIModel: String {
        let trimmedModel = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenAIModelOption.all.contains(where: { $0.id == trimmedModel }) else {
            return StudySettings.defaultOpenAIModel
        }

        return trimmedModel
    }
}

extension AppLanguage {
    var studyLanguage: StudyLanguage {
        switch self {
        case .korean:
            .korean
        case .english:
            .english
        case .japanese:
            .japanese
        }
    }
}

struct StudySettings: Codable, Equatable {
    static let defaultOpenAIModel = "gpt-5.4"
    static let fallbackTopic = "내 학습"
    static let fallbackTopicEnglish = "My Study"
    static let fallbackTopicJapanese = "マイ学習"
    static let defaultCustomPrompt = "짧고 명확하게 질문하세요. 사용자가 답하기 좋은 한 문제만 내세요."
    private static let fallbackCategoryCreatedAt = Date(timeIntervalSince1970: 0)
    private static let fallbackTopicIDByLanguage: [AppLanguage: String] = [
        .korean: "builtin-study-category-default-ko",
        .english: "builtin-study-category-default-en",
        .japanese: "builtin-study-category-default-ja"
    ]

    static func fallbackTopic(for appLanguage: AppLanguage) -> String {
        switch appLanguage {
        case .korean:
            fallbackTopic
        case .english:
            fallbackTopicEnglish
        case .japanese:
            fallbackTopicJapanese
        }
    }

    static func fallbackTopicID(for appLanguage: AppLanguage) -> String {
        fallbackTopicIDByLanguage[appLanguage] ?? "builtin-study-category-default"
    }

    static func deterministicFallbackCategoryID(for appLanguage: AppLanguage) -> String {
        fallbackTopicID(for: appLanguage)
    }

    static func localizedFallbackTopic(for appLanguage: AppLanguage) -> String {
        fallbackTopic(for: appLanguage)
    }

    var topic: String
    var difficulty: Difficulty
    var appLanguage: AppLanguage
    var language: StudyLanguage
    var openAIModel: String
    var notificationSound: NotificationSoundOption
    var voiceTutorVoice: VoiceTutorVoice
    var voiceTutorLanguage: VoiceTutorLanguage
    var customPrompt: String
    var intervalMinutes: Int
    var maxHistoryCount: Int
    var isQuestionPublic: Bool
    var studyCategories: [StudyCategory]
    var selectedStudyCategoryID: String?

    init(
        topic: String,
        difficulty: Difficulty,
        appLanguage: AppLanguage = .korean,
        language: StudyLanguage = .korean,
        openAIModel: String = StudySettings.defaultOpenAIModel,
        notificationSound: NotificationSoundOption = .defaultSound,
        voiceTutorVoice: VoiceTutorVoice = .serverDefault,
        voiceTutorLanguage: VoiceTutorLanguage = .appDefault,
        customPrompt: String,
        intervalMinutes: Int,
        maxHistoryCount: Int = 100,
        isQuestionPublic: Bool = true,
        studyCategories: [StudyCategory] = [],
        selectedStudyCategoryID: String? = nil
    ) {
        let languageFallback = Self.fallbackTopic(for: appLanguage)
        let resolvedTopic = Self.normalizedString(topic, fallback: languageFallback)
        let categoryFallback = studyCategories.isEmpty ? languageFallback : languageFallback
        let normalizedCategories = Self.normalizedCategories(
            categories: studyCategories,
            fallbackTopic: categoryFallback,
            fallbackTitle: languageFallback
        )
        let activeCategoryID = Self.activeCategoryID(
            selected: selectedStudyCategoryID,
            in: normalizedCategories
        )
        let effectiveTopic = Self.resolveActiveTopic(
            topic: resolvedTopic,
            categories: normalizedCategories,
            selectedCategoryID: activeCategoryID,
            fallbackTitle: Self.localizedFallbackTopic(for: appLanguage)
        )

        let activeCategory = normalizedCategories.first { $0.id == activeCategoryID }

        self.topic = effectiveTopic
        self.difficulty = activeCategory?.difficulty ?? difficulty
        self.appLanguage = appLanguage
        self.language = language
        self.openAIModel = activeCategory?.sanitizedOpenAIModel ?? openAIModel
        self.notificationSound = notificationSound
        self.voiceTutorVoice = voiceTutorVoice
        self.voiceTutorLanguage = voiceTutorLanguage
        self.customPrompt = activeCategory?.normalizedCustomPrompt ?? customPrompt
        self.intervalMinutes = intervalMinutes
        self.maxHistoryCount = maxHistoryCount
        self.isQuestionPublic = isQuestionPublic
        self.studyCategories = normalizedCategories
        self.selectedStudyCategoryID = activeCategoryID
    }

    private enum CodingKeys: String, CodingKey {
        case topic
        case difficulty
        case appLanguage
        case language
        case openAIModel
        case notificationSound
        case voiceTutorVoice
        case voiceTutorLanguage
        case customPrompt
        case intervalMinutes
        case maxHistoryCount
        case isQuestionPublic
        case studyCategories
        case selectedStudyCategoryID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTopic = try container.decode(String.self, forKey: .topic)
        let decodedDifficulty = try container.decode(Difficulty.self, forKey: .difficulty)
        appLanguage = try container.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .korean
        language = try container.decodeIfPresent(StudyLanguage.self, forKey: .language) ?? .korean
        openAIModel = try container.decodeIfPresent(String.self, forKey: .openAIModel) ?? Self.defaultOpenAIModel
        notificationSound = try container.decodeIfPresent(NotificationSoundOption.self, forKey: .notificationSound) ?? .defaultSound
        // Missing, removed, or malformed voice preferences must not discard the other settings.
        voiceTutorVoice = (try? container.decode(VoiceTutorVoice.self, forKey: .voiceTutorVoice)) ?? .serverDefault
        voiceTutorLanguage = (try? container.decode(VoiceTutorLanguage.self, forKey: .voiceTutorLanguage)) ?? .appDefault
        let decodedCustomPrompt = try container.decode(String.self, forKey: .customPrompt)
        intervalMinutes = try container.decode(Int.self, forKey: .intervalMinutes)
        maxHistoryCount = try container.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? 100
        isQuestionPublic = try container.decodeIfPresent(Bool.self, forKey: .isQuestionPublic) ?? true

        let decodedCategories = try container.decodeIfPresent([StudyCategory].self, forKey: .studyCategories) ?? []
        let resolvedTopic = Self.normalizedString(rawTopic, fallback: Self.fallbackTopic(for: appLanguage))
        let languageFallback = Self.fallbackTopic(for: appLanguage)
        let categoryFallback = decodedCategories.isEmpty ? languageFallback : languageFallback
        let decodedSelectedID = try container.decodeIfPresent(String.self, forKey: .selectedStudyCategoryID)
        let resolvedCategories = Self.normalizedCategories(
            categories: decodedCategories,
            fallbackTopic: categoryFallback,
            fallbackTitle: languageFallback
        )
        let selectedID = Self.activeCategoryID(
            selected: decodedSelectedID,
            in: resolvedCategories
        )

        let activeCategory = resolvedCategories.first { $0.id == selectedID }

        topic = Self.resolveActiveTopic(
            topic: resolvedTopic,
            categories: resolvedCategories,
            selectedCategoryID: selectedID,
            fallbackTitle: languageFallback
        )
        difficulty = activeCategory?.difficulty ?? decodedDifficulty
        customPrompt = activeCategory?.normalizedCustomPrompt ?? decodedCustomPrompt
        studyCategories = resolvedCategories
        selectedStudyCategoryID = selectedID
    }

    static let `default` = StudySettings(
        topic: fallbackTopic(for: .korean),
        difficulty: .beginner,
        customPrompt: defaultCustomPrompt,
        intervalMinutes: 15
    )

    static func initial(for appLanguage: AppLanguage) -> StudySettings {
        StudySettings(
            topic: fallbackTopic(for: appLanguage),
            difficulty: .beginner,
            appLanguage: appLanguage,
            language: appLanguage.studyLanguage,
            customPrompt: defaultCustomPrompt,
            intervalMinutes: 15
        )
    }

    func category(for id: String?) -> StudyCategory? {
        guard let id else {
            return nil
        }

        return studyCategories.first { $0.id == id }
    }

    var activeCategory: StudyCategory? {
        category(for: selectedStudyCategoryID)
    }

    var effectiveTopic: String {
        activeCategory?.normalizedTitle.isEmpty == true
            ? Self.fallbackTopic(for: appLanguage)
            : activeCategory?.normalizedTitle ?? topic
    }

    var sanitizedIntervalMinutes: Int {
        min(max(intervalMinutes, 1), 240)
    }

    var sanitizedMaxHistoryCount: Int {
        min(max(maxHistoryCount, 10), 10_000)
    }

    var sanitizedOpenAIModel: String {
        let trimmedModel = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenAIModelOption.all.contains(where: { $0.id == trimmedModel }) else {
            return Self.defaultOpenAIModel
        }

        return trimmedModel
    }

    static func normalizedCategories(
        categories: [StudyCategory],
        fallbackTopic: String,
        fallbackTitle: String
    ) -> [StudyCategory] {
        let fallback = normalizedString(fallbackTopic, fallback: fallbackTitle)
        var result: [StudyCategory] = []
        var seen: Set<String> = []
        let fallbackKeys = Set(
            ([fallback] + AppLanguage.allCases.map(Self.fallbackTopic(for:)))
                .map(Self.normalizedCategoryKey)
        )

        for category in categories {
            let title = normalizedString(category.title, fallback: "")
            guard !title.isEmpty else {
                continue
            }

            let key = Self.normalizedCategoryKey(title)
            guard !fallbackKeys.contains(key) else {
                continue
            }

            guard !seen.contains(key) else {
                continue
            }

            seen.insert(key)
            result.append(
                StudyCategory(
                    id: category.id.isEmpty ? UUID().uuidString : category.id,
                    title: title,
                    difficulty: category.difficulty,
                    customPrompt: category.normalizedCustomPrompt,
                    openAIModel: category.sanitizedOpenAIModel,
                    questionFormatPreference: category.questionFormatPreference,
                    createdAt: category.createdAt
                )
            )
        }

        return result
    }

    static func activeCategoryID(
        selected: String?,
        in categories: [StudyCategory]
    ) -> String? {
        guard let selected,
              categories.contains(where: { $0.id == selected }) else {
            return nil
        }

        return selected
    }

    static func resolveActiveTopic(
        topic: String,
        categories: [StudyCategory],
        selectedCategoryID: String?,
        fallbackTitle: String
    ) -> String {
        let normalizedTopic = normalizedString(topic, fallback: fallbackTitle)
        let selectedCategoryTitle = categories
            .first { $0.id == selectedCategoryID }?
            .normalizedTitle

        let fallback = normalizedCategoryTitle(
            from: normalizedTopic,
            fallbackTitle: fallbackTitle
        )

        if let selectedCategoryTitle, !selectedCategoryTitle.isEmpty {
            return selectedCategoryTitle
        }

        return fallback
    }

    private static func normalizedCategoryTitle(
        from text: String,
        fallbackTitle: String
    ) -> String {
        normalizedString(text, fallback: fallbackTitle)
    }

    private static func normalizedString(_ text: String, fallback: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func normalizedCategoryKey(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined()
    }

    func withStudyCategories(_ categories: [StudyCategory], selectedID: String? = nil) -> StudySettings {
        let fallbackTitle = Self.fallbackTopic(for: appLanguage)
        let categoryFallback = fallbackTitle
        let resolved = Self.normalizedCategories(
            categories: categories,
            fallbackTopic: categoryFallback,
            fallbackTitle: fallbackTitle
        )
        let resolvedSelectedID = Self.activeCategoryID(selected: selectedID, in: resolved)
        let resolvedTopic = Self.resolveActiveTopic(
            topic: topic,
            categories: resolved,
            selectedCategoryID: resolvedSelectedID,
            fallbackTitle: fallbackTitle
        )
        let activeCategory = resolved.first { $0.id == resolvedSelectedID }

        return StudySettings(
            topic: resolvedTopic,
            difficulty: activeCategory?.difficulty ?? difficulty,
            appLanguage: appLanguage,
            language: language,
            openAIModel: activeCategory?.sanitizedOpenAIModel ?? openAIModel,
            notificationSound: notificationSound,
            voiceTutorVoice: voiceTutorVoice,
            voiceTutorLanguage: voiceTutorLanguage,
            customPrompt: activeCategory?.normalizedCustomPrompt ?? customPrompt,
            intervalMinutes: intervalMinutes,
            maxHistoryCount: maxHistoryCount,
            isQuestionPublic: isQuestionPublic,
            studyCategories: resolved,
            selectedStudyCategoryID: resolvedSelectedID
        )
    }

    func withSelectedCategoryID(_ categoryID: String?) -> StudySettings {
        let fallbackTitle = Self.fallbackTopic(for: appLanguage)
        let categoryFallback = fallbackTitle
        let normalizedCategories = Self.normalizedCategories(
            categories: studyCategories,
            fallbackTopic: categoryFallback,
            fallbackTitle: fallbackTitle
        )
        let resolvedCategoryID = Self.activeCategoryID(selected: categoryID, in: normalizedCategories)
        let resolvedTopic = Self.resolveActiveTopic(
            topic: topic,
            categories: normalizedCategories,
            selectedCategoryID: resolvedCategoryID,
            fallbackTitle: fallbackTitle
        )
        let activeCategory = normalizedCategories.first { $0.id == resolvedCategoryID }

        return StudySettings(
            topic: resolvedTopic,
            difficulty: activeCategory?.difficulty ?? difficulty,
            appLanguage: appLanguage,
            language: language,
            openAIModel: activeCategory?.sanitizedOpenAIModel ?? openAIModel,
            notificationSound: notificationSound,
            voiceTutorVoice: voiceTutorVoice,
            voiceTutorLanguage: voiceTutorLanguage,
            customPrompt: activeCategory?.normalizedCustomPrompt ?? customPrompt,
            intervalMinutes: intervalMinutes,
            maxHistoryCount: maxHistoryCount,
            isQuestionPublic: isQuestionPublic,
            studyCategories: normalizedCategories,
            selectedStudyCategoryID: resolvedCategoryID
        )
    }

    func withQuestionPrivacy(_ isQuestionPublic: Bool) -> StudySettings {
        StudySettings(
            topic: topic,
            difficulty: difficulty,
            appLanguage: appLanguage,
            language: language,
            openAIModel: openAIModel,
            notificationSound: notificationSound,
            voiceTutorVoice: voiceTutorVoice,
            voiceTutorLanguage: voiceTutorLanguage,
            customPrompt: customPrompt,
            intervalMinutes: intervalMinutes,
            maxHistoryCount: maxHistoryCount,
            isQuestionPublic: isQuestionPublic,
            studyCategories: studyCategories,
            selectedStudyCategoryID: selectedStudyCategoryID
        )
    }
}

struct OpenAIModelOption: Identifiable, Equatable {
    var id: String
    var displayName: String
    var supportsTextVerbosity: Bool

    static let all: [OpenAIModelOption] = [
        OpenAIModelOption(id: "gpt-5.5", displayName: "GPT-5.5", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5.4", displayName: "GPT-5.4", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5.2", displayName: "GPT-5.2", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5.2-pro", displayName: "GPT-5.2 pro", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5.1", displayName: "GPT-5.1", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5", displayName: "GPT-5", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5-mini", displayName: "GPT-5 mini", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-5-nano", displayName: "GPT-5 nano", supportsTextVerbosity: true),
        OpenAIModelOption(id: "gpt-4.1", displayName: "GPT-4.1", supportsTextVerbosity: false),
        OpenAIModelOption(id: "gpt-4.1-mini", displayName: "GPT-4.1 mini", supportsTextVerbosity: false),
        OpenAIModelOption(id: "gpt-4.1-nano", displayName: "GPT-4.1 nano", supportsTextVerbosity: false),
        OpenAIModelOption(id: "gpt-4o", displayName: "GPT-4o", supportsTextVerbosity: false),
        OpenAIModelOption(id: "gpt-4o-mini", displayName: "GPT-4o mini", supportsTextVerbosity: false),
    ]

    static func supportsTextVerbosity(modelID: String) -> Bool {
        all.first { $0.id == modelID }?.supportsTextVerbosity ?? false
    }
}

enum RecommendedPrompt: String, CaseIterable, Identifiable {
    case concept
    case interview
    case practical
    case scale
    case enterprise
    case review

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch language {
        case .korean:
            switch self {
            case .concept:
                return "개념 확인형"
            case .interview:
                return "면접 질문형"
            case .practical:
                return "실전 예제형"
            case .scale:
                return "스케일 설계형"
            case .enterprise:
                return "대기업 실무형"
            case .review:
                return "복습 강화형"
            }
        case .english:
            switch self {
            case .concept:
                return "Concept Check"
            case .interview:
                return "Interview Style"
            case .practical:
                return "Practical Example"
            case .scale:
                return "Scale Design"
            case .enterprise:
                return "Enterprise Practice"
            case .review:
                return "Review Focus"
            }
        case .japanese:
            switch self {
            case .concept:
                return "概念チェック"
            case .interview:
                return "面接形式"
            case .practical:
                return "実践例"
            case .scale:
                return "スケール設計"
            case .enterprise:
                return "大規模運用"
            case .review:
                return "復習重視"
            }
        }
    }

    func text(language: AppLanguage) -> String {
        switch language {
        case .korean:
            switch self {
            case .concept:
                return "핵심 개념을 정확히 이해했는지 확인하는 짧은 질문을 내세요. 한 번에 하나의 개념만 다루세요."
            case .interview:
                return "기술 면접처럼 질문하세요. 단순 정의보다 이유, trade-off, 실제 적용 상황을 설명하게 만드세요."
            case .practical:
                return "실무 상황이나 작은 예제를 기반으로 질문하세요. 사용자가 개념을 적용해서 답하도록 만드세요."
            case .scale:
                return "스케일 인/아웃 관점에서 질문하세요. 트래픽 증가, 병목, 샤딩/파티셔닝, 캐시, 큐, 장애 격리, 비용 trade-off를 함께 설명하게 만드세요."
            case .enterprise:
                return "대기업 실무 관점에서 질문하세요. 운영 안정성, 배포/롤백, 모니터링, 보안, 권한, 데이터 정합성, 장애 대응, 팀 간 협업까지 고려하게 만드세요."
            case .review:
                return "이전 질문과 겹치지 않게 복습 질문을 내세요. 자주 틀릴 만한 부분과 헷갈리는 차이를 확인하세요."
            }
        case .english:
            switch self {
            case .concept:
                return "Ask a short question that checks whether the core concept is understood. Cover only one concept at a time."
            case .interview:
                return "Ask like a technical interview. Make the user explain reasons, trade-offs, and practical usage, not just definitions."
            case .practical:
                return "Ask from a real work scenario or a small example. Make the user apply the concept in the answer."
            case .scale:
                return "Ask from a scale-in/scale-out design perspective. Make the user explain traffic growth, bottlenecks, sharding/partitioning, caching, queues, failure isolation, and cost trade-offs."
            case .enterprise:
                return "Ask from a large-company production perspective. Make the user consider reliability, deployment/rollback, monitoring, security, permissions, data consistency, incident response, and cross-team collaboration."
            case .review:
                return "Ask a review question that does not overlap with previous questions. Check common mistakes and confusing differences."
            }
        case .japanese:
            switch self {
            case .concept:
                return "中心となる概念を正しく理解しているか確認する短い質問をしてください。一度に一つの概念だけを扱ってください。"
            case .interview:
                return "技術面接のように質問してください。定義だけでなく、理由、トレードオフ、実際の利用場面を説明させてください。"
            case .practical:
                return "実務の状況や小さな例をもとに質問し、概念を適用して答えられるようにしてください。"
            case .scale:
                return "スケールイン・アウトの設計観点から、トラフィック増加、ボトルネック、分割、キャッシュ、キュー、障害分離、コストを説明させてください。"
            case .enterprise:
                return "大規模な本番運用の観点から、信頼性、デプロイとロールバック、監視、セキュリティ、権限、整合性、障害対応、チーム連携を考慮させてください。"
            case .review:
                return "以前の質問と重ならない復習問題を出し、よくある間違いや混同しやすい違いを確認してください。"
            }
        }
    }
}

struct OpenAIUsage: Codable, Equatable {
    var inputTokens: Int
    var cachedInputTokens: Int
    var outputTokens: Int
    var totalTokens: Int
}

enum QuestionFormat: String, Codable, Equatable {
    case freeText = "FREE_TEXT"
    case multipleChoice = "MULTIPLE_CHOICE"
}

enum QuestionFormatPreference: String, Codable, CaseIterable, Equatable {
    case freeText = "FREE_TEXT"
    case multipleChoice = "MULTIPLE_CHOICE"
    case mixed = "MIXED"

    func title(strings: AppStrings) -> String {
        switch self {
        case .freeText: strings.freeTextQuestion
        case .multipleChoice: strings.multipleChoiceQuestion
        case .mixed: strings.mixedQuestionFormats
        }
    }
}

struct MultipleChoiceOption: Codable, Equatable, Identifiable {
    var id: String
    var text: String
    var count: Int? = nil
    var percentage: Double? = nil
}

struct MultipleChoiceQuestion: Codable, Equatable {
    var options: [MultipleChoiceOption]
    var selectedOptionId: String? = nil
    var totalParticipants: Int? = nil
    var correctOptionId: String? = nil
    var isCorrect: Bool? = nil
    var explanation: String? = nil

    var hasAnswered: Bool { selectedOptionId != nil }
    var submittedOption: MultipleChoiceOption? { options.first { $0.id == selectedOptionId } }

    func applyingParticipation(_ result: MultipleChoiceQuestion) -> MultipleChoiceQuestion {
        var merged = self
        let resultsByID = result.options.reduce(into: [String: MultipleChoiceOption]()) { $0[$1.id] = $1 }
        merged.options = options.map { option in
            var displayed = option
            displayed.count = resultsByID[option.id]?.count
            displayed.percentage = resultsByID[option.id]?.percentage
            return displayed
        }
        merged.selectedOptionId = result.selectedOptionId
        merged.totalParticipants = result.totalParticipants
        merged.correctOptionId = result.correctOptionId
        merged.isCorrect = result.isCorrect
        merged.explanation = result.explanation
        return merged
    }

    var hasValidOptions: Bool {
        (2...4).contains(options.count) && Set(options.map(\.id)).count == options.count &&
            options.allSatisfy { !$0.id.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

struct StudyAnswerDraft: Codable, Equatable {
    var text: String = ""
    var selectedOptionId: String? = nil
    var unsubmittedOptionID: String? = nil

    init(text: String = "", selectedOptionId: String? = nil, unsubmittedOptionID: String? = nil) {
        self.text = text
        self.selectedOptionId = selectedOptionId
        self.unsubmittedOptionID = unsubmittedOptionID
    }

    private enum CodingKeys: String, CodingKey { case text, selectedOptionId, unsubmittedOptionID }

    init(from decoder: Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode(String.self) {
            text = legacy
            selectedOptionId = nil
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            selectedOptionId = try container.decodeIfPresent(String.self, forKey: .selectedOptionId)
            unsubmittedOptionID = try container.decodeIfPresent(String.self, forKey: .unsubmittedOptionID)
        }
    }
}

struct QuestionItem: Codable, Equatable {
    var question: String
    var expectedAnswerHint: String?
    var createdAt: Date
    var questionFormat: QuestionFormat = .freeText
    var multipleChoice: MultipleChoiceQuestion? = nil

    var displaysSelectedChoice: Bool {
        guard questionFormat == .multipleChoice, let multipleChoice, multipleChoice.hasValidOptions else { return false }
        return multipleChoice.submittedOption != nil
    }

    init(question: String, expectedAnswerHint: String? = nil, createdAt: Date, questionFormat: QuestionFormat = .freeText, multipleChoice: MultipleChoiceQuestion? = nil) {
        self.question = question
        self.expectedAnswerHint = expectedAnswerHint
        self.createdAt = createdAt
        self.questionFormat = questionFormat
        self.multipleChoice = multipleChoice
    }

    private enum CodingKeys: String, CodingKey { case question, expectedAnswerHint, createdAt, questionFormat, multipleChoice }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        question = try container.decode(String.self, forKey: .question)
        expectedAnswerHint = try container.decodeIfPresent(String.self, forKey: .expectedAnswerHint)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        questionFormat = try container.decodeIfPresent(QuestionFormat.self, forKey: .questionFormat) ?? .freeText
        multipleChoice = try container.decodeIfPresent(MultipleChoiceQuestion.self, forKey: .multipleChoice)
    }
}

struct GradingResult: Codable, Equatable {
    var score: Int
    var isCorrect: Bool
    var feedback: String
    var explanation: String

    enum CodingKeys: String, CodingKey {
        case score
        case isCorrect
        case correct
        case feedback
        case explanation
    }

    init(score: Int, isCorrect: Bool, feedback: String, explanation: String) {
        self.score = score
        self.isCorrect = isCorrect
        self.feedback = feedback
        self.explanation = explanation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        score = try container.decode(Int.self, forKey: .score)
        isCorrect = try container.decodeIfPresent(Bool.self, forKey: .isCorrect)
            ?? container.decode(Bool.self, forKey: .correct)
        feedback = try container.decode(String.self, forKey: .feedback)
        explanation = try container.decode(String.self, forKey: .explanation)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(score, forKey: .score)
        try container.encode(isCorrect, forKey: .isCorrect)
        try container.encode(feedback, forKey: .feedback)
        try container.encode(explanation, forKey: .explanation)
    }
}

enum AnswerGradingStatus: String, Codable, Equatable {
    case queued = "QUEUED"
    case analyzingEvidence = "ANALYZING_EVIDENCE"
    case critiquing = "CRITIQUING"
    case judging = "JUDGING"
    case adjudicating = "ADJUDICATING"
    case completed = "COMPLETED"
    case failed = "FAILED"

    var isTerminal: Bool {
        self == .completed || self == .failed
    }
}

struct AnswerGradingProgressEvent: Codable, Equatable, Identifiable {
    var id: Int64
    var recordID: String
    var correlationID: String
    var status: AnswerGradingStatus
    var questionStatus: QuestionStatus?
    var errorMessage: String?
    var occurredAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case recordID = "recordId"
        case correlationID = "correlationId"
        case status
        case questionStatus
        case errorMessage
        case occurredAt
    }
}

struct AnswerGradingProcess: Codable, Equatable {
    var correlationID: String
    var recordID: String
    var status: AnswerGradingStatus
    var questionStatus: QuestionStatus?
    var terminal: Bool
    var pollAfterMilliseconds: Int?
    var events: [AnswerGradingProgressEvent]
    var errorMessage: String?
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case correlationID = "correlationId"
        case recordID = "recordId"
        case status
        case questionStatus
        case terminal
        case pollAfterMilliseconds = "pollAfterMs"
        case events
        case errorMessage
        case updatedAt
    }
}

enum LocalizedContentView: String, Codable {
    case localized
    case original
}

struct ContentLocalizationMetadata: Codable, Equatable {
    var sourceLanguage: String
    var requestedLanguage: String
    var displayLanguage: String
    var translationState: String
    var isTranslated: Bool
    var originalAvailable: Bool
    var translationReason: String

    var isPending: Bool {
        translationState == "PENDING"
    }

    private enum CodingKeys: String, CodingKey {
        case sourceLanguage
        case requestedLanguage
        case displayLanguage
        case translationState
        case isTranslated
        case originalAvailable
        case translationReason
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case translated
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        sourceLanguage = try container.decode(String.self, forKey: .sourceLanguage)
        requestedLanguage = try container.decode(String.self, forKey: .requestedLanguage)
        displayLanguage = try container.decode(String.self, forKey: .displayLanguage)
        translationState = try container.decode(String.self, forKey: .translationState)
        isTranslated = try container.decodeIfPresent(Bool.self, forKey: .isTranslated)
            ?? legacyContainer.decodeIfPresent(Bool.self, forKey: .translated)
            ?? false
        originalAvailable = try container.decode(Bool.self, forKey: .originalAvailable)
        translationReason = try container.decode(String.self, forKey: .translationReason)
    }
}

struct RecordLocalizationMetadata: Codable, Equatable {
    var question: ContentLocalizationMetadata
    var answer: ContentLocalizationMetadata?
    var aiResponse: ContentLocalizationMetadata?

    var containsTranslation: Bool {
        [question, answer, aiResponse].compactMap { $0 }.contains { $0.isTranslated }
    }

    var containsPendingTranslation: Bool {
        [question, answer, aiResponse].compactMap { $0 }.contains { $0.isPending }
    }
}

/// Localized presentation from a v2 read response; raw dates remain the source
/// for ordering. Never reuse text for a different answer or UI language.
struct StudyTimeDisplay: Codable, Equatable {
    var timestamp: Date
    var relativeText: String
    var language: String
    var generatedAt: Date

    func matchingText(timestamp: Date, language: AppLanguage?) -> String? {
        guard self.timestamp == timestamp,
              language == nil || self.language == language?.backendCode,
              !relativeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return relativeText
    }
}

struct StudyRecord: Codable, Equatable, Identifiable {
    var id: String
    var recordType: StudyRecordType
    var voiceRecord: VoiceRecordContent?
    var studyID: Int?
    var question: QuestionItem
    var answer: String?
    var gradingResult: GradingResult?
    var topic: String
    var difficulty: Difficulty?
    var answeredAt: Date?
    var timeDisplay: StudyTimeDisplay?
    var isPublic: Bool
    var likeCount: Int
    var commentCount: Int
    var viewCount: Int
    var gradingRequestID: String?
    var correlationID: String?
    var gradingStatus: AnswerGradingStatus?
    var gradingError: String?
    var questionStatus: QuestionStatus
    var gradingLastEventID: Int64?
    var localization: RecordLocalizationMetadata?
    var parentRecordID: String?
    var rootRecordID: String?
    var followUpDepth: Int
    var source: String

    var isFollowUp: Bool { isQuestion && (followUpDepth > 0 || source == "follow_up" || parentRecordID != nil) }
    var isCustomQuestion: Bool { isQuestion && source == "custom_question" }
    var isCompleted: Bool { isCompletedRecord || (isQuestion && !isDetachedLocalQuestion && hasFailedGrading && answer != nil) }
    var isSubmittedRecord: Bool {
        isCompleted || (isQuestion && !isDetachedLocalQuestion && questionStatus == .grading && answer != nil)
    }
    var isPendingStudyQuestion: Bool { isPendingQuestion }
    var hasFailedGrading: Bool { questionStatus == .failed || gradingStatus == .failed }
    var threadRootID: String { rootRecordID ?? id }

    enum CodingKeys: String, CodingKey {
        case id
        case recordType, voiceRecord
        case studyID = "studyId"
        case question
        case answer
        case gradingResult
        case topic
        case difficulty
        case answeredAt
        case timeDisplay
        case isPublic
        case likeCount
        case commentCount
        case viewCount
        case gradingRequestID = "gradingRequestId"
        case correlationID = "correlationId"
        case gradingStatus
        case gradingError
        case questionStatus
        case gradingLastEventID = "gradingLastEventId"
        case localization
        case parentRecordID = "parentRecordId"
        case rootRecordID = "rootRecordId"
        case followUpDepth
        case source
    }

    private enum BackendBooleanCodingKeys: String, CodingKey {
        case publicValue = "public"
        case questionFormat
        case multipleChoice
    }

    init(
        id: String = UUID().uuidString,
        studyID: Int? = nil,
        question: QuestionItem,
        answer: String? = nil,
        gradingResult: GradingResult? = nil,
        topic: String,
        difficulty: Difficulty?,
        answeredAt: Date? = nil,
        isPublic: Bool? = nil,
        likeCount: Int = 0,
        commentCount: Int = 0,
        viewCount: Int = 0,
        gradingRequestID: String? = nil,
        correlationID: String? = nil,
        gradingStatus: AnswerGradingStatus? = nil,
        gradingError: String? = nil,
        questionStatus: QuestionStatus? = nil,
        gradingLastEventID: Int64? = nil,
        localization: RecordLocalizationMetadata? = nil,
        recordType: StudyRecordType = .question,
        voiceRecord: VoiceRecordContent? = nil,
        parentRecordID: String? = nil,
        rootRecordID: String? = nil,
        followUpDepth: Int = 0,
        source: String = "manual",
        timeDisplay: StudyTimeDisplay? = nil
    ) {
        self.id = id
        self.recordType = recordType
        self.voiceRecord = voiceRecord
        self.studyID = studyID
        self.question = question
        self.answer = answer
        self.gradingResult = recordType == .voiceTutor || source == "custom_question" ? nil : gradingResult
        self.topic = topic
        self.difficulty = source == "custom_question" ? nil : difficulty
        self.answeredAt = answeredAt
        self.timeDisplay = timeDisplay
        self.isPublic = isPublic ?? (recordType == .question)
        self.likeCount = likeCount
        self.commentCount = commentCount
        self.viewCount = viewCount
        self.gradingRequestID = gradingRequestID ?? correlationID
        self.correlationID = correlationID ?? gradingRequestID
        self.gradingStatus = gradingStatus
        self.gradingError = gradingError
        self.questionStatus = recordType == .voiceTutor ? .completed : (questionStatus
            ?? (gradingResult != nil
                ? .graded
                : (self.gradingRequestID?.isEmpty == false || gradingStatus != nil ? .grading : .ungraded)))
        self.gradingLastEventID = gradingLastEventID
        self.localization = localization
        self.parentRecordID = parentRecordID
        self.rootRecordID = rootRecordID
        self.followUpDepth = followUpDepth
        self.source = source
        if isFollowUp { self.isPublic = false }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let backendBooleanContainer = try decoder.container(keyedBy: BackendBooleanCodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        recordType = try container.decodeIfPresent(StudyRecordType.self, forKey: .recordType) ?? .question
        voiceRecord = try container.decodeIfPresent(VoiceRecordContent.self, forKey: .voiceRecord)
        studyID = try container.decodeIfPresent(Int.self, forKey: .studyID)
        question = try container.decode(QuestionItem.self, forKey: .question)
        if let format = try backendBooleanContainer.decodeIfPresent(QuestionFormat.self, forKey: .questionFormat) { question.questionFormat = format }
        if let choices = try backendBooleanContainer.decodeIfPresent(MultipleChoiceQuestion.self, forKey: .multipleChoice) { question.multipleChoice = choices }
        answer = try container.decodeIfPresent(String.self, forKey: .answer)
        gradingResult = try container.decodeIfPresent(GradingResult.self, forKey: .gradingResult)
        topic = try container.decodeIfPresent(String.self, forKey: .topic) ?? ""
        difficulty = try container.decodeIfPresent(Difficulty.self, forKey: .difficulty) ?? Difficulty(level: 5)
        answeredAt = try container.decodeIfPresent(Date.self, forKey: .answeredAt)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? "manual"
        timeDisplay = try container.decodeIfPresent(StudyTimeDisplay.self, forKey: .timeDisplay)
        isPublic = try container.decodeIfPresent(Bool.self, forKey: .isPublic)
            ?? backendBooleanContainer.decodeIfPresent(Bool.self, forKey: .publicValue)
            ?? (recordType == .question && source != "custom_question")
        likeCount = try container.decodeIfPresent(Int.self, forKey: .likeCount) ?? 0
        commentCount = try container.decodeIfPresent(Int.self, forKey: .commentCount) ?? 0
        viewCount = try container.decodeIfPresent(Int.self, forKey: .viewCount) ?? 0
        let decodedGradingRequestID = try container.decodeIfPresent(String.self, forKey: .gradingRequestID)
        let decodedCorrelationID = try container.decodeIfPresent(String.self, forKey: .correlationID)
        gradingRequestID = decodedGradingRequestID ?? decodedCorrelationID
        correlationID = decodedCorrelationID ?? decodedGradingRequestID
        gradingStatus = try container.decodeIfPresent(AnswerGradingStatus.self, forKey: .gradingStatus)
        gradingError = try container.decodeIfPresent(String.self, forKey: .gradingError)
        questionStatus = try container.decodeIfPresent(QuestionStatus.self, forKey: .questionStatus)
            ?? (gradingResult != nil
                ? .graded
                : (gradingRequestID?.isEmpty == false || gradingStatus != nil ? .grading : .ungraded))
        gradingLastEventID = try container.decodeIfPresent(Int64.self, forKey: .gradingLastEventID)
        localization = try container.decodeIfPresent(RecordLocalizationMetadata.self, forKey: .localization)
        parentRecordID = try container.decodeIfPresent(String.self, forKey: .parentRecordID)
        rootRecordID = try container.decodeIfPresent(String.self, forKey: .rootRecordID)
        followUpDepth = try container.decodeIfPresent(Int.self, forKey: .followUpDepth) ?? 0
        if isFollowUp { isPublic = false }
        if isCustomQuestion { difficulty = nil; gradingResult = nil }
        if recordType == .voiceTutor {
            guard voiceRecord != nil, questionStatus == .completed, gradingResult == nil,
                  gradingRequestID == nil, gradingStatus == nil,
                  Int64(id).map({ $0 > 0 }) == true else {
                throw DecodingError.dataCorruptedError(
                    forKey: .recordType, in: container, debugDescription: "Invalid voice record contract."
                )
            }
        } else if voiceRecord != nil {
            throw DecodingError.dataCorruptedError(
                forKey: .recordType, in: container, debugDescription: "Question cannot contain a voice payload."
            )
        }
    }

    func asCommunityQuestion(author: CommunityUserProfile?) -> CommunityQuestion? {
        guard isPublic, canPublish else {
            return nil
        }

        return asQuestionBrowseQuestion(author: author)
    }

    func asQuestionBrowseQuestion(author: CommunityUserProfile?) -> CommunityQuestion {
        CommunityQuestion(
            id: id,
            question: question.question,
            answer: answer,
            gradingResult: gradingResult,
            topic: topic,
            difficultyLevel: difficulty?.level ?? 5,
            status: isVoiceRecord ? "completed" : "graded",
            source: isVoiceRecord ? "voice_tutor" : (isCustomQuestion ? source : "record"),
            createdAt: question.createdAt,
            answeredAt: answeredAt,
            author: author,
            likeCount: likeCount,
            commentCount: commentCount,
            viewCount: viewCount,
            isLikedByMe: false,
            localization: localization,
            recordType: recordType,
            voiceRecord: voiceRecord,
            timeDisplay: timeDisplay,
            questionFormat: question.questionFormat,
            multipleChoice: question.multipleChoice
        )
    }
}

enum StudyFollowUpPolicy {
    static let maximumDepth = 2

    static func orderedThread(containing record: StudyRecord, records: [StudyRecord]) -> [StudyRecord] {
        guard record.isQuestion else { return [record] }
        var byID: [String: StudyRecord] = [record.id: record]
        for candidate in records where candidate.isQuestion && candidate.threadRootID == record.threadRootID {
            byID[candidate.id] = candidate
        }
        return byID.values.sorted {
            if $0.followUpDepth != $1.followUpDepth { return $0.followUpDepth < $1.followUpDepth }
            return $0.question.createdAt < $1.question.createdAt
        }.prefix(maximumDepth + 1).map { $0 }
    }

    static func canRequest(after record: StudyRecord, thread: [StudyRecord]) -> Bool {
        record.isQuestion && !record.isDetachedLocalQuestion && !record.isCustomQuestion &&
            record.gradingResult != nil && record.questionStatus == .graded &&
            record.followUpDepth < maximumDepth &&
            !thread.contains { $0.followUpDepth > record.followUpDepth }
    }
}

enum StudyRecordScorePolicy {
    static func average(records: [StudyRecord]) -> Int? {
        let scores = records
            .filter { !$0.isFollowUp && !$0.isCustomQuestion }
            .compactMap(\.displayScore)
        guard !scores.isEmpty else { return nil }
        return Int((Double(scores.reduce(0, +)) / Double(scores.count)).rounded())
    }
}

enum QuestionStatus: String, Codable, Equatable {
    case ungraded = "UNGRADED"
    case grading = "GRADING"
    case graded = "GRADED"
    case failed = "FAILED"
    case skipped = "SKIPPED"
    case completed = "COMPLETED"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self).uppercased()
        guard let status = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported question status: \(value)"
            )
        }
        self = status
    }
}

struct CustomQuestionDraft: Codable, Equatable {
    var question = ""
    var answer = ""
    var language: AppLanguage
    var idempotencyKey = UUID().uuidString

    var canSave: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            question.utf16.count <= 4_000 && answer.utf16.count <= 12_000
    }
}

enum StudyDateDisplayFormatter {
    private static let absoluteThreshold: TimeInterval = 7 * 24 * 60 * 60

    static func relativeOrShortDateString(
        for date: Date,
        relativeTo referenceDate: Date = Date(),
        language: AppLanguage? = nil
    ) -> String {
        let locale = language?.locale ?? .autoupdatingCurrent

        if abs(referenceDate.timeIntervalSince(date)) >= absoluteThreshold {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = locale
            formatter.timeZone = .autoupdatingCurrent
            formatter.dateStyle = .short
            formatter.timeStyle = .none
            return formatter.string(from: date)
        }

        let relativeFormatter = RelativeDateTimeFormatter()
        relativeFormatter.locale = locale
        relativeFormatter.unitsStyle = .short
        return relativeFormatter.localizedString(for: date, relativeTo: referenceDate)
    }
}

enum StudyAnswerPresentationPolicy {
    enum State: Equatable {
        case awaitingAnswer
        case submitting
        case grading(AnswerGradingStatus)
        case completed
        case failed

        var allowsEditing: Bool {
            self == .awaitingAnswer
        }

        var isInProgress: Bool {
            switch self {
            case .submitting, .grading:
                true
            case .awaitingAnswer, .completed, .failed:
                false
            }
        }
    }

    static func submittedAnswer(for record: StudyRecord?) -> String? {
        guard let answer = record?.answer,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return answer
    }

    static func state(for record: StudyRecord?, isSubmitting: Bool = false) -> State {
        guard let record else {
            return .awaitingAnswer
        }
        guard record.isQuestion else { return .completed }
        if record.questionStatus == .skipped || record.questionStatus == .completed ||
            record.isCustomQuestion || record.questionStatus == .graded ||
            record.gradingResult != nil ||
            record.gradingStatus == .completed {
            return .completed
        }
        if record.hasFailedGrading {
            return .failed
        }
        if record.questionStatus == .grading,
           record.gradingStatus == nil {
            return .grading(.queued)
        }
        if let gradingStatus = record.gradingStatus, !gradingStatus.isTerminal {
            return .grading(gradingStatus)
        }
        if isSubmitting {
            return .submitting
        }
        if submittedAnswer(for: record) != nil ||
            !(record.gradingRequestID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .grading(.queued)
        }
        return .awaitingAnswer
    }

    static func shouldShowEditor(for record: StudyRecord?) -> Bool {
        guard record != nil else {
            return false
        }
        return state(for: record).allowsEditing
    }
}

struct DeletedStudyRecordMarker: Codable, Equatable, Identifiable {
    var recordID: String
    var normalizedQuestion: String
    var mergeKey: String
    var deletedAt: Date
    var recordType: StudyRecordType?

    var id: String {
        [recordID, mergeKey, String(deletedAt.timeIntervalSince1970)].joined(separator: "|")
    }

    init(record: StudyRecord, deletedAt: Date = Date()) {
        self.recordID = record.id
        self.normalizedQuestion = record.isQuestion ? Self.normalizedQuestionText(record.question.question) : ""
        self.mergeKey = Self.mergeKey(for: record)
        self.deletedAt = deletedAt
        self.recordType = record.recordType
    }

    func matches(_ record: StudyRecord) -> Bool {
        guard (recordType ?? .question) == record.recordType else { return false }
        if record.id == recordID { return true }
        if mergeKey.hasPrefix("record|") || record.isFollowUp || record.isCustomQuestion { return false }
        guard !record.isDetachedLocalQuestion, !recordID.hasPrefix("local-draft:") else { return false }
        guard (recordType ?? .question) == .question, record.isQuestion else { return false }
        return Self.mergeKey(for: record) == mergeKey ||
            Self.normalizedQuestionText(record.question.question) == normalizedQuestion
    }

    static func mergeKey(for record: StudyRecord) -> String {
        guard record.isQuestion else { return "record:\(record.id)" }
        if record.isFollowUp || record.isCustomQuestion { return "record|\(record.id)" }
        return [
            record.topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            record.difficulty.map { String($0.level) } ?? "",
            normalizedQuestionText(record.question.question)
        ].joined(separator: "|")
    }

    static func normalizedQuestionText(_ question: String) -> String {
        StudyRecordIdentityPolicy.normalizedQuestionText(question)
    }
}

enum TopicGrouping {
    static func displayTopic(for record: StudyRecord, fallback: String) -> String {
        displayTopic(record.topic, fallback: fallback)
    }

    static func displayTopic(_ topic: String, fallback: String) -> String {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func normalizedKey(for record: StudyRecord, fallback: String) -> String {
        normalizedKey(for: record.topic, fallback: fallback)
    }

    static func normalizedKey(for topic: String, fallback: String) -> String {
        let display = displayTopic(topic, fallback: fallback)
        let expanded = display
            .replacingOccurrences(
                of: "([a-z0-9])([A-Z])",
                with: "$1 $2",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: "([A-Za-z])([0-9])",
                with: "$1 $2",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: "([0-9])([A-Za-z])",
                with: "$1 $2",
                options: .regularExpression
            )
        let folded = expanded
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .lowercased()

        var key = ""
        for scalar in folded.unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            key.unicodeScalars.append(scalar)
        }

        return key.isEmpty ? "study" : key
    }

    static func preferredDisplayTopic(for records: [StudyRecord], fallback: String) -> String {
        var summaries: [String: (name: String, count: Int, latest: Date)] = [:]

        for record in records {
            let name = displayTopic(for: record, fallback: fallback)
            let latest = record.answeredAt ?? record.question.createdAt
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .lowercased()

            if let existing = summaries[key] {
                summaries[key] = (
                    name: existing.name,
                    count: existing.count + 1,
                    latest: max(existing.latest, latest)
                )
            } else {
                summaries[key] = (name: name, count: 1, latest: latest)
            }
        }

        return summaries.values.sorted {
            if $0.count != $1.count {
                return $0.count > $1.count
            }
            if $0.latest != $1.latest {
                return $0.latest > $1.latest
            }
            if $0.name.count != $1.name.count {
                return $0.name.count < $1.name.count
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }.first?.name ?? fallback
    }

    static func displayAliases(for records: [StudyRecord], fallback: String) -> [String] {
        let names = Set(records.map { displayTopic(for: $0, fallback: fallback) })
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

struct CloudSyncState: Codable, Equatable {
    var schemaVersion: Int
    var updatedAt: Date
    var apiKey: String?
    var apiKeyUpdatedAt: Date?
    var settings: StudySettings
    var currentQuestion: QuestionItem?
    var questionHistory: [QuestionItem]
    var lastAnswer: String
    var gradingResult: GradingResult?
    var isRunning: Bool
    var hasCompletedOnboarding: Bool
    var studyRecords: [StudyRecord]
    var deletedStudyRecordMarkers: [DeletedStudyRecordMarker]
    var studyRecordsClearedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case apiKey
        case apiKeyUpdatedAt
        case settings
        case currentQuestion
        case questionHistory
        case lastAnswer
        case gradingResult
        case isRunning
        case hasCompletedOnboarding
        case studyRecords
        case deletedStudyRecordMarkers
        case studyRecordsClearedAt
    }

    init(
        schemaVersion: Int = 3,
        updatedAt: Date,
        apiKey: String? = nil,
        apiKeyUpdatedAt: Date? = nil,
        settings: StudySettings,
        currentQuestion: QuestionItem?,
        questionHistory: [QuestionItem],
        lastAnswer: String,
        gradingResult: GradingResult?,
        isRunning: Bool,
        hasCompletedOnboarding: Bool,
        studyRecords: [StudyRecord],
        deletedStudyRecordMarkers: [DeletedStudyRecordMarker] = [],
        studyRecordsClearedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.apiKey = apiKey
        self.apiKeyUpdatedAt = apiKeyUpdatedAt
        self.settings = settings
        self.currentQuestion = currentQuestion
        self.questionHistory = questionHistory
        self.lastAnswer = lastAnswer
        self.gradingResult = gradingResult
        self.isRunning = isRunning
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.studyRecords = studyRecords
        self.deletedStudyRecordMarkers = deletedStudyRecordMarkers
        self.studyRecordsClearedAt = studyRecordsClearedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey)
        apiKeyUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .apiKeyUpdatedAt)
        settings = try container.decode(StudySettings.self, forKey: .settings)
        currentQuestion = try container.decodeIfPresent(QuestionItem.self, forKey: .currentQuestion)
        questionHistory = try container.decodeIfPresent([QuestionItem].self, forKey: .questionHistory) ?? []
        lastAnswer = try container.decodeIfPresent(String.self, forKey: .lastAnswer) ?? ""
        gradingResult = try container.decodeIfPresent(GradingResult.self, forKey: .gradingResult)
        isRunning = try container.decodeIfPresent(Bool.self, forKey: .isRunning) ?? false
        hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
        studyRecords = try container.decodeIfPresent([StudyRecord].self, forKey: .studyRecords) ?? []
        deletedStudyRecordMarkers = try container.decodeIfPresent(
            [DeletedStudyRecordMarker].self,
            forKey: .deletedStudyRecordMarkers
        ) ?? []
        studyRecordsClearedAt = try container.decodeIfPresent(Date.self, forKey: .studyRecordsClearedAt)
    }
}

struct AppLogEntry: Codable, Equatable, Identifiable {
    var id: String
    var createdAt: Date
    var level: LogLevel
    var message: String

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        level: LogLevel,
        message: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.level = level
        self.message = message
    }
}

struct AppLogPage: Equatable {
    var entries: [AppLogEntry]
    var totalCount: Int
    var page: Int
    var pageSize: Int

    var pageCount: Int {
        let sanitizedPageSize = max(1, pageSize)
        return max(1, (totalCount + sanitizedPageSize - 1) / sanitizedPageSize)
    }
}

struct APITrafficLogEntry: Equatable, Identifiable {
    var id: String
    var createdAt: Date
    var method: String
    var url: String
    var statusCode: Int?
    var durationMS: Double
    var requestHeaders: String
    var requestBody: String
    var responseBody: String
    var error: String?
    var isError: Bool

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        method: String,
        url: String,
        statusCode: Int? = nil,
        durationMS: Double = 0,
        requestHeaders: String = "",
        requestBody: String = "",
        responseBody: String = "",
        error: String? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.durationMS = durationMS
        self.requestHeaders = requestHeaders
        self.requestBody = requestBody
        self.responseBody = responseBody
        self.error = error
        self.isError = isError
    }
}

extension APITrafficLogEntry {
    var headerSummary: String {
        statusCode.map { "\(method) \(url) [\($0)]" } ?? "\(method) \(url)"
    }

    var shortError: String {
        error ?? "No error"
    }

    var durationText: String {
        String(format: "%.0fms", durationMS)
    }

    var compactSummary: String {
        "\(headerSummary) in \(durationText)"
    }
}

enum APITrafficNotification {
    static let didReceiveLog = Notification.Name("studyAPITrafficDidReceiveLog")
    static let userInfoKey = "studyAPITrafficLogEntry"
}

enum BackendAuthorizationNotification {
    static let didReceiveUnauthorized = Notification.Name("studyBackendDidReceiveUnauthorized")
    static let requestIdentityUserInfoKey = "studyBackendUnauthorizedRequestIdentity"
}

// Deliberately in-memory only: never serialize or log request credentials.
// An old request's 401 must not invalidate a newly signed-in account.
struct BackendUnauthorizedRequestIdentity: Equatable, Sendable {
    private var deviceID: String
    private var clientSecret: String
    private var authorization: String?

    init?(request: URLRequest) {
        guard let deviceID = request.value(forHTTPHeaderField: "X-Device-Id"),
              !deviceID.isEmpty,
              let clientSecret = request.value(forHTTPHeaderField: "X-Client-Secret"),
              !clientSecret.isEmpty else {
            return nil
        }
        self.deviceID = deviceID
        self.clientSecret = clientSecret
        authorization = request.value(forHTTPHeaderField: "Authorization")
    }

    func matches(registration: RemotePushRegistration?) -> Bool {
        guard let registration,
              registration.deviceID == deviceID,
              registration.clientSecret == clientSecret else {
            return false
        }
        // Use the actual stored token, not hasAccessToken: expiry can change
        // while an otherwise-current request is in flight.
        let currentAuthorization = registration.accessToken.flatMap { token in
            token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : "Bearer \(token)"
        }
        return authorization == currentAuthorization
    }
}

enum BackendServiceStatus: String, Codable, Equatable {
    case operational = "OPERATIONAL"
    case maintenance = "MAINTENANCE"
}

struct BackendServiceAvailability: Codable, Equatable {
    var status: BackendServiceStatus
    var maintenanceID: Int?
    var title: String?
    var message: String?
    var startsAt: Date?
    var endsAt: Date?
    var retryAfterSeconds: Int?
    var checkedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case status
        case maintenanceID = "maintenanceId"
        case title
        case message
        case startsAt
        case endsAt
        case retryAfterSeconds
        case checkedAt
    }

    init(
        status: BackendServiceStatus,
        maintenanceID: Int?,
        title: String?,
        message: String?,
        startsAt: Date?,
        endsAt: Date?,
        retryAfterSeconds: Int?,
        checkedAt: Date?
    ) {
        self.status = status
        self.maintenanceID = maintenanceID
        self.title = title
        self.message = message
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.retryAfterSeconds = retryAfterSeconds
        self.checkedAt = checkedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decode(BackendServiceStatus.self, forKey: .status)
        maintenanceID = try? container.decode(Int.self, forKey: .maintenanceID)
        title = try? container.decode(String.self, forKey: .title)
        message = try? container.decode(String.self, forKey: .message)
        startsAt = try? container.decode(Date.self, forKey: .startsAt)
        endsAt = try? container.decode(Date.self, forKey: .endsAt)
        retryAfterSeconds = try? container.decode(Int.self, forKey: .retryAfterSeconds)
        checkedAt = try? container.decode(Date.self, forKey: .checkedAt)
    }

    var isUnderMaintenance: Bool {
        status == .maintenance
    }

    static var operational: BackendServiceAvailability {
        BackendServiceAvailability(
            status: .operational,
            maintenanceID: nil,
            title: nil,
            message: nil,
            startsAt: nil,
            endsAt: nil,
            retryAfterSeconds: nil,
            checkedAt: Date()
        )
    }
}

enum BackendAppUpdateMode: String, Codable, Equatable {
    case force = "FORCE"
    case optional = "OPTIONAL"
}

enum BackendAppUpdateEvent: String, Codable {
    case shown = "SHOWN"
    case dismissed = "DISMISSED"
    case appStoreOpened = "APP_STORE_OPENED"
}

enum BackendAppControlEventType: String, Codable {
    case versionObserved = "VERSION_OBSERVED"
    case policyEvaluated = "POLICY_EVALUATED"
    case promptShown = "PROMPT_SHOWN"
    case dismissed = "DISMISSED"
    case storeOpened = "STORE_OPENED"
    case updated = "UPDATED"
    case maintenanceShown = "MAINTENANCE_SHOWN"
    case maintenanceBypassed = "MAINTENANCE_BYPASSED"
}

struct BackendAppControlEventRequest: Codable {
    var eventID: String
    var event: BackendAppControlEventType
    var platform: String
    var channel: AppControlDistributionChannel
    var currentVersion: String
    var currentBuild: String
    var policyID: String?
    var policyRevision: Int64?
    var campaignID: Int64?
    var evaluatedAction: String?
    var occurredAt: Date

    private enum CodingKeys: String, CodingKey {
        case eventID = "eventId"
        case event
        case platform
        case channel
        case currentVersion
        case currentBuild
        case policyID = "policyId"
        case policyRevision
        case campaignID = "campaignId"
        case evaluatedAction
        case occurredAt
    }
}

struct BackendAppUpdateDecision: Codable, Equatable, Identifiable {
    var updateAvailable: Bool
    var shouldPresent: Bool
    var campaignID: Int64?
    var mode: BackendAppUpdateMode?
    var targetVersion: String?
    var targetBuild: String?
    var title: String?
    var message: String?
    var appStoreURL: String?

    var id: Int64 { campaignID ?? -1 }
    var isForced: Bool { mode == .force }

    private enum CodingKeys: String, CodingKey {
        case updateAvailable
        case shouldPresent
        case campaignID = "campaignId"
        case mode
        case targetVersion
        case targetBuild
        case title
        case message
        case appStoreURL = "appStoreUrl"
    }
}

enum LogLevel: String, Codable, CaseIterable {
    case info
    case warning
    case error

    var displayName: String {
        switch self {
        case .info:
            "Info"
        case .warning:
            "Warning"
        case .error:
            "Error"
        }
    }
}

extension Difficulty {
    func displayName(language: AppLanguage) -> String {
        switch language {
        case .korean:
            return displayName
        case .english:
            return "Level \(level)/10"
        case .japanese:
            return "レベル \(level)/10"
        }
    }
}

enum AppLegalLinks {
    static func termsOfServiceURL(language: AppLanguage) -> URL {
        switch language {
        case .korean:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/terms-2026-07-30.html")!
        case .english:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/en/terms-2026-07-30.html")!
        case .japanese:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/ja/terms-2026-07-30.html")!
        }
    }

    static func privacyPolicyURL(language: AppLanguage) -> URL {
        switch language {
        case .korean:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/privacy-2026-08-25.html")!
        case .english:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/en/privacy-2026-08-25.html")!
        case .japanese:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/ja/privacy-2026-08-25.html")!
        }
    }

    static func infoNotificationURL(language: AppLanguage) -> URL {
        switch language {
        case .korean:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/terms-2026-07-30.html#notifications")!
        case .english:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/en/terms-2026-07-30.html#notifications")!
        case .japanese:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/ja/terms-2026-07-30.html#notifications")!
        }
    }

    static func marketingNotificationURL(language: AppLanguage) -> URL {
        switch language {
        case .korean:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/marketing-consent-2026-07-30.html")!
        case .english:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/en/marketing-consent-2026-07-30.html")!
        case .japanese:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/ja/marketing-consent-2026-07-30.html")!
        }
    }

    static func nightMarketingNotificationURL(language: AppLanguage) -> URL {
        switch language {
        case .korean:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/marketing-consent-2026-07-30.html#channel")!
        case .english:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/en/marketing-consent-2026-07-30.html#channel")!
        case .japanese:
            return URL(string: "https://ghkdqhrbals.github.io/buddy-studdy/ja/marketing-consent-2026-07-30.html#channel")!
        }
    }
}

/// Display policy for the deliberately high per-user voice allowance used as
/// an effectively-unlimited account override. Only this exact server value is
/// rendered as unlimited; ordinary large quotas retain their real duration.
enum VoiceTutorQuotaPresentation {
    static let unlimitedLimitSeconds = 31_536_000

    static func isUnlimited(limitSeconds: Int) -> Bool {
        limitSeconds == unlimitedLimitSeconds
    }
}

struct AppStrings {
    var language: AppLanguage

    private func text(_ korean: String, _ english: String, _ japanese: String? = nil) -> String {
        switch language {
        case .korean:
            korean
        case .english:
            english
        case .japanese:
            japanese ?? JapaneseAppStrings.translation(for: english)
        }
    }

    var viewLearningThread: String { text("학습 대화 이어보기", "Continue learning thread", "学習の会話を続ける") }
    var questionFormat: String { text("질문 형식", "Question format", "問題の形式") }
    var freeTextQuestion: String { text("주관식", "Written answer", "記述式") }
    var multipleChoiceQuestion: String { text("객관식", "Multiple choice", "選択式") }
    var mixedQuestionFormats: String { text("혼합", "Mixed", "ミックス") }
    var questionFormatHelp: String { text("예약·새 질문에 적용됩니다. 혼합은 두 형식을 같은 확률로 생성합니다.", "Applies to scheduled and new questions. Mixed gives both formats an equal chance.", "定期配信と新しい問題に適用されます。ミックスは両方の形式を同じ確率で生成します。") }
    var submitChoice: String { text("답변 제출", "Submit answer", "回答を送信") }
    var selectedAnswer: String { text("내 선택", "Your choice", "自分の回答") }
    var answerExpanded: String { text("펼쳐짐", "Expanded", "展開中") }
    var answerCollapsed: String { text("접힘", "Collapsed", "折りたたみ中") }
    var selectedAnswerIsCorrect: String { text("선택한 답이 정답입니다.", "Your answer is correct.", "選んだ回答は正解です。") }
    var correctAnswer: String { text("정답", "Correct answer", "正解") }
    var choiceUnavailable: String { text("선택지를 불러오지 못했습니다. 다시 시도하세요.", "Could not load the options. Please retry.", "選択肢を読み込めませんでした。もう一度お試しください。") }
    var choiceSubmissionFailed: String { text("답변을 확인하지 못했습니다. 같은 선택으로 다시 시도하세요.", "Could not confirm your answer. Retry the same choice.", "回答を確認できませんでした。同じ選択肢で再試行してください。") }
    var signInToChoose: String { text("로그인하고 답변하기", "Sign in to answer", "ログインして回答する") }
    func quizParticipants(_ count: Int) -> String {
        if count == 1 { return text("1명 참여", "1 participant", "1人が回答") }
        return text("\(count)명 참여", "\(count) participants", "\(count)人が回答")
    }
    func quizOptionCount(_ count: Int) -> String {
        if count == 1 { return text("1명", "1 person", "1人") }
        return text("\(count)명", "\(count) people", "\(count)人")
    }

    var followUpQuestion: String { text("꼬리질문 받기", "Get a follow-up", "追加問題を受け取る") }
    var customPublicDefault: String { text("새 질문과 답변 기본 공개", "Make new Q&A public", "新しい質問と回答を公開") }
    var getQuestion: String { text("질문 받기", "Get a question", "質問を受け取る") }
    var writeOwnQA: String { text("직접 작성", "Write your own", "自分で書く") }
    var customRecordDestination: String { text("저장할 스터디 선택", "Choose a study", "保存先の学習を選択") }
    var editCustomQuestion: String { text("수정", "Edit", "編集") }
    var customQuestionUpdateFailed: String { text("수정 내용을 저장하지 못했습니다. 다시 시도해 주세요.", "Couldn’t save changes. Please try again.", "変更を保存できませんでした。もう一度お試しください。") }
    var customQuestionPrompt: String { text("학습할 질문", "Question to study", "学習する問題") }
    var customQuestionAnswer: String { text("내가 작성한 답변", "Your answer", "自分で書いた回答") }
    var customQuestionSaved: String { text("저장했습니다.", "Saved.", "保存しました。") }
    var followUpLimitReached: String { text("이 문제의 꼬리질문 2회를 모두 마쳤습니다.", "You have completed both follow-ups for this question.", "この問題の追加学習を2回とも完了しました。") }
    var followUpUnavailable: String { text("가장 최근 답변의 채점을 마친 뒤 이어 풀 수 있습니다.", "Finish grading the latest answer to continue.", "最新の回答の採点が完了すると続けられます。") }
    var studyThreadLoadFailed: String { text("이전 대화를 불러오지 못했습니다.", "Could not load the earlier conversation.", "前の会話を読み込めませんでした。") }
    var extraPractice: String { text("추가 학습", "Extra practice", "追加学習") }
    var skippedFollowUp: String { text("건너뛴 꼬리질문", "Skipped follow-up", "スキップした追加問題") }
    var originalQuestion: String { text("원래 질문", "Original question", "元の問題") }
    func followUpTurn(_ depth: Int) -> String { text("꼬리질문 \(depth)/2", "Follow-up \(depth)/2", "追加問題 \(depth)/2") }

    var showOriginal: String { text("원문 보기", "Show original", "原文を見る") }
    var updateNow: String { text("지금 업데이트", "Update now", "今すぐアップデート") }
    var updateLater: String { text("나중에", "Later", "あとで") }
    var updateRequired: String { text("필수 업데이트", "Update required", "アップデートが必要です") }
    var showTranslation: String { text("번역 보기", "View translation", "翻訳を見る") }
    var translatedIntoLanguage: String {
        text(
            "한국어로 번역됨",
            "Translated into English",
            "日本語に翻訳済み"
        )
    }

    var gradingQueued: String { text("답변을 접수했습니다. 채점을 준비하고 있습니다.", "Answer received. Preparing to grade.", "回答を受け付けました。採点を準備しています。") }
    var gradingAnalyzing: String { text("답변의 근거를 분석하고 있습니다.", "Analyzing answer evidence.") }
    var gradingCritiquing: String { text("답변의 오류와 누락을 검토하고 있습니다.", "Reviewing errors and omissions.") }
    var gradingJudging: String { text("채점 기준에 따라 판정하고 있습니다.", "Judging against the rubric.") }
    var gradingAdjudicating: String { text("판정 결과를 다시 검증하고 있습니다.", "Verifying the grading decision.") }
    var gradingCompleted: String { text("채점이 완료됐습니다.", "Grading completed.") }
    var gradingInProgressLabel: String { text("채점 중", "Grading", "採点中") }
    var gradingFailedLabel: String { text("채점 실패", "Grading failed", "採点失敗") }
    var savedAnswerGradingFailed: String { text("답변은 저장됐지만 채점을 완료하지 못했습니다.", "Your answer was saved, but grading could not be completed.", "回答は保存されましたが、採点を完了できませんでした。") }
    var gradingFailed: String { text("채점을 완료하지 못했습니다. 다시 시도해 주세요.", "Grading could not be completed. Please try again.") }
    var answerAlreadySubmitted: String {
        text(
            "이미 제출한 답변입니다. 현재 채점 상태를 불러옵니다.",
            "This answer was already submitted. Loading its grading status.",
            "この回答はすでに送信されています。採点状況を読み込みます。"
        )
    }
    var questionGenerationCompleted: String {
        text("새 질문이 준비됐습니다.", "Your new question is ready.")
    }
    var questionGenerationCompletedWhileDrafting: String {
        text(
            "새 질문이 준비됐지만 작성 중인 답변은 유지했습니다.",
            "Your new question is ready. Your current draft was kept."
        )
    }

    var tabStudy: String { text("학습", "Study") }
    var tabHome: String { text("홈", "Home") }
    var tabSettings: String { text("설정", "Settings") }
    var tabRecords: String { text("기록", "Records") }
    var tabStatistics: String { text("통계", "Stats") }
    var myStudyLoginBenefit: String {
        text(
            "로그인하면 학습 주제와 질문 설정을 기기 간에 이어서 관리할 수 있습니다.",
            "Sign in to keep study topics and question settings synced across devices."
        )
    }
    var myStudyGuestPreviewTitle: String { text("내 방식대로 만드는 학습 공간", "A study space built your way") }
    var myStudyGuestPreviewSubtitle: String {
        text(
            "주제마다 난이도와 질문 방식을 정하고, 필요한 공부를 한곳에서 이어가세요.",
            "Set the difficulty and question style for each topic, then keep everything in one place."
        )
    }
    var myStudyGuestTopicOne: String { text("아키텍처 연습 · 레벨 6", "Architecture practice · Level 6") }
    var myStudyGuestTopicTwo: String { text("메시징 시스템 · 레벨 7", "Messaging systems · Level 7") }
    var myStudyGuestTopicThree: String { text("서비스 경계 · 레벨 7", "Service boundaries · Level 7") }
    var myStudyGuestLoginTitle: String { text("첫 학습 주제를 만들어보세요", "Create your first study topic") }
    var myStudyGuestLoginSubtitle: String {
        text(
            "로그인하면 주제 설정과 진행 상황이 계정에 안전하게 저장됩니다.",
            "Sign in to safely keep topic settings and progress with your account."
        )
    }
    var recordsLoginBenefit: String {
        text(
            "학습할수록 나만의 기록이 차곡차곡 쌓입니다.",
            "Your personal record grows with every study session."
        )
    }
    var statisticsLoginBenefit: String {
        text(
            "주제별 변화와 학습 흐름을 한눈에 확인할 수 있습니다.",
            "See topic progress and learning patterns at a glance."
        )
    }
    var myStudyLoginAction: String { text("내 학습 시작하기", "Start My Studies") }
    var recordsLoginAction: String { text("기록 이어가기", "Continue My Records") }
    var statisticsLoginAction: String { text("성장 확인하기", "See My Progress") }
    var recordsGuestPreviewTitle: String { text("꾸준히 쌓이는 학습 기록", "A learning record that grows with you") }
    var recordsGuestPreviewSubtitle: String {
        text(
            "공부할수록 지난 질문과 답변을 더 자세히 돌아볼 수 있어요.",
            "The more you study, the more of your questions and answers you can revisit."
        )
    }
    var statisticsGuestPreviewTitle: String { text("성장을 한눈에", "See your growth at a glance") }
    var statisticsGuestPreviewSubtitle: String {
        text(
            "주제별 답변 수와 레벨, 평균 점수를 확인하세요.",
            "See your answer count, level, and average score for each topic.",
            "トピックごとの回答数、レベル、平均点を確認できます。"
        )
    }
    var guestWeeklySummary: String { text("이번 주 요약", "This week") }
    var guestStudyDays: String { text("학습일", "Study days") }
    var guestActivities: String { text("총 활동", "Activities") }
    var guestAverageScore: String { text("평균 점수", "Average") }
    var guestTopicCount: String { text("학습 주제", "Topics") }
    var learningActivity: String { text("학습 활동", "Learning activity") }
    var recentLearningRecords: String { text("최근 학습 기록", "Recent learning records") }
    var topicGrowthOverview: String { text("주제별 성장", "Growth by topic") }
    var learningRhythmSettings: String { text("학습 리듬", "Learning rhythm") }
    var appEnvironmentSettings: String { text("앱 환경", "App preferences") }
    var appearanceSettings: String { text("화면 모드", "Appearance", "表示モード") }
    var appearanceSettingsHelp: String {
        text("선택하면 바로 적용돼요. 시스템은 기기 설정을 따라요.",
             "Changes apply immediately. System follows your device settings.",
             "選ぶとすぐに反映されます。システムは端末の設定に従います。")
    }
    func appearanceName(_ appearance: AppAppearance) -> String {
        switch appearance {
        case .system: text("시스템", "System", "システム")
        case .light: text("라이트", "Light", "ライト")
        case .dark: text("다크", "Dark", "ダーク")
        }
    }
    var dataSyncSettings: String { text("데이터 동기화", "Data sync") }
    var enabledStatus: String { text("켜짐", "On") }
    var disabledStatus: String { text("꺼짐", "Off") }
    var guestRecentRecords: String { text("최근 기록 미리보기", "Recent record preview") }
    var guestTopicProgress: String { text("주제별 성장 미리보기", "Topic progress preview") }
    var guestPreviewRecordTopicOne: String { text("시스템 설계", "System Design") }
    var guestPreviewRecordTopicTwo: String { "Kafka" }
    var guestPreviewRecordTopicThree: String { "Microservice Architecture" }
    var guestPreviewRecordQuestionOne: String {
        text(
            "확장 가능한 시스템의 병목을 찾아보세요.",
            "Identify a bottleneck in a scalable system."
        )
    }
    var guestPreviewRecordQuestionTwo: String {
        text(
            "Kafka 파티션과 컨슈머 그룹의 관계를 설명해보세요.",
            "Explain how Kafka partitions relate to consumer groups."
        )
    }
    var guestPreviewRecordQuestionThree: String {
        text(
            "서비스 경계와 데이터 소유권을 어떻게 나눌지 설명해보세요.",
            "Explain how you would divide service boundaries and data ownership."
        )
    }
    var guestPreviewProgressOne: String { text("안정적으로 향상 중", "Improving steadily") }
    var guestPreviewProgressTwo: String { text("조금 더 연습하면 좋아요", "A little more practice") }
    var guestPreviewProgressThree: String { text("꾸준히 유지 중", "Holding steady") }
    var recordsGuestLoginTitle: String { text("계정으로 기록을 안전하게 이어가세요", "Keep your records safe with an account") }
    var recordsGuestLoginSubtitle: String {
        text(
            "여러 기기에서도 이어서 학습하고 모든 기록을 보관할 수 있어요.",
            "Continue on any device and keep your full learning history."
        )
    }
    var statisticsGuestLoginTitle: String { text("나만의 학습 흐름을 이어가세요", "Keep your learning progress with you") }
    var statisticsGuestLoginSubtitle: String {
        text(
            "로그인하면 주제별 변화와 학습 통계를 안전하게 보관해요.",
            "Sign in to safely keep topic progress and learning statistics."
        )
    }
    var loading: String { text("불러오는 중", "Loading") }
    var membershipPlansUnavailable: String {
        text(
            "현재 이용 가능한 멤버십이 없습니다.",
            "No memberships are available right now.",
            "現在利用できるメンバーシップはありません。"
        )
    }
    var retry: String { text("다시 시도", "Retry") }
    var serviceTemporarilyUnavailable: String {
        text(
            "서비스가 잠시 불안정합니다. 잠시 후 다시 시도하세요.",
            "The service is temporarily unavailable. Please try again shortly."
        )
    }
    var invalidServerResponse: String {
        text(
            "서버 응답을 확인할 수 없습니다. 잠시 후 다시 시도하세요.",
            "The server response could not be read. Please try again shortly."
        )
    }
    var responseDataUnreadable: String {
        text(
            "응답 데이터를 읽을 수 없습니다. 잠시 후 다시 시도하세요.",
            "The response data could not be read. Please try again shortly."
        )
    }
    var networkUnavailableRetry: String {
        text(
            "인터넷 연결을 확인한 뒤 다시 시도하세요.",
            "Check your internet connection and try again."
        )
    }
    var requestTimedOutRetry: String {
        text(
            "응답이 지연되고 있습니다. 잠시 후 다시 시도하세요.",
            "The response is taking longer than expected. Please try again shortly."
        )
    }
    var monthlyQuestionQuota: String { text("월간 질문", "Monthly questions") }
    var monthlyQuotaReached: String { text("이번 달 질문 한도에 도달했습니다.", "You have reached this month's question limit.") }
    var voiceTutorTitle: String { text("버디", "Buddy", "バディ") }
    var voiceTutorSubtitle: String {
        text(
            "선택한 주제로 말하며 배우고, 학습 요약을 기록하세요.",
            "Learn by speaking about a topic and keep a summary of each session.",
            "選んだトピックについて話しながら学び、学習要約を記録します。"
        )
    }
    var voiceTutorSelectTopic: String { text("대화할 주제", "Conversation topic", "会話するトピック") }
    var voiceTutorNoTopics: String {
        text(
            "먼저 학습 주제를 만들어 주세요.",
            "Create a study topic first.",
            "まず学習トピックを作成してください。"
        )
    }
    var voiceTutorStart: String { text("음성 학습 시작", "Start voice session", "音声学習を開始") }
    var voiceTutorRecentSessions: String { text("최근 음성 학습", "Recent voice sessions", "最近の音声学習") }
    var voiceTutorNoSessions: String {
        text(
            "아직 저장된 음성 학습이 없습니다.",
            "No voice sessions have been saved yet.",
            "保存された音声学習はまだありません。"
        )
    }
    var voiceTutorProRequired: String { text("Plus·Pro 기능", "Available with Plus and Pro", "Plus・Proの機能") }
    var voiceTutorProRequiredMessage: String {
        text(
            "Plus와 Pro에서 버디와 음성으로 대화하고 학습 결과를 기록할 수 있습니다.",
            "With Plus or Pro, you can talk with Buddy and save the learning result.",
            "PlusとProではバディと音声で会話し、学習結果を保存できます。"
        )
    }
    var voiceTutorUpgrade: String { text("멤버십 살펴보기", "Explore memberships", "メンバーシップを見る") }
    var voiceTutorMonthlyUsage: String { text("월간 음성 시간", "Monthly voice time", "月間音声時間") }
    var voiceTutorServiceUnavailable: String {
        text(
            "현재 버디 음성 대화를 이용할 수 없습니다. 서비스가 제공되면 다시 시작할 수 있어요.",
            "Buddy voice conversations are currently unavailable. You can start again when the service is available.",
            "現在、バディの音声会話は利用できません。サービスが利用可能になったら再開できます。"
        )
    }
    var voiceTutorQuotaReached: String {
        text(
            "이번 달 음성 학습 시간을 모두 사용했습니다.",
            "You have used all voice time for this month.",
            "今月の音声学習時間をすべて使用しました。"
        )
    }
    var voiceTutorActiveSessionPending: String {
        text(
            "기존 음성 학습을 정리하고 있습니다. 잠시 후 새로고침해 주세요.",
            "A previous voice session is being finalized. Refresh again shortly.",
            "前回の音声学習を終了処理中です。しばらくしてから更新してください。"
        )
    }
    var voiceTutorConnecting: String { text("버디와 연결하는 중", "Connecting to Buddy", "バディに接続中") }
    var voiceTutorListening: String { text("듣고 있어요", "Listening", "聞いています") }
    var voiceTutorSpeaking: String { text("버디가 말하고 있어요", "Buddy is speaking", "バディが話しています") }
    var voiceTutorEnding: String { text("학습을 정리하는 중", "Wrapping up the session", "学習をまとめています") }
    var voiceTutorEnded: String { text("음성 학습 완료", "Voice session complete", "音声学習が完了しました") }
    var voiceTutorLiveCaptions: String { text("실시간 대화", "Live conversation", "リアルタイム会話") }
    var voiceTutorNoTranscript: String {
        text("저장된 대화가 없습니다.", "No transcript was saved.", "保存された会話はありません。")
    }
    var voiceTutorYou: String { text("나", "You", "自分") }
    var voiceTutorTeacher: String { text("버디", "Buddy", "バディ") }
    var voiceTutorMute: String { text("음소거", "Mute", "ミュート") }
    var voiceTutorUnmute: String { text("음소거 해제", "Unmute", "ミュート解除") }
    var voiceTutorEndSession: String { text("학습 종료", "End session", "学習を終了") }
    var voiceTutorCallTitle: String { text("음성 대화", "Conversation", "音声対話") }
    var voiceTutorCallStart: String { text("대화하기", "Start conversation", "対話する") }
    var voiceTutorCallConnecting: String { text("연결 중", "Connecting", "接続中") }
    var voiceTutorCallListening: String { text("듣는 중", "Listening", "聞いています") }
    var voiceTutorInputRepeat: String { text("다시 말해 주세요", "Please say that again", "もう一度話してください") }
    var voiceTutorAnswerFinish: String { text("답변 종료", "Finish answer", "回答を終える") }
    var voiceTutorAnswerSubmit: String { text("제출", "Submit", "送信") }
    var voiceTutorAnswerSkip: String { text("이 질문 건너뛰기", "Skip this question", "この問題をスキップ") }
    var voiceTutorLearningCancel: String { text("학습 취소", "Cancel exercise", "学習をキャンセル") }
    var voiceTutorLearningCancelling: String { text("학습 취소 중", "Cancelling exercise", "学習をキャンセル中") }
    var voiceTutorLearningCancelHint: String {
        text("답변은 초안으로 남기고 현재 학습을 중단합니다. 대화는 유지됩니다.",
             "Keep your answer as a draft and stop this exercise. The conversation stays open.",
             "回答を下書きとして残し、今の学習を中断します。対話は続けられます。")
    }
    var voiceTutorAnswerListening: String { text("답변 기록 중", "Capturing your answer", "回答を記録中") }
    var voiceTutorAnswerFinalizing: String { text("마지막 말을 받아쓰는 중", "Finishing the transcript", "最後の言葉を書き起こしています") }
    var voiceTutorAnswerReview: String { text("답변을 확인해 주세요", "Review your answer", "回答を確認してください") }
    var voiceTutorAnswerSubmitting: String { text("답변 제출 중", "Submitting your answer", "回答を送信中") }
    var voiceTutorAnswerFailed: String { text("답변을 제출하지 못했어요", "Answer wasn't submitted", "回答を送信できませんでした") }
    var voiceTutorAnswerDraftTitle: String { text("내 답변", "Your answer", "自分の回答") }
    var voiceTutorAnswerEdit: String { text("답변 수정", "Edit answer", "回答を編集") }
    var voiceTutorAnswerPlaceholder: String {
        text("말한 내용이 여기에 모여요. 직접 입력해도 돼요.", "Your words appear here. You can type, too.", "話した内容がここに表示されます。直接入力もできます。")
    }
    var voiceTutorAnswerCaptureHelp: String {
        text("잠시 멈춰도 괜찮아요. 답변 종료를 누를 때까지 들어요.", "Take your time. I'll keep listening until you tap Finish answer.", "途中で休んでも大丈夫です。「回答を終える」をタップするまで聞いています。")
    }
    var voiceTutorAnswerReviewHelp: String {
        text("잘못 받아쓴 말은 고쳐 주세요. 제출한 내용으로만 채점해요.", "Correct any transcription errors. Only your submitted answer will be graded.", "書き起こしの誤りを直してください。送信した内容だけを採点します。")
    }
    var voiceTutorAnswerFailedHelp: String {
        text("답변은 여기에 남아 있어요. 확인한 뒤 다시 제출해 주세요.", "Your answer is still here. Review it and try submitting again.", "回答はここに残っています。確認してからもう一度送信してください。")
    }
    var voiceTutorAnswerTooLong: String {
        text("답변이 너무 길어요. 내용을 줄여서 다시 제출해 주세요.", "This answer is too long. Shorten it and submit again.", "回答が長すぎます。内容を短くしてもう一度送信してください。")
    }
    var voiceTutorAnswerFinishHint: String {
        text("받아쓰기를 마치고 수정할 답변을 확인합니다. 아직 제출하지 않습니다.", "Finish listening and review your editable answer. This doesn't submit it.", "聞き取りを終えて編集できる回答を確認します。まだ送信されません。")
    }
    var voiceTutorAnswerSubmitHint: String {
        text("확인한 답변을 제출하고 채점을 시작합니다.", "Submit the answer you've reviewed for grading.", "確認した回答を送信して採点を開始します。")
    }
    var voiceTutorInputPreparationFailed: String {
        text(
            "음성 입력을 준비하지 못했어요. 다시 시도해 주세요.",
            "Couldn't prepare voice input. Please try again.",
            "音声入力を準備できませんでした。もう一度お試しください。"
        )
    }
    var voiceTutorCallSpeaking: String { text("답변 중", "Speaking", "応答中") }
    var voiceTutorCallEnding: String { text("대화 마치는 중", "Ending conversation", "対話を終了中") }
    var voiceTutorCallEnded: String { text("대화 종료", "Conversation ended", "対話終了") }
    var voiceTutorCallQuotaEnded: String {
        text(
            "이번 달 음성 시간 모두 사용",
            "Monthly voice time used",
            "今月の音声時間を使い切りました"
        )
    }
    var voiceTutorUnlimited: String { text("무제한", "Unlimited", "無制限") }
    var voiceTutorCallFailed: String { text("연결 끊김", "Disconnected", "接続切断") }
    var voiceTutorCallMuted: String { text("마이크 꺼짐", "Mic off", "マイクオフ") }
    var voiceTutorCallTranscript: String { text("대화 내용", "Conversation", "会話内容") }
    var voiceTutorCallRetry: String { text("다시 대화", "Start again", "もう一度対話") }
    var voiceTutorCallEnd: String { text("종료", "End", "終了") }
    var voiceTutorCallDetails: String { text("대화 정보", "Conversation details", "対話情報") }
    var voiceTutorCallSummaryPending: String { text("학습 정리 중", "Summarizing", "学習を整理中") }
    var voiceTutorCallSummaryReady: String { text("학습 기록 보기", "View learning record", "学習記録を見る") }
    var voiceTutorCallSummaryFailed: String { text("학습 정리 실패", "Summary failed", "学習の整理に失敗") }
    var voiceTutorCallSummaryDeferred: String { text("요약 준비 대기", "Summary not ready", "要約の準備待ち") }
    var voiceTutorCallSummaryUnavailable: String { text("요약 조회 실패", "Couldn't load summary", "要約を読み込めません") }
    var voiceTutorSummaryRefresh: String { text("다시 확인", "Check again", "再確認") }
    var voiceTutorCallNoCaptions: String {
        text("대화가 여기에 표시돼요", "Your conversation appears here", "会話がここに表示されます")
    }
    var voiceTutorCallRecording: String { text("녹음 중", "Recording", "録音中") }
    var voiceTutorRecordingConsentTitle: String {
        text(
            "대화 녹음 및 저장에 동의",
            "Agree to record and save this conversation",
            "対話の録音と保存に同意する"
        )
    }
    var voiceTutorRecordingConsentDescription: String {
        text(
            "나와 버디의 음성을 학습 복습용으로 저장합니다. 동의하지 않아도 대화할 수 있으며, 저장된 녹음은 언제든 삭제할 수 있습니다.",
            "Your voice and Buddy’s voice are saved for review. You can talk without recording and delete a saved recording at any time.",
            "自分とバディの音声を復習用に保存します。同意しなくても対話でき、保存した録音はいつでも削除できます。"
        )
    }
    func voiceTutorRecordingRetention(_ days: Int) -> String {
        let safeDays = max(1, days)
        return text(
            "녹음은 기본 \(safeDays)일 동안 보관됩니다.",
            "Recordings are retained for \(safeDays) days by default.",
            "録音は標準で\(safeDays)日間保存されます。"
        )
    }
    var voiceTutorRecordingActive: String { text("REC 녹음 중", "REC Recording", "REC 録音中") }
    var voiceTutorSavedRecording: String { text("저장된 대화 녹음", "Saved conversation recording", "保存された対話録音") }
    var voiceTutorPlayRecording: String { text("녹음 재생", "Play recording", "録音を再生") }
    var voiceTutorPauseRecording: String { text("일시정지", "Pause", "一時停止") }
    var voiceTutorDeleteRecording: String { text("녹음 삭제", "Delete recording", "録音を削除") }
    var voiceTutorDeleteRecordingConfirmation: String {
        text(
            "이 대화 녹음을 영구적으로 삭제할까요?",
            "Permanently delete this conversation recording?",
            "この対話録音を完全に削除しますか？"
        )
    }
    var voiceTutorRecordingPreparing: String {
        text("녹음을 안전하게 저장하는 중입니다.", "The recording is being saved securely.", "録音を安全に保存しています。")
    }
    var voiceTutorRecordingUnavailable: String {
        text("녹음을 불러올 수 없습니다.", "The recording could not be loaded.", "録音を読み込めませんでした。")
    }
    var voiceTutorMicrophoneDenied: String {
        text(
            "음성 학습을 시작하려면 설정에서 마이크 접근을 허용해 주세요.",
            "Allow microphone access in Settings to start a voice session.",
            "音声学習を始めるには、設定でマイクへのアクセスを許可してください。"
        )
    }
    var voiceTutorBackgroundContinuation: String {
        text(
            "앱을 전환하거나 화면을 잠가도 대화가 계속됩니다. 대화를 마치려면 대화 화면에서 종료해 주세요.",
            "Your conversation continues when you switch apps or lock the screen. End it from the conversation screen when you are finished.",
            "アプリを切り替えたり画面をロックしたりしても対話は続きます。対話を終えるときは対話画面で終了してください。"
        )
    }
    var voiceTutorSignInRequired: String {
        text("버디와 대화하려면 로그인해 주세요.", "Sign in to talk with Buddy.", "バディと話すにはログインしてください。")
    }
    var voiceTutorAccountNotReady: String {
        text(
            "계정 연결을 준비하지 못했습니다. 다시 시도해 주세요.",
            "The account connection is not ready. Please try again.",
            "アカウント接続の準備ができていません。もう一度お試しください。"
        )
    }
    var voiceTutorInvalidConnection: String {
        text(
            "음성 연결 주소를 확인할 수 없습니다.",
            "The voice connection address is invalid.",
            "音声接続先を確認できません。"
        )
    }
    var voiceTutorConnectionFailed: String {
        text(
            "음성 연결이 끊겼습니다. 다시 시도해 주세요.",
            "The voice connection was interrupted. Please try again.",
            "音声接続が中断されました。もう一度お試しください。"
        )
    }
    var voiceTutorAudioInterrupted: String {
        text(
            "전화나 다른 오디오 사용으로 음성 학습을 안전하게 종료했습니다.",
            "The voice session ended safely because another call or audio session interrupted it.",
            "通話または別のオーディオにより、音声学習を安全に終了しました。"
        )
    }
    var voiceTutorLearningSummary: String { text("학습 요약", "Learning summary", "学習要約") }
    var voiceTutorStrengths: String { text("잘 이해한 점", "Strengths", "よく理解できた点") }
    var voiceTutorImprovements: String { text("보완할 점", "Areas to improve", "改善する点") }
    var voiceTutorNextSteps: String { text("다음 학습", "Next steps", "次の学習") }
    var voiceTutorSummaryPending: String {
        text(
            "대화를 분석해 학습 요약을 만들고 있습니다.",
            "Your conversation is being analyzed into a learning summary.",
            "会話を分析して学習要約を作成しています。"
        )
    }
    var voiceTutorSummaryFailed: String {
        text(
            "이번 대화의 학습 요약을 만들지 못했습니다. 대화 기록은 그대로 저장되었습니다.",
            "The learning summary could not be created. Your session record is still saved.",
            "今回の会話の学習要約を作成できませんでした。対話記録は保存されています。"
        )
    }
    var voiceTutorSummaryDeferred: String {
        text(
            "요약이 아직 준비되지 않았어요. 잠시 후 다시 확인해 주세요.",
            "The summary isn't ready yet. Check again shortly.",
            "要約はまだ準備できていません。しばらくしてから再確認してください。"
        )
    }
    var voiceTutorSummaryUnavailable: String {
        text(
            "학습 요약을 불러오지 못했어요. 다시 확인해 주세요.",
            "The learning summary couldn't be loaded. Please check again.",
            "学習要約を読み込めませんでした。もう一度ご確認ください。"
        )
    }
    var voiceTutorSummaryEmpty: String {
        text(
            "학습 질문과 답변이 없어 학습 요약을 저장하지 않았습니다.",
            "No learning summary was saved because there was no study question and answer.",
            "学習の質問と回答がなかったため、学習要約は保存されませんでした。"
        )
    }
    func voiceTutorCallRemaining(_ seconds: Int) -> String {
        let duration = voiceTutorCallClock(seconds)
        return text("\(duration) 남음", "\(duration) left", "残り\(duration)")
    }
    func voiceTutorCallMonthlyRemaining(_ seconds: Int) -> String {
        let duration = voiceTutorCallClock(seconds)
        return text("이번 달 \(duration) 남음", "\(duration) left this month", "今月の残り\(duration)")
    }
    private func voiceTutorCallClock(_ seconds: Int) -> String {
        let safeSeconds = max(0, seconds)
        let minutes = safeSeconds / 60
        let remainingSeconds = safeSeconds % 60
        let minuteText = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let secondText = remainingSeconds < 10 ? "0\(remainingSeconds)" : "\(remainingSeconds)"
        return "\(minuteText):\(secondText)"
    }
    func voiceTutorRemainingTime(_ seconds: Int, limitSeconds: Int? = nil) -> String {
        if let limitSeconds, VoiceTutorQuotaPresentation.isUnlimited(limitSeconds: limitSeconds) {
            return voiceTutorUnlimited
        }
        let duration = voiceTutorMonthlyMinutes(seconds, roundsUp: true)
        return text("\(duration) 남음", "\(duration) remaining", "残り\(duration)")
    }
    func voiceTutorUsedTime(_ seconds: Int) -> String {
        let duration = voiceTutorMonthlyMinutes(seconds, roundsUp: false)
        return text("\(duration) 사용", "\(duration) used", "\(duration)使用")
    }
    func voiceTutorUnreservedTime(_ seconds: Int) -> String {
        let duration = voiceTutorMonthlyMinutes(seconds, roundsUp: true)
        return text("추가 대화 가능 \(duration)", "\(duration) available outside this conversation", "追加対話可能 \(duration)")
    }
    func voiceTutorReservedTime(_ seconds: Int) -> String {
        let duration = voiceTutorMonthlyMinutes(seconds, roundsUp: true)
        return text(
            "진행 중인 대화에 \(duration) 예약 중 · 남은 시간은 종료 후 반환됩니다.",
            "\(duration) reserved for this conversation. Unused time is released when it ends.",
            "進行中の対話に\(duration)を確保中。未使用の時間は終了後に戻ります。"
        )
    }
    func voiceTutorSessionLimit(_ seconds: Int) -> String {
        let duration = voiceTutorDuration(seconds)
        return text("한 번에 최대 \(duration)", "Up to \(duration) per session", "1回最大\(duration)")
    }
    func voiceTutorSessionRemaining(_ seconds: Int) -> String {
        let duration = voiceTutorDuration(seconds)
        return text("대화 \(duration) 남음", "Conversation ends in \(duration)", "対話残り\(duration)")
    }
    func voiceTutorMonthlyAllowance(_ seconds: Int) -> String {
        if VoiceTutorQuotaPresentation.isUnlimited(limitSeconds: seconds) {
            return text("매월 음성 무제한", "Unlimited voice each month", "毎月の音声時間は無制限")
        }
        let duration = voiceTutorMonthlyMinutes(seconds, roundsUp: false)
        return text("매월 음성 \(duration)", "\(duration) of voice each month", "毎月音声\(duration)")
    }
    private func voiceTutorMonthlyMinutes(_ seconds: Int, roundsUp: Bool) -> String {
        let safeSeconds = max(0, seconds)
        let minutes = roundsUp
            ? Int(ceil(Double(safeSeconds) / 60.0))
            : safeSeconds / 60
        return text("\(minutes)분", "\(minutes) min", "\(minutes)分")
    }
    func voiceTutorDuration(_ seconds: Int) -> String {
        let safeSeconds = max(0, seconds)
        let hours = safeSeconds / 3_600
        let minutes = (safeSeconds % 3_600) / 60
        let remainingSeconds = safeSeconds % 60
        if hours > 0 {
            return text("\(hours)시간 \(minutes)분", "\(hours) hr \(minutes) min", "\(hours)時間\(minutes)分")
        }
        if minutes > 0 {
            return text("\(minutes)분", "\(minutes) min", "\(minutes)分")
        }
        return text("\(remainingSeconds)초", "\(remainingSeconds) sec", "\(remainingSeconds)秒")
    }
    var membershipAndBilling: String { text("멤버십과 결제", "Membership & billing", "メンバーシップと支払い") }
    var membershipManagement: String { text("멤버십 관리", "Manage membership", "メンバーシップ管理") }
    var membershipPlans: String { text("멤버십", "Membership", "メンバーシップ") }
    var currentMembership: String { text("현재 멤버십", "Current membership", "現在のメンバーシップ") }
    var activeMembership: String { text("이용 중", "Active", "利用中") }
    var adFreePublicFeedBenefit: String {
        text(
            "광고 없는 공개 피드",
            "Ad-free public feed",
            "広告なしの公開フィード"
        )
    }
    func startMembership(_ tierCode: String) -> String {
        let tierName = membershipTierName(tierCode)
        return text("\(tierName) 시작하기", "Get \(tierName)", "\(tierName)を始める")
    }
    func changeMembership(to tierCode: String) -> String {
        let tierName = membershipTierName(tierCode)
        return text("\(tierName) 변경하기", "Switch to \(tierName)", "\(tierName)に変更")
    }
    var membershipChangePending: String { text("App Store에서 변경 일정을 확인할 수 있습니다.", "Review the change schedule in the App Store.", "App Storeで変更予定を確認できます。") }
    var downgradeMembershipNotice: String {
        text(
            "낮은 멤버십은 다음 갱신 시 적용됩니다. 그전까지 현재 멤버십과 남은 질문 수가 유지됩니다.",
            "The lower tier starts at your next renewal. Your current membership and remaining questions stay unchanged until then.",
            "下位メンバーシップは次回更新時に適用されます。それまでは現在のメンバーシップと残りの質問数が維持されます。"
        )
    }
    var membershipChangeSchedule: String { text("변경 일정", "Plan timeline", "変更スケジュール") }
    var membershipExpirationSchedule: String { text("구독 만료 예정", "Subscription ending", "サブスクリプション終了予定") }
    var currentPlanPeriod: String { text("현재", "Current", "現在") }
    var nextPlanPeriod: String { text("다음", "Next", "次回") }
    func membershipAvailableUntil(_ date: Date) -> String {
        let formatted = membershipScheduleDate(date)
        return text("\(formatted)까지", "Until \(formatted)", "\(formatted)まで")
    }
    func membershipStartsOn(_ date: Date) -> String {
        let formatted = membershipScheduleDate(date)
        return text("\(formatted)부터", "From \(formatted)", "\(formatted)から")
    }
    var renewsOn: String { text("다음 갱신", "Renews", "次回更新") }
    var endsOn: String { text("이용 종료", "Ends", "利用終了") }
    var billingHistory: String { text("결제 내역", "Billing history", "支払い履歴") }
    var referAndEarnRewards: String { text("친구 추천 보상", "Refer and earn rewards", "友達紹介特典") }
    var referralBenefitDescription: String {
        text(
            "친구에게 Plus 한 달을 선물하고, 추천한 친구 한 명마다 Plus 한 달을 받으세요.",
            "Give a month of Plus and get 1 month of Plus for each person you refer.",
            "友達にPlusを1か月贈り、紹介した友達1人につきPlusを1か月受け取れます。"
        )
    }
    var referralProgramRules: String {
        text(
            "추천 코드는 계정당 한 번만 등록할 수 있습니다. 본인 추천과 중복 계정 사용은 제한되며, 보상은 양도하거나 현금으로 교환할 수 없습니다.",
            "A referral code can be applied once per account. Self-referrals and duplicate-account use are not allowed, and rewards cannot be transferred or redeemed for cash.",
            "紹介コードは1アカウントにつき1回のみ適用できます。自己紹介や重複アカウントの利用は禁止され、特典の譲渡や換金はできません。"
        )
    }
    var referralYourCode: String { text("내 추천 링크", "My referral link", "自分の紹介リンク") }
    var referralLinkUnavailable: String {
        text(
            "추천 링크를 만들 수 없어 새로고침이 필요합니다.",
            "The referral link could not be created. Refresh and try again.",
            "紹介リンクを作成できませんでした。更新してもう一度お試しください。"
        )
    }
    var referralSuccessfulCount: String { text("추천 완료", "Successful referrals", "紹介完了") }
    var referralRewardMonths: String { text("받은 보상", "Reward earned", "獲得特典") }
    var referralEnterCode: String { text("추천 코드 입력", "Enter referral code", "紹介コードを入力") }
    var referralRedeem: String { text("코드 등록", "Apply code", "コードを適用") }
    var referralRedeemed: String { text("추천 코드 등록 완료", "Referral code applied", "紹介コード適用済み") }
    var referralCopy: String { text("링크 복사", "Copy link", "リンクをコピー") }
    var referralShare: String { text("공유", "Share", "共有") }
    var referralInvitationTitle: String { text("친구의 초대", "A friend's invitation", "友達からの招待") }
    var referralInvitationReady: String {
        text(
            "로그인하면 신규 가입 여부를 확인해 추천 혜택을 연결해 드려요.",
            "Sign in and we'll connect the referral benefit if this creates a new account.",
            "ログインすると、新規アカウントの場合に紹介特典が適用されます。"
        )
    }
    var referralReadyAfterTermsNotice: String {
        text(
            "추천 코드를 보관했어요. 필수 약관에 동의해 가입을 마치면 혜택 적용 여부를 확인할게요.",
            "Your referral code is saved. Finish the required terms and we'll confirm the benefit.",
            "紹介コードを保存しました。必須規約への同意を完了すると、特典の適用を確認します。"
        )
    }
    var referralExistingAccountNotice: String {
        text(
            "추천 혜택은 이 링크로 새 계정을 만드는 경우에만 받을 수 있어요. 현재 계정에는 추천 코드를 저장하지 않았습니다.",
            "Referral benefits are only for a new account created from this link. The code was not saved to your current account.",
            "紹介特典は、このリンクから新しいアカウントを作成した場合のみ受け取れます。現在のアカウントにはコードを保存していません。"
        )
    }
    var referralAttributionPendingTermsNotice: String {
        text(
            "추천 가입이 확인됐어요. 필수 약관에 동의해 가입을 마치면 Plus 한 달 혜택이 적용됩니다.",
            "Your referred sign-up is confirmed. Accept the required terms to receive one month of Plus.",
            "紹介経由の登録を確認しました。必須規約に同意して登録を完了すると、Proを1か月利用できます。"
        )
    }
    var referralRewardAppliedNotice: String {
        text(
            "가입이 완료되어 Plus 한 달 추천 혜택이 적용됐어요.",
            "Sign-up is complete and your one-month Plus referral benefit is now active.",
            "登録が完了し、Proを1か月利用できる紹介特典が適用されました。"
        )
    }
    var referralAttributionPendingNotice: String {
        text(
            "추천 연결은 접수됐어요. 혜택 확인이 지연되고 있어 추천 화면에서 다시 확인할 수 있습니다.",
            "Your referral was received, but benefit confirmation is delayed. You can check again from Referrals.",
            "紹介は受け付けられましたが、特典の確認に時間がかかっています。紹介画面から再確認できます。"
        )
    }
    var referralNotEligibleNotice: String {
        text(
            "이 추천은 신규 가입 혜택 조건에 맞지 않아 적용되지 않았어요.",
            "This referral was not applied because it did not meet the new-account eligibility rules.",
            "この紹介は新規登録特典の条件を満たしていないため、適用されませんでした。"
        )
    }
    var referralLoadFailed: String {
        text(
            "추천 정보를 불러오지 못했습니다. 잠시 후 다시 시도하세요.",
            "Referral details could not be loaded. Please try again shortly.",
            "紹介情報を読み込めませんでした。しばらくしてからもう一度お試しください。"
        )
    }
    var referralRedeemFailed: String {
        text(
            "추천 코드를 등록하지 못했습니다. 코드를 확인한 뒤 다시 시도하세요.",
            "The referral code could not be applied. Check the code and try again.",
            "紹介コードを適用できませんでした。コードを確認してもう一度お試しください。"
        )
    }
    func referralCount(_ count: Int) -> String {
        text("\(count)명", "\(count)", "\(count)人")
    }
    func referralMonths(_ count: Int) -> String {
        count == 1
            ? text("1개월", "1 month", "1か月")
            : text("\(count)개월", "\(count) months", "\(count)か月")
    }
    func referralShareMessage(code: String) -> String {
        text(
            "BuddyStudy에서 함께 공부해요. 이 초대 링크로 새로 가입하면 Pro를 한 달 동안 이용할 수 있어요. (추천 코드: \(code))",
            "Study with me on BuddyStudy. Create a new account from this invitation to get one month of Plus. (Referral code: \(code))",
            "BuddyStudyで一緒に勉強しましょう。この招待から新規登録すると、Proを1か月利用できます。（紹介コード：\(code)）"
        )
    }
    func referralNoticeMessage(_ notice: ReferralNotice) -> String {
        switch notice {
        case .existingAccount:
            referralExistingAccountNotice
        case .readyForSignUp:
            referralInvitationReady
        case .readyAfterTerms:
            referralReadyAfterTermsNotice
        case .attributionPendingTerms:
            referralAttributionPendingTermsNotice
        case .attributionPending:
            referralAttributionPendingNotice
        case .rewardApplied:
            referralRewardAppliedNotice
        case .notEligible:
            referralNotEligibleNotice
        }
    }
    var billingDetails: String { text("결제 상세", "Payment details", "支払い詳細") }
    var billingAmount: String { text("결제 금액", "Amount", "支払い金額") }
    var billingDate: String { text("결제 일시", "Purchase date", "購入日時") }
    var billingExpiresAt: String { text("이용 만료", "Access expires", "利用期限") }
    var billingInvoiceNumber: String { text("결제 번호", "Payment reference", "支払い番号") }
    var billingTransactionID: String { text("거래 번호", "Transaction ID", "取引番号") }
    var restorePurchases: String { text("구매 복원", "Restore purchases", "購入を復元") }
    var manageSubscription: String { text("구독 관리", "Manage subscription", "サブスクリプションを管理") }
    var managePurchases: String { text("결제 관리", "Manage purchases", "購入を管理") }
    var cancelSubscription: String { text("구독 취소", "Cancel subscription", "サブスクリプションを解約") }
    var requestRefund: String { text("환불 요청", "Request refund", "返金をリクエスト") }
    var reviewCancelledPurchase: String { text("결제 확인 및 환불", "Review purchase and refund", "購入確認と返金") }
    var cancelledPurchaseGuidance: String {
        text(
            "처리가 취소됐습니다. App Store에서 결제됐다면 결제 내역을 확인하고 환불을 요청하세요.",
            "Processing was cancelled. If the App Store charged you, review the purchase and request a refund.",
            "処理はキャンセルされました。App Storeで請求された場合は、購入を確認して返金を申請してください。"
        )
    }
    var customerCenterUnavailable: String {
        text(
            "현재 결제 관리 화면을 열 수 없습니다.",
            "Purchase management is currently unavailable.",
            "現在、購入管理を開けません。"
        )
    }
    var subscriptionManagementUnavailable: String {
        text(
            "App Store 구독 관리 화면을 열 수 없습니다. 잠시 후 다시 시도해 주세요.",
            "The App Store subscription management screen could not be opened. Please try again shortly.",
            "App Storeのサブスクリプション管理画面を開けません。しばらくしてからもう一度お試しください。"
        )
    }
    var refundRequestUnavailable: String {
        text(
            "이 결제의 환불 요청 화면을 열 수 없습니다.",
            "The refund request screen could not be opened for this purchase.",
            "この購入の返金リクエスト画面を開けません。"
        )
    }
    var perMonth: String { text("/월", "/month", "/月") }
    var membershipFirstMonth: String { text("첫 1개월", "First month", "最初の1か月") }
    func membershipRenewalPrice(_ price: String) -> String {
        text("이후 월 \(price)", "Then \(price)/month", "以降は月額\(price)")
    }
    func membershipIntroDisclosure(firstPrice: String, renewalPrice: String) -> String {
        text(
            "첫 1개월 \(firstPrice), 이후 매월 \(renewalPrice)으로 자동 갱신됩니다. Apple이 확인한 신규 구독 할인 대상에게 구독 그룹당 1회 적용됩니다.",
            "\(firstPrice) for the first month, then automatically renews at \(renewalPrice)/month. Available once per subscription group to subscribers Apple confirms as eligible.",
            "最初の1か月は\(firstPrice)、以降は月額\(renewalPrice)で自動更新されます。Appleが対象と確認した方に、サブスクリプショングループにつき1回適用されます。"
        )
    }
    var membershipAutoRenewalDisclosure: String {
        text(
            "구매 확인 시 Apple ID로 결제됩니다. 현재 구독 기간이 끝나기 최소 24시간 전에 취소하지 않으면 매월 자동 갱신되며, 갱신 요금은 기간 종료 전 24시간 이내에 청구됩니다. App Store 계정 설정에서 구독을 관리하거나 취소할 수 있습니다.",
            "Payment is charged to your Apple ID at confirmation. The subscription renews monthly unless canceled at least 24 hours before the end of the current period. Your Apple ID is charged within 24 hours before renewal. Manage or cancel in your App Store account settings.",
            "購入の確認時にApple IDへ請求されます。現在の期間が終了する24時間以上前に解約しない限り、サブスクリプションは毎月自動更新されます。更新料金は期間終了前の24時間以内にApple IDへ請求されます。App Storeのアカウント設定で管理または解約できます。"
        )
    }
    var remainingQuestions: String { text("개 남음", "left", "問残り") }
    var noBillingHistory: String { text("아직 결제 내역이 없습니다.", "No billing history yet.", "支払い履歴はまだありません。") }
    var billingPending: String { text("결제가 승인 대기 중입니다.", "The purchase is pending approval.", "購入は承認待ちです。") }
    var membershipDowngradeScheduled: String {
        text(
            "멤버십 변경이 예약되었습니다. 현재 결제 기간이 끝나면 적용됩니다.",
            "Your membership change is scheduled and will apply after the current billing period.",
            "メンバーシップの変更を予約しました。現在の請求期間終了後に適用されます。"
        )
    }
    var billingPurchased: String { text("멤버십이 적용됐습니다.", "Your membership is active.", "メンバーシップが有効になりました。") }
    var billingRestored: String { text("구매 내역을 복원했습니다.", "Purchases restored.", "購入履歴を復元しました。") }
    var billingStoreAccountMismatch: String {
        text(
            "현재 App Store 계정에서 기존 구독을 확인할 수 없어 변경을 중단했습니다. 구독을 구매한 Apple 계정으로 전환한 뒤 구매를 복원해 주세요. 기존 구독은 구독 관리에서 확인할 수 있습니다.",
            "Your existing subscription could not be verified on the current App Store account, so the change was stopped. Switch to the Apple account used for that subscription and restore purchases. You can review it in Manage subscription.",
            "現在のApp Storeアカウントで既存のサブスクリプションを確認できないため、変更を停止しました。購入時のAppleアカウントに切り替えて購入を復元してください。既存の契約はサブスクリプション管理で確認できます。"
        )
    }
    var noRestorablePurchases: String {
        text(
            "복원할 수 있는 활성 구매가 없습니다.",
            "No active purchases are available to restore.",
            "復元できる有効な購入はありません。"
        )
    }
    var billingRestoreFailed: String {
        text(
            "구매 내역을 복원하지 못했습니다. 잠시 후 다시 시도해 주세요.",
            "Purchases could not be restored. Please try again shortly.",
            "購入履歴を復元できませんでした。しばらくしてからもう一度お試しください。"
        )
    }
    var billingRecoveryTitle: String { text("결제 확인 필요", "Purchase needs attention", "購入の確認が必要です") }
    var billingRecoveryMessage: String {
        text(
            "App Store 결제는 완료됐지만 멤버십 반영을 확인하지 못했습니다. 결제 관리에서 구매 복원 또는 환불을 진행해 주세요.",
            "The App Store purchase completed, but membership activation could not be confirmed. Open purchase management to restore the purchase or request a refund.",
            "App Storeでの購入は完了しましたが、メンバーシップの反映を確認できませんでした。購入管理で復元または返金を申請してください。"
        )
    }
    var refundSubmitted: String { text("Apple에 환불 요청을 제출했습니다.", "Refund request submitted to Apple.", "Appleに返金リクエストを送信しました。") }
    var billingStatus: String { text("상태", "Status", "ステータス") }
    var monthlyQuestionAllowance: String { text("월 질문", "Monthly questions", "月間質問数") }
    func monthlyQuestionAllowanceText(_ limit: Int) -> String {
        text(
            "매월 질문 \(limit.formatted())개",
            "\(limit.formatted()) questions each month",
            "毎月\(limit.formatted())問"
        )
    }
    func membershipTierName(_ tierCode: String) -> String {
        switch tierCode.uppercased() {
        case "TIER1":
            return "Free"
        case "TIER2":
            return "Plus"
        case "TIER3":
            return "Pro"
        default:
            return tierCode
        }
    }
    func monthlyQuotaUsage(remaining: Int, limit: Int) -> String {
        text("\(limit)개 중 \(remaining)개 남음", "\(remaining) of \(limit) remaining", "残り\(remaining)件／\(limit)件")
    }
    func monthlyQuotaReset(_ resetAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.timeZone = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return text(
            "\(formatter.string(from: resetAt))에 초기화",
            "Resets \(formatter.string(from: resetAt))",
            "\(formatter.string(from: resetAt))にリセット"
        )
    }
    private func membershipScheduleDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.timeZone = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    var maintenanceDefaultTitle: String {
        text("서비스 점검 중입니다", "Service maintenance", "サービスメンテナンス中です")
    }
    var maintenanceDefaultMessage: String {
        text(
            "더 안정적인 서비스를 위해 점검을 진행하고 있습니다. 잠시 후 다시 확인해 주세요.",
            "BuddyStudy is undergoing maintenance for improved reliability. Please try again shortly.",
            "より安定したサービスのため、メンテナンスを実施しています。しばらくしてからもう一度お試しください。"
        )
    }
    var maintenancePlannedEnd: String {
        text("예상 종료", "Expected completion", "終了予定")
    }
    var maintenanceNoPlannedEnd: String {
        text(
            "점검이 완료되는 대로 자동으로 다시 연결합니다.",
            "The app will reconnect automatically when maintenance is complete.",
            "メンテナンスが完了すると自動的に再接続します。"
        )
    }
    var maintenanceRetry: String { text("다시 확인", "Check again", "もう一度確認") }
    var maintenanceChecking: String { text("확인 중", "Checking", "確認中") }
    var studyTree: String { text("학습 트리", "Study Tree") }
    var rootTopic: String { text("루트", "Root", "ルート") }
    var activateTopics: String { text("주제 활성화", "Activate topics") }
    var deleteTopics: String { text("주제 삭제", "Delete topics") }
    var resetTreeLayout: String { text("트리 배치 초기화", "Reset tree layout") }
    var deleteSelectedTopics: String { text("선택한 주제를 삭제할까요?", "Delete selected topics?") }
    func deleteStudySubtree(_ topic: String) -> String {
        text(
            "\"\(topic)\" 및 모든 하위 주제를 삭제할까요?",
            "Delete \"\(topic)\" and all of its subtopics?",
            "「\(topic)」とそのすべてのサブトピックを削除しますか？"
        )
    }
    func selectedTopicCount(_ count: Int) -> String {
        text("\(count)개 선택", "\(count) selected", "\(count)件選択中")
    }
    func moreStudyTopics(_ count: Int) -> String {
        text("+ \(count)개 주제 더 보기", "+ \(count) more topics", "他\(count)件のトピック")
    }
    var viewFullStudyTree: String { text("전체 트리 보기", "View full tree") }
    var moveToParentTopic: String { text("상위로", "Up one level") }
    var childTopics: String { text("하위 주제", "Child topics") }
    var studyAction: String { text("학습", "Study") }
    var openStudyPage: String { text("학습 열기", "Open study") }
    var collapseStudyTopics: String { text("주제 목록 접기", "Collapse topics") }
    var expandStudyTopics: String { text("주제 목록 펼치기", "Expand topics") }
    func childTopicCount(_ count: Int) -> String {
        text("하위 주제 \(count)개", "\(count) child topics", "サブトピック\(count)件")
    }
    func childTopicAction(_ count: Int) -> String {
        text("하위 \(count)", "\(count) children", "下位\(count)件")
    }
    var addSubstudy: String { text("하위 주제 추가", "Add subtopic") }
    var recommendSubstudy: String { text("추천 주제", "Suggested topics") }
    var recommendSubstudyTab: String { text("추천", "Suggestions") }
    var recommendSubstudyDescription: String {
        text(
            "시스템 주제 목록을 먼저 사용하고, 필요한 경우 새 추천을 만들어 보완합니다.",
            "Uses the system topic catalog first and generates missing suggestions when needed."
        )
    }
    var refreshRecommendations: String { text("다시 추천", "Refresh suggestions") }
    var selectAll: String { text("전체 선택", "Select all") }
    var deselectAll: String { text("선택 해제", "Clear") }
    var addTopicManually: String { text("직접 추가", "Add manually") }
    var recommendedTopicsEmpty: String {
        text("새 추천을 만들지 못했습니다. 다시 시도하거나 직접 추가해 주세요.", "No new suggestions were available. Retry or add one manually.")
    }
    var studyTopicDepthLimit: String {
        text(
            "시스템 주제 트리는 5단계까지 제공합니다. 현재 주제에서 학습을 진행하거나 상위 단계에 주제를 추가해 주세요.",
            "The system topic tree supports five levels. Continue studying here or add a topic to an earlier level."
        )
    }
    var questionTopicToggle: String {
        text("이 주제에서 질문 받기", "Receive questions from this topic")
    }
    var questionTopicActive: String { text("질문 받기 켜짐", "Questions enabled") }
    var questionTopicInactive: String { text("질문 받기 꺼짐", "Questions disabled") }
    var questionRotationHelp: String {
        text(
            "켜 둔 주제에서는 예약 질문이 순서대로 도착합니다.",
            "Scheduled questions rotate through the topics you enable."
        )
    }
    var duplicateStudyTopic: String { text("이미 트리에 있는 주제입니다.", "This topic already exists in the tree.") }
    var addStudyTopicFailed: String { text("하위 주제를 추가하지 못했습니다.", "Could not add the subtopic.") }
    func addSelectedSubstudies(_ count: Int) -> String {
        text("선택한 \(count)개 추가", "Add \(count) selected", "選択した\(count)件を追加")
    }
    func sharedDifficultyDescription(_ count: Int) -> String {
        text(
            "선택한 \(count)개 주제에 같은 숫자가 적용됩니다.",
            "The same number applies to all \(count) selected topics.",
            "選択した\(count)件のトピックすべてに同じ数値が適用されます。"
        )
    }
    func partialSubstudyAddFailure(added: Int, failed: Int) -> String {
        text(
            "\(added)개를 추가했고 \(failed)개는 추가하지 못했습니다. 선택된 주제를 다시 시도해 주세요.",
            "Added \(added). \(failed) could not be added; retry the selected topics.",
            "\(added)件を追加しました。\(failed)件は追加できませんでした。選択したトピックを再試行してください。"
        )
    }
    var deleteStudy: String { text("학습 삭제", "Delete Study") }
    var openQuestions: String { text("질문 열기", "Open Questions") }
    func monthlyQuotaExceededMessage(resetAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.timeZone = .current
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        let resetAtText = formatter.string(from: resetAt)
        return text(
            "\(monthlyQuotaReached) \(resetAtText)에 다시 사용할 수 있습니다.",
            "\(monthlyQuotaReached) You can create questions again on \(resetAtText).",
            "\(monthlyQuotaReached) \(resetAtText)から再び質問を作成できます。"
        )
    }
    func homePath(_ category: String) -> String {
        category
    }
    var onboardingTitle: String { text("BuddyStudy 시작하기", "Set Up BuddyStudy") }
    var onboardingSubtitle: String {
        text(
            "AI를 더 잘 쓰려면 스스로의 지식도 필요합니다. BuddyStudy는 짧은 질문으로 그 지식을 계속 유지하게 돕습니다.",
            "Better AI output still depends on what you know. BuddyStudy keeps that knowledge active with short questions."
        )
    }
    var onboardingFreeNote: String {
        text(
            "앱은 무료입니다. OpenAI API 키만 있으면 바로 사용할 수 있습니다.",
            "The app is free. You only need your own OpenAI API key."
        )
    }
    var onboardingLanguage: String { text("언어", "Language") }
    var onboardingLanguageTitle: String {
        text("사용할 언어를 선택하세요", "Choose your language", "使用する言語を選択")
    }
    var onboardingLanguageDescription: String {
        text(
            "앱 화면과 학습 질문에 사용할 언어입니다. 설정에서 언제든 변경할 수 있습니다.",
            "This language is used for the app and study questions. You can change it later in Settings.",
            "アプリ画面と学習質問に使用します。設定からいつでも変更できます。"
        )
    }
    var onboardingStudyTitle: String {
        text("첫 학습을 설정하세요", "Set up your first study", "最初の学習を設定")
    }
    var onboardingStudyDescription: String {
        text(
            "지금 집중하고 싶은 주제와 시작 난이도를 정하세요.",
            "Choose what you want to focus on and a starting difficulty.",
            "集中したいテーマと開始レベルを選びます。"
        )
    }
    var onboardingTopicPlaceholder: String {
        text("예: Redis, 영어 회화, 운영체제", "For example: Redis, English, Operating Systems", "例：Redis、英会話、オペレーティングシステム")
    }
    var onboardingRhythmTitle: String {
        text("학습 리듬을 정하세요", "Choose your study rhythm", "学習リズムを選択")
    }
    var onboardingRhythmDescription: String {
        text(
            "질문을 받을 기본 간격입니다. 나중에 학습 설정에서 바꿀 수 있습니다.",
            "This is the default interval between questions. You can change it later in study settings.",
            "質問を受け取る基本間隔です。後から学習設定で変更できます。"
        )
    }
    var onboardingQuestionInterval: String {
        text("질문 간격", "Question interval", "質問間隔")
    }
    var onboardingContinue: String { text("계속", "Continue", "続ける") }
    var onboardingBack: String { text("이전", "Back", "戻る") }
    func onboardingStep(current: Int, total: Int) -> String {
        text("총 \(total)단계 중 \(current)단계", "Step \(current) of \(total)", "\(total)ステップ中\(current)ステップ")
    }
    var onboardingOpenAI: String { text("OpenAI 연결", "OpenAI Connection") }
    var onboardingStudySetup: String { text("학습 설정", "Study Setup") }
    var onboardingAPIKeyHelp: String {
        text(
            "API 키는 이 Mac의 앱 설정에 저장됩니다. 나중에 Settings > Secrets에서 바꿀 수 있습니다.",
            "The API key is stored in this Mac's app settings. You can change it later in Settings > Secrets."
        )
    }
    var onboardingCreateAPIKeyHelp: String { text("OpenAI 키가 없다면", "If you don't have an OpenAI key") }
    var onboardingCreateAPIKeyAction: String { text("여기서 키 발급하기", "Create a key here") }
    var onboardingStart: String { text("시작하기", "Start") }
    var onboardingSkip: String { text("나중에 설정", "Set Up Later") }
    var onboardingCompleted: String { text("온보딩을 완료했습니다.", "Onboarding complete.") }
    var onboardingSkipped: String {
        text(
            "프로필의 설정에서 나중에 마저 설정하세요.",
            "Finish setup later from Profile settings.",
            "プロフィール設定から後で設定できます。"
        )
    }
    var onboardingCompletedWithoutAPIKey: String {
        text(
            "API 키가 없어 타이머를 일시정지했습니다. Settings > Secrets에서 키를 입력하세요.",
            "Timer paused because the API key is empty. Add it in Settings > Secrets."
        )
    }
    var apiKeyCheckingAfterOnboarding: String { text("API 키를 확인 중입니다.", "Checking API key.") }

    func statusTitle(isRunning: Bool) -> String {
        if isRunning {
            return text("BuddyStudy 실행 중", "BuddyStudy is running")
        }
        return text("BuddyStudy 정지됨", "BuddyStudy is stopped")
    }

    var invalidAPIKey: String { text("API 키가 잘못되었습니다", "Invalid API key") }
    var newQuestionNotificationTitle: String { text("새 질문 도착", "New Question") }
    var commentNotificationTitle: String { text("댓글", "Comment") }
    func notificationTitle(type: String, threadType: String?, fallback: String) -> String {
        let normalizedType = type.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalizedThreadType = threadType?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normalizedType == "STUDY_QUESTION" || normalizedThreadType == "study_question" {
            return newQuestionNotificationTitle
        }
        if normalizedFallback.contains("댓글") || normalizedFallback.contains("comment") {
            return commentNotificationTitle
        }
        return fallback
    }
    var cloudQuestionPushBody: String {
        text("새 학습 질문이 도착했습니다. 탭해서 이어가세요.", "A new study question is ready. Tap to continue.")
    }
    var reply: String { text("답장", "Reply") }
    var send: String { text("보내기", "Send") }
    var answerPlaceholder: String { text("답변작성", "Write answer") }
    var otherAnswer: String { text("다른 응답", "Other Answer") }
    var ignore: String { text("무시", "Ignore") }
    var openStudy: String { text("학습 열기...", "Open Study...") }
    var aboutStudyMate: String { text("BuddyStudy 정보", "About BuddyStudy") }
    func timerTitle(minutes: Int) -> String { text("타이머: \(minutes)분", "Timer: \(minutes) min", "タイマー：\(minutes)分") }
    func minuteLabel(_ minutes: Int) -> String { text("\(minutes)분", "\(minutes) min", "\(minutes)分") }
    var languageMenu: String { text("언어", "Language") }
    var pause: String { text("일시정지", "Pause") }
    var resume: String { text("재개", "Resume") }
    var quit: String { text("BuddyStudy 종료", "Quit BuddyStudy") }

    var general: String { text("일반", "General", "一般") }
    var secrets: String { text("비밀 키", "Secrets", "シークレット") }
    var study: String { text("학습", "Study", "学習") }
    var records: String { text("기록", "Records", "履歴") }
    var developer: String { text("개발자", "Developer", "開発者") }

    var checking: String { text("확인 중", "Checking") }
    var save: String { text("저장", "Save") }
    var saving: String { text("저장 중", "Saving") }
    var cancel: String { text("취소", "Cancel") }
    var close: String { text("닫기", "Close") }
    var errorPopupTitle: String { text("알림", "Notice") }
    var pasteboardChecking: String { text("클립보드에서 키를 확인 중입니다.", "Checking clipboard for API key.") }
    var saved: String { text("저장됨", "Saved") }
    var done: String { text("완료", "Done") }
    var add: String { text("추가", "Add") }
    var refresh: String { text("새로고침", "Refresh") }
    var refreshed: String { text("새로고침했습니다.", "Refreshed.") }
    var apiKey: String { text("API 키", "API key") }
    var openAIAPIKey: String { text("OpenAI API 키", "OpenAI API key") }
    var hide: String { text("숨기기", "Hide") }
    var show: String { text("보기", "Show") }
    var openAIAPIKeyCopied: String {
        text("OpenAI API 키를 붙여넣었습니다.", "OpenAI API key pasted.")
    }

    var openAIAPIKeyMissing: String {
        text("클립보드에 OpenAI 키가 없습니다.", "No OpenAI key in clipboard.")
    }
    var apiKeyEmpty: String { text("API 키를 입력하세요.", "Enter an API key.") }
    var apiKeyCheck: String { text("API 키를 확인하세요.", "Check the API key.") }
    var apiKeyEmptyDetailed: String { text("API 키가 비어 있습니다. Settings > Secrets에서 OpenAI API 키를 입력하세요.", "API key is empty. Enter an OpenAI API key in Settings > Secrets.") }
    var apiKeyInvalidDetailed: String { text("API 키가 잘못되었습니다. Settings > Secrets에서 OpenAI API 키를 확인하세요.", "API key is invalid. Check your OpenAI API key in Settings > Secrets.") }
    var openAIAPIKeyHelp: String {
        text(
            "질문 생성과 채점에 사용합니다. 일반 프로젝트 API 키를 입력하세요.",
            "Used for question generation and grading. Enter a normal project API key."
        )
    }
    var openAIModel: String { text("모델", "Model") }
    var openAIModelHelp: String {
        text("질문 생성과 채점에 사용할 OpenAI 모델입니다.", "OpenAI model for question generation and grading.")
    }
    var openAIBilling: String { text("OpenAI 사용량/결제", "OpenAI Usage / Billing") }
    var openAIUsageAndCostsPage: String { text("사용량/비용 보기", "View Usage / Costs") }
    var openAIBillingPage: String { text("빌링 추가", "Add Billing") }
    var openAIBillingHelp: String {
        text(
            "사용량, 비용, 빌링은 OpenAI Platform에서 직접 확인하세요.",
            "Check usage, costs, and billing directly in OpenAI Platform."
        )
    }
    var iCloudSync: String { text("iCloud 동기화", "iCloud Sync") }
    var iCloudSyncHelp: String {
        text(
            "학습 설정, 현재 질문, 답변 초안, 기록, OpenAI API 키를 iPhone과 Mac 사이에 동기화합니다.",
            "Syncs study settings, the current question, answer drafts, records, and the OpenAI API key between iPhone and Mac."
        )
    }
    var iCloudSyncOn: String { text("동기화 켜짐", "Sync On") }
    var iCloudSyncOff: String { text("동기화 꺼짐", "Sync Off") }
    var syncNow: String { text("지금 동기화", "Sync Now") }
    var syncing: String { text("동기화 중", "Syncing") }
    var syncAlreadyInProgress: String { text("이미 동기화 중입니다.", "Sync is already in progress.") }
    var syncUpdated: String { text("iCloud 동기화가 완료됐습니다.", "iCloud sync complete.") }
    var syncAlreadyCurrent: String { text("iCloud 데이터가 최신입니다.", "iCloud data is up to date.") }
    var syncPulledRemote: String { text("iCloud의 최신 데이터를 불러왔습니다.", "Loaded the latest iCloud data.") }
    var syncMergedRemote: String {
        text(
            "iCloud 데이터를 불러오고 이 기기의 기록을 함께 병합했습니다.",
            "Loaded iCloud data and merged this device's records."
        )
    }
    var syncPushedLocal: String { text("이 기기의 데이터를 iCloud에 저장했습니다.", "Saved this device's data to iCloud.") }
    var syncUnavailable: String {
        text(
            "iCloud 계정 또는 CloudKit 권한을 확인하세요.",
            "Check the iCloud account or CloudKit permission."
        )
    }
    var syncEntitlementMissing: String {
        text(
            "이 앱 빌드에 iCloud 권한이 없습니다. 최신 릴리즈를 다시 설치하세요.",
            "This app build does not include iCloud entitlement. Reinstall the latest release."
        )
    }
    var syncQuotaExceeded: String {
        text(
            "iCloud 저장 공간이 부족해 동기화하지 못했습니다. iCloud 공간을 확보한 뒤 다시 시도하세요.",
            "iCloud storage is full, so sync could not finish. Free up iCloud storage and try again."
        )
    }
    var syncNotAuthenticated: String {
        text(
            "iCloud 로그인이 필요합니다. 시스템 설정에서 iCloud 계정을 확인하세요.",
            "iCloud sign-in is required. Check your iCloud account in System Settings."
        )
    }
    var syncPermissionDenied: String {
        text(
            "iCloud 권한 또는 앱의 CloudKit 설정을 확인하세요.",
            "Check iCloud permission or the app's CloudKit setup."
        )
    }
    var syncNetworkUnavailable: String {
        text(
            "네트워크 연결 문제로 iCloud 동기화가 실패했습니다. 연결 후 다시 시도하세요.",
            "iCloud sync failed because the network is unavailable. Reconnect and try again."
        )
    }
    var syncServiceUnavailable: String {
        text(
            "iCloud 서비스가 일시적으로 응답하지 않습니다. 잠시 후 다시 시도하세요.",
            "iCloud is temporarily unavailable. Try again later."
        )
    }
    var syncRateLimited: String {
        text(
            "iCloud 요청이 너무 많아 잠시 대기 중입니다. 조금 뒤 다시 시도하세요.",
            "iCloud is rate limiting requests. Try again shortly."
        )
    }
    var syncLimitExceeded: String {
        text(
            "동기화 데이터가 iCloud 제한을 초과했습니다. 오래된 기록을 줄인 뒤 다시 시도하세요.",
            "Sync data exceeded an iCloud limit. Reduce older records and try again."
        )
    }
    var syncConflictRetry: String {
        text(
            "다른 기기와 동시에 변경되어 동기화가 실패했습니다. 다시 동기화하세요.",
            "Sync conflicted with another device change. Sync again."
        )
    }
    func syncFailed(_ reason: String) -> String {
        text("iCloud 동기화 실패: \(reason)", "iCloud sync failed: \(reason)", "iCloudの同期に失敗しました：\(reason)")
    }
    func lastSyncedAt(_ date: Date) -> String {
        text(
            "마지막 동기화: \(date.formatted(date: .abbreviated, time: .shortened))",
            "Last synced: \(date.formatted(date: .abbreviated, time: .shortened))",
            "最終同期：\(date.formatted(date: .abbreviated, time: .shortened))"
        )
    }
    var unsavedAPIKeyHelp: String {
        text("변경사항이 있습니다. 저장해도 API 키 검증 실패 시 값은 유지됩니다.", "You have unsaved changes. Values are kept even if API key validation fails.")
    }
    var apiKeyStorageHelp: String { text("키는 앱 설정에 저장됩니다.", "Keys are stored in app settings.") }

    var generalSettings: String { text("일반", "General") }
    var appLanguageHelp: String { text("언어를 바꾸면 학습 언어도 같은 언어로 설정됩니다.", "Changing Language also sets the study language to match.") }
    var notifications: String { text("알림", "Notifications") }
    var notificationPermissionHelp: String {
        text("시스템 설정에서 BuddyStudy 알림과 사운드 허용 여부를 직접 확인하세요.", "Check BuddyStudy notification and sound permissions directly in system settings.")
    }
    var openNotificationSettings: String { text("시스템 알림 설정 열기", "Open Notification Settings") }
    var testNotification: String { text("테스트 알림", "Test Notification") }
    var testNotificationBody: String {
        text(
            "알림이 보이면 BuddyStudy 알림 권한은 정상입니다.",
            "If you see this, BuddyStudy notification permission is working."
        )
    }
    var testNotificationSent: String { text("테스트 알림을 보냈습니다.", "Test notification sent.") }
    var testNotificationFailed: String {
        text(
            "알림을 보내지 못했습니다. 시스템 알림 설정을 확인하세요.",
            "Could not send a notification. Check system notification settings."
        )
    }
    var notificationSound: String { text("알림음", "Notification sound") }
    var notificationSoundHelp: String { text("질문 알림을 받을 때 소리를 낼지 선택합니다.", "Choose whether question notifications play a sound.") }
    var notificationInbox: String { text("알림", "Notifications") }
    var noNotifications: String { text("아직 알림이 없습니다", "No notifications yet") }
    var unableToLoadNotifications: String { text("알림을 불러오지 못했습니다", "Unable to load notifications") }
    var notificationLoadRetryDescription: String {
        text(
            "잠시 후 다시 시도하거나 화면을 아래로 당겨 새로고침해 주세요.",
            "Try again shortly or pull down to refresh."
        )
    }
    var noNotificationsDescription: String {
        text("댓글, 좋아요 같은 활동이 생기면 여기에 표시됩니다.", "Thread activity such as comments and likes will appear here.")
    }
    var deleteAllNotifications: String { text("전체삭제", "Clear All") }
    var markAllNotificationsRead: String { text("모두 읽음", "Mark All as Read") }
    var deleteNotification: String { text("삭제", "Delete") }
    var unreadNotification: String { text("읽지 않음", "Unread") }
    var updates: String { text("업데이트", "Updates") }
    var automaticallyCheckForUpdates: String { text("자동으로 업데이트 확인", "Automatically check for updates") }
    var automaticallyDownloadUpdates: String { text("가능하면 자동으로 다운로드", "Automatically download updates when available") }
    var checkForUpdates: String { text("업데이트 확인...", "Check for Updates...") }
    var search: String { text("검색", "Search") }
    var edit: String { text("편집", "Edit") }
    var updateHelp: String {
        text("GitHub Releases에 새 DMG가 올라오면 BuddyStudy가 업데이트를 안내합니다.", "BuddyStudy checks GitHub Releases and offers updates when a new DMG is available.")
    }
    var updateInstallHelp: String {
        text(
            "DMG 안이나 임시 위치에서 실행 중이면 업데이트할 수 없습니다. BuddyStudy.app을 Applications 폴더로 옮긴 뒤 다시 실행하세요.",
            "Updates are unavailable when BuddyStudy is running from a DMG or temporary location. Move BuddyStudy.app to Applications and relaunch it."
        )
    }
    var uninstall: String { text("BuddyStudy 제거", "Uninstall BuddyStudy") }
    var uninstallHelp: String {
        text("앱을 휴지통으로 이동하고 로컬 설정과 캐시를 삭제합니다.", "Move the app to Trash and delete local settings and caches.")
    }
    var uninstallConfirmationTitle: String { text("BuddyStudy를 제거할까요?", "Uninstall BuddyStudy?") }
    var uninstallConfirmationMessage: String {
        text("앱, 로컬 설정, 캐시가 삭제되고 BuddyStudy가 종료됩니다.", "The app, local settings, and caches will be deleted, then BuddyStudy will quit.")
    }
    func uninstallFailed(_ reason: String) -> String {
        text("앱 제거 실패: \(reason)", "Uninstall failed: \(reason)", "アンインストールに失敗しました：\(reason)")
    }
    var studySettings: String { text("학습 설정", "Study Settings") }
    var studyCategories: String { text("내 학습", "My Studies") }
    var homeScopeMy: String { text("내 학습", "My Studies") }
    var homeScopeStudyTree: String { text("내 학습트리", "My Study Tree") }
    var homeScopeAll: String { text("모든 학습들", "All Studies") }
    var myStudyLoginHelp: String {
        text(
            "로그인하면 내 학습을 관리할 수 있습니다.",
            "Sign in to manage your studies."
        )
    }
    var editCategories: String { text("학습 편집", "Edit Studies") }
    var selectStudies: String { text("학습 선택", "Select studies", "学習を選択") }
    func selectedStudyCount(_ count: Int) -> String {
        text("학습 \(count)개 선택", "\(count) studies selected", "学習を\(count)件選択中")
    }
    func deleteSelectedStudies(_ count: Int) -> String {
        text(
            "선택한 학습 \(count)개와 모든 하위 주제를 삭제할까요?",
            "Delete \(count) selected studies and all of their subtopics?",
            "選択した学習\(count)件とすべてのサブトピックを削除しますか？"
        )
    }
    var deleteSelectedStudiesAction: String {
        text("선택한 학습 삭제", "Delete selected studies", "選択した学習を削除")
    }
    var studyCategory: String { text("학습", "Study") }
    var newStudyCategory: String { text("학습 추가", "Add Study") }
    var editStudyCategory: String { text("학습 편집", "Edit Study") }
    var activeStudy: String { text("활성 학습", "Active Study") }
    var activateStudy: String { text("활성화", "Activate") }
    var enterStudyTopic: String { text("선택한 학습 시작", "Open selected study") }
    var noStudyCategoryHelp: String { text("학습을 하나 이상 추가하세요.", "Add at least one study.") }
    var currentStudyCategory: String { text("현재 학습", "Current Study") }
    var studyProfileHelp: String {
        text("각 학습마다 주제, 난이도, 프롬프트를 따로 저장합니다. 질문 간격은 설정에서 공통으로 관리합니다.", "Each study keeps its own topic, difficulty, and prompt. Question interval is shared in Settings.")
    }
    var editInHome: String { text("홈에서 관리", "Manage in Home") }
    var questionVisibility: String { text("질문 공개", "Question Visibility") }
    var makeQuestionPublic: String { text("질문 공개", "Make Question Public") }
    var makeQuestionPrivate: String { text("질문 비공개", "Make Question Private") }
    var questionVisibilityHelp: String {
        text(
            "로그인한 사용자에게만 공개됩니다. OFF로 설정하면 내가 생성한 질문이 커뮤니티에 노출되지 않습니다.",
            "Visible only to signed-in users. When off, your generated questions are not shown in the community feed."
        )
    }
    var appLanguage: String { text("언어", "Language") }
    var studyTopic: String { text("공부할 주제", "Study topic") }
    var difficulty: String { text("난이도", "Difficulty") }
    var decrease: String { text("줄이기", "Decrease", "減らす") }
    var increase: String { text("늘리기", "Increase", "増やす") }
    var minutes: String { text("분", "minutes", "分") }
    var answerScore: String { text("답변 점수", "Answer score", "回答スコア") }
    var communityUserGeneratedQuestion: String { text("사용자 생성 질문", "User-created question", "ユーザー作成の問題") }
    func communityQuestionResult(score: Int, difficulty: Int) -> String {
        text(
            "\(score)점 · 난이도 \(difficulty)",
            "\(score) pts · Difficulty \(difficulty)",
            "\(score)点 · 難易度 \(difficulty)"
        )
    }
    var questionDifficulty: String { text("질문 난이도", "Question difficulty", "問題の難易度") }
    var difficultyScaleHint: String { text("1은 가장 쉬움, 10은 전문가 수준입니다.", "1 is easiest, 10 is expert-level.") }
    func questionInterval(minutes: Int) -> String { text("질문 간격: \(minutes)분", "Question interval: \(minutes) min", "質問間隔：\(minutes)分") }
    var recommendedPrompt: String { text("추천 프롬프트", "Recommended Prompt") }
    var relatedPrompt: String { text("관련 프롬프트", "Prompt") }

    var maxRecordCount: String { text("기록 최대 개수", "Max records") }
    var countUnit: String { text("개", "") }
    func recordLimitHelp(limit: Int, count: Int) -> String {
        text(
            "저장 시 \(limit)개 범위로 정리됩니다. 현재 저장된 기록: \(count)개",
            "Records are trimmed to \(limit) on save. Current records: \(count)",
            "保存時に\(limit)件まで整理されます。現在の履歴：\(count)件"
        )
    }
    var deleteRecords: String { text("기록 전체삭제", "Delete All Records") }
    var deleteRecordsHelp: String { text("저장된 질문, 답변, 채점 기록을 모두 삭제합니다.", "Delete all saved questions, answers, and grading results.") }
    var recordSettings: String { text("기록 설정", "Record Settings") }
    var debuggingMode: String { text("디버깅 모드", "Debugging Mode") }
    var paste: String { text("붙여넣기", "Paste") }
    var debuggingHelp: String { text("켜면 Developer 로그를 확인할 수 있습니다.", "When enabled, Developer logs are available.") }
    var debugBackendBaseURL: String { text("Debug API URL", "Debug API URL") }
    var debugBackendBaseURLPlaceholder: String { "https://lowfidev.cloud" }
    var debugBackendBaseURLInvalid: String { text("http 또는 https URL을 입력하세요.", "Enter an http or https URL.") }
    var debugBackendBaseURLHelp: String {
        text(
            "디버깅 모드가 켜져 있고 URL이 유효하면 모든 API 요청이 이 주소로 전송됩니다.",
            "When debugging is on and the URL is valid, all API requests are sent here."
        )
    }
    var cloudflareTunnel: String { text("Cloudflare 터널", "Cloudflare Tunnel") }
    var developerOptions: String { text("개발자 옵션", "Developer Options") }
    var moveDebugPanel: String {
        text("디버그 패널 이동", "Move debug panel", "デバッグパネルを移動")
    }
    var apiDebugWindowTitle: String { text("API 통신 로그", "API Traffic Logs") }
    var resetDebugLogs: String { text("디버그 로그 초기화", "Reset Debug Logs") }
    var resetDebugLogsConfirmation: String {
        text(
            "저장된 앱 로그와 API 요청 및 응답 로그를 모두 삭제합니다.",
            "Delete all saved app logs and API request and response logs."
        )
    }
    var requestLabel: String { text("요청", "Request") }
    var responseLabel: String { text("응답", "Response") }
    var statusLabel: String { text("상태", "Status") }
    var durationLabel: String { text("소요", "Duration") }
    var apiStatus: String { text("API 상태", "API Status") }
    var apiKeyErrorDetected: String { text("API 키 오류가 감지됐습니다.", "An API key error was detected.") }
    var apiKeyNoError: String { text("API 키 오류가 없습니다.", "No API key error.") }
    var logs: String { text("로그", "Logs") }
    var deleteLogs: String { text("로그 삭제", "Delete Logs") }
    var logLimitHelp: String { text("최근 로그는 최대 1000개까지만 보관됩니다. 초과하면 오래된 로그부터 자동 삭제됩니다.", "Only the latest 1000 logs are kept. Older logs are deleted automatically.") }
    var noLogs: String { text("로그 없음", "No Logs") }
    var noLogsDescription: String { text("앱 이벤트와 오류가 여기에 표시됩니다.", "App events and errors appear here.") }

    var newQuestion: String { text("새 질문", "New Question") }
    var studyOverview: String { text("학습 현황", "Study Overview") }
    var studyTopicShort: String { text("주제", "Topic") }
    var studyLevelShort: String { text("레벨", "Level") }
    var studyIntervalShort: String { text("주기", "Interval") }
    var pendingShort: String { text("대기", "Pending") }
    var latestScoreShort: String { text("최근 점수", "Latest") }
    var averageScoreShort: String { text("평균", "Average") }
    var noScoreShort: String { text("-", "-") }
    var draftSaved: String { text("초안 자동 저장됨", "Draft auto-saved") }
    var continueOldestPending: String { text("오래된 질문 이어하기", "Continue Oldest") }
    var pendingQuestions: String { text("미제출 질문", "Pending Questions") }
    func pendingQuestionCount(_ count: Int) -> String { text("\(count)개 대기 중", "\(count) pending", "\(count)件待機中") }
    var pendingQuestionLimitTitle: String { text("답변 대기 중인 질문이 있습니다.", "A question is waiting for your answer.") }
    var pendingQuestionLimitMessage: String {
        text(
            "현재 학습룸의 질문에 먼저 답변한 뒤 새 질문을 생성하세요.",
            "Answer the current study room question before creating a new one."
        )
    }
    var current: String { text("현재", "Current") }
    var openPendingQuestion: String { text("답변하기", "Answer") }
    var question: String { text("질문", "Question") }
    var fetchingQuestion: String { text("새 질문을 준비하고 있어요", "Preparing a new question") }
    var fetchingQuestionDescription: String {
        text(
            "학습 주제와 난이도에 맞춰 질문을 만들고 있습니다.",
            "Creating a question for this topic and difficulty."
        )
    }
    var noQuestion: String { text("질문 없음", "No Question") }
    var noQuestionDescription: String { text("설정을 저장한 뒤 새 질문을 생성하세요.", "Save settings, then create a new question.") }
    var questionSkippedStatus: String { text("건너뛴 문제입니다.", "This question was skipped.", "スキップした問題です。") }
    var questionCompletedStatus: String { text("완료한 문제입니다.", "This question is complete.", "完了した問題です。") }

    var duplicateQuestionSkipped: String {
        text(
            "기존 질문과 너무 비슷한 질문이 반복되어 생성하지 않았습니다.",
            "BuddyStudy did not save a repeated question."
        )
    }
    var notificationQuestionMissingTitle: String { text("열 수 없는 알림", "Unavailable Notification") }
    var openingNotificationQuestion: String { text("알림에서 질문을 여는 중입니다.", "Opening the question from notification.") }
    var notificationQuestionUnavailable: String {
        text(
            "이 질문은 이미 넘기기/삭제되어 열 수 없습니다.",
            "This question was already skipped or deleted and cannot be opened."
        )
    }
    var notificationQuestionUnavailableHelp: String {
        text(
            "남아있는 미제출 질문을 이어가거나 새 질문을 생성하세요.",
            "Continue another pending question or create a new one."
        )
    }
    var answer: String { text("답변", "Answer") }
    var gradeAnswer: String { text("채점 받기", "Grade Answer") }
    var skipQuestion: String { text("넘기기", "Skip") }
    var skipQuestionHelp: String { text("현재 미제출 질문을 넘기고 대기 중인 다음 질문으로 이동합니다.", "Skip the current ungraded question and move to the next pending one.") }
    var skipQuestionFailed: String {
        text(
            "질문을 넘기지 못했습니다. 잠시 후 다시 시도하세요.",
            "The question could not be skipped. Please try again shortly."
        )
    }
    var showHint: String { text("힌트 보기", "Show Hint") }
    var hideHint: String { text("힌트 숨기기", "Hide Hint") }
    var correct: String { text("정답", "Correct") }
    var nearlyCorrect: String { text("정답에 가까움", "Nearly Correct") }
    var partialCorrect: String { text("부분 정답", "Partially Correct") }
    var needsImprovement: String { text("보완 필요", "Needs Work") }

    var clear: String { text("삭제", "Delete") }
    var more: String { text("더보기", "More") }
    var searchRecords: String { text("기록 검색", "Search records") }
    func filteredRecordCount(_ shown: Int, total: Int) -> String {
        text("\(shown)/\(total)개 표시", "\(shown)/\(total) shown", "\(shown)/\(total)件を表示")
    }
    var noSearchResults: String { text("검색 결과 없음", "No Results") }
    var noSearchResultsDescription: String { text("다른 검색어로 기록을 찾아보세요.", "Try another search term.") }
    var noRecords: String { text("기록 없음", "No Records") }
    var noRecordsDescription: String { text("질문을 생성하고 답변을 채점하면 기록이 쌓입니다.", "Records appear after you create questions and grade answers.") }
    var deleteRecordHelp: String { text("기록 삭제", "Delete Record") }
    var studyFallback: String { text("내 학습", "My Study") }
    var ungraded: String { text("미채점", "Ungraded") }
    var recordDetail: String { text("상세기록", "Record Detail") }
    func answerPrefix(_ answer: String) -> String { text("답변: \(answer)", "Answer: \(answer)", "回答：\(answer)") }

    var stats: String { text("통계", "Stats") }
    var noStatsRecords: String { text("기록이 없습니다", "No records") }
    var noScores: String { text("점수 없음", "No Scores") }
    var noScoresDescription: String { text("답변을 채점하면 점수 그래프가 표시됩니다.", "A score graph appears after you grade answers.") }
    var noScoresInPeriod: String { text("선택한 기간에 점수 없음", "No Scores in This Period") }
    var noScoresInPeriodDescription: String {
        text("기간을 넓히거나 새 답변을 채점하면 통계가 표시됩니다.", "Widen the period or grade a new answer to show stats.")
    }
    var responses: String { text("응답", "Responses") }
    var responsesShort: String { text("응답", "Resp") }
    var studyStreak: String { text("연속 학습", "Streak") }
    var longestStreak: String { text("해당 연도 최장 기록", "Best streak that year") }
    var streakKeepGoing: String { text("오늘도 이어가세요", "Keep it going today") }
    var streakStartToday: String { text("오늘 시작해보세요", "Start today") }
    var topicGrowth: String { text("성장 주제", "Growth") }
    var studyGrowth: String { text("학습별 성장", "Growth by study") }
    var studyGrowthCompact: String { text("학습별 성장", "Study growth", "学習別の成長") }
    var growthCalculationHelp: String { text("성장 계산 안내", "How growth is calculated") }
    var abilityScale: String { text("실력 위치 · 1–10", "Ability position · 1–10") }
    var growthHelpAbilityTitle: String { text("실력을 1–10으로 환산", "Ability is placed on a 1–10 scale") }
    var growthHelpAbilityBody: String {
        text(
            "문제 난이도에 ‘(점수 − 50) ÷ 30’을 더한 뒤 1–10 범위로 제한합니다. 예를 들어 난이도 6에서 80점을 받으면 실력 위치는 7입니다.",
            "We add “(score − 50) ÷ 30” to the question difficulty, then clamp it to 1–10. For example, a score of 80 at difficulty 6 gives an ability position of 7."
        )
    }
    var growthHelpComparisonTitle: String { text("겹치지 않는 두 구간 비교", "Two non-overlapping windows are compared") }
    var growthHelpComparisonBody: String {
        text(
            "최근 답변 3–5개와 그 직전 답변 3–5개를 비교합니다. 같은 주제의 채점 답변이 6개보다 적으면 성장을 단정하지 않고 ‘측정 중’으로 표시합니다.",
            "The latest 3–5 graded answers are compared with the preceding 3–5. Fewer than 6 answers in a topic is shown as Measuring."
        )
    }
    var growthHelpTreeTitle: String { text("노드는 해당 주제의 기록만 표시", "Each node uses its own topic records") }
    var growthHelpTreeBody: String {
        text(
            "트리의 각 노드는 해당 주제에서 직접 답변한 기록만 보여줍니다. 하위 주제를 포함한 종합 결과는 학습 트리 상단 요약에서만 확인할 수 있습니다.",
            "Each tree node shows only answers recorded directly for that topic. The summary above the tree is the only place that combines descendant topics.",
            "ツリーの各ノードには、そのトピックで直接回答した履歴のみが表示されます。下位トピックを含む総合結果は、ツリー上部の概要でのみ確認できます。"
        )
    }
    var growthHelpSummaryTitle: String {
        text("요약 숫자는 실제 학습 기록을 기준으로 계산", "Summary counts use actual learning records", "概要の数値は実際の学習記録を基準に計算")
    }
    var growthHelpSummaryBody: String {
        text(
            "총 학습은 선택한 기간에 답변과 채점을 마친 기록 수입니다. 전체 주제에는 모든 하위 주제가 포함되고, 측정 주제는 성장 비교에 필요한 답변이 쌓인 주제 수입니다.",
            "Total learning is the number of records answered and graded in the selected period. Topics include every descendant, while Measured counts topics with enough answers for a growth comparison.",
            "総学習は、選択期間内に回答と採点が完了した記録数です。全トピックにはすべての下位トピックが含まれ、測定トピックは成長比較に必要な回答が蓄積されたトピック数です。"
        )
    }
    var totalLearningShort: String { text("총 학습 수", "Total learned", "総学習数") }
    var totalTopicsShort: String { text("전체 주제 수", "Topics", "全トピック数") }
    var measuredTopicsShort: String { text("측정 주제 수", "Measured", "測定トピック数") }
    var allStudies: String { text("전체 학습", "All studies") }
    var allStudiesDescription: String {
        text("필요할 때 펼쳐서 개별 통계를 확인합니다.", "Expand when you need individual study statistics.")
    }
    var studyGrowthSummary: String {
        text("선택한 기간의 전체 하위 주제 요약", "Summary of all subtopics in the selected period")
    }
    var treeSummary: String { text("트리 종합", "Tree summary", "ツリー総合") }
    var studyStatusTree: String { text("학습 상태 트리", "Study status tree") }
    var studyStatusTreeDescription: String {
        text(
            "각 노드는 해당 주제에서 직접 답변한 기록만 반영합니다.",
            "Each node reflects only answers recorded directly for that topic.",
            "各ノードには、そのトピックで直接回答した履歴のみが反映されます。"
        )
    }
    var comprehensive: String { text("종합", "Overall") }
    var studyMap: String { text("학습 지도", "Learning map") }
    var ability: String { text("실력", "Ability") }
    var notMeasured: String { text("미측정", "Unmeasured") }
    var studyMapFocusHint: String {
        text("두 번 탭하면 이 학습의 하위 지도를 확대합니다.", "Double-tap to focus the map on this study.")
    }
    var attentionStudies: String { text("먼저 볼 학습", "Studies to check first") }
    var attentionStudiesDescription: String {
        text("복습이 필요하거나 아직 측정이 부족한 학습입니다.", "Studies that may need review or more activity.")
    }
    func needsMoreAnswers(_ count: Int) -> String {
        text(
            "성장 측정까지 답변 \(max(6 - count, 0))개",
            "\(max(6 - count, 0)) more answers to measure growth",
            "成長測定まであと\(max(6 - count, 0))件"
        )
    }
    var partialMeasurement: String { text("일부 하위 주제 측정 중", "Some subtopics are still measuring") }
    func allStudiesCount(_ count: Int) -> String {
        text("전체 학습 \(count)개", "All studies \(count)", "すべての学習 \(count)件")
    }
    func growthPositionSummary(previous: String, current: String) -> String {
        text("이전 \(previous) → 현재 \(current)", "Previous \(previous) → Current \(current)", "以前 \(previous) → 現在 \(current)")
    }
    var currentAbility: String { text("현재", "Current") }
    var growthChange: String { text("성장", "Growth") }
    var measuringGrowth: String { text("측정 중", "Measuring") }
    var noGrowthRecords: String { text("아직 성장 기록이 없습니다", "No growth data yet") }
    var noGrowthRecordsDescription: String {
        text("같은 주제에서 답변을 6개 이상 채점하면 이전 구간과 최근 구간을 비교합니다.", "Grade at least 6 answers in a topic to compare previous and recent progress.")
    }
    var topicLearningRecords: String {
        text("이 주제의 학습 기록", "Learning records for this topic", "このトピックの学習履歴")
    }
    func topicRecordCount(_ shown: Int, total: Int) -> String {
        text("\(shown)/\(total)개", "\(shown)/\(total)", "\(shown)/\(total)件")
    }
    var loadingTopicRecords: String {
        text("학습 기록을 불러오고 있어요", "Loading learning records", "学習履歴を読み込んでいます")
    }
    var topicRecordsLoadFailed: String {
        text("기록을 불러오지 못했습니다", "Couldn’t load records", "履歴を読み込めませんでした")
    }
    var topicRecordsLoadFailedDescription: String {
        text("잠시 후 다시 시도해 주세요.", "Please try again shortly.", "しばらくしてからもう一度お試しください。")
    }
    var noTopicRecords: String {
        text("아직 기록이 없습니다", "No records yet", "まだ履歴がありません")
    }
    var noTopicRecordsDescription: String {
        text(
            "이 주제의 질문에 답변하고 채점을 완료하면 여기에 표시됩니다.",
            "Completed answers for this topic will appear here.",
            "このトピックの回答と採点が完了すると、ここに表示されます。"
        )
    }
    var needsReview: String { text("복습 필요", "Review") }
    var includesChildTopics: String { text("하위 포함", "Includes children") }
    var abilityTrend: String { text("실력 변화", "Ability over time", "実力の推移") }
    func lastMeasuredAt(_ date: Date) -> String {
        let value = date.formatted(date: .abbreviated, time: .shortened)
        return text("최근 측정 \(value)", "Last measured \(value)", "最終測定 \(value)")
    }
    var notEnoughTrendData: String { text("변화 기록이 더 필요합니다", "More data needed", "推移データが不足しています") }
    var notEnoughTrendDataDescription: String {
        text(
            "시간에 따른 변화를 보려면 이 주제의 채점 기록이 2개 이상 필요합니다.",
            "At least two graded answers in this topic are needed to show change over time.",
            "時間による変化を表示するには、このトピックで2件以上の採点済み回答が必要です。"
        )
    }
    var growthDetails: String { text("성장 상세", "Growth details") }
    var previousAbility: String { text("이전", "Previous") }
    var lastYear: String { text("최근 1년", "Last year") }
    func measuredTopics(_ measured: Int, total: Int) -> String {
        text("\(measured)/\(total)개 주제 측정", "\(measured)/\(total) topics measured", "\(measured)/\(total)件のトピックを測定")
    }
    func growthAnswerCount(_ count: Int) -> String {
        text("답변 \(count)개", count == 1 ? "1 answer" : "\(count) answers", "回答\(count)件")
    }
    var thisMonth: String { text("이번 달", "This Month") }
    var selectedYear: String { text("선택 연도", "Selected Year") }
    var year: String { text("연도", "Year") }
    var answersUnit: String { text("개", "answers") }
    var noActivityYet: String { text("아직 활동이 없습니다", "No activity yet") }
    func streakValue(_ days: Int) -> String { text("\(days)일", "\(days)d", "\(days)日") }
    func monthSummary(days: Int) -> String { text("\(days)일 학습", days == 1 ? "1 active day" : "\(days) active days", "\(days)日学習") }
    func monthSummaryWithTopic(days: Int, topic: String) -> String {
        text("\(days)일 · \(topic)", "\(days)d · \(topic)", "\(days)日 · \(topic)")
    }
    func yearSummary(days: Int) -> String { text("\(days)일 학습", "\(days) active days", "\(days)日学習") }
    func yearSummaryWithTopic(days: Int, topic: String) -> String {
        text("\(days)일 · \(topic)", "\(days)d · \(topic)", "\(days)日 · \(topic)")
    }
    var average: String { text("평균", "Avg") }
    var best: String { text("최고", "Best") }
    var lowest: String { text("최저", "Low") }
    var latestScore: String { text("최근", "Latest") }
    var trend: String { text("변화", "Trend") }
    var period: String { text("기간", "Period") }
    var topicSearch: String { text("주제 검색", "Search Topics") }
    var clearSearch: String { text("검색어 지우기", "Clear Search") }
    var topic: String { text("주제", "Topic") }
    var topicBrowser: String { text("주제 탐색", "Topic Browser") }
    var communityFeed: String { text("다른 사용자 질문", "Community Questions") }
    var communityQuestion: String { text("질문 둘러보기", "Browse Question") }
    var browseQuestions: String { text("질문 둘러보기", "Browse Question") }
    var comments: String { text("댓글", "Comments") }
    var noComments: String { text("아직 댓글이 없습니다.", "No comments yet.") }
    var writeComment: String { text("댓글 쓰기", "Write a comment") }
    var signInToComment: String { text("로그인 후 댓글을 쓸 수 있습니다.", "Sign in to write a comment.") }
    var communityLogin: String { text("로그인", "Sign In") }
    var signInWithApple: String { text("Apple로 로그인", "Sign in with Apple", "Appleでログイン") }
    var signInWithGoogle: String { text("Google로 로그인", "Sign in with Google", "Googleでログイン") }
    var signInWithEmail: String { text("이메일로 로그인", "Sign in with Email", "メールでログイン") }
    var loginPageHelp: String {
        text(
            "로그인하면 기록, 통계, 내 학습 동기화 기능을 사용할 수 있습니다.",
            "Sign in to use records, statistics, and My Study sync."
        )
    }
    var protectedPageLoginHelp: String {
        text(
            "이 화면은 로그인 후 사용할 수 있습니다.",
            "This page is available after sign-in."
        )
    }
    var loginAgreementPrefix: String { text("로그인하면", "By signing in, you agree to") }
    var loginAgreementConjunction: String { text("및", "and") }
    var loginAgreementSuffix: String { text("에 동의하게됩니다.", ".") }
    var termsOfService: String { text("서비스 이용약관", "Terms of Service") }
    var privacyPolicy: String { text("개인정보 처리 방침", "Privacy Policy") }
    var termsAndConsents: String { text("약관 및 수신 동의", "Terms and Consents") }
    var operatingTerms: String { text("운영 약관", "Terms") }
    var notificationSettings: String { text("알림 설정", "Notification Settings") }
    var usage: String { text("사용량", "Usage") }
    var appVersion: String { text("버전", "Version") }
    var requiredTermsBadge: String { text("필수", "Required") }
    var optionalTermsBadge: String { text("선택", "Optional") }
    var agreeAndStart: String { text("동의하고 시작하기", "Agree and Start") }
    var agreeAllAndStart: String { text("모두 동의하고 시작하기", "Agree All and Start") }
    var agreeRequiredOnlyAndStart: String {
        text(
            "필수 약관만 동의하고 시작하기",
            "Continue with required terms only"
        )
    }
    var requiredTermsGateTitle: String {
        text(
            "BuddyStudy를 시작해볼까요?",
            "Ready to start BuddyStudy?"
        )
    }
    var requiredTermsGateSubtitle: String {
        text(
            "모두 동의하면 이벤트와 새로운 기능 소식도 함께 받아볼 수 있어요. 마케팅 정보 수신 동의는 선택입니다.",
            "Agree to all to receive event and new feature updates too. Marketing consent is optional."
        )
    }
    var marketingNotifications: String { text("마케팅 정보 수신 동의", "Marketing communications") }
    var marketingNotificationsHelp: String {
        text(
            "이벤트, 기능 업데이트 등 마케팅성 안내 수신 여부를 관리합니다.",
            "Manage marketing updates such as events and feature announcements."
        )
    }
    var questionNotifications: String { text("질문 알림", "Question notifications") }
    var questionNotificationsHelp: String {
        text(
            "학습 질문 알림은 시스템 알림 권한과 학습 설정에 따라 전송됩니다.",
            "Study question notifications depend on system permission and study settings."
        )
    }
    var notificationSystemPermissionRequired: String {
        text(
            "iPhone 설정에서 BuddyStudy 알림을 켜야 알림을 받을 수 있습니다.",
            "Turn on BuddyStudy notifications in iPhone Settings to receive notifications."
        )
    }
    var infoNotificationConsent: String { text("정보성 알림 수신 동의", "Informational notifications") }
    var marketingNotificationConsent: String { text("마케팅 알림 수신 동의", "Marketing notifications") }
    var nightMarketingNotificationConsent: String { text("야간 마케팅 알림 수신 동의", "Night marketing notifications") }
    var termsConsentHelp: String {
        text(
            "동의 상태는 기능 사용과 알림 수신 가능 여부에 반영됩니다. 자세한 내용은 각 항목의 링크에서 확인할 수 있습니다.",
            "Consent status affects feature availability and notification delivery. Open each detail link for the full text."
        )
    }
    var details: String { text("자세히", "Details") }
    var email: String { text("이메일", "Email") }
    var password: String { text("비밀번호", "Password") }
    var emailLoginHelp: String {
        text(
            "처음 가입하는 이메일은 인증코드를 요청한 뒤 180초 안에 입력해야 합니다.",
            "New email accounts require a verification code within 180 seconds."
        )
    }
    var emailVerificationCode: String { text("인증코드", "Verification Code") }
    var sendVerificationCode: String { text("인증코드 보내기", "Send Code") }
    var resendVerificationCode: String { text("다시 보내기", "Resend") }
    var emailVerificationSent: String { text("인증코드를 보냈습니다.", "Verification code sent.") }
    var emailVerificationSendFailed: String {
        text(
            "인증코드를 보내지 못했습니다. 잠시 후 다시 시도하세요.",
            "Could not send the verification code. Please try again shortly.",
            "確認コードを送信できませんでした。しばらくしてからもう一度お試しください。"
        )
    }
    var emailVerificationRequired: String {
        text(
            "처음 사용하는 이메일입니다. 인증코드를 보낸 뒤 입력해 로그인하세요.",
            "This email is new. Send a verification code, then enter it to sign in."
        )
    }
    var signInRequiredTitle: String { text("로그인", "Sign In") }
    var communityLogout: String { text("로그아웃", "Sign Out") }
    var communitySignedIn: String { text("다른 사용자 질문 기능을 사용할 수 있습니다.", "Community questions are enabled.") }
    var communitySignedOut: String { text("다른 사용자 질문 기능을 껐습니다.", "Community questions are disabled.") }
    var communityLoginHelp: String {
        text(
            "로그인하면 다른 사용자들이 공개한 질문을 검색하고 볼 수 있습니다. 로그인 전에는 내 질문이 공개되지 않습니다.",
            "Sign in to search and view questions shared by other users. Your questions are private until you sign in."
        )
    }
    var communitySearchHelp: String { text("주제 키워드로 검색해 공개된 질문을 확인하세요.", "Search topic keywords and view public questions.") }
    var noCommunityQuestions: String { text("표시할 공개 질문이 없습니다.", "No public questions to display.") }
    var communityQuestionLimit: String { text("최대 20개씩 표시됩니다.", "Showing up to 20 questions at a time.") }
    var communityUnavailable: String { text("다른 사용자 질문 기능을 현재 사용할 수 없습니다.", "Community questions are currently unavailable.") }
    var communityRequestFailed: String { text("다른 사용자 질문을 불러오지 못했습니다.", "Could not load community questions.") }
    var followQuestionTopic: String { text("이 주제 구독", "Follow this topic", "このトピックをフォロー") }
    var unfollowQuestionTopic: String { text("이 주제 구독 취소", "Unfollow this topic", "このトピックのフォローを解除") }
    var sharePublicQuestion: String { text("질문 공유", "Share question", "質問を共有") }
    var publicQuestionShareTitle: String { text("BuddyStudy 공부 질문", "A study question on BuddyStudy", "BuddyStudyの学習質問") }
    var publicQuestionShareMessage: String { text("이 질문을 함께 생각해 보세요.", "Explore this study question together.", "この学習質問を一緒に考えてみましょう。") }
    var firstStudyStartTitle: String { text("첫 공부를 시작해 보세요", "Start your first study", "最初の学習を始めましょう") }
    var firstStudyStartDescription: String { text("주제를 고르고 나에게 맞는 난이도로 시작하세요.", "Choose a topic and set the difficulty that suits you.", "トピックを選んで、自分に合う難易度で始めましょう。") }
    var firstStudyStarterTopics: [String] {
        [text("Swift 앱 개발", "Swift App Development", "Swiftアプリ開発"), text("영어 회화", "English Conversation", "英会話"), text("데이터 분석", "Data Analysis", "データ分析")]
    }
    var feedAllTopics: String { text("전체 주제", "All topics", "すべてのトピック") }
    var feedFollowingTopics: String { text("구독 주제", "Following", "フォロー中") }
    var feedScope: String { text("질문 범위", "Question scope", "質問の範囲") }
    var homeFeedScope: String { text("학습 보기", "Study view", "学習の表示") }
    var feedSearchEmptyHelp: String { text("검색어를 바꾸거나 검색을 지워 다시 둘러보세요.", "Try another topic or clear your search to keep exploring.", "別のトピックで検索するか、検索をクリアしてご覧ください。") }
    var topicSubscriptions: String { text("관심주제", "Interests", "興味のあるトピック") }
    var topicSubscriptionsHelp: String {
        text(
            "관심주제를 구독하고 구독 주제 피드에서 새 질문을 만나보세요.",
            "Follow your interests and explore questions in your Following feed.",
            "興味のあるトピックをフォローして、フォロー中のフィードで質問を見つけましょう。"
        )
    }
    var topicSubscriptionsPlaceholder: String { text("관심주제 입력", "Add an interest", "トピックを入力") }
    var topicSubscriptionsSuggestions: String { text("추천 주제", "Suggested topics", "おすすめのトピック") }
    var topicSubscriptionAdd: String { text("구독", "Follow", "フォロー") }
    var topicSubscriptionRemove: String { text("구독 취소", "Unfollow", "フォローを解除") }
    var topicSubscriptionsNone: String { text("구독한 주제가 없습니다", "No followed topics yet", "フォロー中のトピックはありません") }
    var topicSubscriptionsLimitHelp: String { text("관심주제는 최대 30개, 각 120자까지 입력할 수 있어요.", "Follow up to 30 topics, each up to 120 characters.", "最大30件、各120文字まで登録できます。") }
    var topicSubscriptionsRequestFailed: String { text("관심주제를 불러오지 못했습니다. 다시 시도해 주세요.", "Could not load your interests. Please try again.", "トピックを読み込めませんでした。もう一度お試しください。") }
    var topicSubscriptionsSaveFailed: String { text("관심주제를 저장하지 못했습니다. 다시 시도해 주세요.", "Could not save your interests. Please try again.", "トピックを保存できませんでした。もう一度お試しください。") }
    var topicSubscriptionsDuplicate: String { text("이미 추가한 관심주제입니다.", "You already follow this topic.", "このトピックは追加済みです。") }
    var topicSubscriptionsInvalidName: String { text("주제 이름을 입력해 주세요. 공백이나 하이픈, 밑줄만으로는 추가할 수 없어요.", "Enter a topic name, not just spaces, hyphens or underscores.", "トピック名を入力してください。空白・ハイフン・アンダースコアだけでは追加できません。") }
    var topicSubscriptionsInvalidCharacters: String { text("주제 이름에 사용할 수 없는 문자가 있어요. 다른 이름을 입력해 주세요.", "This topic contains unsupported characters. Try another name.", "使用できない文字が含まれています。別のトピック名を入力してください。") }
    var topicSubscriptionsTooLong: String { text("주제 이름을 120자 이내로 줄여 주세요.", "Shorten the topic name to 120 characters or fewer.", "トピック名を120文字以内にしてください。") }
    var topicSubscriptionsLimitReached: String { text("관심주제 30개를 모두 채웠어요. 새 주제를 추가하려면 하나를 삭제해 주세요.", "You follow 30 topics. Remove one before adding another.", "30件のトピックをフォロー中です。追加するには1件削除してください。") }
    var topicSubscriptionsEmptyFeed: String { text("구독한 주제의 공개 질문이 아직 없습니다.", "No public questions in your followed topics yet.", "フォロー中のトピックの公開質問はまだありません。") }
    var topicSubscriptionsEmptyFeedHelp: String { text("관심주제를 더 추가하거나 전체 주제를 둘러보세요.", "Add more interests or explore all topics.", "興味のあるトピックを追加するか、すべてのトピックをご覧ください。") }
    var feedExploreAllTopics: String { text("전체 주제 둘러보기", "Explore all topics", "すべてのトピックを見る") }
    var likedQuestions: String { text("좋아요한 질문", "Liked Questions", "いいねした質問") }
    var searchLikedQuestions: String { text("좋아요한 질문 검색", "Search Liked Questions", "いいねした質問を検索") }
    var noLikedQuestions: String { text("좋아요한 질문이 없습니다.", "No liked questions yet.", "いいねした質問はまだありません。") }
    var noLikedQuestionsDescription: String {
        text(
            "질문에서 하트를 누르면 여기에 모아볼 수 있습니다.",
            "Tap the heart on a question to save it here.",
            "質問のハートをタップすると、ここに保存できます。"
        )
    }
    var likedQuestionsRequestFailed: String {
        text(
            "좋아요한 질문을 불러오지 못했습니다.",
            "Could not load liked questions.",
            "いいねした質問を読み込めませんでした。"
        )
    }
    var profile: String { text("프로필", "Profile") }
    var avatar: String { text("아바타", "Avatar") }
    var accountSettings: String { text("계정 설정", "Account Settings") }
    var accountSettingsHelp: String {
        text(
            "로그인 계정과 회원탈퇴를 관리합니다.",
            "Manage your signed-in account and account deletion."
        )
    }
    var profileRequestFailed: String { text("프로필을 불러오지 못했습니다.", "Could not load your profile.") }
    var profileAccount: String { text("로그인 계정", "Signed in as") }
    var profileDisplayName: String { text("이름", "Name") }
    var profileAvatar: String { text("프로필 사진", "Profile Picture") }
    var profileCharacter: String { text("프로필 캐릭터", "Profile Character") }
    var profileColor: String { text("프로필 색상", "Profile Color") }
    var customProfileColor: String { text("직접 설정", "Custom Color") }
    var red: String { text("빨강", "Red") }
    var green: String { text("초록", "Green") }
    var blue: String { text("파랑", "Blue") }
    var profilePhotoScale: String { text("사진 크기", "Photo Size") }
    var useProfilePhoto: String { text("사진 사용", "Use Photo") }
    var profileBio: String { text("소개말", "Bio") }
    var profileSaved: String { text("프로필을 저장했습니다.", "Profile saved.") }
    var deleteAccount: String { text("회원탈퇴", "Delete Account") }
    var deleteAccountNotice: String {
        text(
            "탈퇴하면 즉시 로그아웃되고 계정을 다시 사용할 수 없습니다. 프로필, 공개 질문, 학습과 관련 기록은 탈퇴 이벤트에 따라 순차적으로 삭제됩니다.",
            "You will be signed out immediately and cannot use this account again. Your profile, public questions, studies, and related records are then deleted asynchronously."
        )
    }
    var deleteAccountConfirmMessage: String {
        text(
            "회원탈퇴 후에는 계정과 관련 기록을 복구할 수 없습니다.",
            "Your account and related records cannot be recovered after deletion."
        )
    }
    var deleteAccountActiveSubscriptionWarning: String {
        text(
            "자동 갱신 구독이 아직 활성화되어 있습니다. 지금 탈퇴해도 Apple 결제는 계속될 수 있고 남은 유료 권한은 포기되며, 이 구독을 다른 BuddyStudy 계정으로 복원할 수 없습니다. 먼저 Apple 구독 관리에서 갱신을 취소하는 것을 권장합니다.",
            "Your auto-renewing subscription is still active. Deleting now may not stop Apple billing, forfeits remaining access, and this subscription cannot be restored to another BuddyStudy account. Cancel renewal in Apple subscription management first.",
            "自動更新サブスクリプションが有効です。今すぐ退会してもAppleの請求が続く場合があり、残りの利用権を放棄し、別のBuddyStudyアカウントへ復元できません。先にAppleのサブスクリプション管理で更新をキャンセルしてください。"
        )
    }
    var accountDeleted: String { text("탈퇴 처리되었습니다.", "Account deleted.") }
    var pageAccess: String { text("페이지 접근 허용", "Page Access") }
    var publicQuestionsPage: String { text("공개 질문", "Public Questions") }
    var publicQuestionsPageHelp: String {
        text(
            "켜두면 개별 기록에서 공개로 설정한 채점 완료 질문만 다른 사용자에게 표시됩니다.",
            "When enabled, only graded questions that you individually mark public are shown to other users."
        )
    }
    var statisticsPage: String { text("통계", "Statistics") }
    var studyDetailPage: String { text("내 학습 내부", "My Study Detail") }
    var recordsPage: String { text("기록", "Records") }
    var accessUnavailable: String { text("허용 불가", "Not allowed") }
    var accessAllowed: String { text("허용됨", "Allowed") }
    var pageAccessRequiresLogin: String {
        text(
            "로그인이 필요합니다.",
            "Sign in required."
        )
    }
    func pageAccessDenied(_: String) -> String {
        text(
            "로그인이 필요합니다.",
            "Sign in required."
        )
    }
    var report: String { text("신고", "Report") }
    var questionActions: String { text("질문 옵션", "Question options", "質問のオプション") }
    var deleteQuestion: String { text("질문 삭제", "Delete question", "質問を削除") }
    var deleteQuestionConfirmation: String {
        text(
            "이 질문과 답변 기록을 삭제할까요?",
            "Delete this question and its answer record?",
            "この質問と回答履歴を削除しますか？"
        )
    }
    var reportQuestion: String { text("질문 신고", "Report question", "質問を報告") }
    var reportQuestionConfirmation: String {
        text(
            "이 질문을 부적절한 콘텐츠로 신고할까요?",
            "Report this question as inappropriate?",
            "この質問を不適切なコンテンツとして報告しますか？"
        )
    }
    var reportSubmitted: String { text("신고를 접수했습니다.", "Report submitted.") }
    var reportReasonInappropriate: String { text("부적절한 질문", "Inappropriate question") }
    var blockUser: String { text("사용자 차단", "Block User", "ユーザーをブロック") }
    var blockUserTitle: String {
        text(
            "이 사용자를 차단할까요?",
            "Block this user?",
            "このユーザーをブロックしますか？"
        )
    }
    func blockUserMessage(_ name: String) -> String {
        text(
            "\(name)의 질문과 댓글이 더 이상 표시되지 않습니다.",
            "Questions and comments from \(name) will no longer appear.",
            "\(name)さんの質問とコメントは今後表示されません。"
        )
    }
    var userBlocked: String {
        text(
            "사용자를 차단했습니다.",
            "User blocked.",
            "ユーザーをブロックしました。"
        )
    }
    var googleLoginSetupRequired: String {
        text(
            "Google Login은 OAuth 클라이언트 설정 후 활성화됩니다.",
            "Google Login becomes available after OAuth client configuration."
        )
    }
    var topicRangeHelpTitle: String { text("Range 계산 방식", "How Range Works") }
    var topicRangeHelpBody: String {
        text(
            "각 답변의 레벨과 점수를 능력 추정치로 바꾼 뒤, 표본 수와 답변 간 차이를 함께 반영해 범위를 계산합니다. 서로 먼 레벨에서 엇갈린 점수가 있으면 범위가 넓어지고, 같은 점수대의 질문을 더 많이 답하면 범위가 더 정확하게 좁아집니다.",
            "BuddyStudy converts each answer's level and score into an ability estimate, then combines sample count and disagreement between answers. Mixed results across distant levels make the range wider. Answer more questions around that range to narrow it."
        )
    }
    var topicTrend: String { text("주제 레벨 추세", "Topic Level Trend") }
    var topicSummary: String { text("주제 통합 현황", "Topic Summary") }
    var topicCount: String { text("주제", "Topics") }
    var activeTopics: String { text("활동 주제", "Active Topics") }
    var recentActivity: String { text("최근 활동", "Recent Activity") }
    var activity: String { text("활동", "Activity") }
    var level: String { text("레벨", "Level") }
    var range: String { text("범위", "Range") }
    var sortTopics: String { text("정렬", "Sort") }
    var sortByLevel: String { text("레벨순", "Level") }
    var sortByRecent: String { text("최근순", "Recent") }
    var sortByName: String { text("이름순", "Name") }
    var sortByCount: String { text("응답순", "Count") }
    var noMatchingTopics: String { text("일치하는 주제 없음", "No Matching Topics") }
    var noMatchingTopicsDescription: String {
        text("검색어를 줄이거나 기간을 넓혀보세요.", "Try a broader search or a wider period.")
    }
    var unableToLoadStudies: String {
        text(
            "학습을 불러오지 못했습니다",
            "Couldn’t load your studies",
            "学習を読み込めませんでした"
        )
    }
    var studyLoadRetryDescription: String {
        text(
            "잠시 후 다시 시도하거나 화면을 아래로 당겨 새로고침해 주세요.",
            "Try again shortly or pull down to refresh.",
            "しばらくしてから再試行するか、画面を下に引いて更新してください。"
        )
    }
    var unableToOpenStudy: String {
        text(
            "학습을 열지 못했습니다",
            "Couldn’t open this study",
            "学習を開けませんでした"
        )
    }
    var unableToOpenStudyDescription: String {
        text(
            "네트워크 상태를 확인한 뒤 다시 선택해 주세요.",
            "Check your connection, then select the study again.",
            "通信状態を確認し、もう一度学習を選択してください。"
        )
    }
    var previousPage: String { text("이전 페이지", "Previous Page") }
    var nextPage: String { text("다음 페이지", "Next Page") }
    func topicPageStatus(start: Int, end: Int, total: Int) -> String {
        text("\(start)-\(end)/\(total)", "\(start)-\(end)/\(total)", "\(start)-\(end)/\(total)")
    }
    var firstRecord: String { text("처음", "First") }
    var latestRecord: String { text("최근", "Latest") }
    var startDate: String { text("시작", "Start") }
    var endDate: String { text("끝", "End") }
    var allPeriods: String { text("전체", "All") }
    var today: String { text("오늘", "Today") }
    var last7Days: String { text("최근 7일", "Last 7 Days") }
    var last30Days: String { text("최근 30일", "Last 30 Days") }
    var last90Days: String { text("최근 90일", "Last 90 Days") }
    var customPeriod: String { text("직접 설정", "Custom") }
    var scoreByQuestion: String { text("문제별 기록", "Question Records") }
    var scoreDistribution: String { text("점수 분포", "Score Distribution") }
    var excellentScores: String { text("90-100", "90-100") }
    var goodScores: String { text("70-89", "70-89") }
    var partialScores: String { text("40-69", "40-69") }
    var lowScores: String { text("0-39", "0-39") }
    var problem: String { text("문제", "Question") }
    var hint: String { text("힌트", "Hint") }
    var feedback: String { text("피드백", "Feedback") }
    var feedbackLink: String { text("피드백 보내기", "Send feedback") }
    var feedbackMessage: String { text("내용", "Message") }
    var feedbackMessagePlaceholder: String {
        text("어떤 점을 개선하면 좋을지 알려주세요.", "Describe what we can improve.")
    }
    var feedbackSubmit: String { text("보내기", "Send") }
    var feedbackSubmitted: String { text("피드백을 보냈습니다.", "Feedback sent.") }
    var advertisementProviderCoupang: String { text("쿠팡", "Coupang", "Coupang") }
    var advertisementLabel: String { text("광고", "Ad", "広告") }
    var advertisementLoading: String {
        text("광고 불러오는 중", "Loading advertisement", "広告を読み込み中")
    }
    var advertisementNotInterested: String { text("관심 없음", "Not interested", "興味なし") }
    var advertisementHidden: String { text("이 광고를 더 이상 보여주지 않습니다.", "You won't see this advertisement again.", "この広告は今後表示されません。") }
    var advertisementWhyShown: String {
        text("이 광고가 표시된 이유", "Why this ad is shown", "この広告が表示された理由")
    }
    var advertisementWhyShownExplanation: String {
        text(
            "이 광고는 광고 없는 구독 여부, 공개 피드 위치와 문항 수, 로그인 여부, 캠페인 대상·일정·우선순위·관련도, 최근 광고 전달·열기·관심 없음 및 빈도 이력, 캠페인 전체 선택·열기·관심 없음 성과, 제한된 무작위 탐색을 기준으로 선택되었습니다. 학습 주제·질문·답변·검색어는 사용하지 않았습니다.",
            "This ad was selected using ad-free subscription eligibility, public-feed position and question count, sign-in state, campaign audience, schedule, priority and relevance, recent delivery, open, not-interested and frequency history, aggregate campaign selection, open and not-interested performance, and limited random exploration. Study topics, questions, answers, and search terms were not used.",
            "この広告は、広告なし購読の対象、公開フィードの位置と問題数、ログイン状態、キャンペーンの対象・期間・優先度・関連性、最近の配信・オープン・興味なし・頻度履歴、キャンペーン全体の選択・オープン・興味なし実績、限定的なランダム探索を基準に選ばれました。学習トピック、質問、回答、検索語は使用していません。"
        )
    }
    var advertisementReport: String {
        text("광고 신고", "Report advertisement", "広告を報告")
    }
    var advertisementReportPrompt: String {
        text("신고 이유를 선택해 주세요.", "Choose a reason for the report.", "報告理由を選択してください。")
    }
    var advertisementReportInappropriate: String {
        text("부적절한 광고", "Inappropriate advertisement", "不適切な広告")
    }
    var advertisementReportAgeInappropriate: String {
        text("연령에 부적절한 광고", "Age-inappropriate advertisement", "年齢に不適切な広告")
    }
    var advertisementReportSubmitted: String {
        text("광고 신고를 접수했습니다.", "Advertisement report submitted.", "広告の報告を受け付けました。")
    }
    var advertisementAffiliateDisclosure: String {
        text(
            "이 포스팅은 쿠팡 파트너스 활동의 일환으로, 이에 따른 일정액의 수수료를 제공받습니다.",
            "This content contains Coupang Partners affiliate links, and we may receive a commission from qualifying purchases.",
            "このコンテンツはCoupang Partnersの活動の一環として、購入により一定額の手数料を受け取る場合があります。"
        )
    }
    var advertisingPrivacyChoices: String {
        text("광고 개인정보 선택", "Advertising privacy choices", "広告のプライバシー設定")
    }
    var advertisingPrivacyChoicesHelp: String {
        text(
            "Google 광고의 개인정보 선택을 검토하거나 변경합니다.",
            "Review or change your privacy choices for Google ads.",
            "Google広告のプライバシー設定を確認または変更します。"
        )
    }
    var tipMe: String { text("응원하기", "Tip Me") }
    var supportDeveloper: String { text("개발자 응원", "Support developer") }
    var explanation: String { text("해설", "Explanation") }
    var annualSummary: String { text("연간 요약", "Annual summary", "年間のまとめ") }
    var totalAnswersLabel: String { text("총 답변", "Total answers", "回答数") }
    var statsAnswerCount: String { text("답변 수", "Answers", "回答数") }
    var statsAverageScore: String { text("평균 점수", "Avg. score", "平均点") }
    var statsByTopic: String { text("주제별 통계", "Stats by Topic") }
    func groupedTopics(_ topics: String) -> String { text("묶인 주제: \(topics)", "Grouped topics: \(topics)", "グループ化されたトピック：\(topics)") }
    var notEnoughStats: String { text("통계를 만들려면 채점 기록이 더 필요합니다.", "Grade more answers to build insights.") }
    func itemCount(_ count: Int) -> String { text("\(count)개", "\(count)", "\(count)件") }
    var correctRate: String { text("정답", "Correct") }
}

enum MembershipPrimaryAction: Equatable {
    case subscribe
    case current
    case change
    case downgrade
}

struct MembershipPlanActionPolicy {
    static func resolve(
        activeProductID: String?,
        activeMonthlyLimit: Int?,
        selectedProductID: String?,
        selectedMonthlyLimit: Int?
    ) -> MembershipPrimaryAction {
        guard let selectedProductID else { return .subscribe }
        guard let activeProductID else { return .subscribe }
        if selectedProductID == activeProductID {
            return .current
        }
        if let activeMonthlyLimit,
           let selectedMonthlyLimit,
           selectedMonthlyLimit < activeMonthlyLimit {
            return .downgrade
        }
        return .change
    }
}

struct MembershipProductPolicy {
    static let purchasableMonthlyProductIDs: Set<String> = [
        "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
        "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
    ]
    static let retiredAnnualProductIDs: Set<String> = [
        "io.github.ghkdqhrbals.StudyMate.tier2.yearly",
        "io.github.ghkdqhrbals.StudyMate.tier3.yearly",
    ]
    static let recognizedSubscriptionProductIDs = purchasableMonthlyProductIDs.union(retiredAnnualProductIDs)

    static func isPurchasableMonthlyProduct(
        _ product: BackendBillingTierProduct
    ) -> Bool {
        product.billingPeriod?.uppercased() == "P1M"
            && purchasableMonthlyProductIDs.contains(product.productId)
    }

    static func monthlyProducts(
        _ products: [BackendBillingTierProduct]
    ) -> [BackendBillingTierProduct] {
        products.filter(isPurchasableMonthlyProduct)
    }
}

struct MembershipPlanTransition: Equatable {
    var currentTierCode: String
    var currentPlanEndsAt: Date
    var nextTierCode: String
    var nextPlanStartsAt: Date
}

enum MembershipPlanSchedule: Equatable {
    case change(MembershipPlanTransition)
    case expiration(currentTierCode: String, expiresAt: Date)
}

struct MembershipPlanTimelinePolicy {
    static func resolve(
        status: BackendBillingStatus,
        catalogProducts: [BackendBillingTierProduct],
        at now: Date = Date()
    ) -> MembershipPlanSchedule? {
        guard status.isEntitlementActive else { return nil }

        if !status.willRenew,
           status.renewalStatus.uppercased() == "CANCELED",
           status.productId != nil,
           let expiresAt = status.expiresAt,
           expiresAt > now {
            return .expiration(currentTierCode: status.tierCode, expiresAt: expiresAt)
        }

        if let transition = status.planTransition,
           tierRank(transition.nextTierCode) < tierRank(transition.currentTierCode),
           transition.currentPlanEndsAt > now,
           transition.nextPlanStartsAt > now {
            return .change(MembershipPlanTransition(
                currentTierCode: transition.currentTierCode,
                currentPlanEndsAt: transition.currentPlanEndsAt,
                nextTierCode: transition.nextTierCode,
                nextPlanStartsAt: transition.nextPlanStartsAt
            ))
        }

        // Compatibility with a backend version that only exposes the pending product ID.
        guard let changesAt = status.expiresAt, changesAt > now else { return nil }
        if let pendingProductID = status.pendingChange,
           let nextProduct = catalogProducts.first(where: { $0.productId == pendingProductID }),
           tierRank(nextProduct.tierCode) < tierRank(status.tierCode) {
            return .change(MembershipPlanTransition(
                currentTierCode: status.tierCode,
                currentPlanEndsAt: changesAt,
                nextTierCode: nextProduct.tierCode,
                nextPlanStartsAt: changesAt
            ))
        }
        return nil
    }

    private static func tierRank(_ tierCode: String) -> Int {
        switch tierCode.uppercased() {
        case "TIER3": return 3
        case "TIER2": return 2
        default: return 1
        }
    }
}

struct MembershipRefreshOrder {
    private(set) var latestIssued = 0

    mutating func issue() -> Int {
        latestIssued += 1
        return latestIssued
    }

    func isLatest(_ request: Int) -> Bool {
        request == latestIssued
    }

    mutating func invalidatePendingRequests() {
        latestIssued += 1
    }
}
