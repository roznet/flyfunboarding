//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import XCTest
@testable import flyfunboarding

/// Issue #24: the people CSV, the aircraft match and re-dating a previous flight.
/// Names and numbers below are invented.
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
        let preview = PassengerCSV.preview(try names(Self.formsExport),
                                           existingNames: ["  jane   SAMPLE ", "Someone Else"])
        XCTAssertEqual(preview.new, [ImportedName(firstName: "John", lastName: "Example")])
        XCTAssertEqual(preview.existing, [ImportedName(firstName: "Jane", lastName: "Sample")])
    }
}

final class AircraftMatchTests: XCTestCase {
    func testRegistrationIgnoresCaseSpacesAndDashes() {
        let fleet = [Aircraft(registration: "N122DR", type: "SR22T"),
                     Aircraft(registration: "G-ABCD", type: "PA28")]
        for typed in ["g-abcd", "GABCD", "G ABCD", " g - a b c d "] {
            XCTAssertEqual(AircraftMatch.match(typed, in: fleet)?.type, "PA28", typed)
        }
        XCTAssertEqual(AircraftMatch.match("n122dr", in: fleet)?.type, "SR22T")
    }

    func testNoMatchMeansNewAircraft() {
        let fleet = [Aircraft(registration: "G-ABCD", type: "PA28")]
        XCTAssertNil(AircraftMatch.match("G-ABCE", in: fleet))
        XCTAssertNil(AircraftMatch.match("", in: fleet))
        XCTAssertNil(AircraftMatch.match(" - ", in: fleet))
        XCTAssertNil(AircraftMatch.match(nil, in: fleet))
        // An aircraft saved without a registration never matches an empty one
        XCTAssertNil(AircraftMatch.match("", in: [Aircraft(registration: "", type: "C172")]))
    }
}

final class FlightRedateTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    let paris = TimeZone(identifier: "Europe/Paris")!

    func date(_ iso: String) -> Date {
        return ISO8601DateFormatter().date(from: iso)!
    }

    func testTodayWhenStillAhead() {
        let next = FlightRedate.nextDeparture(after: date("2026-11-02T09:30:00Z"),
                                              now: date("2026-12-30T08:00:00Z"), zone: utc)
        XCTAssertEqual(next, date("2026-12-30T09:30:00Z"))
    }

    func testTomorrowWhenPast() {
        let next = FlightRedate.nextDeparture(after: date("2026-11-02T09:30:00Z"),
                                              now: date("2026-12-30T09:30:00Z"), zone: utc)
        XCTAssertEqual(next, date("2026-12-31T09:30:00Z"))
    }

    func testKeepsTheOriginsWallClockTimeAcrossDST() {
        // 09:00 in Paris in summer (07:00Z) is 09:00 in Paris in winter (08:00Z)
        let next = FlightRedate.nextDeparture(after: date("2026-07-10T07:00:00Z"),
                                              now: date("2026-12-30T06:00:00Z"), zone: paris)
        XCTAssertEqual(next, date("2026-12-30T08:00:00Z"))
    }

    func testUTCWithoutAZone() {
        let next = FlightRedate.nextDeparture(after: date("2026-07-10T07:00:00Z"),
                                              now: date("2026-12-30T06:00:00Z"))
        XCTAssertEqual(next, date("2026-12-30T07:00:00Z"))
    }

    func testTomorrowAcrossTheSpringChange() {
        // Paris: 29 March 2026, 02:00 -> 03:00. A 09:00 departure seen at 10:00 on the 28th is
        // 09:00 on the 29th, 07:00Z, not 08:00Z
        let next = FlightRedate.nextDeparture(after: date("2026-01-10T08:00:00Z"),
                                              now: date("2026-03-28T09:00:00Z"), zone: paris)
        XCTAssertEqual(next, date("2026-03-29T07:00:00Z"))
    }
}
