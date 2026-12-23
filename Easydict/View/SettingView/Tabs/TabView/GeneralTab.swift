//
//  GeneralTab.swift
//  Easydict
//
//  Created by Kyle on 2023/12/29.
//  Copyright © 2023 izual. All rights reserved.
//

import AppKit
import Defaults
import LaunchAtLogin
import SFSafeSymbols
import SwiftUI

// MARK: - GeneralTab

struct GeneralTab: View {
    // MARK: Internal

    var body: some View {
        Form {
            Section {
                Picker("setting.general.language", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases, id: \.rawValue) { language in
                        Text(language.name)
                            .tag(language)
                    }
                }
                .onChange(of: appLanguage) { _ in
                    NotificationCenter.default.post(name: .languagePreferenceChanged, object: nil)
                }

                Picker(
                    "setting.general.appearance.light_dark_appearance",
                    selection: $appearanceType
                ) {
                    ForEach(AppearanceType.allCases, id: \.rawValue) { option in
                        Text(option.localizedStringResource)
                            .tag(option)
                    }
                }

                Button("local_models.title") {
                    LocalWindows.shared.showModels()
                }

                fontSizeSlider

                LaunchAtLogin.Toggle {
                    Text("launch_at_startup")
                }
                .onChange(of: LaunchAtLogin.isEnabled) { newValue in
                    logSettings(["launch_at_startup": newValue])
                }
            } header: {
                Text("setting.general.app_setting.header")
            }

            Section {
                Toggle(isOn: $enableQueryRecords) {
                    SettingRowLabel(
                        titleKey: "setting.general.query_records",
                        subtitleKey: "setting.general.query_records.description"
                    )
                }

                if enableQueryRecords {
                    SheetChevronRow(
                        "setting.general.query_records.view",
                        sheetTitle: "setting.general.query_records",
                        width: 680,
                        height: 540
                    ) {
                        QueryRecordsSheet()
                    }
                }
            }

            Section {
                SheetChevronRow("setting.general.menu_bar") {
                    MenuBarSettingsSheet()
                }

                SheetChevronRow("privacy", width: 560, height: 340) {
                    PrivacySettingsSheet()
                }

                SheetChevronRow("setting.general.integrations") {
                    IntegrationsSettingsSheet()
                }

                SheetChevronRow {
                    SheetChevronTextLabel(
                        titleKey: "setting.advance.header.anki_connect",
                        trailingKey: enableAnkiConnect ? "setting.sheet.enabled" : "setting.sheet.disabled"
                    )
                } content: {
                    AnkiConnectSettingsView()
                }

            } header: {
                Text("setting.general.other.header")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Private

    @AppStorage(AppLanguage.preferenceKey) private var appLanguage = AppLanguage.current

    @Default(.appearanceType) private var appearanceType
    @Default(.fontSizeOptionIndex) private var fontSizeOptionIndex
    @Default(.enableQueryRecords) private var enableQueryRecords
    @Default(.enableAnkiConnect) private var enableAnkiConnect

    private var fontSizeSlider: some View {
        let bindingFontSize = Binding<Double>(
            get: { Double(fontSizeOptionIndex) },
            set: { newValue in fontSizeOptionIndex = UInt(newValue) }
        )

        return VStack(alignment: .leading, spacing: 6) {
            Slider(value: bindingFontSize, in: 0.0 ... 4.0, step: 1) {
                Text("setting.general.font.font_size.label")
            } minimumValueLabel: {
                Text("small")
                    .font(.system(size: 10))
            } maximumValueLabel: {
                Text("large")
                    .font(.system(size: 14))
            }

            Text("hints_keyboard_shortcuts_font_size")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func logSettings(_ parameters: [String: Any]) {
        AnalyticsService.logEvent(withName: "settings", parameters: parameters)
    }
}

// MARK: - MenuBarSettingsSheet

private struct MenuBarSettingsSheet: View {
    // MARK: Internal

    var body: some View {
        Form {
            Section {
                Toggle(
                    isOn: $hideMenuBarIcon.didSet(execute: { state in
                        if state {
                            if !shortcutsHaveSetuped {
                                Defaults[.hideMenuBarIcon] = false
                                showRefuseAlert = true
                            } else {
                                showHideMenuBarIconAlert = true
                            }
                        }
                    })
                ) {
                    Text("hide_menu_bar_icon")
                }

                Picker("modify_menubar_icon", selection: $selectedMenuBarIcon) {
                    ForEach(MenuBarIconType.allCases) { option in
                        Label {
                            EmptyView()
                        } icon: {
                            Image(option.rawValue)
                                .renderingMode(.template)
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert(I18nHelper.localizedString("hide_menu_bar_icon"), isPresented: $showRefuseAlert) {
            Button(I18nHelper.localizedString("ok")) {
                showRefuseAlert = false
            }
        } message: {
            Text(verbatim: I18nHelper.localizedString("refuse_hide_menu_bar_icon_msg"))
        }
        .alert(I18nHelper.localizedString("hide_menu_bar_icon"), isPresented: $showHideMenuBarIconAlert) {
            HStack {
                Button(I18nHelper.localizedString("ok")) {
                    showHideMenuBarIconAlert = false
                }
                Button(I18nHelper.localizedString("cancel")) {
                    Defaults[.hideMenuBarIcon] = false
                }
            }
        } message: {
            Text(verbatim: I18nHelper.localizedString("hide_menu_bar_icon_msg"))
        }
    }

    // MARK: Private

    @State private var showRefuseAlert = false
    @State private var showHideMenuBarIconAlert = false

    @Default(.hideMenuBarIcon) private var hideMenuBarIcon
    @Default(.selectedMenuBarIcon) private var selectedMenuBarIcon

    private var shortcutsHaveSetuped: Bool {
        Defaults[.inputShortcut] != nil || Defaults[.selectionShortcut] != nil
    }
}

// MARK: - IntegrationsSettingsSheet

private struct IntegrationsSettingsSheet: View {
    // MARK: Internal

    var body: some View {
        Form {
            Section {
                Toggle("setting.advance.enable_http_server", isOn: $enableHTTPServer)

                LabeledContent {
                    TextField(text: $httpPort, prompt: Text(verbatim: "8080")) {
                        EmptyView()
                    }
                    .frame(width: 100)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: httpPort) { newValue in
                        httpPort = newValue.filter { $0.isNumber }
                    }
                } label: {
                    SettingRowLabel(
                        titleKey: "setting.advance.http_port",
                        subtitleKey: "setting.advance.http_port_desc"
                    )
                }
            } header: {
                Text("setting.advance.header.http_server")
            }

            Section {
                Toggle(isOn: $enableVocabularyNotebook) {
                    SettingRowLabel(
                        titleKey: "setting.advance.vocabulary_notebook",
                        subtitleKey: "setting.advance.vocabulary_notebook_desc"
                    )
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        Text(displayedVocabularyNotebookDirectory)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Button("setting.advance.vocabulary_notebook_choose_directory") {
                            chooseVocabularyNotebookDirectory()
                        }
                    }
                } label: {
                    SettingRowLabel(titleKey: "setting.advance.vocabulary_notebook_directory")
                }
                .disabled(!enableVocabularyNotebook)
            } header: {
                Text("setting.advance.header.vocabulary_notebook")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Private

    @Default(.enableHTTPServer) private var enableHTTPServer
    @Default(.httpPort) private var httpPort
    @Default(.enableVocabularyNotebook) private var enableVocabularyNotebook
    @Default(.vocabularyNotebookDirectory) private var vocabularyNotebookDirectory

    /// The directory path shown in the picker row, or a placeholder when unset.
    private var displayedVocabularyNotebookDirectory: String {
        vocabularyNotebookDirectory.isEmpty
            ? I18nHelper.localizedString("setting.advance.vocabulary_notebook_directory_placeholder")
            : vocabularyNotebookDirectory
    }

    /// Presents an `NSOpenPanel` for choosing the vocabulary notebook directory.
    private func chooseVocabularyNotebookDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = I18nHelper.localizedString("setting.advance.vocabulary_notebook_choose_directory")

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        let directory = url.path
        guard FileManager.default.isWritableFile(atPath: directory) else {
            let alert = NSAlert()
            alert.messageText = I18nHelper.localizedString("setting.advance.vocabulary_notebook_directory_not_writable")
            alert.addButton(withTitle: I18nHelper.localizedString("ok"))
            alert.runModal()
            return
        }

        vocabularyNotebookDirectory = directory
    }
}

#Preview {
    GeneralTab()
}
