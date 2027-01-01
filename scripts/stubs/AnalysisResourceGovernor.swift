// A fixed, nominal budget. The real governor reads Low Power Mode, heat and
// battery, so on a laptop in Low Power Mode it allows one job and the queue
// checks time out. The budget policy itself is covered by
// check-analysis-governor.sh.
enum AnalysisTaskPriority { case utility; var taskPriority: TaskPriority { .utility } }
struct AnalysisBudget {
    let maxConcurrentJobs = 4
    let allowSpeculativeLookahead = 2
    let taskPriority = AnalysisTaskPriority.utility
}
struct AnalysisResourceGovernor {
    static let shared = AnalysisResourceGovernor()
    let budget = AnalysisBudget()
}
