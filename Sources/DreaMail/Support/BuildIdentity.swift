import Foundation

/// The build identity About shows: set by the Makefile at build time
/// (Config/Signing.xcconfig, DEC-159).
enum BuildIdentity {
    /// The text in About's "Version 0.7.0 (…)" parentheses: commit count, short
    /// hash and commit date (Unix time) of the build, each left out when
    /// unknown (a count of 0, an empty value). Empty when nothing is known.
    static func text(build: String?, commit: String?, commitDate: String?) -> String {
        let count = build.flatMap(Int.init).flatMap { $0 > 0 ? "build \($0)" : nil }
        let hash = commit.flatMap { $0.isEmpty ? nil : $0 }
        let date = commitDate.flatMap(TimeInterval.init).map {
            Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted)
        }
        let head = [count, hash].compactMap { $0 }.joined(separator: " · ")
        return [head.isEmpty ? nil : head, date].compactMap { $0 }.joined(separator: ", ")
    }
}
