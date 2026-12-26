#!/bin/bash
# Kendi iPhone'unuza deneme kurulumu, ücretsiz Apple hesabıyla (Mac + Xcode 26 gerekir). Ayrıntılar: README.md
#   curl -fsSL https://raw.githubusercontent.com/Fiberserver/myphone-ios/main/ci/deneme.sh -o ~/myphone-deneme.sh && bash ~/myphone-deneme.sh
#
# Installs a trial version on user's own iPhone with a free Apple account. Such accounts aren't allowed to receive pushes: the app
# only rings while it is displayed, and must be installed again after 7 days. It has its own identifier, so that the real one
# (com.rockshotel.myphone) stays available for the company's account.
set -u
SOURCE=https://github.com/Fiberserver/myphone-ios
DIR=${MYPHONE_DIR:-$HOME/MyPhone-deneme}
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
stop() { printf '\n\033[1;31mDURDU:\033[0m %s\n' "$*"; exit 1; }

# Everything which depends on the account, in the sources of $1
prepare() { # folder, team
  local id; id=com.rockshotel.myphone.deneme.$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  sed -i '' "s/com\.rockshotel\.myphone/$id/g" "$1/LinphoneApp.xcodeproj/project.pbxproj" "$1/Linphone/Info.plist" "$1/Shared.xcconfig" "$1/Linphone/Linphone.entitlements" || return 1
  /usr/libexec/PlistBuddy -c 'Delete :aps-environment' -c 'Delete :com.apple.developer.aps-environment' "$1/Linphone/Linphone.entitlements" || return 1
}

# Teams of the accounts which were added to Xcode: "identifier<tab>name"
teams() {
  defaults export com.apple.dt.Xcode - 2>/dev/null | python3 -c '
import plistlib, sys
found = {}
def search(value):
    if isinstance(value, dict):
        if value.get("teamID"):
            found[value["teamID"]] = value.get("teamName", "")
        for v in value.values(): search(v)
    elif isinstance(value, list):
        for v in value: search(v)
try:
    data = plistlib.loads(sys.stdin.buffer.read())
    for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"): search(data.get(key))
except Exception: pass
for team, name in found.items(): print(team, name, sep="\t")'
}

# iPhones & iPads known by this Mac: "identifier<tab>UDID<tab>name<tab>developer mode"
phones() {
  local file; file=$(mktemp)
  xcrun devicectl list devices --json-output "$file" > /dev/null 2>&1
  python3 -c '
import json, sys
try: devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception: devices = []
for d in devices:
    hardware, state, properties = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hardware.get("platform") in ("iOS", "iPadOS") and hardware.get("reality", "physical") == "physical" and state.get("tunnelState") != "unavailable":
        print(d["identifier"], hardware.get("udid", ""), properties.get("name", "?"), properties.get("developerModeStatus", "?"), sep="\t")' "$file"
  rm -f "$file"
}

choose() { # question, lines -> chosen line
  if [ "$(printf '%s\n' "$2" | wc -l)" -eq 1 ]; then printf '%s\n' "$2"; return; fi
  printf '%s\n' "$2" | cut -f2- | nl >&2
  local n; read -r -p "$1 (numara): " n < /dev/tty
  printf '%s\n' "$2" | sed -n "${n:-1}p"
}

# Only defines the functions, for the automated test
[ "${1:-}" = functions ] && return 0

[ "$(uname)" = Darwin ] || stop "Bu komut Mac'te çalıştırılmalı."
say "1/5  Xcode denetleniyor"
VERSION=$(xcodebuild -version 2>/dev/null | sed -n 's/^Xcode \([0-9]*\).*/\1/p')
if [ -z "$VERSION" ] && [ -d /Applications/Xcode.app ]; then
  stop "Xcode kurulu ama seçili değil. Şunu çalıştırıp yeniden deneyin:  sudo xcode-select -s /Applications/Xcode.app"
fi
[ -n "$VERSION" ] || stop "Xcode yok. App Store'dan Xcode'u kurun, bir kez açıp istediği ek bileşenleri (iOS) yükleyin, sonra yeniden deneyin."
[ "$VERSION" -ge 26 ] || stop "Xcode $VERSION eski, 26 veya yenisi gerekiyor. App Store'dan güncelleyin."
echo "Xcode $VERSION tamam"

say "2/5  Apple hesabı aranıyor"
TEAMS=$(teams)
[ -n "$TEAMS" ] || { open -a Xcode; stop "Xcode'da Apple hesabı yok. Xcode → Settings → Accounts → + ile Apple hesabınızı ekleyin, sonra yeniden deneyin. (Şifreyi yalnızca Xcode'a yazın.)"; }
TEAM=$(choose "Hangi hesap kullanılsın?" "$TEAMS"); echo "Hesap: $(printf '%s' "$TEAM" | cut -f2)"; TEAM=$(printf '%s' "$TEAM" | cut -f1)

say "3/5  iPhone aranıyor"
PHONES=$(phones)
[ -n "$PHONES" ] || stop "iPhone bulunamadı. Kabloyla bağlayın, kilidini açın, 'Bu bilgisayara güvenilsin mi?' sorusuna Güven deyin, sonra yeniden deneyin."
PHONE=$(choose "Hangi telefona kurulsun?" "$PHONES"); DEVICE=$(printf '%s' "$PHONE" | cut -f1); UDID=$(printf '%s' "$PHONE" | cut -f2)
echo "Telefon: $(printf '%s' "$PHONE" | cut -f3)"
[ "$(printf '%s' "$PHONE" | cut -f4)" != disabled ] || stop "iPhone'da Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu'nu açın (telefon yeniden başlar), sonra yeniden deneyin."

say "4/5  Uygulama indiriliyor ve derleniyor (ilk seferde 10-30 dakika sürebilir)"
if [ -d "$DIR/.git" ]; then
  [ "$(git -C "$DIR" remote get-url origin)" = "$SOURCE" ] || stop "$DIR klasörü başka bir projeye ait."
  git -C "$DIR" fetch -q --depth 1 origin main && git -C "$DIR" reset -q --hard FETCH_HEAD || stop "Güncelleme indirilemedi, interneti denetleyin."
else
  [ ! -e "$DIR" ] || stop "$DIR zaten var ve bu kurucuya ait değil. Adını değiştirip yeniden deneyin."
  git clone -q --depth 1 -b main "$SOURCE" "$DIR" || stop "Uygulama indirilemedi, interneti denetleyin."
fi
prepare "$DIR" "$TEAM" || stop "Proje hazırlanamadı."
echo "Mac 'codesign' için şifre sorarsa Mac'inizin şifresini yazıp Her Zaman İzin Ver'e basın."
cd "$DIR" || exit 1
xcodebuild build -project LinphoneApp.xcodeproj -scheme Linphone -configuration Release -destination "id=$UDID" -derivedDataPath build/deneme \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM" > "$DIR/deneme.log" 2>&1 \
  || { grep -E 'error:' "$DIR/deneme.log" | sort -u | head -15; stop "Derlenemedi. Yukarıdaki satırları gönderin. Tüm kayıt: $DIR/deneme.log"; }

say "5/5  Telefona kuruluyor"
xcrun devicectl device install app --device "$DEVICE" build/deneme/Build/Products/Release-iphoneos/LinphoneApp.app > "$DIR/kurulum.log" 2>&1 \
  || { tail -15 "$DIR/kurulum.log"; stop "Kurulamadı. Telefonun kilidi açık mı? Yukarıdaki satırları gönderin."; }
say "KURULDU"
echo "İlk açılışta 'Güvenilmeyen Geliştirici' yazarsa: Ayarlar → Genel → VPN ve Aygıt Yönetimi → hesabınız → Güven."
echo "Yalnızca uygulama ekrandayken çalar. 7 gün sonra açılmazsa bu komutu yeniden çalıştırın."
