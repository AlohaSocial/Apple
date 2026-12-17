// SPDX-License-Identifier: MIT

// Debug builds only, like the mock server it goes with: the screen tours
// and the tests use it, and a release build has no reason to carry it.
#if DEBUG
    import Foundation

    /// An on-device model that is always there and answers in a fixed way,
    /// so the mock server's tours (`-AlohaMockIntelligence`) and the tests
    /// can see the Intelligence features on a simulator or a runner that has
    /// no Apple Intelligence.
    ///
    /// The catch-up goes through the real packing and the real reading of
    /// the answer (`CatchUpSummariser`); only the model's words are made up,
    /// from the numbered lines it is given.
    public struct MockIntelligence: IntelligenceProviding {
        /// Small, so a catch-up of a few dozen posts is summarised in parts,
        /// as a long one is on a device.
        let budget: Int

        public init(budget: Int = 1200) {
            self.budget = budget
        }

        public var availability: IntelligenceAvailability { .available }
        public var canDescribeImages: Bool { true }

        public func rewrite(
            _ text: String, style: RewriteStyle, maximumCharacters: Int
        ) async throws -> String {
            String(text.prefix(maximumCharacters))
        }

        public func describeImage(_ imageData: Data) async throws -> String {
            "A photograph with soft colours."
        }

        public func summarise(_ passages: [String]) async throws -> String {
            guard !passages.isEmpty else { throw IntelligenceError.failed }
            return "A conversation of \(passages.count) posts."
        }

        public func catchUp(
            _ items: [CatchUpItem], kind: CatchUpKind
        ) async throws -> CatchUpDigest {
            let summariser = CatchUpSummariser(
                budget: budget,
                measure: { ThreadSummariser.estimatedTokens($0) },
                respond: { _, prompt in Self.answer(to: prompt) })
            return try await summariser.digest(items, kind: kind)
        }

        /// One bullet per author, in the order they first appear, naming
        /// what their first line opens with and ending with their lines'
        /// numbers — the shape the instructions ask the model for.
        static func answer(to prompt: String) -> String {
            var order: [String] = []
            var lines: [String: [Int]] = [:]
            var openings: [String: String] = [:]
            for line in prompt.split(whereSeparator: \.isNewline) {
                guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                    let number = Int(line[line.index(after: line.startIndex)..<close])
                else { continue }
                let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                guard let colon = rest.firstIndex(of: ":") else { continue }
                let author = String(rest[..<colon])
                let words = rest[rest.index(after: colon)...].split(separator: " ").prefix(5)
                if lines[author] == nil {
                    order.append(author)
                    openings[author] = words.joined(separator: " ")
                }
                lines[author, default: []].append(number)
            }
            return order.prefix(3).map { author in
                let numbers = (lines[author] ?? []).map(String.init).joined(separator: ", ")
                return "- \(author) posted about “\(openings[author] ?? "")…” [\(numbers)]"
            }.joined(separator: "\n")
        }
    }
#endif
