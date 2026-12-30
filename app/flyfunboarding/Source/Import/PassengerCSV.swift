//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation

/// A passenger's name, the only thing Boarding reads from a people CSV.
struct ImportedName : Equatable, Hashable {
    let firstName : String
    let lastName : String

    /// "First Last", the passenger's `formattedName`
    var formattedName : String {
        return [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Same person: case, accents' width and spaces at the ends don't count
    var matchKey : String {
        return ImportedName.normalized(formattedName)
    }

    static func normalized(_ name : String) -> String {
        return name
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

/// Reads the people CSV that flyfun-forms exports (designs/people_import.md there): a header
/// row, `First Name` and `Last Name` required, any column order, names case-insensitive.
///
/// **Only first and last name are read.** The file also holds dates of birth, nationalities and
/// passport numbers: the parser skips their characters as it reads them, so no other column
/// becomes a value that could be kept, sent or logged (issue #24).
enum PassengerCSV {
    enum ImportError : LocalizedError, Equatable {
        case notText
        case noHeader
        case missingColumns([String])
        /// More new people than `maxNewPassengers`
        case tooMany(Int)

        var errorDescription: String? {
            switch self {
            case .notText:
                return String(localized: "The file isn't a text CSV file.", comment: "CSV import")
            case .noHeader:
                return String(localized: "The file is empty.", comment: "CSV import")
            case .missingColumns(let columns):
                if columns.count > 1 {
                    return String(localized: "The file has no First Name and Last Name columns.", comment: "CSV import")
                }
                let name = columns.first ?? ""
                return String(localized: "The file has no \(name) column.", comment: "CSV import: missing column name")
            case .tooMany(let count):
                return String(localized: "The file has \(count) new passengers. You can import up to \(PassengerCSV.maxNewPassengers) at once.", comment: "CSV import: too many people")
            }
        }
    }

    /// The most people one import may add. A file with more is refused, not cut: the user
    /// would not know who is missing.
    static let maxNewPassengers = 100

    static let firstNameColumn = "first name"
    static let lastNameColumn = "last name"

    /// The names in the file, in file order, each person once (forms writes one row per document).
    /// Rows without any name are skipped.
    static func names(from data: Data) throws -> [ImportedName] {
        guard var text = String(data: data, encoding: .utf8) else { throw ImportError.notText }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

        guard let header = Self.rows(of: text, limit: 1).first else { throw ImportError.noHeader }
        let columns = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let missing = [firstNameColumn, lastNameColumn].filter { !columns.contains($0) }
        if !missing.isEmpty {
            throw ImportError.missingColumns(missing.map { $0.capitalized })
        }
        let iFirst = columns.firstIndex(of: firstNameColumn)!
        let iLast = columns.firstIndex(of: lastNameColumn)!

        var seen = Set<String>()
        var result : [ImportedName] = []
        // every other column is read as empty
        for row in Self.rows(of: text, keepingColumns: [iFirst, iLast]).dropFirst() {
            func field(_ i: Int) -> String {
                return i < row.count ? row[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            let name = ImportedName(firstName: field(iFirst), lastName: field(iLast))
            if name.formattedName.isEmpty { continue }
            if seen.insert(name.matchKey).inserted {
                result.append(name)
            }
        }
        return result
    }

    /// What an import would do: `new` are added, `existing` are already passengers and skipped.
    struct Preview : Equatable {
        let new : [ImportedName]
        let existing : [ImportedName]
    }

    /// Throws `tooMany` past `maxNewPassengers`; people already there don't count.
    static func preview(_ names: [ImportedName], existingNames: [String]) throws -> Preview {
        let known = Set(existingNames.map(ImportedName.normalized))
        var new : [ImportedName] = []
        var existing : [ImportedName] = []
        for name in names {
            if known.contains(name.matchKey) {
                existing.append(name)
            } else {
                new.append(name)
            }
        }
        if new.count > Self.maxNewPassengers { throw ImportError.tooMany(new.count) }
        return Preview(new: new, existing: existing)
    }

    /// Splits CSV text into rows of fields: commas, double quotes (`""` inside quotes is a
    /// quote), and line breaks inside quotes kept. Blank lines are skipped. With
    /// `keepingColumns`, the characters of any other column are skipped and its field is empty;
    /// with `limit`, it stops after that many rows.
    static func rows(of text: String, keepingColumns keep: Set<Int>? = nil, limit: Int? = nil) -> [[String]] {
        var rows : [[String]] = []
        var row : [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text)
        chars.append("\n")
        var i = 0
        var column = 0
        func endRow() {
            row.append(field)
            field = ""
            column = 0
            if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                rows.append(row)
            }
            row = []
        }
        while i < chars.count {
            if let limit, rows.count >= limit { return rows }
            let c = chars[i]
            let kept = keep?.contains(column) ?? true
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        if kept { field.append("\"") }
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else if kept {
                    field.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == "," {
                row.append(field)
                field = ""
                column += 1
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                endRow()
            } else if kept {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
