import XCTest

/// Goes through the Notes screens as a person would, on an empty notes folder of the test's own.
final class NoteEditingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        app.tabBars.buttons["Notes"].tap()
    }

    /// The Notes tab opens on the list of folders; the notes themselves are behind "All Notes"
    private func openAllNotes() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Notes'")).firstMatch.tap()
    }

    func testANewNoteStaysOpenWhileNothingIsTyped() {
        app.buttons["New Note"].tap()
        // Longer than the editor waits before saving
        sleep(2)
        XCTAssertTrue(app.textFields["Title"].exists)
        XCTAssertFalse(app.staticTexts["Note not found"].exists)
    }

    func testATypedNoteIsKept() {
        app.buttons["New Note"].tap()
        app.textViews.firstMatch.tap()
        app.textViews.firstMatch.typeText("Buy oat milk")
        sleep(2)
        app.navigationBars.buttons.firstMatch.tap()
        openAllNotes()
        XCTAssertTrue(app.staticTexts["Buy oat milk"].waitForExistence(timeout: 3))
    }

    func testReturnInALogNoteStartsALineWithTheTimeWrittenInIt() {
        app.buttons["New Note"].tap()
        let title = app.textFields["Title"]
        title.tap()
        title.typeText("Log - gym")
        let text = app.textViews["noteText"]
        XCTAssertTrue(text.waitForExistence(timeout: 3), "a title that starts with Log - switches to the log editor")
        text.tap()
        text.typeText("ran 5k\nbench press")
        let value = (text.value as? String) ?? ""
        XCTAssertNotNil(value.range(of: #"^ran 5k\n20\d\d-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d bench press$"#, options: .regularExpression), value)
    }

    func testLeavingANewNoteEmptyKeepsNothing() {
        app.buttons["New Note"].tap()
        sleep(2)
        app.navigationBars.buttons.firstMatch.tap()
        openAllNotes()
        XCTAssertTrue(app.staticTexts["No notes yet"].waitForExistence(timeout: 3))
    }

    func testEmptyingANoteRemovesItWhenLeaving() {
        app.buttons["New Note"].tap()
        let text = app.textViews.firstMatch
        text.tap()
        text.typeText("Temporary")
        sleep(2)
        text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Temporary".count))
        sleep(2)
        XCTAssertTrue(app.textFields["Title"].exists, "the note stays open while it is empty")
        app.navigationBars.buttons.firstMatch.tap()
        openAllNotes()
        XCTAssertTrue(app.staticTexts["No notes yet"].waitForExistence(timeout: 3))
    }

    func testANewProjectShowsInTheFoldersAndANoteMovesIntoIt() {
        app.buttons["New Project"].tap()
        let name = app.alerts.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        // A name is one folder name: the slash becomes a dash
        name.typeText("Garden/Plans")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Garden-Plans'")).firstMatch.waitForExistence(timeout: 3))

        app.buttons["New Note"].tap()
        app.textViews.firstMatch.tap()
        app.textViews.firstMatch.typeText("Prune the roses")
        app.buttons["More"].tap()
        app.buttons["Move to"].tap()
        app.buttons["Garden-Plans"].tap()
        XCTAssertTrue(app.navigationBars["Garden-Plans"].waitForExistence(timeout: 3), "the editor's title is the note's project")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Garden-Plans'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Prune the roses"].waitForExistence(timeout: 3))
    }

    func testSearchIsVisibleWithoutPullingTheListDown() {
        XCTAssertTrue(app.searchFields["Search all notes"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.searchFields["Search all notes"].isHittable)
    }

    func testSearchFindsATypedNote() {
        app.buttons["New Note"].tap()
        app.textViews.firstMatch.tap()
        app.textViews.firstMatch.typeText("Renew the passport")
        sleep(2)
        app.navigationBars.buttons.firstMatch.tap()
        let search = app.searchFields["Search all notes"]
        search.tap()
        search.typeText("passport")
        XCTAssertTrue(app.staticTexts["Renew the passport"].waitForExistence(timeout: 3))
        search.typeText("zzz")
        XCTAssertFalse(app.staticTexts["Renew the passport"].waitForExistence(timeout: 1))
    }
}
