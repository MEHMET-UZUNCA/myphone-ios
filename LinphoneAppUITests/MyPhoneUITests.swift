import XCTest

/// Runs against ci/mock_pbx.py, never against the real PBX (see .github/workflows/ios.yml)
final class MyPhoneUITests: XCTestCase {
	
	private var app = XCUIApplication()
	
	override func setUpWithError() throws {
		continueAfterFailure = false
	}
	
	override func record(_ issue: XCTIssue) {
		shot("99-hata")
		super.record(issue)
	}
	
	private func shot(_ name: String) {
		let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}
	
	private func acceptSystemAlerts() {
		let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
		for _ in 0..<4 {
			let alert = springboard.alerts.firstMatch
			guard alert.waitForExistence(timeout: 3) else { return }
			shot("alert")
			alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
		}
	}
	
	/// iOS 26 offers to save the password, its window covers the login screen
	private func refuseToSavePassword() {
		let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
		for _ in 0..<5 {
			for owner in [app, springboard] {
				let button = owner.buttons["Not Now"].firstMatch
				if button.exists { button.tap(); sleep(1); return }
			}
			sleep(1)
		}
	}
	
	private func any(_ text: String) -> XCUIElement {
		app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
	}
	
	/// Slow simulators sometimes miss a tap. A screenshot is taken before trying again, to notice it if the app is to blame.
	private func tap(_ element: XCUIElement, _ name: String, until done: () -> Bool) {
		for attempt in 1...3 {
			element.tap()
			if done() { return }
			shot("50-\(name)-\(attempt)")
		}
		XCTFail("\(name): no effect")
	}
	
	private func focus(_ field: XCUIElement, _ name: String) {
		tap(field, name) {
			let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
			return XCTWaiter().wait(for: [focused], timeout: 5) == .completed
		}
	}
	
	func testLoginDirectoryAndCall() throws {
		app.launchArguments = ["-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
		app.launch()
		
		XCTAssertTrue(any("Kişileri okuma").waitForExistence(timeout: 60), "permissions screen")
		shot("01-izinler")
		app.buttons.element(boundBy: app.buttons.count - 1).tap()
		acceptSystemAlerts()
		
		let username = app.textFields["login_username"]
		XCTAssertTrue(username.waitForExistence(timeout: 30), "login screen")
		shot("02-giris")
		
		app.descendants(matching: .any)["login_advanced_settings"].firstMatch.tap()
		let server = app.textFields["login_server"]
		XCTAssertTrue(server.waitForExistence(timeout: 5))
		XCTAssertEqual(server.value as? String, "sip.rockshotel.com:1453")
		shot("03-gelismis-ayarlar")
		app.descendants(matching: .any)["login_advanced_settings"].firstMatch.tap()
		
		focus(username, "kullanici")
		username.typeText("201")
		let password = app.secureTextFields["login_password"]
		focus(password, "sifre")
		// Login has to work after a wrong password
		password.typeText("wrong")
		app.buttons["login_button"].tap()
		refuseToSavePassword()
		acceptSystemAlerts()
		sleep(6)
		shot("02-yanlis-sifre")
		XCTAssertTrue(username.exists, "still on login screen")
		XCTAssertEqual(username.value as? String, "201", "user name is kept")
		XCTAssertFalse(any("Ayşe Yılmaz").exists)
		focus(password, "sifre-2")
		password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "test-only")
		app.buttons["login_button"].tap()
		refuseToSavePassword()
		acceptSystemAlerts()
		
		XCTAssertFalse(any("Ayşe Yılmaz").exists && username.exists)
		XCTAssertTrue(any("Ayşe Yılmaz").waitForExistence(timeout: 40), "company directory")
		shot("04-rehber")
		
		sleep(3)
		shot("04-resim")
		app.staticTexts["Ayşe Yılmaz"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["GSM:"].waitForExistence(timeout: 5), "cell phone")
		XCTAssertTrue(app.staticTexts["+90 532 000 00 10"].exists)
		XCTAssertTrue(any("ayse@example.com").exists, "email")
		shot("04-kisi-resimli")
		app.descendants(matching: .any)["contact_back"].firstMatch.tap()
		
		tap(app.buttons["Casino"], "casino") { any("Ayşe Yılmaz").waitForNonExistence(timeout: 8) }
		XCTAssertTrue(any("Mehmet Şahin").waitForExistence(timeout: 5))
		XCTAssertTrue(any("Güvenlik").exists)
		shot("05-casino")
		
		// One tap is enough to call from the directory
		let call = app.buttons.matching(NSPredicate(format: "identifier == 'call_contact' AND label CONTAINS %@", "Mehmet Şahin")).firstMatch
		let hangUp = app.buttons["call_hang_up"]
		tap(call, "ara") { hangUp.waitForExistence(timeout: 15) }
		acceptSystemAlerts()
		sleep(3)
		shot("07-giden-arama")
		XCTAssertTrue(app.staticTexts["301 · Casino · Kasa"].exists, "extension, company & department are displayed")
		tap(hangUp, "kapat") { hangUp.waitForNonExistence(timeout: 8) }
		app.staticTexts["Mehmet Şahin"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Dahili:"].waitForExistence(timeout: 4), "contact is displayed, with its extension")
		shot("06-kisi")
		
		// Fake PBX calls back 6 seconds later, for 12 seconds. The ringing screen is CallKit's, which simulators don't show:
		// the workflow checks that the app was ringing, and here it has to be a missed call
		sleep(12)
		shot("08-gelen-arama")
		sleep(12)
		app.terminate()
		app.launch()
		let calls = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Aramalar")).firstMatch
		XCTAssertTrue(calls.waitForExistence(timeout: 30), "main screen")
		XCTAssertTrue(app.buttons["Casino"].waitForExistence(timeout: 30), "directory is kept")
		tap(calls, "aramalar") { app.buttons["Casino"].waitForNonExistence(timeout: 8) }
		XCTAssertTrue(any("Ayşe Yılmaz").waitForExistence(timeout: 10), "missed call, with the name from the directory")
		XCTAssertTrue(any("Mehmet Şahin").exists, "outgoing call")
		shot("09-aramalar")
	}
}
