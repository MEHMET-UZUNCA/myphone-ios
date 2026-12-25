/*
 * Copyright (c) 2010-2023 Belledonne Communications SARL.
 *
 * This file is part of linphone-iphone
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

import SwiftUI
import Combine

struct LoginFragment: View {
	
	@ObservedObject private var coreContext = CoreContext.shared
	
	@StateObject private var accountLoginViewModel = AccountLoginViewModel()
	@StateObject private var keyboard = KeyboardResponder()
	
	@State private var isSecured: Bool = true
	
	@FocusState var isNameFocused: Bool
	@FocusState var isPasswordFocused: Bool
	
	@State private var advancedSettingsIsOpen = false
	
	@State var isShowHelpFragment = false
	
	var isShowBack = false
	
	var onBackPressed: (() -> Void)?

	var body: some View {
		NavigationView {
			ZStack {
				GeometryReader { geometry in
					if #available(iOS 16.4, *) {
						ScrollView(.vertical) {
							innerScrollView(geometry: geometry)
						}
						.scrollBounceBehavior(.basedOnSize)
					} else {
						ScrollView(.vertical) {
							innerScrollView(geometry: geometry)
						}
					}
				}
				
				if isShowHelpFragment {
					HelpFragment(
						isShowHelpFragment: $isShowHelpFragment
					)
					.transition(.move(edge: .trailing))
					.zIndex(3)
				}
				
				if coreContext.loggingInProgress {
					PopupLoadingView()
						.background(.black.opacity(0.65))
				}
			}
			.navigationTitle("")
			.navigationBarHidden(true)
			.edgesIgnoringSafeArea(.bottom)
			.edgesIgnoringSafeArea(.horizontal)
		}
		.navigationViewStyle(StackNavigationViewStyle())
	}
	
	func innerScrollView(geometry: GeometryProxy) -> some View {
		VStack {
			ZStack {
				HStack {
					if isShowBack {
						Image("caret-left")
							.renderingMode(.template)
							.resizable()
							.foregroundStyle(Color.grayMain2c500)
							.frame(width: 25, height: 25)
							.padding(.all, 10)
							.onTapGesture {
								withAnimation {
									onBackPressed?()
								}
							}
					} else {
						Color.clear
							.frame(width: 25, height: 25)
							.padding(.all, 10)
					}

					Spacer()
					
					Button {
						withAnimation {
							isShowHelpFragment = true
						}
					} label: {
						HStack {
							Image("question")
								.renderingMode(.template)
								.resizable()
								.foregroundStyle(Color.grayMain2c500)
								.frame(width: 20, height: 20)
							
							Text("help_title")
								.foregroundStyle(Color.grayMain2c500)
								.default_text_style_orange_600(styleSize: 15)
								.frame(height: 35)
						}
						.padding(.horizontal, 20)
					}
				}

				Text("assistant_account_login")
					.default_text_style_800(styleSize: 20)
			}
			.frame(width: geometry.size.width)
			.padding(.top, 10)
			
			Image("linphone")
				.resizable()
				.scaledToFit()
				.frame(height: 120)
				.accessibilityHidden(true)
			
			VStack(alignment: .leading) {
				Text(String(localized: "username")+"*")
					.default_text_style_700(styleSize: 15)
					.padding(.bottom, -5)
				
				TextField("username", text: $accountLoginViewModel.username)
					.default_text_style(styleSize: 15)
					.disableAutocorrection(true)
					.autocapitalization(.none)
					.frame(height: 25)
					.padding(.horizontal, 20)
					.padding(.vertical, 15)
					.cornerRadius(60)
					.overlay(
						RoundedRectangle(cornerRadius: 60)
							.inset(by: 0.5)
							.stroke(isNameFocused ? Color.orangeMain500 : Color.gray200, lineWidth: 1)
					)
					.padding(.bottom)
					.focused($isNameFocused)
					.accessibilityIdentifier("login_username")
				
				Text(String(localized: "password")+"*")
					.default_text_style_700(styleSize: 15)
					.padding(.bottom, -5)
				
				ZStack(alignment: .trailing) {
					Group {
						if isSecured {
							SecureField("password", text: $accountLoginViewModel.passwd)
								.default_text_style(styleSize: 15)
								.frame(height: 25)
								.focused($isPasswordFocused)
								.accessibilityIdentifier("login_password")
						} else {
							TextField("password", text: $accountLoginViewModel.passwd)
								.default_text_style(styleSize: 15)
								.disableAutocorrection(true)
								.autocapitalization(.none)
								.frame(height: 25)
								.focused($isPasswordFocused)
								.accessibilityIdentifier("login_password")
						}
					}
					
					Button(action: {
						isSecured.toggle()
					}, label: {
						Image(self.isSecured ? "eye-slash" : "eye")
							.renderingMode(.template)
							.resizable()
							.foregroundStyle(Color.grayMain2c500)
							.frame(width: 20, height: 20)
					})
				}
				.padding(.horizontal, 20)
				.padding(.vertical, 15)
				.cornerRadius(60)
				.overlay(
					RoundedRectangle(cornerRadius: 60)
						.inset(by: 0.5)
						.stroke(isPasswordFocused ? Color.orangeMain500 : Color.gray200, lineWidth: 1)
				)
				.padding(.bottom)
				
				Button(action: {
					hideKeyboard()
					coreContext.loggingInProgress = true
					self.accountLoginViewModel.login()
				}, label: {
					Text("assistant_account_login")
						.default_text_style_white_600(styleSize: 20)
						.frame(height: 35)
						.frame(maxWidth: .infinity)
				})
				.padding(.horizontal, 20)
				.padding(.vertical, 10)
				.background(!canLogin ? Color.orangeMain100 : Color.orangeMain500)
				.cornerRadius(60)
				.disabled(!canLogin)
				.accessibilityIdentifier("login_button")
				.padding(.bottom)
				
				HStack {
					Text("settings_advanced_title")
						.default_text_style_800(styleSize: 16)
					Spacer()
					Image(advancedSettingsIsOpen ? "caret-up" : "caret-down")
						.renderingMode(.template)
						.resizable()
						.foregroundStyle(Color.grayMain2c600)
						.frame(width: 25, height: 25)
				}
				.padding(.vertical, 10)
				.contentShape(Rectangle())
				.onTapGesture {
					withAnimation {
						advancedSettingsIsOpen.toggle()
					}
				}
				.accessibilityElement(children: .combine)
				.accessibilityAddTraits(.isButton)
				.accessibilityIdentifier("login_advanced_settings")
				
				if advancedSettingsIsOpen {
					advancedField("pbx_address", text: $accountLoginViewModel.domain, identifier: "login_server")
						.keyboardType(.URL)
					advancedField("sip_address_display_name", text: $accountLoginViewModel.displayName, identifier: "login_display_name")
					
					Text("assistant_sip_account_transport_protocol")
						.default_text_style_700(styleSize: 15)
						.padding(.bottom, -5)
					Picker("assistant_sip_account_transport_protocol", selection: $accountLoginViewModel.transportType) {
						ForEach(["UDP", "TCP", "TLS"], id: \.self) { Text($0) }
					}
					.pickerStyle(.segmented)
					.padding(.bottom)
					
					advancedField("authentication_id", text: $accountLoginViewModel.authId, identifier: "login_auth_id")
					advancedField("account_settings_outbound_proxy_title", text: $accountLoginViewModel.outboundProxy, identifier: "login_outbound_proxy")
				}
			}
			.frame(maxWidth: SharedMainViewModel.shared.maxWidth)
			.padding(.horizontal, 20)
			
			Spacer()
			
			Image("mountain2")
				.resizable()
				.scaledToFill()
				.frame(width: geometry.size.width, height: 60)
				.clipped()
		}
		.frame(minHeight: geometry.size.height)
		.padding(.bottom, keyboard.currentHeight)
	}
	
	private var canLogin: Bool {
		!accountLoginViewModel.username.isEmpty && !accountLoginViewModel.passwd.isEmpty && !accountLoginViewModel.domain.isEmpty
	}
	
	private func hideKeyboard() {
		isNameFocused = false
		isPasswordFocused = false
	}
	
	private func advancedField(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
		VStack(alignment: .leading) {
			Text(title)
				.default_text_style_700(styleSize: 15)
				.padding(.bottom, -5)
			TextField(title, text: text)
				.default_text_style(styleSize: 15)
				.disableAutocorrection(true)
				.autocapitalization(.none)
				.frame(height: 25)
				.padding(.horizontal, 20)
				.padding(.vertical, 15)
				.overlay(
					RoundedRectangle(cornerRadius: 60)
						.inset(by: 0.5)
						.stroke(Color.gray200, lineWidth: 1)
				)
				.accessibilityIdentifier(identifier)
		}
		.padding(.bottom)
	}
}

#Preview {
	LoginFragment()
}
