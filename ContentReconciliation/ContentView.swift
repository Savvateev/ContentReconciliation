import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = ImportViewModel()
    @State private var showSubscriptionCheck = false

    private let xlsxType = UTType(filenameExtension: "xlsx") ?? .data

    private var isBusy: Bool { vm.isFetchingTokens || vm.isFetchingData }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {

            HStack(spacing: 8) {
                Button("Обновить UID Login…") {
                    vm.showImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(isBusy)

                Button("Импорт сервисных заявок…") {
                    vm.showRequestsImporter = true
                }
                .disabled(isBusy)

                Button("Обновить токены") {
                    Task { await vm.fetchTokens() }
                }
                .disabled(vm.records.isEmpty || isBusy)

                Button("Обновить данные") {
                    Task { await vm.fetchData() }
                }
                .disabled(vm.records.isEmpty || isBusy)

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer()

                Text("Записей: \(vm.records.count)")
                    .foregroundStyle(.secondary)
            }

            if vm.tokenProgress.isActive || vm.tokenProgress.done > 0 {
                ProgressCounter(title: "Токены", progress: vm.tokenProgress)
            }
            if vm.dataProgress.isActive || vm.dataProgress.done > 0 {
                ProgressCounter(title: "Данные", progress: vm.dataProgress)
            }

            HStack(spacing: 8) {
                Button("Экспорт user info") {
                    Task { await vm.exportUserInfo() }
                }
                .disabled(vm.records.allSatisfy { $0.token == nil } || isBusy)

                Spacer()
            }

            HStack(spacing: 8) {
                Button("Экспорт статистики") {
                    vm.analyze()
                }
                .disabled(vm.records.isEmpty || isBusy)

                Button("Отчет по сервису за 3 кв.") {
                    vm.exportServiceReport()
                }
                .disabled(vm.records.isEmpty || isBusy)

                Button("Сверка Смотрешка") {
                    vm.showSmotreshkaImporter = true
                }
                .disabled(vm.records.isEmpty || isBusy)

                Button("Сверка 24TV") {
                    vm.show24TVImporter = true
                }
                .disabled(vm.records.isEmpty || isBusy)

                Button("Проверить подписку") {
                    showSubscriptionCheck = true
                }
                .disabled(vm.records.isEmpty || isBusy)

                Spacer()
            }

            GroupBox("Данные") {
                List(Array(vm.records.enumerated()), id: \.offset) { _, record in
                    RecordRow(record: record)
                }
                .frame(minHeight: 200)
            }

            GroupBox("Сервисные заявки: \(vm.requests.count)") {
                List(Array(vm.requests.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("№ \(item.number) · логин \(item.login) · \(item.type) · создана \(item.createdAt)")
                        Text(item.address)
                            .foregroundStyle(.secondary)
                        if !item.comment.isEmpty {
                            Text(item.comment)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .textSelection(.enabled)
                }
                .frame(minHeight: 120)
            }

            GroupBox("Журнал") {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(vm.logs.enumerated()), id: \.offset) { index, line in
                                Text(line)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                            }
                        }
                        .padding(4)
                    }
                    .onChange(of: vm.logs.count) { _ in
                        if let last = vm.logs.indices.last {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
                .frame(minHeight: 180)
            }
        }
        .padding()
        .frame(minWidth: 700, minHeight: 600)
        .sheet(isPresented: $showSubscriptionCheck) {
            SubscriptionCheckSheet(records: vm.records) {
                showSubscriptionCheck = false
            }
        }
        .sheet(item: $vm.failure) { failure in
            FailureSheet(failure: failure) { action in
                vm.resolveFailure(action)
            }
        }
        // Каждый импортёр — на своём представлении: два fileImporter на одном
        // представлении на macOS не открываются оба, и выбор файла не срабатывает.
        .background(
            Color.clear.fileImporter(
                isPresented: $vm.showImporter,
                allowedContentTypes: [xlsxType],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { vm.importFile(url) }
                case .failure(let error):
                    vm.log("Выбор файла отменён или с ошибкой: \(error.localizedDescription)")
                }
            }
        )
        .background(
            Color.clear.fileImporter(
                isPresented: $vm.show24TVImporter,
                allowedContentTypes: [xlsxType],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { vm.reconcile24TV(url) }
                case .failure(let error):
                    vm.log("Выбор файла 24TV отменён или с ошибкой: \(error.localizedDescription)")
                }
            }
        )
        .background(
            Color.clear.fileImporter(
                isPresented: $vm.showSmotreshkaImporter,
                allowedContentTypes: [xlsxType],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { vm.reconcileSmotreshka(url) }
                case .failure(let error):
                    vm.log("Выбор файла Смотрешки отменён или с ошибкой: \(error.localizedDescription)")
                }
            }
        )
        .background(
            Color.clear.fileImporter(
                isPresented: $vm.showRequestsImporter,
                allowedContentTypes: [xlsxType],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { vm.importRequests(url) }
                case .failure(let error):
                    vm.log("Выбор файла заявок отменён или с ошибкой: \(error.localizedDescription)")
                }
            }
        )
    }
}

private struct RecordRow: View {
    let record: UserRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("uid \(record.uid) · login \(record.login)")

            let contacts = [record.fio, record.phone, record.mobTel, record.smsTel]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            if !contacts.isEmpty {
                Text(contacts.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }

            if let address = record.address, !address.isEmpty {
                Text(address)
                    .foregroundStyle(.secondary)
            }

            if let subs = record.subscriptions, !subs.isEmpty {
                Text("Подписки: " + subs.map { "\($0.name) — \(String(format: "%.2f", $0.price))" }.joined(separator: "; "))
            }

            Text("Токен: " + (record.token.map { String($0.prefix(24)) + "…" } ?? "нет"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}

/// Строка хода обновления: «получено» зелёным, «ошибок» красным, «всего» серым.
struct ProgressCounter: View {
    let title: String
    let progress: ImportViewModel.Progress

    var body: some View {
        HStack(spacing: 14) {
            Text(title + ":")
                .font(.callout.weight(.semibold))
            HStack(spacing: 4) {
                Text("получено")
                    .foregroundStyle(.secondary)
                Text("\(progress.ok)")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(.green)
                    .monospacedDigit()
            }
            HStack(spacing: 4) {
                Text("ошибок")
                    .foregroundStyle(.secondary)
                Text("\(progress.failed)")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(progress.failed > 0 ? .red : .secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 4) {
                Text("из")
                    .foregroundStyle(.secondary)
                Text("\(progress.total)")
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if progress.isActive {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
        }
        .padding(.horizontal, 4)
    }
}

/// Окно ошибки запроса: подробности и кнопки «Повторить» / «Пропустить».
struct FailureSheet: View {
    let failure: ImportViewModel.FetchFailure
    let onAction: (ImportViewModel.FailureAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ошибка: \(failure.stage.lowercased())")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.red)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Время", failure.time)
                row("uid", failure.uid)
                row("Логин", failure.login.isEmpty ? "—" : failure.login)
                row("Запрос", failure.endpoint)
            }

            GroupBox("Подробности") {
                ScrollView {
                    Text(failure.details)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(4)
                }
                .frame(minHeight: 120, maxHeight: 220)
            }

            HStack {
                Spacer()
                Button("Пропустить") { onAction(.skip) }
                    .keyboardShortcut(.cancelAction)
                Button("Повторить") { onAction(.retry) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 520)
        .interactiveDismissDisabled()
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }
}

