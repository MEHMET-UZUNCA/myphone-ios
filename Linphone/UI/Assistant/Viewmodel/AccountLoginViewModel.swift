/*
 * Copyright (c) 2010-2023 Belledonne Communications SARL.
 *
 * This file is part of Linphone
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

import linphonesw
import SwiftUI

class AccountLoginViewModel: ObservableObject {
	
	static let defaultDomain = "sip.rockshotel.com"
	static let defaultPort = 1453
	static let defaultServer = "\(defaultDomain):\(defaultPort)"
	static let defaultTransport = "UDP"
	
	private var coreContext = CoreContext.shared
	
	@Published var username: String = ""
	@Published var passwd: String = ""
	@Published var domain: String = AccountLoginViewModel.defaultServer
	@Published var displayName: String = ""
	@Published var transportType: String = AccountLoginViewModel.defaultTransport
	@Published var authId: String = ""
	@Published var sipProxyUrl: String = ""
	@Published var outboundProxy: String = ""
	
	private var mCoreDelegate: CoreDelegate!
	
	// Login screen is created again if the login fails, everything but the password is kept
	private static var currentAttempt: (username: String, domain: String, transportType: String)?
	
	init() {
		if let attempt = AccountLoginViewModel.currentAttempt {
			username = attempt.username
			domain = attempt.domain
			transportType = attempt.transportType
		}
	}
	
	func login() {
		AccountLoginViewModel.currentAttempt = (username, domain, transportType)
		coreContext.doOnCoreQueue { core in
			guard self.coreContext.networkStatusIsConnected else {
				DispatchQueue.main.async {
					self.coreContext.loggingInProgress = false
					ToastViewModel.shared.show("Unavailable_network")
				}
				return
			}
			do {
				// Parse synchronously: the username can be entered as a full SIP address
				// (username@domain) and the parsed values are used right below
				func cleaned(_ value: String) -> String {
					let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
					for scheme in ["sips:", "sip:"] where trimmed.lowercased().hasPrefix(scheme) {
						return String(trimmed.dropFirst(scheme.count))
					}
					return trimmed
				}
				let username = cleaned(self.username).split(separator: "@").first.map(String.init) ?? ""
				let password = self.passwd.trimmingCharacters(in: .whitespacesAndNewlines)
				let domain = cleaned(self.domain)

				if let defaultValues = Bundle.main.path(forResource: "assistant_third_party_default_values", ofType: nil) {
					core.loadConfigFromXml(xmlUri: defaultValues)
				}
				
				// Get the transport protocol to use.
				// TLS is strongly recommended
				// Only use UDP if you don't have the choice
				var transport: TransportType
				if self.transportType == "TLS" {
					transport = TransportType.Tls
				} else if self.transportType == "TCP" {
					transport = TransportType.Tcp
				} else { transport = TransportType.Udp }
				
				// To configure a SIP account, we need an Account object and an AuthInfo object
				// The first one is how to connect to the proxy server, the second one stores the credentials
				
				// Account object replaces deprecated ProxyConfig object
				// Account object is configured through an AccountParams object that we can obtain from the Core
				
				let accountParams = try core.createAccountParams()

				// A SIP account is identified by an identity address that we can construct from the username and domain
				// The identity and auth info only use the host of the entered domain, the port (if any) is kept for the server address
				let domainAddress = try Factory.Instance.createAddress(addr: String("sip:user@" + domain))
				let host = domainAddress.domain ?? domain
				if domainAddress.port <= 0 && host == AccountLoginViewModel.defaultDomain {
					try domainAddress.setPort(newValue: AccountLoginViewModel.defaultPort)
				}
				let identity = try Factory.Instance.createAddress(addr: String("sip:" + username + "@" + host))
				let displayName = self.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
				if !displayName.isEmpty {
					try identity.setDisplayname(newValue: displayName)
				}
				try accountParams.setIdentityaddress(newValue: identity)

				// The auth info can be created from the Factory as it's only a data class
				// userID is set to null as it's the same as the username in our case
				// ha1 is set to null as we are using the clear text password. Upon first register, the hash will be computed automatically.
				// The realm will be determined automatically from the first register, as well as the algorithm
				let authInfo = try Factory.Instance.createAuthInfo(
					username: username,
					userid: self.authId,
					passwd: password,
					ha1: "",
					realm: "",
					domain: host
				)

				if let existingAccount = core.accountList.first(where: { $0.params?.identityAddress?.weakEqual(address2: identity) == true }) {
					Log.warn("Account with identity address [" + (existingAccount.params?.identityAddress?.asStringUriOnly() ?? "") + "] already exists, do not add it again")
					DispatchQueue.main.async {
						self.coreContext.loggingInProgress = false
					}
					return
				}
				
				// We also need to configure where the proxy server is located
				var serverAddress: Address
				if (!self.sipProxyUrl.isEmpty) {
					let server = self.sipProxyUrl.starts(with: "sip:") ? self.sipProxyUrl : String("sip:" + self.sipProxyUrl)
					serverAddress = try Factory.Instance.createAddress(addr: server)
				} else if (!self.outboundProxy.isEmpty) {
					// Same behaviour as Android: when no SIP proxy is set, the outbound
					// proxy is used as server address so the REGISTER goes through it
					let server = self.outboundProxy.starts(with: "sip:") ? self.outboundProxy : String("sip:" + self.outboundProxy)
					serverAddress = try Factory.Instance.createAddress(addr: server)
				} else {
					serverAddress = domainAddress
				}
				
				// We use the Address object to easily set the transport protocol
				try serverAddress.setTransport(newValue: transport)
				try accountParams.setServeraddress(newValue: serverAddress)
				
				var routeAddress: Address
				if (!self.outboundProxy.isEmpty) {
					let server = self.outboundProxy.starts(with: "sip:") ? self.outboundProxy : String("sip:" + self.outboundProxy)
					routeAddress = try Factory.Instance.createAddress(addr: server)
					try routeAddress.setTransport(newValue: transport)
					try accountParams.setRoutesaddresses(newValue: [routeAddress])
				} else {
					try accountParams.setRoutesaddresses(newValue: [])
					// Always go through the PBX, even when calling back an address containing its IP and not the SIP port
					accountParams.outboundProxyEnabled = true
				}
				
				// Otherwise a prefix would be added to PBX extensions
				accountParams.useInternationalPrefixForCallsAndChats = false
				
				// FreePBX "My Voicemail" feature code
				accountParams.voicemailAddress = try? Factory.Instance.createAddress(addr: "sip:*97@" + host)
				
				// And we ensure the account will start the registration process
				accountParams.registerEnabled = true
				
				// See PushCallManager
				accountParams.pushNotificationAllowed = false
				accountParams.remotePushNotificationAllowed = false
#if DEBUG
				let pushEnvironment = ".dev"
#else
				let pushEnvironment = ""
#endif
				accountParams.pushNotificationConfig?.provider = "apns" + pushEnvironment
				
				self.mCoreDelegate = CoreDelegateStub(onAccountRegistrationStateChanged: { (core: Core, account: Account, state: RegistrationState, message: String) in
					guard account.params?.identityAddress?.weakEqual(address2: identity) == true else { return }

					
					Log.info("New registration state is \(state) for user id " +
							 "\( String(describing: account.params?.identityAddress?.asString())) = \(message)\n")
					
					switch state {
						case .Ok:
							DispatchQueue.main.async {
								AccountLoginViewModel.currentAttempt = nil
							}
							core.removeDelegate(delegate: self.mCoreDelegate)
					case .Failed:  // If registration failed, remove account from core
						if let authInfo = account.findAuthInfo() {
							core.removeAuthInfo(info: authInfo)
						}
						
						Log.warn("Registration failed for account \(account.displayName()), deleting it from core")
							core.removeAccountWithData(account: account)

						if self.coreContext.networkStatusIsConnected {
							DispatchQueue.main.async {
								// If network is disconnected, a toast message with key "Unavailable_network" should already be displayed
								ToastViewModel.shared.show("Registration_failed")
							}
						}
						core.removeDelegate(delegate: self.mCoreDelegate)
					default:
						break
					}
				})
				
				self.coreContext.mCore.addDelegate(delegate: self.mCoreDelegate)
				
				// Now that our AccountParams is configured, we can create the Account object
				let account = try core.createAccount(params: accountParams)
				
				// Now let's add our objects to the Core
				core.addAuthInfo(info: authInfo)
				try core.addAccount(account: account)
				
				// Also set the newly added account as default
				core.defaultAccount = account
				
				DispatchQueue.main.async {
					self.domain = AccountLoginViewModel.defaultServer
					self.transportType = AccountLoginViewModel.defaultTransport
					self.authId = ""
					self.outboundProxy = ""
				}
				
			} catch {
				Log.error("[AccountLoginViewModel] Failed to create account: \(error)")
				DispatchQueue.main.async {
					self.coreContext.loggingInProgress = false
					ToastViewModel.shared.show("Registration_failed")
				}
			}
		}
	}
	
	func unregister() {
		coreContext.doOnCoreQueue { core in
			// Here we will disable the registration of our Account
			if let account = core.defaultAccount {
				
				let params = account.params
				// Returned params object is const, so to make changes we first need to clone it
				let clonedParams = params?.clone()
				
				// Now let's make our changes
				clonedParams?.registerEnabled = false
				
				// And apply them
				account.params = clonedParams
			}
		}
	}
	
	func delete() {
		coreContext.doOnCoreQueue { core in
			// To completely remove an Account
			if let account = core.defaultAccount {
				core.removeAccountWithData(account: account)
				
				// To remove all accounts use
				core.clearAccounts()
				
				// Same for auth info
				core.clearAllAuthInfo()
			}
		}
	}
}
