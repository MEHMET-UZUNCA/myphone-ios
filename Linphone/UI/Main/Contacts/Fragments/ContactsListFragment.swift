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
import linphonesw

struct ContactsListFragment: View {
	
	@ObservedObject var contactsManager = ContactsManager.shared
	
	@EnvironmentObject var contactsListViewModel: ContactsListViewModel
	
	@Binding var showingSheet: Bool
	
	// Company filter is only displayed in contacts tab
	var useCompanyFilter = false
	
    var startCallFunc: (_ addr: Address) -> Void
	
	var body: some View {
		let contacts = useCompanyFilter ? contactsManager.filteredAvatarListModel : contactsManager.avatarListModel
		let showDepartments = useCompanyFilter && contactsManager.selectedCompany?.isEmpty == false
		ForEach(Array(contacts.enumerated()), id: \.element.id) { index, contactAvatarModel in
			ContactRow(
				contactAvatarModel: contactAvatarModel,
				previous: index > 0 ? contacts[index - 1] : nil,
				showDepartments: showDepartments,
				showCallButton: useCompanyFilter,
				showingSheet: $showingSheet,
				startCallFunc: startCallFunc
			)
		}
	}
}

struct ContactRow: View {
	@ObservedObject var contactsManager = ContactsManager.shared
	
	@EnvironmentObject var contactsListViewModel: ContactsListViewModel
	
	@ObservedObject var contactAvatarModel: ContactAvatarModel
	
	let previous: ContactAvatarModel?
	let showDepartments: Bool
	let showCallButton: Bool
	
	@Binding var showingSheet: Bool
	
	var startCallFunc: (_ addr: Address) -> Void
	
	private func firstLetter(_ name: String) -> String {
		name.uppercased().folding(options: .diacriticInsensitive, locale: .current).first.map(String.init) ?? "?"
	}
	
	private var displayedLetter: String {
		let letter = firstLetter(contactAvatarModel.name)
		if showDepartments { return "" }
		if let previous, firstLetter(previous.name) == letter { return "" }
		return letter
	}
	
	/// Calls at once when there is only one number, displays the contact to choose one otherwise
	private func callContact() {
		// Colleagues are called on their extension, their cell phone has its own button
		if !contactAvatarModel.isFromCompanyDirectory
			&& contactAvatarModel.addresses.count + contactAvatarModel.phoneNumbersWithLabel.count != 1 {
			withAnimation {
				SharedMainViewModel.shared.displayedFriend = contactAvatarModel
			}
			return
		}
		let sipAddress = contactAvatarModel.addresses.first
		let phoneNumber = contactAvatarModel.phoneNumbersWithLabel.first?.phoneNumber
		CoreContext.shared.doOnCoreQueue { core in
			let address = sipAddress != nil
				? try? Factory.Instance.createAddress(addr: sipAddress!)
				: core.interpretUrl(url: phoneNumber ?? "", applyInternationalPrefix: LinphoneUtils.applyInternationalPrefix(core: core))
			if let address {
				TelecomManager.shared.doCallOrJoinConf(address: address)
			}
		}
	}
	
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if showDepartments && previous?.department != contactAvatarModel.department {
				Text(contactAvatarModel.department.isEmpty ? String(localized: "company_directory_no_department") : contactAvatarModel.department)
					.default_text_style_orange_600(styleSize: 14)
					.padding(.top, previous == nil ? 0 : 8)
			}
			
			HStack {
				Text(displayedLetter)
					.contact_text_style_500(styleSize: 20)
					.frame(width: 18)
					.padding(.leading, -5)
					.padding(.trailing, 10)
				
				Avatar(contactAvatarModel: contactAvatarModel, avatarSize: 50)
				
				VStack(alignment: .leading, spacing: 2) {
					Text(contactAvatarModel.name)
						.default_text_style(styleSize: 16)
						.lineLimit(1)
						.frame(maxWidth: .infinity, alignment: .leading)
					if !contactAvatarModel.subtitle.isEmpty {
						Text(contactAvatarModel.subtitle)
							.default_text_style_300(styleSize: 12)
							.lineLimit(1)
							.frame(maxWidth: .infinity, alignment: .leading)
					}
				}
				
				if showCallButton {
					Button {
						callContact()
					} label: {
						Image("phone")
							.renderingMode(.template)
							.resizable()
							.foregroundStyle(Color.orangeMain500)
							.frame(width: 24, height: 24)
							.padding(12)
							.contentShape(Rectangle())
					}
					.accessibilityIdentifier("call_contact")
					.accessibilityLabel(Text(String(localized: "contact_call_action") + " " + contactAvatarModel.name))
				}
			}
			.frame(height: 50)
		}
		.buttonStyle(.borderless)
		.listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
		.listRowSeparator(.hidden)
		.background(.white)
		.onTapGesture {
            if SharedMainViewModel.shared.indexView == 0 {
                withAnimation {
                    SharedMainViewModel.shared.displayedFriend = contactAvatarModel
                }
            }
			
			CoreContext.shared.doOnCoreQueue { core in
				if let friend = contactAvatarModel.friend {
					if let friendAddress = friend.address ?? friend.addresses.first {
						startCallFunc(friendAddress)
					} else if !friend.phoneNumbers.isEmpty {
						if let address = core.interpretUrl(url: friend.phoneNumbers.first ?? "", applyInternationalPrefix: LinphoneUtils.applyInternationalPrefix(core: core)) {
							startCallFunc(address)
						}
					}
				}
			}
		}
		.onLongPressGesture(minimumDuration: 0.2) {
            if SharedMainViewModel.shared.indexView == 0 {
                contactsListViewModel.selectedFriend = contactAvatarModel
                showingSheet.toggle()
            }
		}
	}
}

#Preview {
    ContactsListFragment(showingSheet: .constant(false), startCallFunc: {_ in })
}
