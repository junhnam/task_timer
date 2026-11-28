import Foundation

public struct ProjectMatchResult: Sendable, Equatable {
    public enum Reason: String, Sendable, Equatable {
        case workspacePath
        case keywordOrName
    }

    public let project: Project
    public let reason: Reason

    public init(project: Project, reason: Reason) {
        self.project = project
        self.reason = reason
    }
}

public enum ProjectMatcher {
    /// Normalize a filesystem path using NFC canonical mapping (prevents macOS NFD/NFC mismatch).
    public static func normalizePath(_ rawPath: String) -> String {
        let expanded = (rawPath as NSString).expandingTildeInPath
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let nfc = standardized.precomposedStringWithCanonicalMapping
        if nfc.count > 1 && nfc.hasSuffix("/") {
            return String(nfc.dropLast())
        }
        return nfc
    }

    public static func normalizeText(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Returns true if the given path is a broad container folder (such as home, Documents, Desktop,
    /// or a non-git parent directory of another registered project) that must NOT be bound to a single project.
    public static func isGenericContainerPath(
        _ rawPath: String,
        existingProjects: [Project] = [],
        fileManager: FileManager = .default
    ) -> Bool {
        let norm = normalizePath(rawPath)
        if norm.isEmpty || norm == "/" { return true }

        // If the folder itself is a concrete git repository, it is a specific project root
        let gitPath = URL(fileURLWithPath: norm).appendingPathComponent(".git").path
        if fileManager.fileExists(atPath: gitPath) {
            return false
        }

        let home = normalizePath(NSHomeDirectory())
        let genericNames = [
            home,
            "\(home)/Documents",
            "\(home)/ドキュメント",
            "\(home)/Desktop",
            "\(home)/デスクトップ",
            "\(home)/Downloads",
            "\(home)/ダウンロード",
            "/tmp",
            "/private/tmp",
            "/Users"
        ].map(normalizePath)
        if genericNames.contains(norm) {
            return true
        }

        // If this non-git path is a parent of any existing project's workspacePath, treat it as a container folder
        for project in existingProjects {
            for existingPath in project.workspacePaths {
                let normExisting = normalizePath(existingPath)
                if normExisting != norm && normExisting.hasPrefix(norm + "/") {
                    return true
                }
            }
        }

        return false
    }

    /// Attempts to match an existing non-archived project from filesystem paths or user prompt text.
    public static func match(
        projects: [Project],
        paths: [String],
        prompt: String?
    ) -> ProjectMatchResult? {
        let activeProjects = projects.filter { !$0.isArchived }
        let normalizedInputPaths = paths
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(normalizePath)

        // 1. Workspace path match (exact or subpath, longest registered path wins; skip generic containers)
        var bestPathMatch: (project: Project, length: Int)?
        for project in activeProjects {
            for registered in project.workspacePaths {
                let normReg = normalizePath(registered)
                guard !normReg.isEmpty else { continue }
                if isGenericContainerPath(normReg, existingProjects: activeProjects) { continue }
                for input in normalizedInputPaths {
                    if input == normReg || input.hasPrefix(normReg + "/") {
                        if bestPathMatch == nil || normReg.count > bestPathMatch!.length {
                            bestPathMatch = (project, normReg.count)
                        }
                    }
                }
            }
        }
        if let bestPathMatch {
            return ProjectMatchResult(project: bestPathMatch.project, reason: .workspacePath)
        }

        // 2. Project name or keyword match in prompt text
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalizedPrompt = normalizeText(prompt)
            var bestTextMatch: (project: Project, score: Int)?

            for project in activeProjects {
                var candidates = [project.name] + project.keywords
                candidates = candidates.map(normalizeText).filter { !$0.isEmpty }
                for term in candidates {
                    if textContainsTerm(haystack: normalizedPrompt, term: term) {
                        let score = term.count
                        if bestTextMatch == nil || score > bestTextMatch!.score {
                            bestTextMatch = (project, score)
                        }
                    }
                }
            }

            if let bestTextMatch {
                return ProjectMatchResult(project: bestTextMatch.project, reason: .keywordOrName)
            }
        }

        return nil
    }

    /// Infers a concrete project name & root path when the given directory is a dedicated project root (e.g. contains `.git`).
    /// Returns nil for generic parent directories (such as home directory, Documents, Desktop, etc.).
    public static func inferProjectFromGitRepository(at path: String, fileManager: FileManager = .default) -> (name: String, rootPath: String)? {
        let normalized = normalizePath(path)
        guard !normalized.isEmpty, normalized != "/" else { return nil }

        let home = normalizePath(NSHomeDirectory())
        if normalized == home { return nil }

        var current = URL(fileURLWithPath: normalized)
        var depth = 0
        while depth < 6 {
            let currentPath = normalizePath(current.path)
            if currentPath == "/" || currentPath == home {
                return nil
            }
            let gitDir = current.appendingPathComponent(".git").path
            if fileManager.fileExists(atPath: gitDir) {
                let name = current.lastPathComponent.precomposedStringWithCanonicalMapping
                if !name.isEmpty {
                    return (name: name, rootPath: currentPath)
                }
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
            depth += 1
        }
        return nil
    }

    private static func textContainsTerm(haystack: String, term: String) -> Bool {
        let isASCIIAlnumOnly = term.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
        if isASCIIAlnumOnly && term.count <= 2 {
            // Avoid accidental substring hits for very short ASCII tokens (e.g. "ai", "qa")
            let pattern = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: term) + "(?![a-z0-9])"
            return haystack.range(of: pattern, options: .regularExpression) != nil
        }
        return haystack.contains(term)
    }
}
