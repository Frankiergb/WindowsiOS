// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct LocalSettingsPage<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var disablesDone = false
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .frame(maxWidth: 610)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(disablesDone)
                }
            }
        }
        .tint(.primary)
    }
}

struct LocalSettingsCard<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
    }
}

struct LocalSettingsRow: View {
    let title: String
    let symbol: String
    var detail: String?
    var value: String?
    var indicator: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let value {
                Text(value).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .layoutPriority(1)
            }
            if let indicator {
                Image(systemName: indicator)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(indicator == "checkmark.circle.fill" ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct LocalSettingsDivider: View {
    var body: some View { Divider().padding(.leading, 68) }
}
