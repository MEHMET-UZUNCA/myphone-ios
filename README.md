# MyPhone (iPhone)

FreePBX için kurum içi SIP telefonu / In-house SIP phone for FreePBX.

- Varsayılan santral: `sip.rockshotel.com:1453`
- Merkezi rehber: Android sürümündeki `freepbx/module/myphone` kullanılır.
- Derleme: Xcode 26 ile `LinphoneApp.xcodeproj` açılır. GitHub Actions (`.github/workflows/ios.yml`) simülatörde derler ve sahte bir santralle (`ci/mock_pbx.py`) dener.

## Kendi iPhone'unuzda deneme (ücretsiz)

Apple Developer hesabı olmadan, Mac'e kabloyla bağlı kendi iPhone'unuza kurulur. Bir kez yapılacaklar:

1. Mac'e App Store'dan **Xcode** (26 veya yenisi) kurun, açın ve istediği *iOS* bileşenini yükleyin.
2. **Xcode → Settings → Accounts → +** ile Apple hesabınızı ekleyin. Şifre yalnızca Xcode'a yazılır.
3. iPhone'u kabloyla bağlayın, **Güven** deyin. *Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu*'nu açın (iPhone Mac'e bağlanınca görünür).
4. Mac'te **Terminal**'i açıp şunu yapıştırın:

        curl -fsSL https://raw.githubusercontent.com/Fiberserver/myphone-ios/main/ci/deneme.sh -o ~/myphone-deneme.sh && bash ~/myphone-deneme.sh

5. İlk açılışta *Güvenilmeyen Geliştirici* yazarsa: *Ayarlar → Genel → VPN ve Aygıt Yönetimi → hesabınız → Güven*.

Denenebilenler: giriş, rehber, resimler, giden arama, ses, bekletme, aktarma ve **uygulama ekrandayken** gelen arama.
Denenemeyen: uygulama kapalıyken veya arka plandayken çalma. Bu, Apple bildirimi ister ve ücretsiz hesaplarda yoktur.
Uygulama 7 gün sonra açılmaz, aynı komutla yeniden kurulur.

## Telefonlara kurma (TestFlight)

Mac gerekmez, uygulamayı GitHub derleyip Apple'a gönderir. Bir kez yapılacaklar:

1. **Apple Developer hesabı** açın (developer.apple.com/programs, yıllık 99 dolar). Şirket adına açmak için D-U-N-S numarası istenir.
2. **Takım kodu:** developer.apple.com → *Account → Membership details → Team ID*
3. **Uygulama kimliği:** *Certificates, Identifiers & Profiles → Identifiers → +*
   - *App Groups*: `group.com.rockshotel.myphone`
   - *App IDs → App*: `com.rockshotel.myphone`, *Push Notifications* ve *App Groups* işaretli (grup olarak yukarıdaki seçilir)
4. **Uygulama kaydı:** appstoreconnect.apple.com → *Apps → + → New App*: iOS, ad, dil, Bundle ID `com.rockshotel.myphone`
5. **Gönderme anahtarı:** App Store Connect → *Users and Access → Integrations → App Store Connect API → +*, yetki *Admin*.
   *Issuer ID* ve *Key ID* not edilir, `.p8` dosyası indirilir (bir kez indirilebilir).
6. **GitHub:** bu depoda *Settings → Secrets and variables → Actions → New repository secret*:

   | Ad | Değer |
   |---|---|
   | `APPLE_TEAM_ID` | Takım kodu |
   | `ASC_ISSUER_ID` | Issuer ID |
   | `ASC_KEY_ID` | Key ID |
   | `ASC_KEY_P8` | `.p8` dosyasının tüm içeriği |

Her yeni sürümde: *Actions → TestFlight → Run workflow*. Yaklaşık yarım saat sonra uygulama App Store Connect'te *TestFlight* sayfasında görünür;
çalışanlar oradan eklenir ve telefonlarına Apple'ın *TestFlight* uygulamasıyla kurar.

Uygulama kapalıyken çalması için santrale konan anahtar (*APNs* anahtarı) bundan farklıdır, Android deposundaki `freepbx/README-TR.md` 10. bölümde anlatılır.

Based on [linphone-iphone](https://github.com/BelledonneCommunications/linphone-iphone) 6.2.5,
© Belledonne Communications, modified in 2026. Licensed under the GNU General Public License v3, see `LICENSE.txt`.
