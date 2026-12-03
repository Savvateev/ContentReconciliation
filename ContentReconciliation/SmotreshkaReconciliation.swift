//
//  SmotreshkaReconciliation.swift
//  ContentReconciliation
//

import Foundation
import CoreXLSX

/// Строка отчёта Смотрешки, которая участвует в сверке: без даты закрытия.
struct SmotreshkaRow: Hashable {
    let login: String          // логин без «@…», в нижнем регистре
    let subscription: String   // название подписки как в файле
}

/// Результат сверки. Счётчики и списки строятся по правилам, описанным в `reconcile`.
struct SmotreshkaResult {
    var smotreshkaRows: Int = 0          // всех строк с логином в отчёте Смотрешки (открытые + закрытые)
    var closedRows: Int = 0              // строк с непустой датой закрытия (считаются отсутствующими)
    var matchedRows: Int = 0             // строк Смотрешки, совпавших с приложением по логину и подписке
    var unmatchedRows: [SmotreshkaRow] = []   // логин есть в приложении, но подписка не совпала
    var loginMissingRows: [SmotreshkaRow] = [] // логина из Смотрешки нет в данных приложения
    var appOnlyRecords: [UserRecord] = []     // записи приложения без строки Смотрешки
}

enum SmotreshkaReconciliation {

    static let sheetName = "Sheet1"
    static let headerRow = 8    // строка заголовков в отчёте Смотрешки (1-based)

    /// Сопоставляет логин и подписку.
    /// - Логин: часть до «@», без учёта регистра.
    /// - Подписка: совпадение подстроки в любую сторону, без учёта регистра и лишних пробелов.
    /// - Строка с непустой датой закрытия считается отсутствующей в Смотрешке, даже если логин есть.
    static func reconcile(rows: [SmotreshkaRow],
                          closedCount: Int,
                          appRecords: [UserRecord]) -> SmotreshkaResult {
        var result = SmotreshkaResult()
        result.smotreshkaRows = rows.count + closedCount
        result.closedRows = closedCount

        // Подписки приложения по логину, нормализованные
        var appSubs: [String: [String]] = [:]
        for record in appRecords {
            let key = loginKey(record.login)
            let names = (record.subscriptions ?? []).map { $0.name }
            appSubs[key, default: []].append(contentsOf: names)
        }

        for row in rows {
            guard let subs = appSubs[row.login] else {
                // Логина нет в приложении: отдельный список
                result.loginMissingRows.append(row)
                continue
            }
            let found = subs.contains { sameSubscription(row.subscription, $0) }
            if found {
                result.matchedRows += 1
            } else {
                result.unmatchedRows.append(row)
            }
        }

        // Записи приложения, чьего логина нет среди открытых строк Смотрешки
        let openLogins = Set(rows.map { $0.login })
        result.appOnlyRecords = appRecords.filter { !openLogins.contains(loginKey($0.login)) }

        return result
    }

    /// Логин для сравнения: часть до «@», пробелы по краям убраны, нижний регистр.
    static func loginKey(_ login: String) -> String {
        let trimmed = login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
    }

    /// Совпадают ли две подписки (из Смотрешки и из приложения).
    /// 1. Из названий удаляется всё в круглых и квадратных скобках (вложенные — тоже).
    /// 2. Очищенное название приводится к каноническому виду по таблице эквивалентных подписок.
    /// 3. Проверяется совпадение подстроки в любую сторону, без учёта пробелов.
    static func sameSubscription(_ a: String, _ b: String) -> Bool {
        let wa = canonicalSubscription(strippedKey(a)).filter { !$0.isWhitespace }
        let wb = canonicalSubscription(strippedKey(b)).filter { !$0.isWhitespace }
        guard !wa.isEmpty, !wb.isEmpty else { return false }
        return wa.contains(wb) || wb.contains(wa)
    }

    /// Эквивалентные подписки: каждая строка — варианты одной подписки (Смотрешка и приложение).
    /// Названия задаются уже без скобок; сравнение нечувствительно к регистру и пробелам.
    static let equivalentSubscriptions: [[String]] = [
        ["Комбо Люкс + PREMIER + Amediateka", "Комбо люкс + PREMIER+лучшее от more.tv"],
        ["Третий Бандл + ivi", "Третий Бандл + START"],
        ["Стандарт ТМ", "Стандарт+Premier"],
        ["Наш Футбол HD", "МАТЧ ПРЕМЬЕР"],
        ["Старт new", "Promo"],
    ]

    /// Нормализованный вариант названия → каноническое (первое в группе).
    static let canonicalMap: [String: String] = {
        var map: [String: String] = [:]
        for group in equivalentSubscriptions {
            guard let first = group.first else { continue }
            let canonical = normalize(first)
            for name in group {
                map[normalize(name)] = canonical
            }
        }
        return map
    }()

    /// Каноническое название: если очищенное название есть в таблице эквивалентных, берётся каноническое.
    static func canonicalSubscription(_ key: String) -> String {
        canonicalMap[key] ?? key
    }

    /// Название без скобок: текст в круглых и квадратных скобках удаляется, остальное нормализуется.
    static func strippedKey(_ s: String) -> String {
        var stripped = s
        while let range = stripped.range(of: "\\([^()]*\\)|\\[[^\\[\\]]*\\]", options: .regularExpression) {
            stripped.removeSubrange(range)
        }
        return normalize(stripped)
    }

    /// Название подписки для сравнения: нижний регистр, пробелы схлопнуты.
    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    /// CSV: логин / подписка Смотрешки / подписка приложения (для строк без совпадения — пусто).
    static func csv(_ result: SmotreshkaResult, appRecords: [UserRecord]) -> String {
        var lines = ["Логин;Подписка Смотрешки;Подписка приложения"]
        for row in result.unmatchedRows {
            let appSubs = appRecords
                .filter { loginKey($0.login) == row.login }
                .flatMap { ($0.subscriptions ?? []).map { $0.name } }
                .joined(separator: " | ")
            lines.append([row.login, row.subscription, appSubs].map(escape).joined(separator: ";"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// CSV для логинов из Смотрешки, которых нет в данных приложения: логин / подписка Смотрешки.
    static func csvLoginMissing(_ result: SmotreshkaResult) -> String {
        var lines = ["Логин;Подписка Смотрешки"]
        for row in result.loginMissingRows {
            lines.append([row.login, row.subscription].map(escape).joined(separator: ";"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escape(_ field: String) -> String {
        if field.contains(";") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}

/// Чтение отчёта Смотрешки: колонки «Логин», «Дата закрытия подписки», «Название подписки».
/// Заголовки ищутся в первых строках листа, поэтому номер строки не зашит жёстко.
enum SmotreshkaReader {

    static func read(from path: String, progress: (String) -> Void) throws -> (rows: [SmotreshkaRow], closedCount: Int) {
        progress("Открываю отчёт Смотрешки…")
        guard let file = XLSXFile(filepath: path) else {
            throw ImportError.cannotOpen(path)
        }
        let sharedStrings = try file.parseSharedStrings()
        guard let workbook = try file.parseWorkbooks().first else {
            throw ImportError.noSheets
        }
        let sheets = try file.parseWorksheetPathsAndNames(workbook: workbook)
        guard let sheet = sheets.first(where: { $0.name?.trimmingCharacters(in: .whitespaces) == SmotreshkaReconciliation.sheetName })
                ?? sheets.first else {
            throw ImportError.noSheets
        }
        let worksheet = try file.parseWorksheet(at: sheet.path)
        guard let allRows = worksheet.data?.rows, !allRows.isEmpty else {
            throw ImportError.emptySheet
        }

        // Заголовки: ищем в первых 50 строках
        var loginCol: String?
        var closeCol: String?
        var subscriptionCol: String?
        var headerIndex: Int?
        for (index, row) in allRows.prefix(50).enumerated() {
            var login: String?
            var close: String?
            var subscription: String?
            for cell in row.cells {
                let name = SmotreshkaReader.normalizeHeader(text(of: cell, sharedStrings))
                let column = cell.reference.column.value
                if name == "логин" { login = column }
                if name == "дата закрытия подписки" { close = column }
                if name == "название подписки" { subscription = column }
            }
            if let login, let close, let subscription {
                headerIndex = index
                loginCol = login
                closeCol = close
                subscriptionCol = subscription
                break
            }
        }
        guard let headerIndex, let loginColumn = loginCol, let closeColumn = closeCol, let subColumn = subscriptionCol else {
            throw ImportError.columnsNotFound(["Логин", "Дата закрытия подписки", "Название подписки"])
        }
        progress("Строка заголовков: \(headerIndex + 1)")

        var rows: [SmotreshkaRow] = []
        var closed = 0
        for row in allRows.dropFirst(headerIndex + 1) {
            let rawLogin = value(in: row, column: loginColumn, sharedStrings)
            // Строки без логина (подписи, футер отчёта) пропускаем
            guard !rawLogin.isEmpty else { continue }
            let closeValue = value(in: row, column: closeColumn, sharedStrings)
            // Любая непустая дата закрытия: строка считается отсутствующей в Смотрешке
            if !closeValue.isEmpty {
                closed += 1
                continue
            }
            let subscription = value(in: row, column: subColumn, sharedStrings)
            rows.append(SmotreshkaRow(
                login: SmotreshkaReconciliation.loginKey(rawLogin),
                subscription: subscription
            ))
        }
        progress("Открытых строк: \(rows.count), с датой закрытия: \(closed)")
        return (rows, closed)
    }

    fileprivate static func normalizeHeader(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    private static func text(of cell: Cell, _ sharedStrings: SharedStrings?) -> String {
        if let sharedStrings, let s = cell.stringValue(sharedStrings) {
            return s
        }
        return cell.value ?? ""
    }

    private static func value(in row: Row, column: String, _ sharedStrings: SharedStrings?) -> String {
        guard let cell = row.cells.first(where: { $0.reference.column.value == column }) else {
            return ""
        }
        return text(of: cell, sharedStrings).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
