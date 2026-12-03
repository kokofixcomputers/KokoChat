import UIKit
import UserNotifications
import BackgroundTasks

/// Local notifications: a reply finished, or the AI is waiting for your answer, while the app is not in front.
/// Same settings as the web (enabled, onFinish, onApproval, sound).
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var openChat: ((String) -> Void)?
    private var bg: [String: UIBackgroundTaskIdentifier] = [:]

    func install() { UNUserNotificationCenter.current().delegate = self }

    func ensurePermission() async -> Bool {
        let c = UNUserNotificationCenter.current()
        let s = await c.notificationSettings()
        switch s.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default: return (try? await c.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    func post(id: String, title: String, body: String, chatId: String?, sound: Bool) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        if sound { c.sound = .default }
        if let chatId { c.userInfo = ["chatId": chatId] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// Keep a reply running for the extra time iOS grants after you leave the app.
    func keepAlive(_ key: String, title: String = "Koko") {
        // asks the first time only (iOS remembers the answer); without it nothing can be shown when the reply is done
        Task { _ = await ensurePermission() }
        guard bg[key] == nil else { return }
        bg[key] = UIApplication.shared.beginBackgroundTask(withName: "reply-\(key)") { [weak self] in self?.release(key) }
        // iOS 26+: a continued processing task keeps the reply running well past the usual few seconds and shows
        // its progress on the Lock Screen / Dynamic Island. It has to start from something the user just did.
        if #available(iOS 26.0, *) { continued(key, title: title) }
    }
    func release(_ key: String) {
        if let t = bg.removeValue(forKey: key) { UIApplication.shared.endBackgroundTask(t) }
        if #available(iOS 26.0, *) { endContinued(key) }
    }

    static let bgPrefix = "cc.kokodev.kokochat.run."
    private var cont: [String: Any] = [:]          // chatId -> BGContinuedProcessingTask
    private var contTicks: [String: Task<Void, Never>] = [:]
    private var registeredBG = Set<String>()
    private var contDone = Set<String>()           // finished before the system started the task

    @available(iOS 26.0, *)
    private func continued(_ key: String, title: String) {
        contDone.remove(key)
        let id = Self.bgPrefix + key
        // each task needs its own handler registered before it is submitted (once per identifier per launch)
        if !registeredBG.contains(id) {
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
                guard let t = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                MainActor.assumeIsolated { Notifier.shared.began(t) }
            }
            guard ok else { NSLog("Koko: continued processing not registered"); return }
            registeredBG.insert(id)
        }
        let r = BGContinuedProcessingTaskRequest(identifier: id, title: title.isEmpty ? "Koko" : title, subtitle: "Writing a reply")
        r.strategy = .queue
        do { try BGTaskScheduler.shared.submit(r) } catch { NSLog("Koko: continued processing refused: \(error)") }
    }

    @available(iOS 26.0, *)
    private func began(_ t: BGContinuedProcessingTask) {
        let key = String(t.identifier.dropFirst(Self.bgPrefix.count))
        if contDone.remove(key) != nil || bg[key] == nil { t.setTaskCompleted(success: true); return }
        cont[key] = t
        t.progress.totalUnitCount = 100
        t.progress.completedUnitCount = 2
        t.expirationHandler = { [weak self] in Task { @MainActor in self?.endContinued(key, success: false) } }
        // the system expects steady progress, and a reply has no known length: creep towards the end
        contTicks[key]?.cancel()
        contTicks[key] = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let p = t.progress
                p.completedUnitCount = min(95, p.completedUnitCount + max(1, (96 - p.completedUnitCount) / 12))
            }
        }
    }

    /// what the task shows while it runs ("Searching the web", "Running a command")
    func continuedStatus(_ key: String, _ text: String) {
        if #available(iOS 26.0, *), let t = cont[key] as? BGContinuedProcessingTask { t.updateTitle(t.title, subtitle: text) }
    }

    @available(iOS 26.0, *)
    private func endContinued(_ key: String, success: Bool = true) {
        contTicks.removeValue(forKey: key)?.cancel()
        if let t = cont.removeValue(forKey: key) as? BGContinuedProcessingTask {
            t.progress.completedUnitCount = t.progress.totalUnitCount
            t.setTaskCompleted(success: success)
        } else { contDone.insert(key) }
    }

    // the completion-handler forms: UIKit wants the handler called on the main thread
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["chatId"] as? String
        DispatchQueue.main.async {
            if let id { MainActor.assumeIsolated { Notifier.shared.openChat?(id) } }
            done()
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([]) }
}

extension Store {
    private func chatTitle(_ id: String) -> String { chat(id)?.title ?? "Koko" }
    private func clean(_ s: String, _ n: Int) -> String { String(s.replacingOccurrences(of: "[*_`#>]", with: "", options: .regularExpression).split(whereSeparator: \.isNewline).joined(separator: " ").prefix(n)) }

    func notifyFinished(_ chatId: String, text: String, error: String?) {
        let s = settings
        guard s.notifyEnabled, s.notifyOnFinish, !appActive else { return }
        Notifier.shared.post(id: "done:\(chatId)", title: error == nil ? chatTitle(chatId) : "\(chatTitle(chatId)) · failed", body: error ?? (clean(text, 160).isEmpty ? "Reply finished." : clean(text, 160)), chatId: chatId, sound: s.notifySound)
    }
    func notifyAsk(_ chatId: String, question: String) {
        let s = settings
        guard s.notifyEnabled, s.notifyOnApproval, !appActive else { return }
        Notifier.shared.post(id: "ask:\(chatId)", title: "\(chatTitle(chatId)) · question", body: clean(question, 180).isEmpty ? "The AI needs your answer." : clean(question, 180), chatId: chatId, sound: s.notifySound)
    }
}
