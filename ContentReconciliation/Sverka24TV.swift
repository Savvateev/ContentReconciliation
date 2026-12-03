//
//  Sverka24TV.swift
//  ContentReconciliation
//

import Foundation
import CoreXLSX

/// Сверка с файлом 24TV. Колонки: «Абонент» (номер телефона), «Пакет» (подписка), «Дата конца».
/// Проверяются только строки, у которых дата конца — последний день месяца.
/// Абонент находится по номеру телефона без первой цифры.
enum Sverka24TV {

    struct SubscriberRow {
        let phone: String          // номер из файла, как он записан
        let subscription: String   // «Пакет»
        let endText: String        // «Дата конца», как записана
    }

    struct Outcome {
        let row: SubscriberRow
        let status: String         // «совпало», «номера нет в приложении», «подписка не совпадает»
        let appSubscriptions: String
    }

    struct Result {
        var totalRows = 0          // строк с номером и пакетом
        var notLastDay = 0         // пропущено: дата конца не последний день месяца
        var noDate = 0             // пропущено: дата конца не распознана
        var checked = 0            // проверено (дата конца — последний день)
        var matched = 0
        var phoneMissing = 0
        var subscriptionMismatch = 0
        var outcomes: [Outcome] = []   // строки, которые не совпали
    }

    // MARK: - Расчёт

    /// Ключ номера: только цифры. Если номер начинается с 7, эта цифра меняется на 8.
    /// Затем первая цифра отбрасывается, и по остатку идёт сравнение.
    static func phoneKey(_ s: String) -> String {
        var digits = String(s.filter { $0.isASCII && $0.isNumber })
        if digits.hasPrefix("7") {
            digits = "8" + digits.dropFirst()
        }
        return String(digits.dropFirst())
    }

    static func evaluate(rows: [SubscriberRow], appRecords: [UserRecord]) -> Result {
        var result = Result()

        // Ключ номера → записи приложения. Номер ищется по телефону, мобильному и SMS-номеру.
        var byPhone: [String: [UserRecord]] = [:]
        for record in appRecords {
            let numbers = [record.phone, record.mobTel, record.smsTel].compactMap { $0 }
            for number in Set(numbers.map(phoneKey)) where !number.isEmpty {
                byPhone[number, default: []].append(record)
            }
        }

        for row in rows {
            result.totalRows += 1
            guard let end = parseEndDate(row.endText) else {
                result.noDate += 1
                continue
            }
            guard isLastDayOfMonth(end) else {
                result.notLastDay += 1
                continue
            }
            result.checked += 1

            let key = phoneKey(row.phone)
            let records = byPhone[key] ?? []
            if records.isEmpty {
                result.phoneMissing += 1
                result.outcomes.append(Outcome(row: row, status: "номера нет в приложении", appSubscriptions: ""))
                continue
            }

            let subs = records.flatMap { ($0.subscriptions ?? []).map { $0.name } }
            if subs.contains(where: { SmotreshkaReconciliation.sameSubscription(row.subscription, $0) }) {
                result.matched += 1
            } else {
                result.subscriptionMismatch += 1
                result.outcomes.append(Outcome(row: row,
                                               status: "подписка не совпадает",
                                               appSubscriptions: subs.joined(separator: " | ")))
            }
        }
        return result
    }

    // MARK: - Дата

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func isLastDayOfMonth(_ date: Date) -> Bool {
        let day = utc.component(.day, from: date)
        guard let range = utc.range(of: .day, in: .month, for: date) else { return false }
        return day == range.count
    }

    /// Дата конца: число Excel (серийный номер) или текст dd.MM.yyyy и подобные. Для нескольких строк — первая непустая.
    static func parseEndDate(_ raw: String) -> Date? {
        let first = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        guard !first.isEmpty else { return nil }

        // Серийный номер Excel: дни от 1899-12-30; 25569 — 1970-01-01
        if let serial = Double(first.replacingOccurrences(of: ",", with: ".")), serial > 1000, serial < 100000 {
            return Date(timeIntervalSince1970: (serial - 25569) * 86400)
        }

        let formats = ["dd.MM.yyyy HH:mm:ss", "dd.MM.yyyy HH:mm", "dd.MM.yyyy",
                       "dd.MM.yy HH:mm:ss", "dd.MM.yy HH:mm", "dd.MM.yy",
                       "yyyy-MM-dd", "dd/MM/yyyy"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: first) { return date }
        }
        return nil
    }

    // MARK: - Чтение файла

    static func read(from path: String, progress: (String) -> Void) throws -> [SubscriberRow] {
        progress("Открываю файл 24TV…")
        guard let file = XLSXFile(filepath: path) else {
            throw ImportError.cannotOpen(path)
        }
        let sharedStrings = try file.parseSharedStrings()
        guard let workbook = try file.parseWorkbooks().first else {
            throw ImportError.noSheets
        }
        let sheets = try file.parseWorksheetPathsAndNames(workbook: workbook)
        guard let sheet = sheets.first else {
            throw ImportError.noSheets
        }
        let worksheet = try file.parseWorksheet(at: sheet.path)
        guard let rows = worksheet.data?.rows, !rows.isEmpty else {
            throw ImportError.emptySheet
        }

        var phoneCol: String?
        var subCol: String?
        var endCol: String?
        var headerIndex: Int?
        for (index, row) in rows.prefix(50).enumerated() {
            var phone: String?
            var sub: String?
            var end: String?
            for cell in row.cells {
                let name = SmotreshkaReader.normalizeHeader(text(of: cell, sharedStrings))
                let column = cell.reference.column.value
                if name == "абонент" { phone = column }
                if name == "пакет" { sub = column }
                if name == "дата конца" { end = column }
            }
            if let phone, let sub, let end {
                headerIndex = index
                phoneCol = phone
                subCol = sub
                endCol = end
                break
            }
        }
        guard let headerIndex, let phoneColumn = phoneCol, let subColumn = subCol, let endColumn = endCol else {
            throw ImportError.columnsNotFound(["Абонент", "Пакет", "Дата конца"])
        }
        progress("Строка заголовков: \(headerIndex + 1)")

        var result: [SubscriberRow] = []
        for row in rows.dropFirst(headerIndex + 1) {
            let phone = value(in: row, column: phoneColumn, sharedStrings)
            guard !phone.isEmpty else { continue }
            result.append(SubscriberRow(
                phone: phone,
                subscription: value(in: row, column: subColumn, sharedStrings),
                endText: value(in: row, column: endColumn, sharedStrings)
            ))
        }
        progress("Строк с абонентом: \(result.count)")
        return result
    }

    static func csv(_ outcomes: [Outcome]) -> String {
        var lines = ["Абонент;Пакет;Дата конца;Статус;Подписка приложения"]
        for item in outcomes {
            let fields = [item.row.phone, item.row.subscription, item.row.endText, item.status, item.appSubscriptions]
            lines.append(fields.map(escape).joined(separator: ";"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escape(_ field: String) -> String {
        if field.contains(";") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    private static func text(of cell: Cell, _ sharedStrings: SharedStrings?) -> String {
        if let sharedStrings, let s = cell.stringValue(sharedStrings) {
            return s
        }
        return cell.value ?? ""
    }

    private static func value(in row: CoreXLSX.Row, column: String, _ sharedStrings: SharedStrings?) -> String {
        guard let cell = row.cells.first(where: { $0.reference.column.value == column }) else {
            return ""
        }
        return text(of: cell, sharedStrings).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
