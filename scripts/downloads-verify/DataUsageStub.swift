import Foundation

/// The app counts transferred bytes per category (DataSaver.swift); that
/// file needs the whole app, so the download checks count nothing.
enum DataUsageMetrics {
    static func record(_ metrics: URLSessionTaskMetrics, task: URLSessionTask, download: Bool = false) {}
}
