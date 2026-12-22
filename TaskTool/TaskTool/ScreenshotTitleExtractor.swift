//
//  ScreenshotTitleExtractor.swift
//  TaskTool
//

import Foundation

/// A single recognized line of text from Vision OCR with normalized geometry (0...1).
struct OCRTextBlock: Equatable, Sendable {
    let text: String
    /// Normalized bounding box height (0...1), used to detect headings / prominent text.
    let height: Double
    /// Normalized vertical position from top (0 = top, 1 = bottom).
    let topY: Double

    nonisolated init(text: String, height: Double = 0.03, topY: Double = 0.5) {
        self.text = text
        self.height = height
        self.topY = topY
    }
}

enum ScreenshotTitleExtractor {
    private static let maxTitleLength = 80

    /// Produces a concise, human-friendly task title from OCR text blocks.
    /// Prefers prominent/heading text near the top while skipping short UI chrome/timestamps.
    static func suggestTitle(from blocks: [OCRTextBlock], fallbackDate: Date = Date()) -> String {
        let cleanedBlocks: [(text: String, height: Double, topY: Double)] = blocks.compactMap { block in
            let normalized = normalizeWhitespace(block.text)
            guard isMeaningfulTitleCandidate(normalized) else { return nil }
            return (normalized, block.height, block.topY)
        }

        guard !cleanedBlocks.isEmpty else {
            return fallbackTitle(for: fallbackDate)
        }

        // Score candidates: favor larger font height (headings/subjects) and earlier vertical position,
        // with a small bonus for multi-word phrases over single tokens.
        let maxHeight = cleanedBlocks.map(\.height).max() ?? 0.03
        let best = cleanedBlocks.max { lhs, rhs in
            score(lhs, maxHeight: maxHeight) < score(rhs, maxHeight: maxHeight)
        }

        return truncateTitle(best?.text ?? cleanedBlocks[0].text)
    }

    /// Formats all non-empty OCR lines into clean markdown notes so the screenshot is searchable.
    static func formatExtractedNotes(from blocks: [OCRTextBlock]) -> String {
        let lines = blocks
            .sorted { lhs, rhs in
                if abs(lhs.topY - rhs.topY) > 0.015 {
                    return lhs.topY < rhs.topY
                }
                return lhs.text < rhs.text
            }
            .map { normalizeWhitespace($0.text) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return "" }
        return "## Extracted Text\n" + lines.joined(separator: "\n")
    }

    static func fallbackTitle(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return "Screenshot – \(formatter.string(from: date))"
    }

    private static func score(
        _ candidate: (text: String, height: Double, topY: Double),
        maxHeight: Double
    ) -> Double {
        let relativeHeight = maxHeight > 0 ? (candidate.height / maxHeight) : 0.5
        let positionScore = max(0, 1.0 - candidate.topY)
        let wordCount = candidate.text.split(separator: " ").count
        let lengthBonus: Double = (wordCount >= 2 && wordCount <= 14) ? 0.25 : 0.0
        let urlPenalty: Double = isURLOnly(candidate.text) ? -0.6 : 0.0
        return (relativeHeight * 0.55) + (positionScore * 0.35) + lengthBonus + urlPenalty
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func isMeaningfulTitleCandidate(_ text: String) -> Bool {
        guard text.count >= 3 else { return false }
        // Must contain at least two letters so pure timestamps ("12:45"), counters ("3/10"), or symbols are skipped.
        let letterCount = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return false }
        // Skip common single-word macOS/browser chrome noise.
        let chromeNoise: Set<String> = [
            "file", "edit", "view", "window", "help", "search", "close", "cancel",
            "ok", "save", "done", "back", "next", "menu", "share", "reply", "forward"
        ]
        if chromeNoise.contains(text.lowercased()) {
            return false
        }
        return true
    }

    private static func isURLOnly(_ text: String) -> Bool {
        let lower = text.lowercased()
        return !lower.contains(" ") && (lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www."))
    }

    private static func truncateTitle(_ text: String) -> String {
        guard text.count > maxTitleLength else { return text }
        let prefix = String(text.prefix(maxTitleLength))
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > 30 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }
}
