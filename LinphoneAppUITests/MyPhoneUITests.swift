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
	
	private func any(_ text: String) -> XCUIElement {
		app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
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
		
		username.tap()
		username.typeText("201")
		let password = app.secureTextFields["login_password"]
		password.tap()
		password.typeText("test-only")
		app.buttons["login_button"].tap()
		acceptSystemAlerts()
		
		XCTAssertFalse(any("Ayşe Yılmaz").exists && username.exists)
		XCTAssertTrue(any("Ayşe Yılmaz").waitForExistence(timeout: 40), "company directory")
		shot("04-rehber")
		
		app.buttons["Casino"].tap()
		XCTAssertTrue(any("Mehmet Şahin").waitForExistence(timeout: 5))
		XCTAssertFalse(any("Ayşe Yılmaz").exists)
		XCTAssertTrue(any("Güvenlik").exists)
		shot("05-casino")
		
		any("Mehmet Şahin").tap()
		let call = app.staticTexts["Ara"].firstMatch
		XCTAssertTrue(call.waitForExistence(timeout: 5), "contact page")
		shot("06-kisi")
		
		call.tap()
		let hangUp = app.buttons["call_hang_up"]
		XCTAssertTrue(hangUp.waitForExistence(timeout: 15), "outgoing call")
		acceptSystemAlerts()
		sleep(3)
		shot("07-giden-arama")
		hangUp.tap()
		XCTAssertTrue(hangUp.waitForNonExistence(timeout: 5), "call is over")
		
		// Fake PBX calls back 6 seconds later, for 12 seconds. The ringing screen is CallKit's, which simulators don't show:
		// the workflow checks that the app was ringing, and here it has to be a missed call
		sleep(12)
		shot("08-gelen-arama")
		sleep(12)
		app.terminate()
		app.launch()
		XCTAssertTrue(any("Aramalar").waitForExistence(timeout: 20))
		any("Aramalar").tap()
		XCTAssertTrue(any("Ayşe Yılmaz").waitForExistence(timeout: 10), "missed call, with the name from the directory")
		XCTAssertTrue(any("Mehmet Şahin").exists, "outgoing call")
		shot("09-aramalar")
	}
}
