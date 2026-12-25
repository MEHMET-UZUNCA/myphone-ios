# MyPhone (iPhone)

FreePBX için kurum içi SIP telefonu / In-house SIP phone for FreePBX.

- Varsayılan santral: `sip.rockshotel.com:1453`
- Merkezi rehber: Android sürümündeki `freepbx/myphone/directory.php` kullanılır.
- Derleme: Xcode 26 ile `LinphoneApp.xcodeproj` açılır. GitHub Actions (`.github/workflows/ios.yml`) simülatörde derler ve sahte bir santralle (`ci/mock_pbx.py`) dener.

Based on [linphone-iphone](https://github.com/BelledonneCommunications/linphone-iphone) 6.2.5,
© Belledonne Communications, modified in 2026. Licensed under the GNU General Public License v3, see `LICENSE.txt`.
