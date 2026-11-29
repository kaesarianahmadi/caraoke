import Foundation
import MetricKit
#if canImport(Sentry)
import Sentry
#endif

/// Native crash & diagnostic reporter backed by Sentry + MetricKit.
final class CrashReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReporter()

    private let userDefaultsKey = "app.caraoke.pending_crash"
    private var isStarted = false

    private override init() {
        super.init()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        #if canImport(Sentry)
        if let dsn = SecretsLoader.sentryDSN {
            SentrySDK.start { options in
                options.dsn = dsn
                options.enableAutoSessionTracking = true
                options.enableWatchdogTerminationTracking = true
                #if DEBUG
                options.debug = true
                #endif
            }
        }
        #endif

        installExceptionHandler()
        MXMetricManager.shared.add(self)
        flushPendingCrashReport()
    }

    static func recordError(_ error: Error) {
        #if canImport(Sentry)
        SentrySDK.capture(error: error)
        #endif
    }

    private func installExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            let crashData: [String: Any] = [
                "type": "UncaughtException",
                "name": exception.name.rawValue,
                "reason": exception.reason ?? "Unknown",
                "callStack": exception.callStackSymbols,
                "timestamp": ISO8601DateFormatter().string(from: Date())
            ]
            if let data = try? JSONSerialization.data(withJSONObject: crashData) {
                UserDefaults.standard.set(data, forKey: "app.caraoke.pending_crash")
            }
        }
    }

    private func flushPendingCrashReport() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey) else { return }
        UserDefaults.standard.removeObject(forKey: userDefaultsKey)
        #if canImport(Sentry)
        if let summary = String(data: data, encoding: .utf8) {
            SentrySDK.capture(message: "PendingUncaughtException: \(summary.prefix(1500))")
        }
        #endif
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        #if canImport(Sentry)
        for payload in payloads {
            guard let crashes = payload.crashDiagnostics, !crashes.isEmpty else { continue }
            for crash in crashes {
                if let text = String(data: crash.jsonRepresentation(), encoding: .utf8) {
                    SentrySDK.capture(message: "MetricKitCrash: \(text.prefix(1500))")
                }
            }
        }
        #endif
    }

    func didReceive(_ payloads: [MXMetricPayload]) {}
}
