import Foundation

enum LLMUsageLog {
    /// One summary row per task over the window.
    struct TaskSpend: Equatable {
        var task: LLMTask
        var promptTokens: Int
        var completionTokens: Int
        var cacheCreationTokens = 0
        var cacheReadTokens = 0
    }

    private struct Aggregate {
        var task: LLMTask
        var promptTokens = 0
        var completionTokens = 0
        var cacheCreationTokens = 0
        var cacheReadTokens = 0
    }

    static func summarize(rows: [LLMUsageRow], since: Date) -> [TaskSpend] {
        var aggregates: [String: Aggregate] = [:]

        for row in rows where row.createdAt >= since {
            guard let task = LLMTask(rawValue: row.task) else { continue }
            var aggregate = aggregates[task.rawValue] ?? Aggregate(task: task)
            aggregate.promptTokens += row.promptTokens
            aggregate.completionTokens += row.completionTokens
            aggregate.cacheCreationTokens += row.cacheCreationTokens
            aggregate.cacheReadTokens += row.cacheReadTokens
            aggregates[task.rawValue] = aggregate
        }

        return LLMTask.allCases.compactMap { task in
            guard let aggregate = aggregates[task.rawValue] else { return nil }
            return TaskSpend(task: aggregate.task,
                             promptTokens: aggregate.promptTokens,
                             completionTokens: aggregate.completionTokens,
                             cacheCreationTokens: aggregate.cacheCreationTokens,
                             cacheReadTokens: aggregate.cacheReadTokens)
        }
    }

    static func row(task: LLMTask, config: LLMProviderConfig, model: String,
                    usage: LLMUsage, now: Date) -> LLMUsageRow {
        LLMUsageRow(id: UUID().uuidString, task: task.rawValue,
                    providerID: config.id.uuidString, model: model,
                    promptTokens: usage.promptTokens,
                    completionTokens: usage.completionTokens,
                    cacheCreationTokens: usage.cacheCreationInputTokens,
                    cacheReadTokens: usage.cacheReadInputTokens,
                    createdAt: now)
    }
}
