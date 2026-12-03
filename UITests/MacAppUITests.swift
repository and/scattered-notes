import XCTest

/// Uses the Mac app as a person would, on a notes folder of the test's own: the app is started
/// with `-uiTesting`, so it never sees real notes, iCloud or update checks.
final class MacAppUITests: XCTestCase {
    private var app: XCUIApplication!
    private var folder: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sn-uitest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Projects/Work"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    private func launch(_ arguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting"] + arguments
        app.launchEnvironment["SN_UITEST_NOTES"] = folder.path
        app.launch()
        // XCUIApplication can start the app without the open-application event SwiftUI waits for
        // before it makes the first window. A reopen event makes it, as a click on the Dock icon would.
        if !app.windows.firstMatch.waitForExistence(timeout: 3),
           let url = NSRunningApplication.runningApplications(withBundleIdentifier: "com.scatterednotes.app.debug").first?.bundleURL {
            NSWorkspace.shared.open(url)
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
    }

    /// Writes a note file the way the app does, so the app finds it when it starts
    @discardableResult
    private func writeNote(_ text: String, in subfolder: String = "Inbox", id: UUID = UUID()) throws -> URL {
        let url = folder.appendingPathComponent(subfolder).appendingPathComponent("2026-10-28_\(id.uuidString.prefix(8)).md")
        let markdown = """
        ---
        id: \(id.uuidString)
        title: ""
        type: inbox
        created_at: 2026-10-28T09:00:00Z
        updated_at: 2026-10-28T09:00:00Z
        ---

        \(text)
        """
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The text of every note file in the folder, by the folder it is in, e.g. "Projects/Work"
    private func noteFiles() -> [(folder: String, text: String)] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.filter { $0.pathExtension == "md" }.map { url in
            let parent = url.deletingLastPathComponent().path.replacingOccurrences(of: folder.path + "/", with: "")
            return (parent, (try? String(contentsOf: url, encoding: .utf8)) ?? "")
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// Text on screen; SwiftUI shows it as the value of a static text, not its label
    private func text(_ string: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", string, string)).firstMatch
    }

    /// A row in the sidebar, such as "All Notes", a project, a person or a tag
    private func sidebarItem(_ name: String) -> XCUIElement {
        app.outlines["Sidebar"].buttons[name].firstMatch
    }

    private func quickNoteStatus() -> String {
        let status = app.descendants(matching: .any)["quickNoteStatus"].firstMatch
        guard status.exists else { return "" }
        return [status.label, status.value as? String ?? ""].joined(separator: " ")
    }

    private func openNote(titled title: String) {
        sidebarItem("All Notes").click()
        let row = text(title)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5))
    }

    // MARK: - Quick Note

    func testQuickNoteSavesAsYouTypeAndFilesItOnEscape() throws {
        launch()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quick Capture'")).firstMatch.click()
        let text = app.textViews["quickNoteText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("Plant tulips +garden #spring @ana")

        // Saved to the Inbox while typing, before the panel closes
        XCTAssertTrue(waitUntil { self.quickNoteStatus().contains("Saved to Inbox") }, "status: \(quickNoteStatus())")
        XCTAssertTrue(noteFiles().contains { $0.folder == "Inbox" && $0.text.contains("Plant tulips") })
        XCTAssertFalse(app.buttons["Save Note"].exists, "auto-save hides the Save button")

        text.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.noteFiles().contains { $0.folder == "Projects/Garden" } }, "the note is filed under +garden")
        let filed = try XCTUnwrap(noteFiles().first { $0.folder == "Projects/Garden" })
        XCTAssertTrue(filed.text.contains("+garden"), "the +project stays in the text, so a sentence ending in it still reads whole")
        XCTAssertTrue(filed.text.contains("#spring @ana"))
        XCTAssertEqual(noteFiles().count, 1, "no copy is left in the Inbox")

        XCTAssertTrue(sidebarItem("Garden").waitForExistence(timeout: 5))
        XCTAssertTrue(sidebarItem("spring").exists)
        XCTAssertTrue(sidebarItem("ana").exists)
    }

    func testQuickNoteLeavesNothingWhenEverythingTypedIsDeleted() throws {
        launch()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quick Capture'")).firstMatch.click()
        let text = app.textViews["quickNoteText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("never mind")
        XCTAssertTrue(waitUntil { self.quickNoteStatus().contains("Saved to Inbox") })
        text.typeKey("a", modifierFlags: .command)
        text.typeKey(.delete, modifierFlags: [])
        text.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.noteFiles().isEmpty })
    }

    func testQuickNoteWithManualSavingShowsASaveButtonAndDiscardsOnEscape() throws {
        launch(["-manualQuickNote"])
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quick Capture'")).firstMatch.click()
        let text = app.textViews["quickNoteText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save Note"].exists)
        text.typeText("thrown away")
        sleep(2)
        XCTAssertTrue(noteFiles().isEmpty, "nothing is saved before Save is pressed")
        text.typeKey(.escape, modifierFlags: [])
        sleep(1)
        XCTAssertTrue(noteFiles().isEmpty)
    }

    // MARK: - Editor

    func testMovingANoteFromTheEditorKeepsWhatWasTyped() throws {
        try writeNote("Quarterly plan")
        launch()
        openNote(titled: "Quarterly plan")
        let text = app.textViews["noteText"]
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\nhire two people")
        XCTAssertTrue(waitUntil { self.noteFiles().first?.text.contains("hire two people") == true })

        app.descendants(matching: .any)["noteDestination"].firstMatch.click()
        app.menuItems["Work"].click()
        XCTAssertTrue(waitUntil { self.noteFiles().first?.folder == "Projects/Work" })
        XCTAssertTrue(noteFiles().first?.text.contains("hire two people") == true, "typing survives the move")

        // Typing after the move keeps the note where it was moved to
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\nbook a room")
        XCTAssertTrue(waitUntil { self.noteFiles().first?.text.contains("book a room") == true })
        XCTAssertEqual(noteFiles().map(\.folder), ["Projects/Work"])
    }

    /// The colour drawn at `offset` points from the top left of `element`, from a screenshot of it
    private func color(at offset: CGPoint, in element: XCUIElement) -> NSColor? {
        let image = element.screenshot().image
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = CGFloat(cg.width) / image.size.width
        let bitmap = NSBitmapImageRep(cgImage: cg)
        return bitmap.colorAt(x: Int(offset.x * scale), y: Int(offset.y * scale))?.usingColorSpace(.sRGB)
    }

    /// Whether the colour at `offset` in `element` is roughly `expected`: the screenshot goes through the
    /// display's colour profile, so only which channels are strong is compared
    private func shows(_ expected: NSColor, at offset: CGPoint, in element: XCUIElement) -> Bool {
        guard let found = color(at: offset, in: element), let want = expected.usingColorSpace(.sRGB) else { return false }
        let pairs = [(found.redComponent, want.redComponent), (found.greenComponent, want.greenComponent),
                     (found.blueComponent, want.blueComponent)]
        return pairs.allSatisfy { abs($0.0 - $0.1) < 0.45 } && abs(found.redComponent - found.blueComponent) > 0.25
    }

    private func pngData(_ color: NSColor, width: Int = 64, height: Int = 48) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// Where a picture under a note's second line is drawn: under the link, left in the text
    private let insidePicture = CGPoint(x: 80, y: 150)

    /// ⌘V with a picture on the pasteboard saves it, puts its link where the cursor is and shows the picture
    func testPastingAPictureAddsItToTheNote() throws {
        let file = try writeNote("Paste test")
        launch()
        openNote(titled: "Paste test")
        let text = app.textViews["noteText"]
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(pngData(.systemOrange), forType: .png)
        text.typeKey("v", modifierFlags: .command)

        XCTAssertTrue(waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.contains("![](attachments/") == true },
                      "the link is saved in the note")
        XCTAssertTrue(waitUntil { self.shows(.systemOrange, at: self.insidePicture, in: text) }, "the picture shows in the text")
    }

    /// A picture file dropped on the text arrives as its path, as a pasted path does: it becomes the picture
    func testAPicturePathPutInTheTextBecomesThePicture() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshot \(UUID().uuidString.prefix(6)) at 6.42.58 PM.png")
        try pngData(.systemOrange).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let file = try writeNote("Drop test")
        launch()
        openNote(titled: "Drop test")
        let text = app.textViews["noteText"]
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\n")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(outside.path, forType: .string)
        text.typeKey("v", modifierFlags: .command)

        XCTAssertTrue(waitUntil {
            let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return saved.contains("![](attachments/") && !saved.contains(outside.lastPathComponent)
        }, "the path became a picture link")
        XCTAssertTrue(waitUntil { self.shows(.systemOrange, at: self.insidePicture, in: text) }, "the picture shows in the text")
    }

    /// A note with a picture shows it in the text, under its link; taking it out of the note leaves the file
    func testAPictureInANoteShowsInItsTextAndCanBeTakenOut() throws {
        let pictures = folder.appendingPathComponent("attachments")
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try pngData(.systemTeal).write(to: pictures.appendingPathComponent("scan.png"))
        let file = try writeNote("Prescription\n![](attachments/scan.png)\ntake twice a day")
        launch()
        openNote(titled: "Prescription")
        let text = app.textViews["noteText"]
        XCTAssertTrue(waitUntil { self.shows(.systemTeal, at: self.insidePicture, in: text) }, "the picture in the text")

        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: insidePicture.x, dy: insidePicture.y)).rightClick()
        // The picture's menu: Open, Show in Finder, Remove from Note. The test can not see it, so it is
        // used with the keyboard
        sleep(1)
        for _ in 0..<3 { app.typeKey(.downArrow, modifierFlags: []) }
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil {
            let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return !saved.contains("scan.png") && saved.contains("take twice a day")
        })
        XCTAssertTrue(waitUntil { !self.shows(.systemTeal, at: self.insidePicture, in: text) }, "the picture is gone from the text")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pictures.appendingPathComponent("scan.png").path), "the file stays")
    }

    func testAnOpenNoteShowsAVersionSavedElsewhere() throws {
        let id = UUID()
        let file = try writeNote("Shopping list", id: id)
        launch()
        openNote(titled: "Shopping list")
        let text = app.textViews["noteText"]

        // Another device saves the note while it is open here
        sleep(1)
        let newer = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "Shopping list", with: "Shopping list\nadded on the iPhone")
        try newer.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil { (text.value as? String)?.contains("added on the iPhone") == true }, "the editor shows the newer version")

        // Typing now adds to that version instead of putting the old one back
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\nand on the Mac")
        XCTAssertTrue(waitUntil {
            let saved = self.noteFiles().first?.text ?? ""
            return saved.contains("added on the iPhone") && saved.contains("and on the Mac")
        })
    }

    /// Typing here while another device saves the same note: neither version is saved over unseen. The bar
    /// asks which to keep, and Keep Mine saves the typing.
    func testTypingDuringAChangeFromElsewhereAsksWhichToKeep() throws {
        let id = UUID()
        let file = try writeNote("Packing list", id: id)
        launch()
        openNote(titled: "Packing list")
        let text = app.textViews["noteText"]
        sleep(1)

        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\ntyped on the Mac")
        // Saved elsewhere before the typing here is saved
        let newer = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "Packing list", with: "Packing list\nadded on the iPhone")
        try newer.write(to: file, atomically: true, encoding: .utf8)

        let bar = app.otherElements["newerVersionBar"].exists ? app.otherElements["newerVersionBar"] : app.buttons["Keep Mine"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the bar asking which version to keep")
        sleep(1)
        XCTAssertTrue((try String(contentsOf: file, encoding: .utf8)).contains("added on the iPhone"), "nothing saved over the newer version while the bar shows")

        app.buttons["Keep Mine"].click()
        XCTAssertTrue(waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.contains("typed on the Mac") == true })
        XCTAssertFalse(app.buttons["Keep Mine"].exists)
    }

    func testReloadInTheBarShowsTheNewerVersion() throws {
        let id = UUID()
        let file = try writeNote("Reading list", id: id)
        launch()
        openNote(titled: "Reading list")
        let text = app.textViews["noteText"]
        sleep(1)

        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeText("\ntyped on the Mac")
        let newer = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "Reading list", with: "Reading list\nadded on the iPhone")
        try newer.write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(app.buttons["Reload"].waitForExistence(timeout: 5))
        app.buttons["Reload"].click()
        XCTAssertTrue(waitUntil { (text.value as? String)?.contains("added on the iPhone") == true })
        XCTAssertFalse((text.value as? String ?? "").contains("typed on the Mac"))
        XCTAssertTrue((try String(contentsOf: file, encoding: .utf8)).contains("added on the iPhone"))
    }

    // MARK: - Links

    func testTheLinksColumnShowsWhatANoteMentionsAndWhatMentionsIt() throws {
        try writeNote("Budget\nmoney for the trip")
        try writeNote("Trip plan\ncheck the budget first, then book")
        launch()
        openNote(titled: "Trip plan")

        let toggle = app.buttons["linksToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        let panel = app.descendants(matching: .any)["linksPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "the Links column opens")
        let budgetRow = panel.buttons.matching(NSPredicate(format: "label CONTAINS 'Budget'")).firstMatch
        XCTAssertTrue(budgetRow.waitForExistence(timeout: 5), "the plan mentions Budget")

        // Clicking the row opens that note, whose column says the plan mentions it
        budgetRow.click()
        let planRow = panel.buttons.matching(NSPredicate(format: "label CONTAINS 'Trip plan'")).firstMatch
        XCTAssertTrue(planRow.waitForExistence(timeout: 5), "Budget lists Trip plan under Linked from")
    }

    // MARK: - Log notes

    func testReturnInALogNoteStartsALineWithTheTimeWrittenInIt() throws {
        let first = "2026-11-05T18:02:00+05:30 ran 5k"
        try writeNote("Log - gym\n\(first)")
        launch()
        openNote(titled: "Log - gym")
        let text = app.textViews["noteText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertEqual((text.value as? String) ?? "", "Log - gym\n\(first)", "the time is part of the text")

        // Return starts a new line with the time of that moment already in it
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeKey(.return, modifierFlags: [])
        text.typeText("bench press")
        XCTAssertTrue(waitUntil {
            self.noteFiles().contains {
                $0.text.range(of: #"(?m)^20\d\d-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d bench press$"#, options: .regularExpression) != nil
                    && $0.text.contains("\n" + first)
            }
        }, "the new line starts with its time in the file and the old line keeps its own")
    }

    // MARK: - Dashboard

    func testProjectDashboardListsItsNotesAndChipsScroll() throws {
        try writeNote("- [ ] send the report today\nKickoff notes", in: "Projects/Work")
        launch()
        sidebarItem("Work").click()
        XCTAssertTrue(text("Notes").waitForExistence(timeout: 5), "the notes log is on the project dashboard")
        XCTAssertTrue(text("send the report today").exists)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'today'")).firstMatch.click()
    }

    /// ⌘N starts the note in the project that is open now, also after moving between projects
    func testCommandNCreatesTheNoteInTheOpenProject() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Projects/Garden"), withIntermediateDirectories: true)
        try writeNote("Kickoff notes", in: "Projects/Work")
        try writeNote("Seeds to order", in: "Projects/Garden")
        launch()

        func notes(in project: String) -> Int { noteFiles().filter { $0.folder == "Projects/\(project)" }.count }

        sidebarItem("Work").click()
        XCTAssertTrue(app.buttons["Work Dashboard"].waitForExistence(timeout: 5))
        sidebarItem("Garden").click()
        XCTAssertTrue(app.buttons["Garden Dashboard"].waitForExistence(timeout: 5))

        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(waitUntil { notes(in: "Garden") == 2 }, "⌘N in Garden files the note in Garden")
        XCTAssertEqual(notes(in: "Work"), 1, "and not in the project that was open before")

        sidebarItem("Work").click()
        XCTAssertTrue(app.buttons["Work Dashboard"].waitForExistence(timeout: 5))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(waitUntil { notes(in: "Work") == 2 }, "⌘N in Work files the note in Work")
        XCTAssertEqual(notes(in: "Garden"), 2)
    }

    func testTypingStartsAtOnceInANewNote() throws {
        launch()
        sidebarItem("Inbox").click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5))
        app.typeText("Order seeds")
        XCTAssertTrue(waitUntil { self.noteFiles().contains { $0.text.contains("Order seeds") } }, "what is typed goes into the new note without a click")
        XCTAssertTrue(waitUntil { self.noteFiles().contains { $0.text.contains("title: \"Order seeds\"") } }, "the title follows the first line")
    }

    func testPointingAtANoteInTheListDoesNotOpenIt() throws {
        try writeNote("Seeds to order for the garden")
        launch()
        sidebarItem("Inbox").click()
        let row = text("Seeds to order for the garden")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(app.textViews["noteText"].exists, "hovering only marks the row; it does not select it")
    }

    func testArrowKeysWalkBetweenTheProjectListAndItsNotes() throws {
        try writeNote("Kickoff notes for the project", in: "Projects/Work")
        launch()
        openNote(titled: "Kickoff notes for the project")

        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(sidebarItem("Work").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Work Dashboard"].waitForExistence(timeout: 5), "left from a note opens the note's project")
        XCTAssertTrue(text("Notes").waitForExistence(timeout: 5))

        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5), "right then down opens the project's first note")
    }

    func testArrowKeysKeepWorkingInTheProjectListAfterTheDashboard() throws {
        try writeNote("Kickoff notes for the project", in: "Projects/Work")
        launch()
        openNote(titled: "Kickoff notes for the project")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(app.buttons["Work Dashboard"].waitForExistence(timeout: 5))

        // Work, the note opened a moment ago under Recent, Inbox, All Notes, Dashboard
        for _ in 0..<4 {
            app.typeKey(.upArrow, modifierFlags: [])
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        // The window has no title of its own; the project's own dashboard shows its name as text, the main Dashboard does not
        XCTAssertFalse(text("Work").exists, "four ups from the project reach the Dashboard")
        XCTAssertFalse(app.buttons["Work Dashboard"].exists)

        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        app.typeKey(.downArrow, modifierFlags: [])
        // The window has no title; the note list, hidden on the Dashboard, is back on All Notes
        XCTAssertTrue(app.textFields["Search notes or #tags..."].waitForExistence(timeout: 5), "down from the Dashboard reaches All Notes")
    }

    func testTheDashboardHidesTheNoteListAndOpeningANoteBringsItBack() throws {
        try writeNote("- [ ] water the plants\nGarden notes")
        launch()
        let field = app.textFields["Search notes or #tags..."]
        XCTAssertTrue(text("water the plants").waitForExistence(timeout: 5), "the Dashboard is showing")
        XCTAssertFalse(field.exists && field.isHittable, "the note list is hidden on the Dashboard")

        sidebarItem("All Notes").click()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "other places show the note list")
        sidebarItem("Dashboard").click()
        XCTAssertTrue(waitUntil { !(field.exists && field.isHittable) }, "back on the Dashboard the list is hidden again")
    }

    func testRightArrowFromTheInboxSelectsItsFirstNote() throws {
        try writeNote("Seeds to order for the garden")
        launch()
        sidebarItem("Inbox").click()
        XCTAssertTrue(text("Seeds to order for the garden").waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["noteText"].exists, "no note is open yet")

        // The sidebar has the keyboard after a click; wait for the list to settle
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5), "right selects the first note, as it selects the dashboard row in a project")
    }

    func testArrowKeysWalkTheDashboardItemsAndTheSearchBox() throws {
        try writeNote("- [ ] water the plants\nGarden notes")
        launch()
        sidebarItem("Dashboard").click()
        XCTAssertTrue(text("water the plants").waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        // Right goes to the first item; Return opens its note
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5), "right then Return opens the first item's note")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(text("water the plants").waitForExistence(timeout: 5), "Escape is back on the Dashboard")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        // Up from the first item goes to the search box, and down from there to the first item again
        sidebarItem("Dashboard").click()
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeText("plants")
        let search = app.textFields["dashboardSearch"]
        XCTAssertEqual(search.value as? String, "plants", "up from the first item reaches the search box")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5), "down from the search box reaches the first item")
    }

    func testCompletedItemsAreFoldedAwayUntilAsked() throws {
        try writeNote("- [x] send the form ✅ 2026-10-20\nKickoff notes", in: "Projects/Work")
        launch()
        sidebarItem("Work").click()
        let completed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Completed'")).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 5), "an older ticked item has a Completed section")
        XCTAssertFalse(app.buttons["Mark send the form as not done"].exists, "folded away to begin with")

        completed.click()
        XCTAssertTrue(app.buttons["Mark send the form as not done"].waitForExistence(timeout: 5))
    }

    func testCommandOJumpsToAProjectByName() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Projects/Garden"), withIntermediateDirectories: true)
        try writeNote("Kickoff notes for the project", in: "Projects/Work")
        try writeNote("Seeds to order", in: "Projects/Garden")
        launch()

        // A key pressed the moment the window appears can be lost, so press again like a person would
        let field = app.textFields["goToField"]
        for _ in 0..<3 where !field.exists {
            app.typeKey("o", modifierFlags: .command)
            _ = field.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(field.exists, "⌘O opens the switcher")
        field.typeText("gar")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["Garden Dashboard"].waitForExistence(timeout: 5), "Return goes to the project")
        XCTAssertFalse(field.exists, "the switcher closes")

        // The keyboard is in that project's notes, so down opens the first one
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.textViews["noteText"].waitForExistence(timeout: 5))
    }

    func testDraggingANoteOntoAProjectMovesItAndUndoBringsItBack() throws {
        // Mouse events do nothing while the screen is locked, so there is nothing to check
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true {
            throw XCTSkip("the screen is locked")
        }
        try writeNote("Seeds to order for the garden")
        launch()
        let row = text("Seeds to order for the garden")
        sidebarItem("All Notes").click()
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        // XCUITest's own drag: mouse events posted with CGEvent never reach the app from the test runner
        row.press(forDuration: 0.8, thenDragTo: sidebarItem("Work"))

        XCTAssertTrue(waitUntil(8) { self.noteFiles().contains { $0.folder == "Projects/Work" && $0.text.contains("Seeds to order") } },
                      "the note is filed in the project it was dropped on; files are in \(noteFiles().map { $0.folder })")
        XCTAssertFalse(noteFiles().contains { $0.folder == "Inbox" })

        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitUntil(8) { self.noteFiles().contains { $0.folder == "Inbox" && $0.text.contains("Seeds to order") } },
                      "⌘Z moves it back")
    }

    func testTickingTodaysLastTaskShowsTheSunAndCompletedCanBeHidden() throws {
        try writeNote("- [ ] water the plants today\n- [ ] call mum")
        launch()
        sidebarItem("Dashboard").click()
        let tick = app.buttons["Mark water the plants today as done"]
        XCTAssertTrue(tick.waitForExistence(timeout: 5))
        tick.click()

        XCTAssertTrue(waitUntil { self.noteFiles().first?.text.contains("- [x] water the plants today") == true })
        XCTAssertTrue(text("All done for today: 1 completed").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["All done, today"].exists, "the today count turns into a sun")
        XCTAssertTrue(app.buttons["Mark water the plants today as not done"].exists, "a ticked task stays, struck through")

        app.buttons["Hide Completed"].click()
        XCTAssertTrue(waitUntil { !self.app.buttons["Mark water the plants today as not done"].exists })
        XCTAssertTrue(text("All done for today.").exists)
        app.buttons["Show Completed"].click()
        XCTAssertTrue(app.buttons["Mark water the plants today as not done"].waitForExistence(timeout: 5))
    }
}
