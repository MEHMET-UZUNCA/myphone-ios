/*
 * This file is part of MyPhone, which is based on linphone-iphone
 * (see https://www.linphone.org).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <http://www.gnu.org/licenses/>.
 */

import AVFoundation
import CallKit
import Foundation
import PushKit
import UIKit
import linphonesw

/// Makes the phone ring when the app isn't running, see MyPhone module for FreePBX.
///
/// 1. PBX asks Apple to wake the app up, with an id for the call. iOS requires the call to be displayed at once.
/// 2. App registers with that id in its contact (;mp=<id>), so the PBX knows it can send the call to it.
/// 3. The SIP call has the same id in X-MyPhone-Call header, it is attached to the one already displayed.
///
/// SDK's own push support isn't used, as it needs to know SIP Call-ID in advance & Asterisk can't tell it.
final class PushCallManager: NSObject, PKPushRegistryDelegate {
	
	static let shared = PushCallManager()
	
	private static let TAG = "[Push Call Manager]"
	private static let callIdPrefix = "push-"
	// PBX stops waiting for the phone after 20 seconds
	private static let maxWait: TimeInterval = 22
	// Once registered the call is received right away, unless caller has already hung up
	private static let maxWaitOnceRegistered: TimeInterval = 5
	
	private final class PendingCall {
		let uuid: UUID
		let name: String
		var answerAction: CXAnswerCallAction?
		var declined = false
		var registered = false
		
		init(uuid: UUID, name: String) {
			self.uuid = uuid
			self.name = name
		}
	}
	
	// CallKit uses main queue while everything else runs on core queue
	private let lock = NSLock()
	private var pendingCalls: [String: PendingCall] = [:]
	private var backgroundTask = UIBackgroundTaskIdentifier.invalid
	private var token: String?
	
	/// The only one of the app: EarlyPushkitDelegate uses it until the phone is unlocked for the first time after a reboot
	static let registry = PKPushRegistry(queue: coreQueue)
	
	/// Must be called on core queue
	func start() {
		let registry = PushCallManager.registry
		registry.delegate = self
		registry.desiredPushTypes = [.voIP]
		if let known = registry.pushToken(for: .voIP) {
			token = hexadecimal(known)
		}
	}
	
	/// True while a displayed call hasn't been received yet, core must be kept running
	var isWaitingForCall: Bool {
		lock.withLock { !pendingCalls.isEmpty }
	}
	
	private func hexadecimal(_ data: Data) -> String {
		data.map { String(format: "%02x", $0) }.joined()
	}
	
	// MARK: - PushKit
	
	func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
		Log.info("\(PushCallManager.TAG) Push token received")
		token = hexadecimal(pushCredentials.token)
		CoreContext.shared.doOnCoreQueue { core in
			self.sendToken(core: core)
		}
	}
	
	func pushRegistry(
		_ registry: PKPushRegistry,
		didReceiveIncomingPushWith payload: PKPushPayload,
		for type: PKPushType,
		completion: @escaping () -> Void
	) {
		onPush(payload.dictionaryPayload, completion: completion)
	}
	
	private func onPush(_ payload: [AnyHashable: Any], completion: @escaping () -> Void) {
		let data = payload["myphone"] as? [String: Any]
		let id = (data?["id"] as? String) ?? UUID().uuidString
		let number = (data?["number"] as? String) ?? ""
		let givenName = (data?["name"] as? String) ?? ""
		let name = [givenName, number].first { !$0.isEmpty } ?? NSLocalizedString("early_push_unknown_caller", comment: "")
		Log.info("\(PushCallManager.TAG) Incoming call [\(id)] announced by the PBX")
		
		let pending = PendingCall(uuid: UUID(), name: name)
		lock.withLock { pendingCalls[id] = pending }
		keepRunning()
		
		let telecomManager = TelecomManager.shared
		let callId = PushCallManager.callIdPrefix + id
		telecomManager.providerDelegate.callInfos[pending.uuid] = CallInfo.newIncomingCallInfo(callId: callId)
		telecomManager.providerDelegate.uuids[callId] = pending.uuid
		
		// Must be done before returning, otherwise iOS kills the app and stops waking it up
		let update = CXCallUpdate()
		update.remoteHandle = CXHandle(type: .generic, value: number.isEmpty ? name : number)
		update.localizedCallerName = name
		update.hasVideo = false
		telecomManager.providerDelegate.provider.reportNewIncomingCall(with: pending.uuid, update: update) { error in
			if let error {
				// Do Not Disturb, blocked caller...
				Log.warn("\(PushCallManager.TAG) Call [\(id)] refused by iOS: \(error.localizedDescription)")
				self.lock.withLock { pending.declined = true }
			}
			completion()
		}
		
		register(id: id, number: data?["extension"] as? String)
		coreQueue.asyncAfter(deadline: .now() + PushCallManager.maxWait) {
			self.giveUp(id: id)
		}
	}
	
	func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
		Log.warn("\(PushCallManager.TAG) Push token invalidated")
		token = nil
	}
	
	// MARK: - SIP
	
	private func register(id: String, number: String?) {
		// Core is stopped when app goes to background
		try? CoreContext.shared.mCore.start()
		CoreContext.shared.doOnCoreQueue { core in
			let account = core.accountList.first { $0.params?.identityAddress?.username == number } ?? core.defaultAccount
			guard let account, let params = account.params?.clone() else {
				Log.error("\(PushCallManager.TAG) No account to register")
				return
			}
			params.contactUriParameters = "mp=\(id)"
			params.registerEnabled = true
			account.params = params
		}
	}
	
	/// Must be called when an account is registered
	func onAccountRegistered(core: Core, account: Account) {
		if let domain = account.params?.identityAddress?.domain {
			LinphoneUtils.pbxDomain = domain
		}
		sendToken(core: core)
		
		let parameters = account.params?.contactUriParameters ?? ""
		let ids = lock.withLock {
			pendingCalls.filter { !$0.value.registered && parameters == "mp=\($0.key)" }.map { id, pending in
				pending.registered = true
				return id
			}
		}
		for id in ids {
			coreQueue.asyncAfter(deadline: .now() + PushCallManager.maxWaitOnceRegistered) {
				self.giveUp(id: id)
			}
		}
	}
	
	/// Attaches a SIP call to the one already displayed by CallKit. Must be called on core queue, before anything else is done with it.
	/// Returns false if user has already declined it: it must not be displayed again.
	func onIncomingCall(call: Call, callId: String) -> Bool {
		guard let id = call.remoteParams?.getCustomHeader(headerName: "X-MyPhone-Call"), !id.isEmpty,
			  let pending = lock.withLock({ pendingCalls.removeValue(forKey: id) }) else { return true }
		Log.info("\(PushCallManager.TAG) Call [\(id)] received")
		stopKeepingRunning()
		
		let providerDelegate = TelecomManager.shared.providerDelegate
		providerDelegate.uuids.removeValue(forKey: PushCallManager.callIdPrefix + id)
		
		if pending.declined {
			providerDelegate.callInfos.removeValue(forKey: pending.uuid)
			coreQueue.async {
				try? call.decline(reason: .Declined)
			}
			return false
		}
		
		providerDelegate.callInfos[pending.uuid] = CallInfo.newIncomingCallInfo(callId: callId)
		providerDelegate.uuids[callId] = pending.uuid
		if let action = pending.answerAction {
			coreQueue.async {
				providerDelegate.provider(providerDelegate.provider, perform: action)
			}
		}
		return true
	}
	
	// iOS may suspend the app while it is registering
	private func keepRunning() {
		DispatchQueue.main.async {
			guard self.backgroundTask == .invalid else { return }
			self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Incoming call") {
				self.endBackgroundTask()
			}
		}
	}
	
	private func stopKeepingRunning() {
#if DEBUG && targetEnvironment(simulator)
		// Calls displayed by CallKit keep the app running, but simulators end them at once
		if PushCallManager.isTesting { return }
#endif
		DispatchQueue.main.async {
			if !self.isWaitingForCall {
				self.endBackgroundTask()
			}
		}
	}
	
	private func endBackgroundTask() {
		guard backgroundTask != .invalid else { return }
		UIApplication.shared.endBackgroundTask(backgroundTask)
		backgroundTask = .invalid
	}
	
	func isPending(uuid: UUID) -> Bool {
		lock.withLock { pendingCalls.values.contains { $0.uuid == uuid } }
	}
	
	// MARK: - CallKit
	
	/// User answered before the SIP call was received: answers it later. Returns false if there is nothing to wait for.
	func answerLater(_ action: CXAnswerCallAction) -> Bool {
		lock.withLock {
			guard let pending = pendingCalls.values.first(where: { $0.uuid == action.callUUID }) else { return false }
			pending.answerAction = action
			return true
		}
	}
	
	/// User declined before the SIP call was received
	func onEnded(uuid: UUID) {
		lock.withLock {
			pendingCalls.values.first { $0.uuid == uuid }?.declined = true
		}
	}
	
	private func giveUp(id: String) {
		guard let pending = lock.withLock({ pendingCalls.removeValue(forKey: id) }) else { return }
		Log.warn("\(PushCallManager.TAG) Call [\(id)] was never received")
		
		let providerDelegate = TelecomManager.shared.providerDelegate
		providerDelegate.uuids.removeValue(forKey: PushCallManager.callIdPrefix + id)
		providerDelegate.callInfos.removeValue(forKey: pending.uuid)
		pending.answerAction?.fail()
		if !pending.declined {
			providerDelegate.provider.reportCall(with: pending.uuid, endedAt: nil, reason: .unanswered)
			notifyMissedCall(name: pending.name)
		}
		
		DispatchQueue.main.async {
			if UIApplication.shared.applicationState == .background {
				CoreContext.shared.onEnterBackground()
			}
		}
		stopKeepingRunning()
	}
	
	private func notifyMissedCall(name: String) {
		let content = UNMutableNotificationContent()
		content.title = NSLocalizedString("notification_missed_call_title", comment: "")
		content.body = name
		content.sound = .default
		UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
	}
	
	// MARK: - Token
	
	/// Tells the PBX which phone must be woken up. Only sent when it changes, and once a day in case the PBX has lost it.
	private func sendToken(core: Core) {
		guard let token, let account = core.defaultAccount, account.state == .Ok,
			  let config = core.config,
			  let identity = account.params?.identityAddress?.asStringUriOnly() else { return }
		let current = "\(identity) \(token)"
		let lastSent = Date(timeIntervalSince1970: TimeInterval(config.getInt64(section: "app", key: "push_token_time", defaultValue: 0)))
		guard config.getString(section: "app", key: "push_token_sent", defaultString: "") != current
				|| Date().timeIntervalSince(lastSent) > 24 * 3600 else { return }
		
		send(token: token, account: account) { sent in
			guard sent else { return }
			CoreContext.shared.doOnCoreQueue { _ in
				config.setString(section: "app", key: "push_token_sent", value: current)
				config.setInt64(section: "app", key: "push_token_time", value: Int64(Date().timeIntervalSince1970))
			}
		}
	}
	
	/// Must be called before removing an account, its calls would otherwise still wake this phone up
	func forget(account: Account, config: Config?) {
		config?.setString(section: "app", key: "push_token_sent", value: "")
		send(token: "", account: account) { _ in }
	}
	
	private func send(token: String, account: Account, completion: @escaping (Bool) -> Void) {
#if DEBUG
		let environment = "dev"
#else
		let environment = "prod"
#endif
		guard var request = CompanyDirectory.signedRequest(
			account: account,
			page: "push-token.php",
			message: { "push:\($0):\($1):\(environment):\(token)" }
		) else { return }
		request.httpMethod = "POST"
		request.httpBody = Data("environment=\(environment)&token=\(token)".utf8)
		request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
		CompanyDirectory.shared.session.dataTask(with: request) { _, response, error in
			let status = (response as? HTTPURLResponse)?.statusCode ?? 0
			if status == 200 {
				Log.info("\(PushCallManager.TAG) Push token sent to the PBX")
			} else {
				Log.error("\(PushCallManager.TAG) Failed to send push token, HTTP status is \(status): \(String(describing: error))")
			}
			completion(status == 200)
		}.resume()
	}
	
#if DEBUG && targetEnvironment(simulator)
	// MARK: - Automated tests
	
	/// Simulators don't have VoIP pushes & CallKit has no screen there: ci/test_push.sh sends an usual background push instead,
	/// which also says what the user does. Everything else is the same as on a real phone.
	static var isTesting = false
	private var testAction: UUID?
	
	func isDoneByTest(_ action: CXAction) -> Bool {
		action.uuid == testAction
	}
	
	/// CallKit does it once the app says that the call is answered
	private func activateAudio(once action: CXAction, delegate: ProviderDelegate) {
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
			guard action.isComplete else {
				self.activateAudio(once: action, delegate: delegate)
				return
			}
			try? AVAudioSession.sharedInstance().setActive(true)
			delegate.provider(delegate.provider, didActivate: AVAudioSession.sharedInstance())
		}
	}
	
	func onTestPush(_ payload: [AnyHashable: Any]) {
		guard let data = payload["myphone"] as? [String: Any], let action = data["test"] as? String else { return }
		PushCallManager.isTesting = true
		// Tells what is late: the whole app when it's suspended (or the computer is too slow), or only one of its threads
		Thread.detachNewThread {
			let start = Date()
			var last = start
			while last.timeIntervalSince(start) < 45 {
				Thread.sleep(forTimeInterval: 0.2)
				let now = Date()
				if now.timeIntervalSince(last) > 1 {
					Log.info("\(PushCallManager.TAG) [Test] Whole app was stopped for \(now.timeIntervalSince(last)) s")
				}
				last = now
			}
		}
		for second in stride(from: 1, through: 40, by: 1) {
			DispatchQueue.global().asyncAfter(deadline: .now() + Double(second)) {
				let asked = Date()
				DispatchQueue.main.async {
					let late = Date().timeIntervalSince(asked)
					if late > 1 { Log.info("\(PushCallManager.TAG) [Test] Main thread was busy for \(late) s") }
				}
				coreQueue.async {
					let late = Date().timeIntervalSince(asked)
					if late > 1 { Log.info("\(PushCallManager.TAG) [Test] Core thread was busy for \(late) s") }
				}
			}
		}
		coreQueue.async {
			if let token = data["token"] as? String {
				self.token = token
				CoreContext.shared.mCore.config?.setString(section: "app", key: "push_token_sent", value: "")
			}
			self.onPush(payload) { Log.info("\(PushCallManager.TAG) [Test] CallKit has displayed the call") }
			guard let id = data["id"] as? String, let uuid = self.lock.withLock({ self.pendingCalls[id]?.uuid }) else { return }
			let delay = (data["after"] as? Double) ?? 3
			DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
				// What CallKit does when user touches its buttons
				let delegate: ProviderDelegate = TelecomManager.shared.providerDelegate
				Log.info("\(PushCallManager.TAG) [Test] User: \(action) [\(id)]")
				if action == "answer" {
					let answer = CXAnswerCallAction(call: uuid)
					delegate.provider(delegate.provider, perform: answer)
					self.activateAudio(once: answer, delegate: delegate)
				} else if action == "decline" {
					let end = CXEndCallAction(call: uuid)
					self.testAction = end.uuid
					delegate.provider(delegate.provider, perform: end)
				}
			}
		}
	}
#endif
}
