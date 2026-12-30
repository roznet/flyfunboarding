//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import XCTest
@testable import flyfunboarding

/// Issue #24: the people CSV from flyfun-forms. Names and numbers below are invented.
final class PassengerCSVTests: XCTestCase {
    /// The shape flyfun-forms exports: one row per document, every column filled
    static let formsExport = """
    First Name,Last Name,Gender,DoB,Nationality,Doc Type,Doc Number,Doc Expiry,Doc Issuing State,Type
    Jane,Sample,Female,1985-03-22,GBR,Passport,P0000001X,2030-05-29,GBR,Crew
    Jane,Sample,Female,1985-03-22,GBR,Identity card,ID0000002Y,2031-01-01,GBR,Crew
    John,Example,Male,1990-11-07,USA,Passport,P0000003Z,2033-10-30,USA,
    """

    func names(_ csv: String) throws -> [ImportedName] {
        return try PassengerCSV.names(from: Data(csv.utf8))
    }

    func testFormsExportGivesEachPersonOnce() throws {
        XCTAssertEqual(try names(Self.formsExport), [
            ImportedName(firstName: "Jane", lastName: "Sample"),
            ImportedName(firstName: "John", lastName: "Example"),
        ])
    }

    /// Only first and last name leave the parser: no other column's value is in what it returns
    func testOnlyNamesAreRead() throws {
        let result = try names(Self.formsExport)
        let everything = result.map { "\($0.firstName)|\($0.lastName)|\($0.formattedName)|\($0.matchKey)" }
            .joined(separator: "|")
        for secret in ["1985-03-22", "1990-11-07", "GBR", "USA", "Passport", "P0000001X", "ID0000002Y",
                       "P0000003Z", "2030-05-29", "Female", "Male", "Crew"] {
            XCTAssertFalse(everything.contains(secret), "\(secret) left the parser")
        }
        // ImportedName has no other stored property that could carry them
        XCTAssertEqual(Mirror(reflecting: result[0]).children.map { $0.label }, ["firstName", "lastName"])
    }

    func testColumnsInAnyOrderAndCase() throws {
        let csv = "DOB,last NAME,Doc Number,FIRST name\n2000-01-01,Sample,X1,Ann\n"
        XCTAssertEqual(try names(csv), [ImportedName(firstName: "Ann", lastName: "Sample")])
    }

    func testQuotesCommasLineEndingsAndBOM() throws {
        let csv = "\u{FEFF}First Name,Last Name\r\n\"Mary, Jo\",\"O\"\"Sample\"\r\n\r\n\"Multi\nLine\",Name\r\n"
        XCTAssertEqual(try names(csv), [
            ImportedName(firstName: "Mary, Jo", lastName: "O\"Sample"),
            ImportedName(firstName: "Multi\nLine", lastName: "Name"),
        ])
    }

    func testRowsWithoutAnyNameAndShortRowsAreSkipped() throws {
        let csv = "First Name,Last Name,DoB\n,,2000-01-01\nSolo\n,Lastonly\n"
        XCTAssertEqual(try names(csv), [
            ImportedName(firstName: "Solo", lastName: ""),
            ImportedName(firstName: "", lastName: "Lastonly"),
        ])
    }

    func testMissingColumnsAndEmptyFile() {
        XCTAssertThrowsError(try names("Name,DoB\nAnn,2000-01-01\n")) {
            XCTAssertEqual($0 as? PassengerCSV.ImportError, .missingColumns(["First Name", "Last Name"]))
        }
        XCTAssertThrowsError(try names("First Name\nAnn\n")) {
            XCTAssertEqual($0 as? PassengerCSV.ImportError, .missingColumns(["Last Name"]))
        }
        XCTAssertThrowsError(try names("\n\n")) {
            XCTAssertEqual($0 as? PassengerCSV.ImportError, .noHeader)
        }
        XCTAssertThrowsError(try PassengerCSV.names(from: Data([0xFF, 0xFE, 0x00, 0xD8]))) {
            XCTAssertEqual($0 as? PassengerCSV.ImportError, .notText)
        }
    }

    func testPreviewSkipsPeopleAlreadyThere() throws {
        let preview = try PassengerCSV.preview(try names(Self.formsExport),
                                           existingNames: ["  jane   SAMPLE ", "Someone Else"])
        XCTAssertEqual(preview.new, [ImportedName(firstName: "John", lastName: "Example")])
        XCTAssertEqual(preview.existing, [ImportedName(firstName: "Jane", lastName: "Sample")])
    }

    /// At most 100 new people at once; those already there don't count
    func testTooManyPeopleAreRefused() throws {
        let people = (1...101).map { ImportedName(firstName: "Ann", lastName: "Sample\($0)") }
        XCTAssertEqual(PassengerCSV.maxNewPassengers, 100)
        XCTAssertThrowsError(try PassengerCSV.preview(people, existingNames: [])) {
            XCTAssertEqual($0 as? PassengerCSV.ImportError, .tooMany(101))
            XCTAssertTrue($0.localizedDescription.contains("101") && $0.localizedDescription.contains("100"))
        }
        let preview = try PassengerCSV.preview(people, existingNames: ["Ann Sample7"])
        XCTAssertEqual(preview.new.count, 100)
        XCTAssertEqual(preview.existing.count, 1)
    }

    /// The parser skips the other columns as it reads: their text never becomes a field
    func testOtherColumnsAreNeverRead() {
        let rows = PassengerCSV.rows(of: Self.formsExport, keepingColumns: [0, 1])
        let everything = rows.flatMap { $0 }.joined(separator: "|")
        XCTAssertFalse(everything.contains("P0000001X"))
        XCTAssertFalse(everything.contains("1985-03-22"))
        XCTAssertEqual(rows[1][0], "Jane")
        XCTAssertEqual(rows[1][6], "")
        XCTAssertEqual(PassengerCSV.rows(of: Self.formsExport, limit: 1).count, 1)
    }
}
