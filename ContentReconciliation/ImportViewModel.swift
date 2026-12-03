//
//  ImportViewModel.swift
//  ContentReconciliation
//
//  Created by Pavel Savvateev on 10.11.2026.
//

import Foundation
import SwiftUI
import Combine
import AppKit


@MainActor
final class ImportViewModel: ObservableObject {
    @Published var records: [UserRecord] = []
    @Published var logs: [String] = []
    @Published var showImporter = false
    @Published var requests: [ServiceRequest] = []
    @Published var showRequestsImporter = false
    @Published var showSmotreshkaImporter = false
    @Published var show24TVImporter = false
    @Published var isFetchingTokens = false
    @Published var isFetchingData = false

    /// Счётчики хода обновления токенов и данных, видны в интерфейсе.
    @Published var tokenProgress = Progress()
    @Published var dataProgress = Progress()

    /// Ошибка запроса, ожидающая решения пользователя (окно с кнопками).
    @Published var failure: FetchFailure?
    private var failureContinuation: CheckedContinuation<FailureAction, Never>?

    enum FailureAction {
        case retry
        case skip
    }

    struct FetchFailure: Identifiable {
        let id = UUID()
        let stage: String          // «Токен» или «Данные»
        let uid: String
        let login: String
        let endpoint: String
        let time: String
        let details: String
    }

    struct Progress: Equatable {
        var total = 0
        var done = 0
        var ok = 0
        var failed = 0
        var isActive = false
    }

    init() {
        log("Запуск приложения")
        do {
            records = try DataStore.load()
            log("Загружен файл данных: \(records.count) записей")
            log("Путь к файлу данных: \(DataStore.fileURL.path)")
            removeDuplicateUIDs()
        } catch {
            log("Ошибка чтения файла данных: \(error.localizedDescription)")
        }
        do {
            requests = try DataStore.loadRequests()
            log("Загружены заявки: \(requests.count)")
        } catch {
            log("Ошибка чтения файла заявок: \(error.localizedDescription)")
        }
    }

    /// Импорт сервисных заявок из первого листа файла. Заявка с тем же номером заменяется.
    func importRequests(_ url: URL) {
        log("Выбран файл заявок: \(url.lastPathComponent)")

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let imported = try ServiceRequestReader.read(from: url.path) { message in
                self.log(message)
            }

            // Новый файл полностью заменяет прежний набор заявок: обновляются все поля,
            // заявки, которых нет в файле, убираются. Повторы номера внутри файла сохраняются.
            let previousCount = requests.count
            let removed = requests.filter { old in !imported.contains(where: { $0.number == old.number }) }.count
            try DataStore.saveRequests(imported)
            requests = imported
            log("Заявки: записано \(imported.count), было \(previousCount), убрано отсутствующих в файле \(removed)")
        } catch {
            log("Ошибка импорта заявок: \(error.localizedDescription)")
        }
    }

    /// Сверка с отчётом Смотрешки: строки без даты закрытия сравниваются с записями приложения.
    /// Результат: статистика в журнале и CSV в Загрузках (smotreshka_sverka.csv).
    func reconcileSmotreshka(_ url: URL) {
        log("Выбран отчёт Смотрешки: \(url.lastPathComponent)")

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard !records.isEmpty else {
            log("Сверка: записей приложения нет, сначала выполните импорт UID Login")
            return
        }

        do {
            let read = try SmotreshkaReader.read(from: url.path) { message in
                self.log(message)
            }
            let result = SmotreshkaReconciliation.reconcile(
                rows: read.rows,
                closedCount: read.closedCount,
                appRecords: records
            )
            log("Сверка Смотрешки: строк с логином \(result.smotreshkaRows), с датой закрытия \(result.closedRows), открытых \(read.rows.count)")
            log("Совпало со строками приложения: \(result.matchedRows), не найдено в приложении: \(result.unmatchedRows.count)")
            log("Логина нет в приложении: \(result.loginMissingRows.count)")
            log("Записей приложения без строки Смотрешки: \(result.appOnlyRecords.count)")

            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                log("Ошибка сверки: папка «Загрузки» не найдена")
                return
            }
            let csv = SmotreshkaReconciliation.csv(result, appRecords: records)
            let fileURL = downloads.appendingPathComponent("smotreshka_sverka.csv")
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(csv.utf8))
            try data.write(to: fileURL, options: .atomic)
            log("Сверка сохранена: \(fileURL.path)")

            // Логины из Смотрешки, которых нет в приложении: отдельный файл
            let loginCSV = SmotreshkaReconciliation.csvLoginMissing(result)
            let loginURL = downloads.appendingPathComponent("smotreshka_logins_missing.csv")
            var loginData = Data([0xEF, 0xBB, 0xBF])
            loginData.append(Data(loginCSV.utf8))
            try loginData.write(to: loginURL, options: .atomic)
            log("Логины без записей в приложении сохранены: \(loginURL.path)")
        } catch {
            log("Ошибка сверки Смотрешки: \(error.localizedDescription)")
        }
    }

    /// Сверка с файлом 24TV: только строки, у которых дата конца — последний день месяца.
    /// Результат: статистика в журнале и CSV с несовпавшими строками в Загрузках (sverka_24tv.csv).
    func reconcile24TV(_ url: URL) {
        log("Выбран файл 24TV: \(url.lastPathComponent)")

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard !records.isEmpty else {
            log("Сверка 24TV: записей приложения нет, сначала выполните импорт UID Login")
            return
        }

        do {
            let rows = try Sverka24TV.read(from: url.path) { message in
                self.log(message)
            }
            let result = Sverka24TV.evaluate(rows: rows, appRecords: records)
            log("Сверка 24TV: строк \(result.totalRows), проверено (дата конца — последний день месяца) \(result.checked)")
            log("Пропущено: дата конца не последний день месяца \(result.notLastDay), дата не распознана \(result.noDate)")
            log("Совпало: \(result.matched), номера нет в приложении: \(result.phoneMissing), подписка не совпала: \(result.subscriptionMismatch)")

            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                log("Ошибка сверки 24TV: папка «Загрузки» не найдена")
                return
            }
            let csv = Sverka24TV.csv(result.outcomes)
            let fileURL = downloads.appendingPathComponent("sverka_24tv.csv")
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(csv.utf8))
            try data.write(to: fileURL, options: .atomic)
            log("Сверка 24TV сохранена: \(fileURL.path)")
        } catch {
            log("Ошибка сверки 24TV: \(error.localizedDescription)")
        }
    }

    /// Оставляет одну запись на каждый uid: первую. Пустые поля первой записи
    /// заполняются значениями из дубликатов, чтобы не потерять токен или подписки.
    /// Файл перезаписывается только если дубли были.
    private func removeDuplicateUIDs() {
        var result: [UserRecord] = []
        var indexByUID: [String: Int] = [:]
        var removed = 0

        for record in records {
            guard let index = indexByUID[record.uid] else {
                indexByUID[record.uid] = result.count
                result.append(record)
                continue
            }
            removed += 1
            result[index] = Self.merge(keep: result[index], extra: record)
        }

        guard removed > 0 else { return }

        do {
            try DataStore.save(result)
            records = result
            log("Очистка uid: удалено дублей \(removed), осталось записей \(result.count)")
        } catch {
            log("Ошибка сохранения после очистки дублей: \(error.localizedDescription)")
        }
    }

    /// Берёт поля из keep; если поле пустое, берёт его из extra.
    private static func merge(keep: UserRecord, extra: UserRecord) -> UserRecord {
        var out = keep
        if out.login.isEmpty { out.login = extra.login }
        if out.status == nil { out.status = extra.status }
        if out.token == nil { out.token = extra.token }
        if out.user == nil { out.user = extra.user }
        if out.fio == nil { out.fio = extra.fio }
        if out.phone == nil { out.phone = extra.phone }
        if out.address == nil { out.address = extra.address }
        if out.mobTel == nil { out.mobTel = extra.mobTel }
        if out.smsTel == nil { out.smsTel = extra.smsTel }
        if out.activated == nil { out.activated = extra.activated }
        if out.blocked == nil { out.blocked = extra.blocked }
        if out.password == nil { out.password = extra.password }
        if out.subscriptions == nil { out.subscriptions = extra.subscriptions }
        return out
    }

    func log(_ message: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        logs.append("[\(time)] \(message)")
    }

    func importFile(_ url: URL) {
        log("Выбран файл: \(url.lastPathComponent)")

        // Нужно для файлов, выбранных через fileImporter в песочнице
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let imported = try XLSXReader.readUIDLogin(from: url.path) { message in
                self.log(message)
            }

            // Новый файл полностью заменяет прежний набор абонентов.
            // Поля из API (токен, ФИО, подписки) сохраняются для тех uid, что есть в новом файле;
            // абоненты, которых нет в файле, удаляются.
            log("Заменяю набор абонентов данными из файла…")
            var seenInFile = Set<String>()
            var skippedDuplicates = 0
            var previousByUID: [String: UserRecord] = [:]
            for record in records where previousByUID[record.uid] == nil {
                previousByUID[record.uid] = record
            }

            var merged: [UserRecord] = []
            for item in imported {
                // Повтор uid внутри самого файла: берём первую строку
                if !seenInFile.insert(item.uid).inserted {
                    skippedDuplicates += 1
                    continue
                }
                if var kept = previousByUID[item.uid] {
                    kept.login = item.login
                    kept.status = item.status
                    merged.append(kept)
                } else {
                    merged.append(item)
                }
            }

            let removed = previousByUID.keys.filter { !seenInFile.contains($0) }.count
            try DataStore.save(merged)
            records = merged
            log("Записано: \(merged.count), было: \(previousByUID.count), убрано отсутствующих в файле: \(removed), повторов uid в файле пропущено: \(skippedDuplicates)")
            log("Готово. Всего записей в файле данных: \(merged.count)")
        } catch {
            log("Ошибка импорта: \(error.localizedDescription)")
        }
    }

    /// Запрашивает токен для каждой записи и сохраняет их в файл данных.
    /// В журнал токены не пишутся, только факт получения.
    func fetchTokens() async {
        guard !records.isEmpty else {
            log("Нет записей: сначала выполните импорт")
            return
        }

        isFetchingTokens = true
        tokenProgress = Progress(total: records.count, isActive: true)
        defer {
            isFetchingTokens = false
            tokenProgress.isActive = false
        }

        log("Обновляю токены для \(records.count) пользователей…")
        let hadTokens = records.filter { $0.token != nil }.count
        var ok = 0
        var failed = 0

        // Старый токен заменяется новым. Если запрос не удался, токен сбрасывается,
        // чтобы в файле не осталось устаревшего значения.
        for index in records.indices {
            let uid = records[index].uid
            let login = records[index].login
            if let token = await withRetryOrSkip(stage: "Токен", uid: uid, login: login, endpoint: TokenService.endpoint.absoluteString, operation: {
                try await TokenService.fetchToken(uid: uid)
            }) {
                records[index].token = token
                ok += 1
            } else {
                // Пропущено: без токена прежние данные абонента тоже не должны оставаться
                records[index].token = nil
                resetCabinetFields(at: index)
                failed += 1
            }
            tokenProgress.done += 1
            tokenProgress.ok = ok
            tokenProgress.failed = failed
        }

        do {
            try DataStore.save(records)
            log("Токены обновлены. Было: \(hadTokens), получено: \(ok), с ошибкой: \(failed)")
        } catch {
            log("Ошибка сохранения файла данных: \(error.localizedDescription)")
        }
    }

    /// Строит отчёт по населённым пунктам и сохраняет его в Загрузки/analiz.csv.
    /// На экран отчёт не выводится; в журнале пишутся только шаги и итоги.
    /// Отчёт по сервису за 3 квартал 2026 в «Загрузки/service_report_q3_2026.csv».
    func exportServiceReport() {
        guard !records.isEmpty else {
            log("Нет записей: сначала выполните импорт")
            return
        }

        let rows = ServiceReport.build(records: records, requests: requests)
        let repeats = ServiceReport.repeatSubscribers(records: records, requests: requests)
        let csv = ServiceReport.csv(rows, repeats: repeats)
        let quarterRequests = requests.filter { ServiceReport.inQuarter($0) }.count
        let noDate = requests.filter { ServiceReport.createdDate($0.createdAt) == nil }.count
        log("Отчёт по сервису, 3 кв. 2026: населённых пунктов \(rows.count), заявок в квартале \(quarterRequests)")
        if noDate > 0 {
            log("Внимание: у \(noDate) заявок нет даты создания. Загрузите файл заявок заново, чтобы даты подтянулись")
        }

        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            log("Ошибка отчёта: папка «Загрузки» не найдена")
            return
        }
        let fileURL = downloads.appendingPathComponent("service_report_q3_2026.csv")

        do {
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(csv.utf8))
            try data.write(to: fileURL, options: .atomic)
            log("Отчёт сохранён: \(fileURL.path)")
        } catch {
            log("Ошибка сохранения отчёта: \(error.localizedDescription)")
        }
    }

    func analyze() {
        guard !records.isEmpty else {
            log("Нет записей: сначала выполните импорт")
            return
        }

        let withData = records.filter { $0.address != nil || $0.subscriptions != nil }.count
        log("Экспорт статистики: записей \(records.count), с данными из cabinet/user: \(withData)")
        if withData < records.count {
            log("Внимание: у \(records.count - withData) записей нет данных, нажмите «Обновить данные»")
        }

        let rows = AnalysisReport.build(records)
        let csv = AnalysisReport.csv(rows, records: records)

        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            log("Ошибка анализа: папка «Загрузки» не найдена")
            return
        }
        let fileURL = downloads.appendingPathComponent("analiz.csv")

        do {
            // BOM в начале файла: Excel читает кириллицу в UTF-8 без искажений
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(csv.utf8))
            try data.write(to: fileURL, options: .atomic)
            log("Отчёт сохранён: \(fileURL.path). Населённых пунктов: \(rows.count)")
        } catch {
            log("Ошибка сохранения отчёта: \(error.localizedDescription)")
        }
    }

    /// Запрашивает cabinet/user для первой записи с токеном и пишет ответ с именами полей в Downloads/export.txt.
    func exportUserInfo() async {
        guard let record = records.first(where: { $0.token != nil }),
              let token = record.token else {
            log("Нет токена: сначала нажмите «Обновить токены»")
            return
        }

        isFetchingData = true
        defer { isFetchingData = false }

        log("Экспорт: запрашиваю данные uid \(record.uid)…")
        do {
            let raw = try await CabinetService.fetchRaw(token: token)
            let text = try UserInfoExport.makeText(uid: record.uid, login: record.login, raw: raw)

            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                log("Ошибка экспорта: папка «Загрузки» не найдена")
                return
            }
            let fileURL = downloads.appendingPathComponent("export.txt")
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
            log("Экспорт сохранён: \(fileURL.path)")
        } catch {
            log("Ошибка экспорта: \(error.localizedDescription)")
        }
    }

    /// Получает данные пользователя по токену для каждой записи и сохраняет их в файл данных.
    /// Персональные данные в журнал не пишутся.
    /// Выполняет запрос. При ошибке показывает окно: «Повторить» снова вызывает запрос,
    /// «Пропустить» возвращает nil. Цикл ждёт решения, поэтому кнопки обновления заблокированы.
    private func withRetryOrSkip<T>(stage: String, uid: String, login: String, endpoint: String,
                                    operation: () async throws -> T) async -> T? {
        while true {
            do {
                return try await operation()
            } catch {
                let action = await askFailureAction(stage: stage, uid: uid, login: login, endpoint: endpoint, error: error)
                if action == .skip {
                    log("uid \(uid): пропущен после ошибки (\(stage.lowercased()))")
                    return nil
                }
                log("uid \(uid): повтор запроса (\(stage.lowercased()))")
            }
        }
    }

    private func askFailureAction(stage: String, uid: String, login: String, endpoint: String, error: Error) async -> FailureAction {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        let details = Self.describe(error)
        log("uid \(uid): ошибка (\(stage.lowercased())), \(details)")
        return await withCheckedContinuation { continuation in
            failureContinuation = continuation
            failure = FetchFailure(stage: stage, uid: uid, login: login, endpoint: endpoint, time: time, details: details)
            // Звуковой сигнал один раз на каждую ошибку, пока окно ждёт решения
            NSSound(named: "Basso")?.play()
        }
    }

    /// Вызывается кнопками окна ошибки.
    func resolveFailure(_ action: FailureAction) {
        guard let continuation = failureContinuation else { return }
        failureContinuation = nil
        failure = nil
        continuation.resume(returning: action)
    }

    /// Текст ошибки с кодом: для сетевых ошибок — код URLError, для сервисов — код ответа и тело.
    static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "сетевая ошибка \(urlError.code.rawValue): \(urlError.localizedDescription)"
        }
        return error.localizedDescription
    }

    /// Сбрасывает поля, пришедшие из cabinet/user, чтобы не оставлять прежние данные при ошибке.
    private func resetCabinetFields(at index: Int) {
        records[index].user = nil
        records[index].fio = nil
        records[index].phone = nil
        records[index].address = nil
        records[index].mobTel = nil
        records[index].smsTel = nil
        records[index].activated = nil
        records[index].blocked = nil
        records[index].password = nil
        records[index].subscriptions = nil
    }

    func fetchData() async {
        guard !records.isEmpty else {
            log("Нет записей: сначала выполните импорт")
            return
        }

        // Нет токена — нет данных: у записей без токена данные сбрасываются
        let withoutToken = records.indices.filter { records[$0].token == nil }
        for index in withoutToken {
            resetCabinetFields(at: index)
        }
        let indices = records.indices.filter { records[$0].token != nil }
        guard !indices.isEmpty else {
            try? DataStore.save(records)
            log("Нет токенов: сначала нажмите «Обновить токены». Данные без токенов сброшены")
            return
        }

        isFetchingData = true
        dataProgress = Progress(total: indices.count, isActive: true)
        defer {
            isFetchingData = false
            dataProgress.isActive = false
        }

        log("Обновляю данные для \(indices.count) пользователей…")
        var ok = 0
        var failed = 0

        // Данные из API полностью заменяют прежние: поля, которых нет в ответе, сбрасываются.
        // Записи без токена уже сброшены выше.
        for index in indices {
            let uid = records[index].uid
            guard let token = records[index].token else { continue }
            let login = records[index].login
            if let info = await withRetryOrSkip(stage: "Данные", uid: uid, login: login, endpoint: CabinetService.endpoint.absoluteString, operation: {
                try await CabinetService.fetchUser(token: token)
            }) {
                records[index].user = info.user
                records[index].fio = info.fio
                records[index].phone = info.phone
                records[index].address = info.address
                records[index].mobTel = info.mobTel
                records[index].smsTel = info.smsTel
                records[index].activated = info.activated
                records[index].blocked = info.blocked
                records[index].password = info.password
                records[index].subscriptions = info.subscriptions
                ok += 1
            } else {
                resetCabinetFields(at: index)
                failed += 1
            }
            dataProgress.done += 1
            dataProgress.ok = ok
            dataProgress.failed = failed
        }

        do {
            try DataStore.save(records)
            log("Данные обновлены. Успешно: \(ok), с ошибкой: \(failed), сброшено без токена: \(withoutToken.count)")
        } catch {
            log("Ошибка сохранения файла данных: \(error.localizedDescription)")
        }
    }
}
