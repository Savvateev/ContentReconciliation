//
//  SubscriptionCheckSheet.swift
//  ContentReconciliation
//

import SwiftUI

/// Окно «Проверить подписку»: вводится логин, выводятся подписки этого логина из данных приложения.
struct SubscriptionCheckSheet: View {
    let records: [UserRecord]
    let onClose: () -> Void

    @State private var login = ""
    @State private var searched = false
    @State private var found: [UserRecord] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Проверить подписку")
                .font(.title2.weight(.semibold))

            HStack {
                Text("Логин:")
                TextField("например, yst0323", text: $login)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { search() }
                Button("Проверить") { search() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if searched {
                GroupBox("Результат") {
                    if found.isEmpty {
                        Text("Логин «\(login.trimmingCharacters(in: .whitespacesAndNewlines))» в данных приложения не найден.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(found, id: \.uid) { record in
                                    SubscriptionList(record: record)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                        }
                        .frame(minHeight: 120, maxHeight: 300)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Закрыть") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 520)
    }

    /// Ищет записи по логину: сравнивается часть до «@», без учёта регистра и пробелов.
    private func search() {
        let key = SmotreshkaReconciliation.loginKey(login)
        guard !key.isEmpty else { return }
        found = records.filter { SmotreshkaReconciliation.loginKey($0.login) == key }
        searched = true
    }
}

/// Подписки одной записи: название и цена. Если подписок нет, так и пишется.
private struct SubscriptionList: View {
    let record: UserRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("uid \(record.uid) · login \(record.login)")
                .font(.callout.weight(.semibold))
                .textSelection(.enabled)

            if let subs = record.subscriptions, !subs.isEmpty {
                ForEach(Array(subs.enumerated()), id: \.offset) { _, sub in
                    Text("• \(sub.name) — \(String(format: "%.2f", sub.price))")
                        .font(.callout)
                        .textSelection(.enabled)
                }
            } else {
                Text("Подписок нет или данные не загружены: нажмите «Обновить данные»")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
