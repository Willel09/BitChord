import Foundation

// ProxyTransport reports every request to the app's data-usage counter
// (DataSaver.swift), which drags in the player and the video stack. The
// standalone checks do not count bytes, so they link this empty one instead.
enum DataUsageMetrics {
    static func record(_ metrics: URLSessionTaskMetrics, task: URLSessionTask, download: Bool = false) {}
}
