//
//  PrivacySettingsSheet.swift
//  Easydict
//
//  Created by Kyle on 2023/10/30.
//  Copyright © 2023 izual. All rights reserved.
//

import SwiftUI

struct PrivacySettingsSheet: View {
    var body: some View {
        Form {
            Section {
                Text("local_models.privacy")
                    .font(.body)
                    .multilineTextAlignment(.leading)
            } header: {
                Text("privacy_statement")
            }
        }
        .formStyle(.grouped)
    }
}

#Preview {
    PrivacySettingsSheet()
}
