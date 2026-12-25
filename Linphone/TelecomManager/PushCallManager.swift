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
	private var registry: PKPushRegistry?
	private var token: String?
	
	func start() {
		guard registry == nil else { return }
		let registry = PKPushRegistry(queue: coreQueue)
		registry.delegate = self
		registry.desiredPushTypes = [.voIP]
		self.registry = registry
	}
	
	// MARK: - PushKit
	
	func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
		Log.info("\(PushCallManager.TAG) Push token received")
		token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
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
		let data = payload.dictionaryPayload["myphone"] as? [String: Any]
		let id = (data?["id"] as? String) ?? UUID().uuidString
		let number = (data?["number"] as? String) ?? ""
		let givenName = (data?["name"] as? String) ?? ""
		let name = [givenName, number].first { !$0.isEmpty } ?? NSLocalizedString("early_push_unknown_caller", comment: "")
		Log.info("\(PushCallManager.TAG) Incoming call [\(id)] announced by the PBX")
		
		let pending = PendingCall(uuid: UUID(), name: name)
		lock.withLock { pendingCalls[id] = pending }
		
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
	func onIncomingCall(call: Call, callId: String) {
		guard let id = call.remoteParams?.getCustomHeader(headerName: "X-MyPhone-Call"), !id.isEmpty,
			  let pending = lock.withLock({ pendingCalls.removeValue(forKey: id) }) else { return }
		Log.info("\(PushCallManager.TAG) Call [\(id)] received")
		
		let providerDelegate = TelecomManager.shared.providerDelegate
		providerDelegate.uuids.removeValue(forKey: PushCallManager.callIdPrefix + id)
		
		if pending.declined {
			providerDelegate.callInfos.removeValue(forKey: pending.uuid)
			coreQueue.async {
				try? call.decline(reason: .Declined)
			}
			return
		}
		
		providerDelegate.callInfos[pending.uuid] = CallInfo.newIncomingCallInfo(callId: callId)
		providerDelegate.uuids[callId] = pending.uuid
		if let action = pending.answerAction {
			coreQueue.async {
				providerDelegate.provider(providerDelegate.provider, perform: action)
			}
		}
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
			TelecomManager.shared.callInProgress = TelecomManager.shared.callInProgress && CoreContext.shared.mCore.callsNb > 0
			if UIApplication.shared.applicationState == .background {
				CoreContext.shared.onEnterBackground()
			}
		}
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
}
