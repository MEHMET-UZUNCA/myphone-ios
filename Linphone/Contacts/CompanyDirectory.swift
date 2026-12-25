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

import CryptoKit
import Foundation
import linphonesw

/// Downloads the company directory from the PBX (see freepbx/module/myphone in MyPhone for Android)
/// and stores it in a dedicated friend list. That list is persisted by the SDK, so the last known directory
/// is available offline.
///
/// Company (Otel, Casino...) is stored in friend's organization & department in friend's job title.
/// Unless told otherwise, everything here runs on the core queue.
final class CompanyDirectory: NSObject {

	static let shared = CompanyDirectory()
	static let friendListName = "Company directory"

	private static let TAG = "[Company Directory]"
	private static let refKeyPrefix = "company-directory-"
	private static let minDelayBetweenSyncs: TimeInterval = 15 * 60

	private struct Entry: Decodable {
		let `extension`: String
		let name: String
		let company: String?
		let department: String?
	}

	private struct Response: Decodable {
		let contacts: [Entry]
	}

	private var lastSync = Date.distantPast

	private(set) lazy var session: URLSession = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.timeoutIntervalForRequest = 10
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
	}()

	static func findByExtension(core: Core, number: String?) -> Friend? {
		guard let number, !number.isEmpty else { return nil }
		return core.getFriendListByName(name: friendListName)?.findFriendByRefKey(refKey: refKeyPrefix + number)
	}

	/// Request to a page of MyPhone module on the PBX. `message` gives what must be signed from the extension & current time.
	static func signedRequest(account: Account, page: String, message: (String, String) -> String) -> URLRequest? {
		guard let domain = account.params?.domain, !domain.isEmpty,
			  let number = account.params?.identityAddress?.username, !number.isEmpty,
			  let password = account.findAuthInfo()?.password, !password.isEmpty,
			  let url = URL(string: "http://\(domain)/myphone/\(page)") else { return nil }
		
		let time = String(Int(Date().timeIntervalSince1970))
		let signature = HMAC<SHA256>.authenticationCode(
			for: Data(message(number, time).utf8),
			using: SymmetricKey(data: Data(password.utf8))
		).map { String(format: "%02x", $0) }.joined()
		
		var request = URLRequest(url: url)
		request.setValue(number, forHTTPHeaderField: "X-MyPhone-Extension")
		request.setValue(time, forHTTPHeaderField: "X-MyPhone-Time")
		request.setValue(signature, forHTTPHeaderField: "X-MyPhone-Signature")
		return request
	}
	
	// MARK: - Account events

	func onAccountRegistered(core: Core, account: Account) {
		guard let defaultAccount = core.defaultAccount, defaultAccount == account else { return }
		if Date().timeIntervalSince(lastSync) > CompanyDirectory.minDelayBetweenSyncs {
			synchronize(core: core)
		}
	}

	func onDefaultAccountChanged(account: Account) {
		lastSync = .distantPast
		if account.state == .Ok, let core = CoreContext.shared.mCore {
			synchronize(core: core)
		}
	}

	func onAccountRemoved(core: Core) {
		guard core.globalState == .On, core.accountList.isEmpty else { return }
		Log.info("\(CompanyDirectory.TAG) Last account was removed, clearing directory")
		lastSync = .distantPast
		if let friendList = core.getFriendListByName(name: CompanyDirectory.friendListName) {
			core.removeFriendList(list: friendList)
		}
		refreshContacts()
	}

	// MARK: - Synchronization

	/// Can be called from any queue, returns whether the directory is up to date.
	func refresh() async -> Bool {
		await withCheckedContinuation { continuation in
			CoreContext.shared.doOnCoreQueue { core in
				self.synchronize(core: core) { continuation.resume(returning: $0) }
			}
		}
	}

	/// `completion` is always called, exactly once.
	private func synchronize(core: Core, completion: @escaping (Bool) -> Void = { _ in }) {
		guard let account = core.defaultAccount,
			  let domain = account.params?.domain,
			  let number = account.params?.identityAddress?.username,
			  let request = CompanyDirectory.signedRequest(account: account, page: "directory.php", message: { "\($0):\($1)" }) else {
			Log.warn("\(CompanyDirectory.TAG) No account with a password available, can't synchronize")
			completion(false)
			return
		}
		
		lastSync = Date()
		Log.info("\(CompanyDirectory.TAG) Synchronizing from [\(domain)]")
		
		session.dataTask(with: request) { data, response, error in
			var entries: [Entry]?
			let status = (response as? HTTPURLResponse)?.statusCode ?? 0
			if let data, error == nil, status == 200 {
				do {
					entries = try JSONDecoder().decode(Response.self, from: data).contacts
				} catch {
					Log.error("\(CompanyDirectory.TAG) Failed to parse directory: \(error)")
				}
			} else {
				Log.error("\(CompanyDirectory.TAG) Failed to download directory, HTTP status is \(status): \(String(describing: error))")
			}

			// If the app went to background in the meantime, this is executed once core is started again
			CoreContext.shared.doOnCoreQueue { core in
				let params = core.defaultAccount?.params
				guard let entries, params?.identityAddress?.username == number, params?.domain == domain else {
					self.lastSync = .distantPast // Try again upon next registration
					completion(false)
					return
				}
				self.store(core: core, entries: entries.filter { $0.extension != number }, domain: domain)
				if let own = entries.first(where: { $0.extension == number }) {
					self.updateOwnName(core: core, name: own.name)
				}
				completion(true)
			}
		}.resume()
	}

	private func store(core: Core, entries: [Entry], domain: String) {
		let friends = entries.compactMap { entry -> Friend? in
			do {
				let address = try Factory.Instance.createAddress(addr: "sip:\(entry.extension)@\(domain)")
				let friend = try core.createFriend()
				try friend.setName(newValue: entry.name)
				friend.refKey = CompanyDirectory.refKeyPrefix + entry.extension
				friend.organization = entry.company ?? ""
				friend.jobTitle = entry.department ?? ""
				friend.addAddress(address: address)
				try friend.setSubscribesenabled(newValue: false)
				try friend.setIncsubscribepolicy(newValue: .SPDeny)
				return friend
			} catch {
				Log.warn("\(CompanyDirectory.TAG) Can't create a contact for extension [\(entry.extension)], skipping it")
				return nil
			}
		}

		if let existing = core.getFriendListByName(name: CompanyDirectory.friendListName) {
			// Keep favourites, they only exist on this device
			let favourites = Set(existing.friends.filter { $0.starred }.compactMap { $0.refKey })
			friends.forEach { $0.starred = favourites.contains($0.refKey ?? "") }
			_ = existing.synchronizeFriendsWith(sourceFriends: friends)
		} else if let friendList = try? core.createFriendList() {
			friendList.databaseStorageEnabled = true
			friendList.type = .Default
			friendList.displayName = CompanyDirectory.friendListName
			core.addFriendList(list: friendList)
			friends.forEach { _ = friendList.addLocalFriend(linphoneFriend: $0) }
		}

		Log.info("\(CompanyDirectory.TAG) Directory contains [\(friends.count)] contacts")
		refreshContacts()
	}

	/// Shows user's own name instead of the extension, unless a name was already set.
	private func updateOwnName(core: Core, name: String) {
		guard !name.isEmpty,
			  let account = core.defaultAccount,
			  let params = account.params?.clone(),
			  let identity = params.identityAddress?.clone(),
			  identity.displayName?.isEmpty != false else { return }
		do {
			try identity.setDisplayname(newValue: name)
			try params.setIdentityaddress(newValue: identity)
			account.params = params
			Log.info("\(CompanyDirectory.TAG) Account's display name has been set from directory")
		} catch {
			Log.error("\(CompanyDirectory.TAG) Failed to set account's display name: \(error)")
		}
	}

	private func refreshContacts() {
		MagicSearchSingleton.shared.magicSearch?.resetSearchCache()
		MagicSearchSingleton.shared.searchForContacts()
	}
}

extension CompanyDirectory: URLSessionTaskDelegate {
	// Signed request must only be sent to the PBX
	func urlSession(
		_ session: URLSession,
		task: URLSessionTask,
		willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest,
		completionHandler: @escaping (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}
