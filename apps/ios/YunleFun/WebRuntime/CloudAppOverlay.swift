import UIKit

/// Bounded, zero-coordinate native action sheet declaration (`UIAlertController.Style.actionSheet`).
struct CloudAppActionSheet: Equatable {
    struct Action: Equatable {
        let id: String
        let title: String
        let icon: String?
        let destructive: Bool
        let disabled: Bool

        fileprivate init?(_ payload: [String: Any]) {
            guard Set(payload.keys).isSubset(of: ["id", "title", "icon", "destructive", "disabled"]),
                  let id = CloudAppNavigation.identifier(payload["id"]),
                  let title = CloudAppNavigation.label(payload["title"], limit: 32) else { return nil }
            let icon: String?
            if let rawIcon = payload["icon"] {
                guard let parsed = CloudAppNavigation.symbol(rawIcon) else { return nil }
                icon = parsed
            } else {
                icon = nil
            }
            guard let destructive = CloudAppNavigation.boolean(payload["destructive"]),
                  let disabled = CloudAppNavigation.boolean(payload["disabled"]) else { return nil }
            self.id = id
            self.title = title
            self.icon = icon
            self.destructive = destructive
            self.disabled = disabled
        }
    }

    let title: String
    let message: String?
    let actions: [Action]
    let cancelTitle: String?

    init?(payload: [String: Any]) {
        guard Set(payload.keys).isSubset(of: ["version", "title", "message", "actions", "cancelTitle"]),
              CloudAppNavigation.integer(payload["version"]) == 1,
              let title = CloudAppNavigation.label(payload["title"], limit: 32),
              let rawActions = payload["actions"] as? [[String: Any]],
              (1...8).contains(rawActions.count) else { return nil }
        let message: String?
        if let rawMessage = payload["message"] {
            guard let parsed = CloudAppOverlayValidation.plainText(rawMessage, limit: 160) else { return nil }
            message = parsed
        } else {
            message = nil
        }
        let cancelTitle: String?
        if let rawCancel = payload["cancelTitle"] {
            guard let parsed = CloudAppNavigation.label(rawCancel, limit: 16) else { return nil }
            cancelTitle = parsed
        } else {
            cancelTitle = nil
        }
        var parsedActions = [Action]()
        var seenIDs = Set<String>()
        for entry in rawActions {
            guard let action = Action(entry), seenIDs.insert(action.id).inserted else { return nil }
            parsedActions.append(action)
        }
        self.title = title
        self.message = message
        self.actions = parsedActions
        self.cancelTitle = cancelTitle
    }
}

/// Bounded, zero-coordinate native confirmation alert (`UIAlertController.Style.alert`).
struct CloudAppConfirmDialog: Equatable {
    let title: String
    let message: String?
    let confirmTitle: String
    let cancelTitle: String?
    let destructive: Bool

    init?(payload: [String: Any]) {
        guard Set(payload.keys).isSubset(of: ["version", "title", "message", "confirmTitle", "cancelTitle", "destructive"]),
              CloudAppNavigation.integer(payload["version"]) == 1,
              let title = CloudAppNavigation.label(payload["title"], limit: 32),
              let confirmTitle = CloudAppNavigation.label(payload["confirmTitle"], limit: 16),
              let destructive = CloudAppNavigation.boolean(payload["destructive"]) else { return nil }
        let message: String?
        if let rawMessage = payload["message"] {
            guard let parsed = CloudAppOverlayValidation.plainText(rawMessage, limit: 240) else { return nil }
            message = parsed
        } else {
            message = nil
        }
        let cancelTitle: String?
        if let rawCancel = payload["cancelTitle"] {
            guard let parsed = CloudAppNavigation.label(rawCancel, limit: 16) else { return nil }
            cancelTitle = parsed
        } else {
            cancelTitle = nil
        }
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.destructive = destructive
    }
}

/// Presents at most one native overlay alert/sheet per WebViewController and guarantees a one-shot reply.
@MainActor
final class CloudAppOverlayPresenter {
    private weak var activeController: UIAlertController?
    private var activeCompletion: (() -> Void)?

    var isPresenting: Bool { activeController != nil }

    func presentActionSheet(
        _ sheet: CloudAppActionSheet,
        from presenter: UIViewController,
        reply: @escaping (String?) -> Void
    ) -> Bool {
        guard activeController == nil,
              presenter.view.window != nil,
              presenter.presentedViewController == nil else { return false }

        var finished = false
        let finish: (String?) -> Void = { [weak self] value in
            guard !finished else { return }
            finished = true
            self?.activeController = nil
            self?.activeCompletion = nil
            reply(value)
        }

        let alert = UIAlertController(title: sheet.title, message: sheet.message, preferredStyle: .actionSheet)
        for item in sheet.actions {
            let style: UIAlertAction.Style = item.destructive ? .destructive : .default
            let action = UIAlertAction(title: item.title, style: style) { _ in
                finish(item.disabled ? nil : item.id)
            }
            action.isEnabled = !item.disabled
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: sheet.cancelTitle ?? "取消", style: .cancel) { _ in
            finish(nil)
        })
        if let popover = alert.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 24, width: 1, height: 1)
            popover.permittedArrowDirections = [.down]
        }
        activeController = alert
        activeCompletion = { finish(nil) }
        presenter.present(alert, animated: true)
        return true
    }

    func presentConfirm(
        _ dialog: CloudAppConfirmDialog,
        from presenter: UIViewController,
        reply: @escaping (Bool) -> Void
    ) -> Bool {
        guard activeController == nil,
              presenter.view.window != nil,
              presenter.presentedViewController == nil else { return false }

        var finished = false
        let finish: (Bool) -> Void = { [weak self] accepted in
            guard !finished else { return }
            finished = true
            self?.activeController = nil
            self?.activeCompletion = nil
            reply(accepted)
        }

        let alert = UIAlertController(title: dialog.title, message: dialog.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: dialog.cancelTitle ?? "取消", style: .cancel) { _ in
            finish(false)
        })
        let confirmStyle: UIAlertAction.Style = dialog.destructive ? .destructive : .default
        alert.addAction(UIAlertAction(title: dialog.confirmTitle, style: confirmStyle) { _ in
            finish(true)
        })
        activeController = alert
        activeCompletion = { finish(false) }
        presenter.present(alert, animated: true)
        return true
    }

    func cancel() {
        let controller = activeController
        let completion = activeCompletion
        activeController = nil
        activeCompletion = nil
        controller?.dismiss(animated: false)
        completion?()
    }
}

private enum CloudAppOverlayValidation {
    static func plainText(_ value: Any?, limit: Int, allowEmpty: Bool = false) -> String? {
        guard let text = value as? String, text.utf8.count <= limit * 4, text.count <= limit,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !text.unicodeScalars.contains(where: { $0.properties.isDefaultIgnorableCodePoint }) else { return nil }
        if !allowEmpty {
            guard !text.isEmpty, text == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        }
        return text
    }
}
