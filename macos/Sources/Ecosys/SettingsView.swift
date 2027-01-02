import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        Form {
            Section {
                TextField(l10n.t("settings.deviceName"), text: $model.deviceName)
                Text(l10n.t("settings.deviceNameHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker(l10n.t("settings.language"), selection: $l10n.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.label).tag(language)
                    }
                }

                HStack {
                    Text(l10n.t("settings.receiveFolder"))
                    Spacer()
                    Text(model.receiveDirectoryPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button(l10n.t("common.chooseFolder")) {
                        model.pickReceiveDirectory()
                    }
                }
            } header: {
                Text(l10n.t("settings.general"))
            }

            Section {
                Text(l10n.t("settings.securityInfo"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let deviceID = model.localDeviceID {
                    LabeledContent {
                        Text(deviceID)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    } label: {
                        Text(l10n.t("receive.deviceID"))
                    }
                }
            } header: {
                Text(l10n.t("settings.security"))
            }

            Section {
                Text(l10n.t("settings.networkInfo"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text(l10n.t("settings.network"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 500)
    }
}
