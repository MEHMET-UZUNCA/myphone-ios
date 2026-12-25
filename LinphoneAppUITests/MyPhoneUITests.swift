import XCTest

/// Runs against ci/mock_pbx.py, never against the real PBX (see .github/workflows/ios.yml)
final class MyPhoneUITests: XCTestCase {
	
	private var app = XCUIApplication()
	
	override func setUpWithError() throws {
		continueAfterFailure = false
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
		sleep(2)
		shot("06-kisi")
	}
}
