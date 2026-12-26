import FastLink
import UIKit

/// The front Mac app's menus as this device's own, for the Menus button and the iPad's menu bar. Each menu is
/// read from the Mac when it is opened. Mac shortcuts are shown beside a line and never taken as this device's,
/// so that the keys still go to the Mac.
@MainActor enum MacMenuElements {
    static func top(_ session: Session) -> [UIMenu] {
        guard let bar = session.menuBar, !session.isViewOnly else { return [] }
        return bar.titles.enumerated().map { index, title in
            UIMenu(title: title, children: [lines(session, app: bar.app, at: [index])])
        }
    }

    private static func lines(_ session: Session, app: String, at path: [Int]) -> UIDeferredMenuElement {
        .uncached { [weak session] done in
            Task { @MainActor in
                let found = await session?.menuItems(path) ?? []
                guard let session, !found.isEmpty else { return done([UIAction(title: "The Mac did not answer", attributes: .disabled) { _ in }]) }
                // Separators become the gaps between groups.
                var groups: [[UIMenuElement]] = [[]]
                for (index, item) in found.enumerated() {
                    if item.title.isEmpty { groups.append([]) }
                    else if item.hasSubmenu {
                        groups[groups.count - 1].append(UIMenu(title: item.title, children: [lines(session, app: app, at: path + [index])]))
                    } else {
                        let action = UIAction(title: item.title, attributes: item.enabled ? [] : .disabled, state: item.marked ? .on : .off) { [weak session] _ in
                            session?.chooseMenu(app: app, path: path + [index], title: item.title)
                        }
                        if !item.shortcut.isEmpty { action.subtitle = item.shortcut }
                        groups[groups.count - 1].append(action)
                    }
                }
                done(groups.filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) })
            }
        }
    }
}

/// Puts the menus in the iPad's menu bar while a Mac is being viewed. Set once, at launch, as Apple asks.
final class MenuBarDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // None of the system's own: their keys belong to the Mac.
        let configuration = UIMainMenuSystem.Configuration()
        configuration.newScenePreference = .removed
        configuration.documentPreference = .removed
        configuration.printingPreference = .removed
        configuration.findingPreference = .removed
        configuration.toolbarPreference = .removed
        configuration.sidebarPreference = .removed
        configuration.inspectorPreference = .removed
        configuration.textFormattingPreference = .removed
        UIMainMenuSystem.shared.setBuildConfiguration(configuration) { builder in
            guard let session = Session.frontmost, !session.screen.isAside else { return }
            let menus = MacMenuElements.top(session)
            guard !menus.isEmpty else { return }
            // Its own File, Edit and View would sit beside the Mac's of the same names.
            for own in [UIMenu.Identifier.file, .edit, .format, .view] { builder.remove(menu: own) }
            for menu in menus { builder.insertSibling(menu, beforeMenu: .window) }
        }
        return true
    }
}
