import SwiftUI
import UIKit

private struct ChatAttachmentPreviewerKey: EnvironmentKey {
    static let defaultValue: (ChatAttachment) -> Void = { _ in }
}

private struct WorkspaceFileOpenerKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

private struct ChatConversationIdKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var chatAttachmentPreviewer: (ChatAttachment) -> Void {
        get { self[ChatAttachmentPreviewerKey.self] }
        set { self[ChatAttachmentPreviewerKey.self] = newValue }
    }

    var workspaceFileOpener: (String) -> Void {
        get { self[WorkspaceFileOpenerKey.self] }
        set { self[WorkspaceFileOpenerKey.self] = newValue }
    }

    var chatConversationId: String? {
        get { self[ChatConversationIdKey.self] }
        set { self[ChatConversationIdKey.self] = newValue }
    }
}

enum MarkdownBlock: Identifiable, Equatable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case list(id: Int, items: [MarkdownListItem])
    case blockquote(id: Int, text: String)
    case codeBlock(id: Int, language: String, code: String)
    case table(id: Int, headers: [String], alignments: [HorizontalAlignment], rows: [[String]])
    case divider(id: Int)

    var diagnosticType: String {
        switch self {
        case .heading: return "heading"
        case .paragraph: return "paragraph"
        case .list: return "list"
        case .blockquote: return "blockquote"
        case .codeBlock: return "code"
        case .table: return "table"
        case .divider: return "divider"
        }
    }

    var id: Int {
        switch self {
        case .heading(let id, _, _): return id
        case .paragraph(let id, _): return id
        case .list(let id, _): return id
        case .blockquote(let id, _): return id
        case .codeBlock(let id, _, _): return id
        case .table(let id, _, _, _): return id
        case .divider(let id): return id
        }
    }
}

struct MarkdownListItem: Identifiable, Equatable {
    enum Marker: Equatable {
        case bullet
        case ordered(String)
        case task(Bool)
    }

    let id: Int
    let indent: Int
    let marker: Marker
    var text: String
}

struct CachedNSAttributedText: Equatable {
    let key: String
    let sourceText: String
    let attr: NSAttributedString

    static func == (lhs: CachedNSAttributedText, rhs: CachedNSAttributedText) -> Bool {
        lhs.key == rhs.key && lhs.sourceText == rhs.sourceText
    }
}

enum MarkdownDisplaySegment: Identifiable {
    case prose(id: Int, text: CachedNSAttributedText)
    case blockquote(id: Int, text: CachedNSAttributedText)
    case codeBlock(id: Int, language: String, code: String)
    case table(id: Int, headers: [String], alignments: [HorizontalAlignment], rows: [[String]])
    case divider(id: Int)

    var id: Int {
        switch self {
        case .prose(let id, _): return id
        case .blockquote(let id, _): return id
        case .codeBlock(let id, _, _): return id
        case .table(let id, _, _, _): return id
        case .divider(let id): return id
        }
    }

    var kindTag: String {
        switch self {
        case .prose: return "prose"
        case .blockquote: return "bq"
        case .codeBlock: return "code"
        case .table: return "tbl"
        case .divider: return "div"
        }
    }
}

extension NSAttributedString.Key {
    static let inlineCodePillColor = NSAttributedString.Key("openmcp.inlineCodePillColor")
    static let inlineCodePillBorderColor = NSAttributedString.Key("openmcp.inlineCodePillBorderColor")
}

final class InlineCodeLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        guard glyphsToShow.length > 0,
              let storage = textStorage,
              let ctx = UIGraphicsGetCurrentContext() else {
            return
        }

        let showCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard showCharRange.location != NSNotFound, showCharRange.length > 0 else { return }

        let plain = storage.string as NSString

        storage.enumerateAttribute(.inlineCodePillColor, in: showCharRange, options: []) { value, attrCharRange, _ in
            guard let pillColor = value as? UIColor else { return }
            let borderColor = storage.attribute(.inlineCodePillBorderColor, at: attrCharRange.location, effectiveRange: nil) as? UIColor

            let runGlyphRange = self.glyphRange(forCharacterRange: attrCharRange, actualCharacterRange: nil)
            guard runGlyphRange.location != NSNotFound, runGlyphRange.length > 0 else { return }

            self.enumerateLineFragments(forGlyphRange: runGlyphRange) { lineRect, _, textContainer, lineGlyphRange, _ in
                var segRange = NSIntersectionRange(runGlyphRange, lineGlyphRange)
                while segRange.length > 0 {
                    let lastGlyph = segRange.upperBound - 1
                    let lastCharIdx = self.characterIndexForGlyph(at: lastGlyph)
                    if lastCharIdx >= 0 && lastCharIdx < plain.length {
                        let ch = plain.character(at: lastCharIdx)
                        let isTrailingWrapSpace = (ch == 0x20 && segRange.upperBound < runGlyphRange.upperBound)
                        if ch == 0x0A || ch == 0x0D || isTrailingWrapSpace {
                            segRange.length -= 1
                            continue
                        }
                    }
                    break
                }
                guard segRange.length > 0 else { return }

                var rect = self.boundingRect(forGlyphRange: segRange, in: textContainer)
                guard rect.width > 0.5, rect.height > 0.5 else { return }

                let firstCharIdx = self.characterIndexForGlyph(at: segRange.location)
                let font = (firstCharIdx >= 0 && firstCharIdx < storage.length
                    ? storage.attribute(.font, at: firstCharIdx, effectiveRange: nil) as? UIFont
                    : nil) ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

                let glyphOrigin = self.location(forGlyphAt: segRange.location)
                let baselineY = lineRect.origin.y + glyphOrigin.y
                let topY = baselineY - font.ascender
                let bottomY = baselineY - font.descender
                if bottomY > topY {
                    rect.origin.y = topY
                    rect.size.height = bottomY - topY
                }

                let pillRect = rect
                    .insetBy(dx: -2.5, dy: -1.8)
                    .offsetBy(dx: origin.x, dy: origin.y)

                ctx.saveGState()
                let path = UIBezierPath(roundedRect: pillRect, cornerRadius: 4.5)
                pillColor.setFill()
                path.fill()
                if let borderColor {
                    borderColor.setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
                ctx.restoreGState()
            }
        }
    }
}

@MainActor
final class MarkdownTextMeasurer {
    static let shared = MarkdownTextMeasurer()

    private let scratchTextView: SelectableUITextView
    private let heightCache = NSCache<NSString, NSNumber>()

    private init() {
        let tv = SelectableUITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.contentInsetAdjustmentBehavior = .never
        tv.textContainerInset = UIEdgeInsets(top: 3, left: 2.5, bottom: 2, right: 2.5)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = true
        scratchTextView = tv
        heightCache.countLimit = 4_000
    }

    func cachedHeight(renderKey: String, width: CGFloat) -> CGFloat? {
        let w = max(40, floor(width))
        let cacheKey = "\(renderKey)|\(Int(w))" as NSString
        guard let cached = heightCache.object(forKey: cacheKey) else { return nil }
        return CGFloat(cached.doubleValue)
    }

    /// 快速 O(n) UTF-8 字节级估算高度，避免 `estimatedHeightForRowAt` 在首次 `reloadData()` 时
    /// 对屏幕外数百条 prose/blockquote 同步调用 `UITextView.sizeThatFits` 卡死主线程。
    nonisolated static func estimatedHeight(
        for sourceText: String,
        width: CGFloat,
        fontSize: CGFloat = 15,
        lineSpacing: CGFloat = 3.5,
        isBlockquote: Bool = false
    ) -> CGFloat {
        let usableWidth = max(40, floor(width) - 5) // textContainerInset left 2.5 + right 2.5
        // UTF-8 下 ASCII 1 字节≈0.54*fontSize，中文 3 字节≈1.0*fontSize（即 ~0.33*fontSize/字节）
        // 取折中每字节平均宽度 ~0.41*fontSize，对中英混排估算非常贴近真实行数
        let bytesPerLine = max(12, Int(usableWidth / max(5.2, fontSize * 0.41)))
        let lineHeight = fontSize * 1.2 + lineSpacing
        let paragraphGap: CGFloat = isBlockquote ? 0 : 7

        var lines = 0
        var lineBytes = 0
        var paragraphs = 0
        for byte in sourceText.utf8 {
            if byte == 0x0A {
                lines += max(1, (lineBytes + bytesPerLine - 1) / bytesPerLine)
                if lineBytes > 0 {
                    paragraphs += 1
                }
                lineBytes = 0
            } else {
                lineBytes += 1
            }
        }
        if lineBytes > 0 || lines == 0 {
            lines += max(1, (lineBytes + bytesPerLine - 1) / bytesPerLine)
            paragraphs += 1
        }
        let extraGaps = max(0, paragraphs - 1)
        let insetVertical: CGFloat = 5 // top 3 + bottom 2
        return max(18, ceil(CGFloat(lines) * lineHeight + CGFloat(extraGaps) * paragraphGap + insetVertical))
    }

    func height(for attr: NSAttributedString, renderKey: String, width: CGFloat) -> CGFloat {
        let w = max(40, floor(width))
        let cacheKey = "\(renderKey)|\(Int(w))" as NSString
        if let cached = heightCache.object(forKey: cacheKey) {
            return CGFloat(cached.doubleValue)
        }
        scratchTextView.bounds = CGRect(x: 0, y: 0, width: w, height: 10)
        scratchTextView.attributedText = attr
        let fitted = scratchTextView.sizeThatFits(CGSize(width: w, height: CGFloat.greatestFiniteMagnitude))
        let h = max(1, ceil(fitted.height))
        heightCache.setObject(NSNumber(value: Double(h)), forKey: cacheKey)
        return h
    }
}

final class MarkdownRenderCache {
    static let shared = MarkdownRenderCache()

    private let blockCache = NSCache<NSString, BlockBox>()
    private let attrCache = NSCache<NSString, AttrBox>()
    private let nsAttrCache = NSCache<NSString, NSAttrBox>()
    private let segmentCache = NSCache<NSString, SegmentBox>()
    private let streamingBlockSegCache = NSCache<NSString, CachedSegmentTextBox>()

    private struct StreamingCheckpoint {
        let stablePrefix: String
        let stableUTF8Count: Int
        let stableBlocks: [MarkdownBlock]
        let nextBlockId: Int
    }

    private var streamingCheckpoint: StreamingCheckpoint?
    private var lastStreamingFullInput: String = ""
    private var lastStreamingFullBlocks: [MarkdownBlock] = []

    final class BlockBox {
        let source: String
        let blocks: [MarkdownBlock]
        init(source: String, blocks: [MarkdownBlock]) {
            self.source = source
            self.blocks = blocks
        }
    }

    final class AttrBox {
        let attr: AttributedString
        let urls: [URL]
        init(attr: AttributedString, urls: [URL]) {
            self.attr = attr
            self.urls = urls
        }
    }

    final class NSAttrBox {
        let attr: NSAttributedString
        init(attr: NSAttributedString) {
            self.attr = attr
        }
    }

    final class SegmentBox {
        let source: String
        let segments: [MarkdownDisplaySegment]
        init(source: String, segments: [MarkdownDisplaySegment]) {
            self.source = source
            self.segments = segments
        }
    }

    final class CachedSegmentTextBox {
        let cached: CachedNSAttributedText
        init(cached: CachedNSAttributedText) {
            self.cached = cached
        }
    }

    private init() {
        blockCache.countLimit = 240
        attrCache.countLimit = 1500
        nsAttrCache.countLimit = 1500
        segmentCache.countLimit = 240
        streamingBlockSegCache.countLimit = 600
    }

    func blocks(for content: String, isStreaming: Bool = false) -> [MarkdownBlock] {
        if isStreaming {
            return streamingBlocks(for: content)
        }
        if content.utf8.count > 256_000 {
            return MarkdownParser.parse(content)
        }
        let key = "\(content.utf8.count)|\(content.hashValue)" as NSString
        if let cached = blockCache.object(forKey: key), cached.source == content {
            return cached.blocks
        }
        let parsed = MarkdownParser.parse(content)
        blockCache.setObject(BlockBox(source: content, blocks: parsed), forKey: key)
        return parsed
    }

    func hasCachedSegments(for content: String, theme: AppThemePalette, conversationId: String? = nil) -> Bool {
        guard content.utf8.count <= 256_000 else { return false }
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let cacheKey = "\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(content.utf8.count)|\(content.hashValue)" as NSString
        guard let cached = segmentCache.object(forKey: cacheKey) else { return false }
        return cached.source == content
    }

    func prewarm(content: String, theme: AppThemePalette, conversationId: String? = nil) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, content.utf8.count <= 256_000 else { return }
        let builtSegments = segments(for: content, theme: theme, conversationId: conversationId)
        for segment in builtSegments {
            if case .table(_, let headers, _, let rows) = segment {
                for h in headers {
                    _ = nsCellText(h, isHeader: true, alignment: .leading, theme: theme, conversationId: conversationId)
                }
                for row in rows {
                    for cell in row {
                        _ = nsCellText(cell, isHeader: false, alignment: .leading, theme: theme, conversationId: conversationId)
                    }
                }
            }
        }
    }

    func segments(for content: String, theme: AppThemePalette, conversationId: String? = nil) -> [MarkdownDisplaySegment] {
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let cacheKey = "\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(content.utf8.count)|\(content.hashValue)" as NSString
        if content.utf8.count <= 256_000,
           let cached = segmentCache.object(forKey: cacheKey),
           cached.source == content {
            return cached.segments
        }

        let parsed = blocks(for: content, isStreaming: false)
        var result: [MarkdownDisplaySegment] = []
        result.reserveCapacity(parsed.count)

        var proseBuffer: [MarkdownBlock] = []

        func flushProse() {
            guard !proseBuffer.isEmpty else { return }
            let firstId = proseBuffer[0].id
            let combined = buildProseAttributedString(from: proseBuffer, theme: theme, conversationId: conversationId)
            let rawText = combined.string
            let segKey = "prose|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(firstId)|\(combined.length)|\(rawText.hashValue)"
            result.append(.prose(id: firstId, text: CachedNSAttributedText(key: segKey, sourceText: rawText, attr: combined)))
            proseBuffer.removeAll(keepingCapacity: true)
        }

        for block in parsed {
            switch block {
            case .heading, .paragraph, .list:
                proseBuffer.append(block)
            case .blockquote(let id, let text):
                flushProse()
                let attr = nsRichInline(
                    for: text,
                    fontSize: 14,
                    baseWeight: .regular,
                    lineSpacing: 3.5,
                    paragraphSpacing: 0,
                    paragraphSpacingBefore: 0,
                    firstLineHeadIndent: 0,
                    headIndent: 0,
                    theme: theme,
                    isSecondary: true,
                    alignment: .natural,
                    conversationId: conversationId
                )
                let segKey = "bq|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(id)|\(attr.length)|\(text.hashValue)"
                result.append(.blockquote(id: id, text: CachedNSAttributedText(key: segKey, sourceText: text, attr: attr)))
            case .codeBlock(let id, let language, let code):
                flushProse()
                result.append(.codeBlock(id: id, language: language, code: code))
            case .table(let id, let headers, let alignments, let rows):
                flushProse()
                result.append(.table(id: id, headers: headers, alignments: alignments, rows: rows))
            case .divider(let id):
                flushProse()
                result.append(.divider(id: id))
            }
        }
        flushProse()

        if content.utf8.count <= 256_000 {
            segmentCache.setObject(SegmentBox(source: content, segments: result), forKey: cacheKey)
        }
        return result
    }

    func streamingSegments(for content: String, theme: AppThemePalette, conversationId: String? = nil) -> [MarkdownDisplaySegment] {
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let parsed = blocks(for: content, isStreaming: true)
        guard !parsed.isEmpty else { return [] }

        var result: [MarkdownDisplaySegment] = []
        result.reserveCapacity(parsed.count)

        for (idx, block) in parsed.enumerated() {
            let isLast = (idx == parsed.count - 1)
            switch block {
            case .heading(let id, let level, let rawText):
                let text = isLast ? MarkdownParser.stabilizeStreamingInline(rawText) : rawText
                let cacheKey = "shdr|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(id)|\(level)|\(text.utf8.count)|\(text.hashValue)" as NSString
                if !isLast, let box = streamingBlockSegCache.object(forKey: cacheKey), box.cached.sourceText == text {
                    result.append(.prose(id: id, text: box.cached))
                } else {
                    let attr = buildProseAttributedString(from: [.heading(id: id, level: level, text: text)], theme: theme, conversationId: conversationId)
                    let cached = CachedNSAttributedText(key: cacheKey as String, sourceText: text, attr: attr)
                    if !isLast && text.utf8.count < 24_000 {
                        streamingBlockSegCache.setObject(CachedSegmentTextBox(cached: cached), forKey: cacheKey)
                    }
                    result.append(.prose(id: id, text: cached))
                }

            case .paragraph(let id, let rawText):
                let text = isLast ? MarkdownParser.stabilizeStreamingInline(rawText) : rawText
                let cacheKey = "spara|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(id)|\(text.utf8.count)|\(text.hashValue)" as NSString
                if !isLast, let box = streamingBlockSegCache.object(forKey: cacheKey), box.cached.sourceText == text {
                    result.append(.prose(id: id, text: box.cached))
                } else {
                    let attr = buildProseAttributedString(from: [.paragraph(id: id, text: text)], theme: theme, conversationId: conversationId)
                    let cached = CachedNSAttributedText(key: cacheKey as String, sourceText: text, attr: attr)
                    if !isLast && text.utf8.count < 24_000 {
                        streamingBlockSegCache.setObject(CachedSegmentTextBox(cached: cached), forKey: cacheKey)
                    }
                    result.append(.prose(id: id, text: cached))
                }

            case .list(let id, var items):
                if isLast && !items.isEmpty {
                    let lastIdx = items.count - 1
                    items[lastIdx].text = MarkdownParser.stabilizeStreamingInline(items[lastIdx].text)
                }
                let joinedSource = items.map { "\($0.indent):\($0.text)" }.joined(separator: "\n")
                let cacheKey = "slist|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(id)|\(items.count)|\(joinedSource.utf8.count)|\(joinedSource.hashValue)" as NSString
                if !isLast, let box = streamingBlockSegCache.object(forKey: cacheKey), box.cached.sourceText == joinedSource {
                    result.append(.prose(id: id, text: box.cached))
                } else {
                    let attr = buildProseAttributedString(from: [.list(id: id, items: items)], theme: theme, conversationId: conversationId)
                    let cached = CachedNSAttributedText(key: cacheKey as String, sourceText: joinedSource, attr: attr)
                    if !isLast && joinedSource.utf8.count < 24_000 {
                        streamingBlockSegCache.setObject(CachedSegmentTextBox(cached: cached), forKey: cacheKey)
                    }
                    result.append(.prose(id: id, text: cached))
                }

            case .blockquote(let id, let rawText):
                let text = isLast ? MarkdownParser.stabilizeStreamingInline(rawText) : rawText
                let cacheKey = "sbq|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(id)|\(text.utf8.count)|\(text.hashValue)" as NSString
                if !isLast, let box = streamingBlockSegCache.object(forKey: cacheKey), box.cached.sourceText == text {
                    result.append(.blockquote(id: id, text: box.cached))
                } else {
                    let attr = nsRichInline(
                        for: text,
                        fontSize: 14,
                        baseWeight: .regular,
                        lineSpacing: 3.5,
                        paragraphSpacing: 0,
                        paragraphSpacingBefore: 0,
                        firstLineHeadIndent: 0,
                        headIndent: 0,
                        theme: theme,
                        isSecondary: true,
                        alignment: .natural,
                        conversationId: conversationId
                    )
                    let cached = CachedNSAttributedText(key: cacheKey as String, sourceText: text, attr: attr)
                    if !isLast && text.utf8.count < 24_000 {
                        streamingBlockSegCache.setObject(CachedSegmentTextBox(cached: cached), forKey: cacheKey)
                    }
                    result.append(.blockquote(id: id, text: cached))
                }

            case .codeBlock(let id, let language, let code):
                result.append(.codeBlock(id: id, language: language, code: code))

            case .table(let id, let headers, let alignments, let rows):
                result.append(.table(id: id, headers: headers, alignments: alignments, rows: rows))

            case .divider(let id):
                result.append(.divider(id: id))
            }
        }
        return result
    }

    private func buildProseAttributedString(
        from proseBlocks: [MarkdownBlock],
        theme: AppThemePalette,
        conversationId: String? = nil
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let newline = NSAttributedString(string: "\n")

        for (blockIdx, block) in proseBlocks.enumerated() {
            let isFirst = (blockIdx == 0)
            let isLast = (blockIdx == proseBlocks.count - 1)
            if !isFirst {
                out.append(newline)
            }

            switch block {
            case .heading(_, let level, let text):
                let size: CGFloat = {
                    switch level {
                    case 1: return 19.0
                    case 2: return 17.0
                    case 3: return 15.8
                    default: return 15.0
                    }
                }()
                let attr = nsRichInline(
                    for: text,
                    fontSize: size,
                    baseWeight: .bold,
                    lineSpacing: 2.5,
                    paragraphSpacing: isLast ? 0 : 7,
                    paragraphSpacingBefore: isFirst ? 0 : (level <= 2 ? 6 : 3),
                    firstLineHeadIndent: 0,
                    headIndent: 0,
                    theme: theme,
                    isSecondary: false,
                    alignment: .natural,
                    conversationId: conversationId
                )
                out.append(attr)

            case .paragraph(_, let text):
                let attr = nsRichInline(
                    for: text,
                    fontSize: 15,
                    baseWeight: .regular,
                    lineSpacing: 3.5,
                    paragraphSpacing: isLast ? 0 : 8,
                    paragraphSpacingBefore: 0,
                    firstLineHeadIndent: 0,
                    headIndent: 0,
                    theme: theme,
                    isSecondary: false,
                    alignment: .natural,
                    conversationId: conversationId
                )
                out.append(attr)

            case .list(_, let items):
                let minIndent = items.map(\.indent).min() ?? 0
                for (itemIdx, item) in items.enumerated() {
                    if itemIdx > 0 {
                        out.append(newline)
                    }
                    let isLastItem = isLast && (itemIdx == items.count - 1)
                    let normalizedIndent = max(0, min(item.indent - minIndent, 4))
                    let baseLeft = CGFloat(normalizedIndent) * 14
                    let markerText: String
                    let markerFont: UIFont
                    let markerColor: UIColor
                    let markerWidth: CGFloat

                    switch item.marker {
                    case .bullet:
                        markerText = (normalizedIndent == 0 ? "•  " : (normalizedIndent == 1 ? "◦  " : "▪  "))
                        markerFont = .systemFont(ofSize: 14.5, weight: .bold)
                        markerColor = UIColor(theme.primaryText)
                        markerWidth = 15
                    case .ordered(let num):
                        markerText = "\(num) "
                        markerFont = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
                        markerColor = UIColor(theme.primaryText)
                        markerWidth = max(20, CGFloat(markerText.count) * 7.8)
                    case .task(let checked):
                        markerText = checked ? "☑ " : "☐ "
                        markerFont = .systemFont(ofSize: 14.5, weight: .semibold)
                        markerColor = checked ? UIColor(theme.accent) : UIColor(theme.secondaryText)
                        markerWidth = 18
                    }

                    let itemParagraph = NSMutableParagraphStyle()
                    itemParagraph.lineSpacing = 3.5
                    itemParagraph.paragraphSpacing = isLastItem ? 0 : (itemIdx == items.count - 1 ? 8 : 4.5)
                    itemParagraph.firstLineHeadIndent = baseLeft
                    itemParagraph.headIndent = baseLeft + markerWidth

                    let markerAttr = NSAttributedString(
                        string: markerText,
                        attributes: [
                            .font: markerFont,
                            .foregroundColor: markerColor,
                            .paragraphStyle: itemParagraph
                        ]
                    )
                    let bodyAttr = nsRichInline(
                        for: item.text,
                        fontSize: 15,
                        baseWeight: .regular,
                        lineSpacing: 3.5,
                        paragraphSpacing: itemParagraph.paragraphSpacing,
                        paragraphSpacingBefore: 0,
                        firstLineHeadIndent: baseLeft,
                        headIndent: baseLeft + markerWidth,
                        theme: theme,
                        isSecondary: false,
                        alignment: .natural,
                        conversationId: conversationId
                    )
                    out.append(markerAttr)
                    out.append(bodyAttr)
                }

            case .blockquote, .codeBlock, .table, .divider:
                break
            }
        }
        return out
    }

    func nsPlainText(
        _ text: String,
        fontSize: CGFloat,
        weight: UIFont.Weight = .regular,
        lineSpacing: CGFloat = 3.5,
        color: UIColor,
        isMonospaced: Bool = false
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let font: UIFont = isMonospaced
            ? .monospacedSystemFont(ofSize: fontSize, weight: weight)
            : .systemFont(ofSize: fontSize, weight: weight)
        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }

    func nsCellText(
        _ text: String,
        isHeader: Bool,
        alignment: HorizontalAlignment,
        theme: AppThemePalette,
        conversationId: String? = nil
    ) -> NSAttributedString {
        let fontSize: CGFloat = isHeader ? 13 : 13.5
        let weight: UIFont.Weight = isHeader ? .semibold : .regular
        let nsAlign: NSTextAlignment = {
            switch alignment {
            case .center: return .center
            case .trailing: return .right
            default: return .left
            }
        }()
        return nsRichInline(
            for: text,
            fontSize: fontSize,
            baseWeight: weight,
            lineSpacing: 2.5,
            paragraphSpacing: 0,
            paragraphSpacingBefore: 0,
            firstLineHeadIndent: 0,
            headIndent: 0,
            theme: theme,
            isSecondary: false,
            alignment: nsAlign,
            conversationId: conversationId
        )
    }

    func nsRichInline(
        for input: String,
        fontSize: CGFloat,
        baseWeight: UIFont.Weight,
        lineSpacing: CGFloat,
        paragraphSpacing: CGFloat,
        paragraphSpacingBefore: CGFloat,
        firstLineHeadIndent: CGFloat,
        headIndent: CGFloat,
        theme: AppThemePalette,
        isSecondary: Bool,
        alignment: NSTextAlignment,
        conversationId: String? = nil
    ) -> NSAttributedString {
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let key = "\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(Int(fontSize * 10))|\(Int(baseWeight.rawValue * 100))|\(Int(lineSpacing * 10))|\(Int(paragraphSpacing * 10))|\(Int(paragraphSpacingBefore * 10))|\(Int(firstLineHeadIndent))|\(Int(headIndent))|\(isSecondary ? 1 : 0)|\(alignment.rawValue)|\(input)" as NSString
        if input.utf8.count < 24_000, let cached = nsAttrCache.object(forKey: key) {
            return cached.attr
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.paragraphSpacingBefore = paragraphSpacingBefore
        paragraph.firstLineHeadIndent = firstLineHeadIndent
        paragraph.headIndent = headIndent
        paragraph.alignment = alignment

        let baseColor = isSecondary ? UIColor(theme.secondaryText) : UIColor(theme.primaryText)
        let baseFont = UIFont.systemFont(ofSize: fontSize, weight: baseWeight)

        guard MarkdownParser.mayNeedRichInlineParsing(input, conversationId: conversationId) else {
            let plain = NSAttributedString(
                string: input,
                attributes: [
                    .font: baseFont,
                    .foregroundColor: baseColor,
                    .paragraphStyle: paragraph
                ]
            )
            if input.utf8.count < 24_000 {
                nsAttrCache.setObject(NSAttrBox(attr: plain), forKey: key)
            }
            return plain
        }

        let prepared = MarkdownParser.enrichAutoLinksAndSpaces(input)
        guard let mdAttr = try? AttributedString(
            markdown: prepared,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            let fallback = NSAttributedString(
                string: input,
                attributes: [
                    .font: baseFont,
                    .foregroundColor: baseColor,
                    .paragraphStyle: paragraph
                ]
            )
            if input.utf8.count < 24_000 {
                nsAttrCache.setObject(NSAttrBox(attr: fallback), forKey: key)
            }
            return fallback
        }

        let result = NSMutableAttributedString()
        let codePillBg = theme.isDark ? UIColor.white.withAlphaComponent(0.11) : UIColor.black.withAlphaComponent(0.06)
        let codePillBorder = theme.isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.06)
        let codeFg = UIColor(theme.primaryText)
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(12.0, fontSize - 2.0), weight: .regular)
        let linkFg = UIColor(theme.accent)
        let boldFont = UIFont.systemFont(ofSize: fontSize, weight: .bold)

        for run in mdAttr.runs {
            let segmentText = String(mdAttr[run.range].characters)
            guard !segmentText.isEmpty else { continue }

            var attrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: baseColor,
                .paragraphStyle: paragraph
            ]
            var isCodeRun = false

            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    isCodeRun = true
                    attrs[.font] = codeFont
                    attrs[.foregroundColor] = codeFg
                    attrs[.inlineCodePillColor] = codePillBg
                    attrs[.inlineCodePillBorderColor] = codePillBorder
                } else {
                    let isBold = intent.contains(.stronglyEmphasized) || baseWeight.rawValue >= UIFont.Weight.semibold.rawValue
                    let isItalic = intent.contains(.emphasized)
                    if isBold && isItalic {
                        if let desc = boldFont.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) {
                            attrs[.font] = UIFont(descriptor: desc, size: fontSize)
                        } else {
                            attrs[.font] = boldFont
                        }
                    } else if isBold {
                        attrs[.font] = boldFont
                    } else if isItalic {
                        attrs[.font] = UIFont.italicSystemFont(ofSize: fontSize)
                    }
                    if intent.contains(.strikethrough) {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                }
            }

            if let url = run.link {
                let resolvedWSPath: String? = {
                    if let decoded = WorkspaceLinkCodec.decoded(from: url) {
                        return decoded.path
                    }
                    if url.scheme == nil {
                        return LocalWorkspaceManager.resolveMentionedWorkspacePath(url.relativePath, conversationId: conversationId)
                    }
                    return nil
                }()
                if let matchedPath = resolvedWSPath,
                   let wsURL = WorkspaceLinkCodec.url(for: matchedPath, conversationId: conversationId) {
                    result.append(
                        Self.workspaceFileAttributedString(
                            displayText: segmentText,
                            relativePath: matchedPath,
                            wsURL: wsURL,
                            baseFont: baseFont,
                            linkColor: linkFg,
                            paragraph: paragraph
                        )
                    )
                    continue
                }
                attrs[.link] = url
                attrs[.foregroundColor] = linkFg
                if !isCodeRun {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: segmentText, attributes: attrs))
                continue
            }

            if isCodeRun,
               let matchedPath = LocalWorkspaceManager.resolveMentionedWorkspacePath(segmentText, conversationId: conversationId),
               let wsURL = WorkspaceLinkCodec.url(for: matchedPath, conversationId: conversationId) {
                result.append(
                    Self.workspaceFileAttributedString(
                        displayText: segmentText,
                        relativePath: matchedPath,
                        wsURL: wsURL,
                        baseFont: baseFont,
                        linkColor: linkFg,
                        paragraph: paragraph
                    )
                )
                continue
            }

            if !isCodeRun {
                let matches = MarkdownParser.workspaceMentionMatches(in: segmentText, conversationId: conversationId)
                if !matches.isEmpty {
                    var cursor = segmentText.startIndex
                    for match in matches {
                        if cursor < match.range.lowerBound {
                            result.append(NSAttributedString(string: String(segmentText[cursor..<match.range.lowerBound]), attributes: attrs))
                        }
                        if let wsURL = WorkspaceLinkCodec.url(for: match.relativePath, conversationId: conversationId) {
                            result.append(
                                Self.workspaceFileAttributedString(
                                    displayText: String(segmentText[match.range]),
                                    relativePath: match.relativePath,
                                    wsURL: wsURL,
                                    baseFont: baseFont,
                                    linkColor: linkFg,
                                    paragraph: paragraph
                                )
                            )
                        } else {
                            result.append(NSAttributedString(string: String(segmentText[match.range]), attributes: attrs))
                        }
                        cursor = match.range.upperBound
                    }
                    if cursor < segmentText.endIndex {
                        result.append(NSAttributedString(string: String(segmentText[cursor..<segmentText.endIndex]), attributes: attrs))
                    }
                    continue
                }
            }

            result.append(NSAttributedString(string: segmentText, attributes: attrs))
        }

        if input.utf8.count < 24_000 {
            nsAttrCache.setObject(NSAttrBox(attr: result), forKey: key)
        }
        return result
    }

    private static func workspaceFileSymbolName(for relativePath: String) -> String {
        let ext = (relativePath as NSString).pathExtension.lowercased()
        switch ext {
        case "swift":
            return "swift"
        case "json":
            return "curlybraces"
        default:
            return "doc.text"
        }
    }

    private static func workspaceFileAttributedString(
        displayText: String,
        relativePath: String,
        wsURL: URL,
        baseFont: UIFont,
        linkColor: UIColor,
        paragraph: NSParagraphStyle
    ) -> NSAttributedString {
        let linkFont = UIFont.systemFont(ofSize: baseFont.pointSize, weight: .medium)
        let linkAttrs: [NSAttributedString.Key: Any] = [
            .link: wsURL,
            .font: linkFont,
            .foregroundColor: linkColor,
            .paragraphStyle: paragraph
        ]

        let out = NSMutableAttributedString()
        let iconPt = max(11.5, baseFont.pointSize - 2.0)
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: iconPt, weight: .medium)
        if let symbol = UIImage(systemName: workspaceFileSymbolName(for: relativePath), withConfiguration: symbolConfig)?
            .withTintColor(linkColor, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment()
            attachment.image = symbol
            let aspect = symbol.size.height > 0 ? (symbol.size.width / symbol.size.height) : 1.0
            let iconWidth = max(iconPt * 0.85, iconPt * aspect)
            let yOffset = (baseFont.capHeight - iconPt) / 2.0
            attachment.bounds = CGRect(x: 0, y: yOffset, width: iconWidth, height: iconPt)

            let iconStr = NSMutableAttributedString(attachment: attachment)
            iconStr.addAttributes(linkAttrs, range: NSRange(location: 0, length: iconStr.length))
            out.append(iconStr)
            out.append(NSAttributedString(string: "\u{202F}", attributes: linkAttrs))
        }

        out.append(NSAttributedString(string: displayText, attributes: linkAttrs))
        return out
    }

    private func streamingBlocks(for raw: String) -> [MarkdownBlock] {
        let normalized = raw.contains("\r") ? raw.replacingOccurrences(of: "\r\n", with: "\n") : raw
        if normalized == lastStreamingFullInput {
            return lastStreamingFullBlocks
        }

        if let cp = streamingCheckpoint,
           normalized.utf8.count >= cp.stableUTF8Count,
           normalized.hasPrefix(cp.stablePrefix),
           let tailStart = normalized.utf8.index(normalized.utf8.startIndex, offsetBy: cp.stableUTF8Count).samePosition(in: normalized) {
            let tail = String(normalized[tailStart...])
            let tailResult = MarkdownParser.parseIncremental(tail, startingId: cp.nextBlockId)
            let combined = cp.stableBlocks + tailResult.blocks
            if let localSafeUTF8 = tailResult.safePrefixUTF8Count, localSafeUTF8 > 0,
               let newSafeEnd = tail.utf8.index(tail.utf8.startIndex, offsetBy: localSafeUTF8).samePosition(in: tail) {
                let newPrefix = cp.stablePrefix + String(tail[..<newSafeEnd])
                streamingCheckpoint = StreamingCheckpoint(
                    stablePrefix: newPrefix,
                    stableUTF8Count: newPrefix.utf8.count,
                    stableBlocks: cp.stableBlocks + tailResult.safeBlocks,
                    nextBlockId: tailResult.safeNextBlockId
                )
            }
            lastStreamingFullInput = normalized
            lastStreamingFullBlocks = combined
            return combined
        }

        let fullResult = MarkdownParser.parseIncremental(normalized, startingId: 1)
        if let safeUTF8 = fullResult.safePrefixUTF8Count, safeUTF8 > 0,
           let safeEnd = normalized.utf8.index(normalized.utf8.startIndex, offsetBy: safeUTF8).samePosition(in: normalized) {
            let prefix = String(normalized[..<safeEnd])
            streamingCheckpoint = StreamingCheckpoint(
                stablePrefix: prefix,
                stableUTF8Count: prefix.utf8.count,
                stableBlocks: fullResult.safeBlocks,
                nextBlockId: fullResult.safeNextBlockId
            )
        } else {
            streamingCheckpoint = nil
        }
        lastStreamingFullInput = normalized
        lastStreamingFullBlocks = fullResult.blocks
        return fullResult.blocks
    }

    func richInline(
        for normalizedInput: String,
        fontSize: CGFloat,
        theme: AppThemePalette,
        conversationId: String? = nil
    ) -> (attr: AttributedString, urls: [URL]) {
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let cacheKey = "\(theme.backgroundHex)-\(theme.accentHex)-ws\(wsScope)#\(wsVer)-\(Int(fontSize * 10))-\(normalizedInput)" as NSString
        if normalizedInput.utf8.count < 24_000, let cached = attrCache.object(forKey: cacheKey) {
            return (cached.attr, cached.urls)
        }

        let prepared = MarkdownParser.enrichAutoLinksAndSpaces(normalizedInput)
        guard var attr = try? AttributedString(
            markdown: prepared,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            let fallback = AttributedString(normalizedInput)
            if normalizedInput.utf8.count < 24_000 {
                attrCache.setObject(AttrBox(attr: fallback, urls: []), forKey: cacheKey)
            }
            return (fallback, [])
        }

        let codeBg = UIColor(theme.elevatedBackground)
        let codeFg = UIColor(theme.primaryText)
        let linkFg = UIColor(theme.accent)
        var seenURLs = Set<String>()
        var extractedURLs: [URL] = []
        var workspaceLinkEdits: [(range: Range<AttributedString.Index>, url: URL)] = []

        for run in attr.runs {
            let range = run.range
            let isCode = run.inlinePresentationIntent?.contains(.code) ?? false
            if isCode {
                attr[range].font = .system(size: max(12.5, fontSize - 1.5), weight: .medium, design: .monospaced)
                attr[range].backgroundColor = codeBg
                attr[range].foregroundColor = codeFg
            }
            if let url = run.link {
                if url.scheme == nil,
                   let matchedPath = LocalWorkspaceManager.resolveMentionedWorkspacePath(url.relativePath, conversationId: conversationId),
                   let wsURL = WorkspaceLinkCodec.url(for: matchedPath, conversationId: conversationId) {
                    workspaceLinkEdits.append((range: range, url: wsURL))
                } else {
                    attr[range].foregroundColor = linkFg
                    attr[range].underlineStyle = .single
                    if WorkspaceLinkCodec.relativePath(from: url) == nil,
                       seenURLs.insert(url.absoluteString).inserted {
                        extractedURLs.append(url)
                    }
                }
                continue
            }
            if isCode {
                let codeText = String(attr[range].characters)
                if let matchedPath = LocalWorkspaceManager.resolveMentionedWorkspacePath(codeText, conversationId: conversationId),
                   let wsURL = WorkspaceLinkCodec.url(for: matchedPath, conversationId: conversationId) {
                    workspaceLinkEdits.append((range: range, url: wsURL))
                }
                continue
            }
            let segmentText = String(attr[range].characters)
            let matches = MarkdownParser.workspaceMentionMatches(in: segmentText, conversationId: conversationId)
            for match in matches {
                guard let wsURL = WorkspaceLinkCodec.url(for: match.relativePath, conversationId: conversationId) else { continue }
                let startOffset = segmentText.distance(from: segmentText.startIndex, to: match.range.lowerBound)
                let endOffset = segmentText.distance(from: segmentText.startIndex, to: match.range.upperBound)
                let subStart = attr.characters.index(range.lowerBound, offsetBy: startOffset)
                let subEnd = attr.characters.index(range.lowerBound, offsetBy: endOffset)
                workspaceLinkEdits.append((range: subStart..<subEnd, url: wsURL))
            }
        }

        for edit in workspaceLinkEdits {
            attr[edit.range].link = edit.url
            attr[edit.range].foregroundColor = linkFg
            attr[edit.range].underlineStyle = .single
        }

        if normalizedInput.utf8.count < 24_000 {
            attrCache.setObject(AttrBox(attr: attr, urls: extractedURLs), forKey: cacheKey)
        }
        return (attr, extractedURLs)
    }

    func attributedString(
        for text: String,
        fontSize: CGFloat,
        theme: AppThemePalette,
        isStreaming: Bool = false,
        conversationId: String? = nil
    ) -> AttributedString {
        let normalizedInput = isStreaming ? MarkdownParser.stabilizeStreamingInline(text) : text
        if !MarkdownParser.mayNeedRichInlineParsing(normalizedInput, conversationId: conversationId) {
            return AttributedString(normalizedInput)
        }
        return richInline(for: normalizedInput, fontSize: fontSize, theme: theme, conversationId: conversationId).attr
    }
}

final class SelectableUITextView: UITextView {
    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = InlineCodeLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        disableTextDragInteractions()
    }

    override var isSelectable: Bool {
        didSet {
            disableTextDragInteractions()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        disableTextDragInteractions()
    }

    private func disableTextDragInteractions() {
        // 避免 iOS 16 长按只读富文本时触发 UITextDragAssistant / _UITextStorageDraggableGeometry
        // 删除选区外字符导致 NSMutableRLEArray NSRangeException 闪退；保留正常选择与复制菜单。
        textDragInteraction?.isEnabled = false
        for case let drag as UIDragInteraction in interactions {
            drag.isEnabled = false
        }
    }

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            super.contentOffset = isScrollEnabled ? newValue : .zero
        }
    }

    override func layoutSubviews() {
        if !isScrollEnabled && super.contentOffset != .zero {
            super.contentOffset = .zero
        }
        super.layoutSubviews()
    }
}

struct SelectableRichTextView: UIViewRepresentable {
    @Environment(\.workspaceFileOpener) private var openWorkspaceFile
    let attributedText: NSAttributedString
    let renderKey: String
    let accentColor: Color
    var wrapsLines: Bool = true
    var maxLayoutWidth: CGFloat? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenWorkspaceFile: openWorkspaceFile)
    }

    func makeUIView(context: Context) -> SelectableUITextView {
        let tv = SelectableUITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.contentInsetAdjustmentBehavior = .never
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 3, left: 2.5, bottom: 2, right: 2.5)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = wrapsLines
        if !wrapsLines {
            tv.textContainer.size = CGSize(width: CGFloat(100_000), height: CGFloat.greatestFiniteMagnitude)
        }
        tv.clipsToBounds = false
        tv.delaysContentTouches = false
        tv.delegate = context.coordinator
        tv.tintColor = UIColor(accentColor)
        tv.linkTextAttributes = [
            .foregroundColor: UIColor(accentColor)
        ]
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)

        context.coordinator.lastRenderKey = renderKey
        tv.attributedText = attributedText
        return tv
    }

    func updateUIView(_ uiView: SelectableUITextView, context: Context) {
        context.coordinator.onOpenWorkspaceFile = openWorkspaceFile
        uiView.tintColor = UIColor(accentColor)
        uiView.linkTextAttributes = [
            .foregroundColor: UIColor(accentColor)
        ]
        if context.coordinator.lastRenderKey != renderKey {
            context.coordinator.lastRenderKey = renderKey
            uiView.selectedTextRange = nil
            uiView.attributedText = attributedText
            uiView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableUITextView, context: Context) -> CGSize? {
        if !wrapsLines {
            let fitted = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            return CGSize(width: max(1, ceil(fitted.width)), height: max(1, ceil(fitted.height)))
        }
        if let maxWidth = maxLayoutWidth, maxWidth > 1 {
            let boundedProposal: CGFloat
            if let pw = proposal.width, pw.isFinite, pw > 1 {
                boundedProposal = min(pw, maxWidth)
            } else {
                boundedProposal = maxWidth
            }
            let natural = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            if ceil(natural.width) <= boundedProposal {
                return CGSize(width: max(1, ceil(natural.width)), height: max(1, ceil(natural.height)))
            }
            let wrappedHeight = MarkdownTextMeasurer.shared.height(for: attributedText, renderKey: renderKey, width: boundedProposal)
            return CGSize(width: boundedProposal, height: wrappedHeight)
        }
        let targetWidth = proposal.width ?? uiView.bounds.width
        guard targetWidth > 1 && targetWidth.isFinite else { return nil }
        let measured = MarkdownTextMeasurer.shared.height(for: attributedText, renderKey: renderKey, width: targetWidth)
        return CGSize(width: targetWidth, height: measured)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var lastRenderKey: String = ""
        var onOpenWorkspaceFile: (String) -> Void

        init(onOpenWorkspaceFile: @escaping (String) -> Void) {
            self.onOpenWorkspaceFile = onOpenWorkspaceFile
        }

        func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
            if let path = WorkspaceLinkCodec.relativePath(from: URL) {
                onOpenWorkspaceFile(path)
                return false
            }
            return true
        }
    }
}

private struct MarkdownLinkCopyContextMenu: ViewModifier {
    let urls: [URL]

    func body(content: Content) -> some View {
        if urls.isEmpty {
            content
        } else {
            content.contextMenu {
                ForEach(urls, id: \.absoluteString) { url in
                    Button {
                        UIPasteboard.general.url = url
                    } label: {
                        Label(copyTitle(for: url), systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }

    private func copyTitle(for url: URL) -> String {
        let host = url.host ?? url.absoluteString
        let path = url.path == "/" ? "" : url.path
        return "复制 \(String((host + path).prefix(42)))"
    }
}

struct MarkdownDocumentView: View {
    @Environment(\.chatConversationId) private var conversationId
    let content: String
    let theme: AppThemePalette
    var contentWidth: CGFloat? = nil
    var isStreaming: Bool = false
    var diagnosticIDPrefix: String? = nil

    var body: some View {
        if isStreaming {
            let blocks = MarkdownRenderCache.shared.blocks(for: content, isStreaming: true)
            let lastBlockId = blocks.last?.id
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    MarkdownBlockItemView(
                        block: block,
                        theme: theme,
                        contentWidth: contentWidth,
                        isStreaming: true,
                        isTrailingStreamingBlock: (block.id == lastBlockId)
                    )
                    .equatable()
                    .modifier(ChatLayoutProbe(identifier: diagnosticIDPrefix.map { "markdownBlock|\($0)|\(block.id)|\(block.diagnosticType)" }))
                }
                .modifier(ChatLayoutProbe(identifier: diagnosticIDPrefix.map { "markdownBlocksGroup|\($0)" }))
            }
            .modifier(ChatLayoutProbe(identifier: diagnosticIDPrefix.map { "markdownStack|\($0)" }))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            let segments = MarkdownRenderCache.shared.segments(for: content, theme: theme, conversationId: conversationId)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(segments) { segment in
                    switch segment {
                    case .prose(_, let text):
                        SelectableRichTextView(
                            attributedText: text.attr,
                            renderKey: text.key,
                            accentColor: theme.accent,
                            wrapsLines: true
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                    case .blockquote(_, let text):
                        SelectableRichTextView(
                            attributedText: text.attr,
                            renderKey: text.key,
                            accentColor: theme.accent,
                            wrapsLines: true
                        )
                        .padding(.leading, 12)
                        .padding(.trailing, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.elevatedBackground.opacity(0.6))
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(theme.accent.opacity(0.8))
                                .frame(width: 3.5)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    case .codeBlock(_, let language, let code):
                        CodeBlockCard(
                            language: language,
                            code: code,
                            theme: theme,
                            cardWidth: contentWidth,
                            isStreaming: false
                        )

                    case .table(_, let headers, let alignments, let rows):
                        MarkdownTableView(headers: headers, alignments: alignments, rows: rows, theme: theme, tableMaxWidth: contentWidth)

                    case .divider:
                        Rectangle()
                            .fill(theme.border)
                            .frame(height: 1)
                            .padding(.vertical, 2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MarkdownBlockItemView: View, Equatable {
    let block: MarkdownBlock
    let theme: AppThemePalette
    let contentWidth: CGFloat?
    let isStreaming: Bool
    var isTrailingStreamingBlock: Bool = false

    static func == (lhs: MarkdownBlockItemView, rhs: MarkdownBlockItemView) -> Bool {
        lhs.block == rhs.block &&
        lhs.theme == rhs.theme &&
        lhs.contentWidth == rhs.contentWidth &&
        lhs.isStreaming == rhs.isStreaming &&
        lhs.isTrailingStreamingBlock == rhs.isTrailingStreamingBlock
    }

    var body: some View {
        switch block {
        case .heading(_, let level, let text):
            headingView(level: level, text: text)

        case .paragraph(_, let text):
            MarkdownInlineText(text: text, fontSize: 15, weight: .regular, theme: theme, isStreaming: isTrailingStreamingBlock)
                .equatable()
                .lineSpacing(3.5)

        case .list(_, let items):
            let minIndent = items.map(\.indent).min() ?? 0
            let lastItemId = items.last?.id
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { item in
                    listItemView(item, baseIndent: minIndent, isLastItem: isTrailingStreamingBlock && (item.id == lastItemId))
                }
            }
            .padding(.vertical, 1)

        case .blockquote(_, let text):
            MarkdownInlineText(text: text, fontSize: 14, weight: .regular, theme: theme, isSecondary: true, isStreaming: isTrailingStreamingBlock)
                .equatable()
                .lineSpacing(3.5)
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.elevatedBackground.opacity(0.6))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(theme.accent.opacity(0.8))
                        .frame(width: 3.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .codeBlock(_, let language, let code):
            CodeBlockCard(
                language: language,
                code: code,
                theme: theme,
                cardWidth: contentWidth,
                isStreaming: isStreaming
            )

        case .table(_, let headers, let alignments, let rows):
            MarkdownTableView(headers: headers, alignments: alignments, rows: rows, theme: theme, tableMaxWidth: contentWidth)

        case .divider:
            Rectangle()
                .fill(theme.border)
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        let size: CGFloat = {
            switch level {
            case 1: return 19.0
            case 2: return 17.0
            case 3: return 15.8
            default: return 15.0
            }
        }()

        VStack(alignment: .leading, spacing: 4) {
            MarkdownInlineText(text: text, fontSize: size, weight: .bold, theme: theme, isStreaming: isTrailingStreamingBlock)
                .equatable()
                .lineSpacing(2.5)

            if level == 1 {
                Rectangle()
                    .fill(theme.border.opacity(0.6))
                    .frame(height: 1)
            }
        }
        .padding(.top, level <= 2 ? 4 : 2)
    }

    @ViewBuilder
    private func listItemView(_ item: MarkdownListItem, baseIndent: Int, isLastItem: Bool) -> some View {
        let normalizedIndent = max(0, min(item.indent - baseIndent, 4))
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch item.marker {
            case .bullet:
                Text(normalizedIndent == 0 ? "•" : (normalizedIndent == 1 ? "◦" : "▪"))
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundColor(theme.primaryText)
                    .frame(width: 12, alignment: .center)

            case .ordered(let num):
                Text(num)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(theme.primaryText)
                    .frame(minWidth: 16, alignment: .trailing)

            case .task(let checked):
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(checked ? theme.accent : theme.secondaryText)
                    .frame(width: 15, alignment: .center)
            }

            MarkdownInlineText(text: item.text, fontSize: 15, weight: .regular, theme: theme, isStreaming: isLastItem)
                .equatable()
                .lineSpacing(3.5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(normalizedIndent) * 14)
    }
}

private struct StreamingRevealSegment: Equatable {
    let startOffset: Int
    let endOffset: Int
    let startTime: TimeInterval
    let duration: TimeInterval
}

private struct StreamingSoftRevealText: View {
    let attributedText: AttributedString
    let fontSize: CGFloat
    let weight: Font.Weight
    let baseColor: Color
    let accentColor: Color

    @State private var revealedCount: Int = 0
    @State private var segments: [StreamingRevealSegment] = []
    @State private var pruneWorkItem: DispatchWorkItem? = nil

    private static let fadeDuration: TimeInterval = 0.18
    private static let staggerStep: TimeInterval = 0.012
    private static let minAlpha: Double = 0.35

    private var totalCount: Int {
        attributedText.characters.count
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: segments.isEmpty)) { context in
            Text(renderedAttributedString(at: context.date.timeIntervalSinceReferenceDate))
                .font(.system(size: fontSize, weight: weight))
                .tint(accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            let count = totalCount
            if count > 0 && revealedCount == 0 {
                revealedCount = count
                if count <= 80 {
                    let tailStart = max(0, count - min(24, count))
                    appendSegments(from: tailStart, to: count)
                }
            }
        }
        .onChange(of: totalCount) { newCount in
            if newCount > revealedCount {
                appendSegments(from: revealedCount, to: newCount)
                revealedCount = newCount
            } else if newCount < revealedCount {
                revealedCount = newCount
                let now = Date.timeIntervalSinceReferenceDate
                segments = segments.compactMap { seg in
                    guard now < seg.startTime + seg.duration else { return nil }
                    let s = min(seg.startOffset, newCount)
                    let e = min(seg.endOffset, newCount)
                    guard e > s else { return nil }
                    return StreamingRevealSegment(startOffset: s, endOffset: e, startTime: seg.startTime, duration: seg.duration)
                }
            }
        }
        .onDisappear {
            pruneWorkItem?.cancel()
            pruneWorkItem = nil
        }
    }

    private func appendSegments(from start: Int, to end: Int) {
        let delta = end - start
        guard delta > 0 else { return }
        let now = Date.timeIntervalSinceReferenceDate

        var active = segments.filter { now < $0.startTime + $0.duration }
        let sliceCount: Int
        if delta >= 12 {
            sliceCount = 3
        } else if delta >= 4 {
            sliceCount = 2
        } else {
            sliceCount = 1
        }

        let baseSize = delta / sliceCount
        let remainder = delta % sliceCount
        var cursor = start
        var maxEndTime = now

        for idx in 0..<sliceCount {
            let len = baseSize + (idx < remainder ? 1 : 0)
            guard len > 0 else { continue }
            let segStartTime = now + Double(idx) * Self.staggerStep
            let seg = StreamingRevealSegment(
                startOffset: cursor,
                endOffset: cursor + len,
                startTime: segStartTime,
                duration: Self.fadeDuration
            )
            active.append(seg)
            maxEndTime = max(maxEndTime, segStartTime + Self.fadeDuration)
            cursor += len
        }

        if active.count > 16 {
            active = Array(active.suffix(16))
        }
        segments = active

        pruneWorkItem?.cancel()
        let delay = max(0.04, maxEndTime - now + 0.03)
        let work = DispatchWorkItem {
            let current = Date.timeIntervalSinceReferenceDate
            let remaining = segments.filter { current < $0.startTime + $0.duration }
            if remaining.count != segments.count {
                segments = remaining
            }
        }
        pruneWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func preparedBaseAttributedString() -> AttributedString {
        var result = attributedText
        for run in result.runs {
            let r = run.range
            if result[r][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] == nil {
                if let uiFg = result[r][AttributeScopes.UIKitAttributes.ForegroundColorAttribute.self] {
                    result[r][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color(uiColor: uiFg)
                } else if run.link != nil {
                    result[r][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = accentColor
                } else {
                    result[r][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = baseColor
                }
            }
            if result[r][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] == nil,
               let uiBg = result[r][AttributeScopes.UIKitAttributes.BackgroundColorAttribute.self] {
                result[r][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Color(uiColor: uiBg)
            }
        }
        return result
    }

    private func renderedAttributedString(at now: TimeInterval) -> AttributedString {
        var result = preparedBaseAttributedString()
        guard !segments.isEmpty else { return result }
        let count = result.characters.count
        guard count > 0 else { return result }

        for seg in segments {
            let s = max(0, min(seg.startOffset, count))
            let e = max(s, min(seg.endOffset, count))
            guard e > s else { continue }

            let rawProgress = max(0.0, min(1.0, (now - seg.startTime) / seg.duration))
            guard rawProgress < 1.0 else { continue }

            let inv = 1.0 - rawProgress
            let eased = 1.0 - inv * inv
            let alpha = Self.minAlpha + (1.0 - Self.minAlpha) * eased

            let startIdx = result.characters.index(result.startIndex, offsetBy: s)
            let endIdx = result.characters.index(startIdx, offsetBy: e - s)

            for run in result[startIdx..<endIdx].runs {
                let runRange = run.range
                let fg = result[runRange][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] ?? baseColor
                result[runRange][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = fg.opacity(alpha)
                if let bg = result[runRange][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] {
                    result[runRange][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = bg.opacity(alpha)
                }
            }
        }

        return result
    }
}

struct MarkdownInlineText: View, Equatable {
    @Environment(\.chatConversationId) private var conversationId
    let text: String
    var fontSize: CGFloat = 15
    var weight: Font.Weight = .regular
    let theme: AppThemePalette
    var isSecondary: Bool = false
    var isStreaming: Bool = false

    static func == (lhs: MarkdownInlineText, rhs: MarkdownInlineText) -> Bool {
        lhs.text == rhs.text &&
        lhs.fontSize == rhs.fontSize &&
        lhs.weight == rhs.weight &&
        lhs.theme == rhs.theme &&
        lhs.isSecondary == rhs.isSecondary &&
        lhs.isStreaming == rhs.isStreaming
    }

    var body: some View {
        let normalizedInput = isStreaming ? MarkdownParser.stabilizeStreamingInline(text) : text
        let baseColor: Color = isSecondary ? theme.secondaryText : theme.primaryText
        let needsRich = MarkdownParser.mayNeedRichInlineParsing(normalizedInput, conversationId: conversationId)

        if isStreaming {
            let rich: (attr: AttributedString, urls: [URL]) = needsRich
                ? MarkdownRenderCache.shared.richInline(for: normalizedInput, fontSize: fontSize, theme: theme, conversationId: conversationId)
                : (AttributedString(normalizedInput), [])
            StreamingSoftRevealText(
                attributedText: rich.attr,
                fontSize: fontSize,
                weight: weight,
                baseColor: baseColor,
                accentColor: theme.accent
            )
            .modifier(MarkdownLinkCopyContextMenu(urls: rich.urls))
        } else if !needsRich {
            Text(normalizedInput)
                .font(.system(size: fontSize, weight: weight))
                .foregroundColor(baseColor)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let rich = MarkdownRenderCache.shared.richInline(
                for: normalizedInput,
                fontSize: fontSize,
                theme: theme,
                conversationId: conversationId
            )
            Text(rich.attr)
                .font(.system(size: fontSize, weight: weight))
                .foregroundColor(baseColor)
                .tint(theme.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(MarkdownLinkCopyContextMenu(urls: rich.urls))
        }
    }
}

struct MarkdownTableView: View {
    @Environment(\.chatConversationId) private var conversationId
    let headers: [String]
    let alignments: [HorizontalAlignment]
    let rows: [[String]]
    let theme: AppThemePalette
    var tableMaxWidth: CGFloat? = nil

    private var columnCount: Int {
        max(headers.count, rows.map { $0.count }.max() ?? 0)
    }

    private var columnWidths: [CGFloat] {
        guard columnCount > 0 else { return [] }
        var widths: [CGFloat] = []
        for col in 0..<columnCount {
            let headerText = col < headers.count ? MarkdownParser.stripInlineSyntax(headers[col]) : ""
            var maxUnits = MarkdownParser.visualWidth(of: headerText)
            for row in rows where col < row.count {
                let cellText = MarkdownParser.stripInlineSyntax(row[col])
                maxUnits = max(maxUnits, MarkdownParser.visualWidth(of: cellText))
            }

            let calculated: CGFloat
            if maxUnits <= 3 {
                calculated = 44
            } else if maxUnits <= 8 {
                calculated = max(64, CGFloat(maxUnits) * 10.0 + 20)
            } else if maxUnits <= 18 {
                calculated = min(150, max(88, CGFloat(maxUnits) * 8.5 + 20))
            } else {
                calculated = min(220, max(145, CGFloat(maxUnits) * 6.2 + 24))
            }
            widths.append(calculated)
        }

        let availableWidth = tableMaxWidth ?? max(240, UIScreen.main.bounds.width - 40)
        let total = widths.reduce(0, +)
        if total > 0 && total < availableWidth {
            let scale = availableWidth / total
            return widths.map { floor($0 * scale) }
        }
        return widths
    }

    var body: some View {
        let widths = columnWidths
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                tableRowView(cells: headers, widths: widths, isHeader: true)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    Rectangle()
                        .fill(theme.border)
                        .frame(height: 1)

                    tableRowView(
                        cells: row,
                        widths: widths,
                        isHeader: false,
                        isAlternate: rowIndex % 2 == 1
                    )
                }
            }
            .background(theme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(theme.border, lineWidth: 1)
            )
        }
        .frame(maxWidth: tableMaxWidth ?? .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func tableRowView(
        cells: [String],
        widths: [CGFloat],
        isHeader: Bool,
        isAlternate: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { col in
                let cellText = col < cells.count ? cells[col] : ""
                let width = col < widths.count ? widths[col] : 100
                let align = col < alignments.count ? alignments[col] : .leading

                cellContent(text: cellText, isHeader: isHeader, alignment: align)
                    .padding(.horizontal, 10)
                    .padding(.vertical, isHeader ? 9 : 8)
                    .frame(width: width, alignment: frameAlignment(for: align))
                    .overlay(alignment: .trailing) {
                        if col < columnCount - 1 {
                            Rectangle()
                                .fill(theme.border.opacity(0.75))
                                .frame(width: 1)
                        }
                    }
            }
        }
        .background(
            isHeader
                ? theme.elevatedBackground
                : (isAlternate ? theme.elevatedBackground.opacity(0.28) : theme.cardBackground)
        )
    }

    @ViewBuilder
    private func cellContent(text: String, isHeader: Bool, alignment: HorizontalAlignment) -> some View {
        let attr = MarkdownRenderCache.shared.nsCellText(text, isHeader: isHeader, alignment: alignment, theme: theme, conversationId: conversationId)
        let wsScope = conversationId ?? "__legacy__"
        let wsVer = LocalWorkspaceManager.workspaceVersion(for: conversationId)
        let key = "tbl|\(theme.backgroundHex)|\(theme.accentHex)|ws\(wsScope)#\(wsVer)|\(isHeader ? 1 : 0)|\(text.hashValue)|\(text.utf8.count)"
        SelectableRichTextView(
            attributedText: attr,
            renderKey: key,
            accentColor: theme.accent,
            wrapsLines: true
        )
        .frame(maxWidth: .infinity, alignment: frameAlignment(for: alignment))
    }

    private func frameAlignment(for align: HorizontalAlignment) -> Alignment {
        switch align {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }
}

enum MarkdownParser {
    struct IncrementalResult {
        let blocks: [MarkdownBlock]
        let safePrefixUTF8Count: Int?
        let safeBlocks: [MarkdownBlock]
        let safeNextBlockId: Int
    }

    struct WorkspaceMentionMatch {
        let range: Range<String.Index>
        let relativePath: String
    }

    private static func isAsciiPathTokenChar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar, scalar.isASCII else { return false }
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39)
            || (v >= 0x41 && v <= 0x5A)
            || (v >= 0x61 && v <= 0x7A)
            || v == 0x5F
            || v == 0x2E
            || v == 0x2F
            || v == 0x2D
    }

    static func workspaceMentionMatches(in text: String, conversationId: String? = nil) -> [WorkspaceMentionMatch] {
        let searchTerms = LocalWorkspaceManager.workspaceLinkSearchTerms(for: conversationId)
        guard !searchTerms.isEmpty, !text.isEmpty else { return [] }
        var occupied: [Range<String.Index>] = []
        var matches: [WorkspaceMentionMatch] = []

        for entry in searchTerms {
            let term = entry.term
            guard !term.isEmpty else { continue }
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: term, options: [], range: searchStart..<text.endIndex) {
                let overlaps = occupied.contains { found.lowerBound < $0.upperBound && $0.lowerBound < found.upperBound }
                if !overlaps {
                    let leftChar = found.lowerBound > text.startIndex
                        ? text[text.index(before: found.lowerBound)].unicodeScalars.last
                        : nil
                    let rightChar = found.upperBound < text.endIndex
                        ? text[found.upperBound].unicodeScalars.first
                        : nil
                    if !isAsciiPathTokenChar(leftChar) && !isAsciiPathTokenChar(rightChar) {
                        occupied.append(found)
                        matches.append(WorkspaceMentionMatch(range: found, relativePath: entry.relativePath))
                    }
                }
                searchStart = found.upperBound
            }
        }

        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// 零分配 UTF-8 扫描：判断字符串是否可能包含任何 Markdown 内联标记或缩进/自动链接
    static func mayNeedRichInlineParsing(_ text: String, conversationId: String? = nil) -> Bool {
        let utf8 = text.utf8
        guard let first = utf8.first else { return false }
        if first == 0x20 || first == 0x09 {
            return true
        }
        var prevWasNewline = false
        var hasSlash = false
        for byte in utf8 {
            if prevWasNewline && (byte == 0x20 || byte == 0x09) {
                return true
            }
            prevWasNewline = (byte == 0x0A)
            switch byte {
            case 0x2A, 0x5F, 0x60, 0x5B, 0x7E, 0x5C, 0x3C:
                // * _ ` [ ~ \ <
                return true
            case 0x2F:
                hasSlash = true
            default:
                break
            }
        }
        if hasSlash && (text.contains("http://") || text.contains("https://") || text.contains("github.com/")) {
            return true
        }
        let searchTerms = LocalWorkspaceManager.workspaceLinkSearchTerms(for: conversationId)
        if !searchTerms.isEmpty {
            for entry in searchTerms where text.contains(entry.term) {
                return true
            }
        }
        return false
    }

    static func parse(_ raw: String) -> [MarkdownBlock] {
        let normalized = raw.contains("\r") ? raw.replacingOccurrences(of: "\r\n", with: "\n") : raw
        return parseIncremental(normalized, startingId: 1).blocks
    }

    static func parseIncremental(_ normalized: String, startingId: Int) -> IncrementalResult {
        let lines = normalized.components(separatedBy: "\n")
        var lineStartUTF8Offsets: [Int] = []
        lineStartUTF8Offsets.reserveCapacity(lines.count + 1)
        var runningOffset = 0
        for (idx, l) in lines.enumerated() {
            lineStartUTF8Offsets.append(runningOffset)
            runningOffset += l.utf8.count + (idx < lines.count - 1 ? 1 : 0)
        }
        lineStartUTF8Offsets.append(normalized.utf8.count)

        var blocks: [MarkdownBlock] = []
        var nextId = startingId

        var safePrefixUTF8Count: Int? = nil
        var safeBlocks: [MarkdownBlock] = []
        var safeNextBlockId = startingId

        var i = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.paragraph(id: nextId, text: joined))
                nextId += 1
            }
            paragraphBuffer.removeAll()
        }

        func recordCheckpointIfHasRemaining(atLineIndex lineIdx: Int) {
            guard !blocks.isEmpty, lineIdx < lines.count else { return }
            safePrefixUTF8Count = lineStartUTF8Offsets[lineIdx]
            safeBlocks = blocks
            safeNextBlockId = nextId
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    i += 1
                }
                if i < lines.count {
                    recordCheckpointIfHasRemaining(atLineIndex: i)
                }
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let fence = String(trimmed.prefix(3))
                let langRaw = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let lang = langRaw.isEmpty ? "code" : langRaw
                i += 1
                var codeLines: [String] = []
                var didCloseFence = false
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) {
                        didCloseFence = true
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(id: nextId, language: lang, code: codeLines.joined(separator: "\n")))
                nextId += 1
                if didCloseFence && i < lines.count {
                    recordCheckpointIfHasRemaining(atLineIndex: i)
                }
                continue
            }

            if i + 1 < lines.count,
               line.contains("|"),
               let alignments = parseTableSeparator(lines[i + 1]) {
                let headerCells = splitTableRow(line)
                if !headerCells.isEmpty {
                    flushParagraph()
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count {
                        let rowLine = lines[i]
                        let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowLine.contains("|") || rowTrimmed.hasPrefix("```") || rowTrimmed.hasPrefix("#") {
                            break
                        }
                        if parseTableSeparator(rowLine) != nil {
                            i += 1
                            continue
                        }
                        let cells = splitTableRow(rowLine)
                        if !cells.isEmpty {
                            rows.append(cells)
                        }
                        i += 1
                    }
                    blocks.append(.table(id: nextId, headers: headerCells, alignments: alignments, rows: rows))
                    nextId += 1
                    continue
                }
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider(id: nextId))
                nextId += 1
                i += 1
                if i < lines.count {
                    recordCheckpointIfHasRemaining(atLineIndex: i)
                }
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(id: nextId, level: heading.level, text: heading.text))
                nextId += 1
                i += 1
                if i < lines.count {
                    recordCheckpointIfHasRemaining(atLineIndex: i)
                }
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if qTrimmed.hasPrefix(">") {
                        var dropped = String(qTrimmed.dropFirst())
                        if dropped.hasPrefix(" ") {
                            dropped.removeFirst()
                        }
                        quoteLines.append(dropped)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.blockquote(id: nextId, text: quoteLines.joined(separator: "\n")))
                nextId += 1
                continue
            }

            if let firstItem = parseListItem(line, id: 0) {
                flushParagraph()
                var items: [MarkdownListItem] = [firstItem]
                i += 1
                var itemCounter = 1
                while i < lines.count {
                    let nextLine = lines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        break
                    }
                    if let parsedItem = parseListItem(nextLine, id: itemCounter) {
                        items.append(parsedItem)
                        itemCounter += 1
                        i += 1
                    } else if (nextLine.hasPrefix("  ") || nextLine.hasPrefix("\t")),
                              !nextTrimmed.hasPrefix("#"),
                              !nextTrimmed.hasPrefix("```"),
                              !nextTrimmed.hasPrefix(">"),
                              !nextTrimmed.hasPrefix("|") {
                        items[items.count - 1].text += "\n" + nextTrimmed
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.list(id: nextId, items: items))
                nextId += 1
                continue
            }

            paragraphBuffer.append(line)
            i += 1
        }

        flushParagraph()
        return IncrementalResult(
            blocks: blocks,
            safePrefixUTF8Count: safePrefixUTF8Count,
            safeBlocks: safeBlocks,
            safeNextBlockId: safeNextBlockId
        )
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.first == "#" else { return nil }
        var level = 0
        for ch in trimmed {
            if ch == "#" {
                level += 1
            } else {
                break
            }
        }
        guard level >= 1 && level <= 6 else { return nil }
        let remainder = trimmed.dropFirst(level)
        guard let first = remainder.first,
              first == " " || first == "\t" || (first.unicodeScalars.first?.value ?? 0) > 127 else {
            return nil
        }
        var cleaned = remainder.trimmingCharacters(in: .whitespaces)
        while cleaned.hasSuffix("#") {
            cleaned.removeLast()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        return (level, cleaned)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard let first = trimmed.first, first == "-" || first == "*" || first == "_" else { return false }
        guard trimmed.count >= 3 else { return false }
        var count = 0
        for ch in trimmed {
            if ch == first {
                count += 1
            } else if ch != " " {
                return false
            }
        }
        return count >= 3
    }

    private static func parseListItem(_ line: String, id: Int) -> MarkdownListItem? {
        var leadingSpaces = 0
        for ch in line {
            if ch == " " {
                leadingSpaces += 1
            } else if ch == "\t" {
                leadingSpaces += 2
            } else {
                break
            }
        }
        let indent = leadingSpaces / 2
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return nil }

        if first == "-" || first == "*" || first == "+" || first == "•" {
            let afterBullet = trimmed.dropFirst()
            guard afterBullet.first == " " || afterBullet.first == "\t" else { return nil }
            let body = afterBullet.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("[ ] ") || body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                let checked = body.hasPrefix("[x] ") || body.hasPrefix("[X] ")
                let taskText = String(body.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                return MarkdownListItem(id: id, indent: indent, marker: .task(checked), text: taskText)
            }
            return MarkdownListItem(id: id, indent: indent, marker: .bullet, text: body)
        }

        if first.isNumber {
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex, trimmed[idx].isNumber {
                idx = trimmed.index(after: idx)
            }
            guard idx < trimmed.endIndex, (trimmed[idx] == "." || trimmed[idx] == ")") else {
                return nil
            }
            let afterDot = trimmed.index(after: idx)
            guard afterDot < trimmed.endIndex, (trimmed[afterDot] == " " || trimmed[afterDot] == "\t") else {
                return nil
            }
            let markerStr = String(trimmed[..<afterDot])
            let body = String(trimmed[afterDot...]).trimmingCharacters(in: .whitespaces)
            return MarkdownListItem(id: id, indent: indent, marker: .ordered(markerStr), text: body)
        }

        return nil
    }

    private static func parseTableSeparator(_ line: String) -> [HorizontalAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return nil }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return nil }

        var alignments: [HorizontalAlignment] = []
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            var slice = Substring(c)
            let hasLeadingColon = slice.first == ":"
            if hasLeadingColon { slice = slice.dropFirst() }
            let hasTrailingColon = slice.last == ":"
            if hasTrailingColon { slice = slice.dropLast() }
            guard !slice.isEmpty && slice.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if hasLeadingColon && hasTrailingColon {
                alignments.append(.center)
            } else if hasTrailingColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var working = line.trimmingCharacters(in: .whitespaces)
        if working.hasPrefix("|") {
            working.removeFirst()
        }
        if working.hasSuffix("|") && !working.hasSuffix("\\|") {
            working.removeLast()
        }

        let placeholder = "\u{FFFF}"
        let safe = working.replacingOccurrences(of: "\\|", with: placeholder)
        return safe.components(separatedBy: "|").map {
            $0.replacingOccurrences(of: placeholder, with: "|").trimmingCharacters(in: .whitespaces)
        }
    }

    static func stabilizeStreamingInline(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var lines = input.components(separatedBy: "\n")
        guard let lastIdx = lines.indices.last else { return input }
        var lastLine = lines[lastIdx]

        let backtickCount = lastLine.filter { $0 == "`" }.count
        if backtickCount % 2 == 1 {
            if lastLine.hasSuffix("`") {
                lastLine.removeLast()
            } else {
                lastLine += "`"
            }
            lines[lastIdx] = lastLine
            return lines.joined(separator: "\n")
        }

        if let linkSplit = lastLine.range(of: "](", options: .backwards) {
            let afterParen = lastLine[linkSplit.upperBound...]
            if !afterParen.contains(")") && !afterParen.contains(" ") {
                let beforeLinkSplit = lastLine[..<linkSplit.lowerBound]
                if let openBracket = beforeLinkSplit.lastIndex(of: "[") {
                    let label = lastLine[lastLine.index(after: openBracket)..<linkSplit.lowerBound]
                    lastLine = String(lastLine[..<openBracket]) + label
                }
            }
        }

        if lastLine.hasSuffix("**") {
            let withoutTrailing = String(lastLine.dropLast(2))
            let previousPairs = withoutTrailing.components(separatedBy: "**").count - 1
            if previousPairs % 2 == 0 {
                lastLine = withoutTrailing
            }
        } else if lastLine.hasSuffix("*") && !lastLine.hasSuffix("**") {
            lastLine.removeLast()
        }

        let boldCount = lastLine.components(separatedBy: "**").count - 1
        if boldCount % 2 == 1 {
            lastLine += "**"
        }

        lines[lastIdx] = lastLine
        return lines.joined(separator: "\n")
    }

    static func enrichAutoLinksAndSpaces(_ input: String) -> String {
        let lines = input.components(separatedBy: "\n")
        let processedLines = lines.map { line -> String in
            var leadingCount = 0
            for ch in line {
                if ch == " " {
                    leadingCount += 1
                } else if ch == "\t" {
                    leadingCount += 2
                } else {
                    break
                }
            }
            if leadingCount > 0 {
                let nbsp = String(repeating: "\u{00A0}", count: leadingCount)
                let rest = line.drop(while: { $0 == " " || $0 == "\t" })
                return nbsp + rest
            }
            return line
        }

        var joined = processedLines.joined(separator: "\n")

        if joined.contains("github.com/") && !joined.contains("](") && !joined.contains("`") {
            joined = joined.replacingOccurrences(
                of: #"(?<![/\w])(github\.com/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)?)"#,
                with: "[$1](https://$1)",
                options: .regularExpression
            )
        }
        return joined
    }

    static func stripInlineSyntax(_ text: String) -> String {
        var s = text
        if s.contains("](") {
            s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func visualWidth(of text: String) -> Double {
        var total = 0.0
        for scalar in text.unicodeScalars {
            if scalar.value > 0x2E80 {
                total += 1.85
            } else {
                total += 1.0
            }
        }
        return total
    }
}
