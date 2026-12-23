//
//  MainMenuCommand.swift
//  Easydict
//
//  Created by Sharker on 2024/2/4.
//  Copyright © 2024 izual. All rights reserved.
//

import SwiftUI

struct EasydictMainMenu: Commands {
    // MARK: Internal

    var body: some Commands {
        // Shortcuts
        MainMenuShortcutCommand(language: language)

        // Override Help
        CommandGroup(replacing: .help) {
            Button(I18nHelper.localizedString("menu_feedback", language: language)) {
                openURL(AppConstants.issuesURL)
            }
        }

        // Override About
        CommandGroup(replacing: .appInfo) {
            Button {
                HostWindowManager.shared.showAboutWindow()
            } label: {
                Text(verbatim: I18nHelper.localizedString("menubar.about", language: language))
            }
        }

        CommandGroup(after: .appInfo) {
            Button(I18nHelper.localizedString("paper.title", language: language)) {
                LocalWindows.shared.showPaper()
            }
            Button(I18nHelper.localizedString("local_models.title", language: language)) {
                LocalWindows.shared.showModels()
            }
        }
    }

    // MARK: Private

    @Environment(\.openURL) private var openURL
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.current
}
