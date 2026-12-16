#!/usr/bin/env bash
# =====================================================================================
#  Installation du serveur « Statut de porte » sur un PC portable (Ubuntu Server 24.04)
#  Le portable crée son propre Wi-Fi privé, SANS internet, et sert l'application aux iPad.
#
#  Usage (portable branché en Ethernet, avec internet, au dépôt) :
#    curl -fsSL https://autinfabian-maker.github.io/statut-porte/install.sh | sudo bash -s -- Statut-Direction
#  Le dernier mot est le nom du Wi-Fi à créer (lettres, chiffres, - et _).
#  Relancer la même commande plus tard met l'application à jour sans rien perdre.
# =====================================================================================
set -euo pipefail

SSID="${1:-Statut-Porte}"
SRC="${STATUT_SRC:-https://autinfabian-maker.github.io/statut-porte}"
APP=/opt/statut-porte
DATA=/var/lib/statut-porte
CONF=/etc/statut-porte

say(){ printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn(){ printf '\033[1;33mATTENTION : %s\033[0m\n' "$*"; }
die(){ printf '\n\033[1;31mERREUR : %s\033[0m\n' "$*"; exit 1; }
rnd(){ python3 -c "import secrets;a='ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';print(''.join(secrets.choice(a) for _ in range($1)),end='')"; }

[ "$(id -u)" -eq 0 ] || die "lance ce script avec sudo"
[[ "$SSID" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || die "nom de Wi-Fi invalide : « $SSID » (lettres, chiffres, - et _ seulement)"

say "1/7 Installation des logiciels (internet nécessaire)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q network-manager wpasupplicant dnsmasq-base iw nftables python3 curl

say "2/7 Téléchargement de l'application depuis GitHub"
mkdir -p "$APP" "$DATA" "$CONF"
curl -fsSL "$SRC/server.py?t=$(date +%s)"  -o "$APP/server.py.new"
curl -fsSL "$SRC/index.html?t=$(date +%s)" -o "$APP/index.html.new"
grep -q "const VERSION" "$APP/index.html.new" || die "index.html téléchargé invalide"
python3 -m py_compile "$APP/server.py.new"   || die "server.py téléchargé invalide"
mv -f "$APP/server.py.new" "$APP/server.py"
mv -f "$APP/index.html.new" "$APP/index.html"
VERSION=$(grep -o "const VERSION = '[^']*'" "$APP/index.html" | cut -d"'" -f2)
echo "Version de l'application : $VERSION"
if [ ! -s "$DATA/data.json" ]; then
  # Première installation : on reprend les statuts et bibliothèques déjà enregistrés dans Firebase.
  TOPIC=$(grep -o "const TOPIC = '[^']*'" "$APP/index.html" | cut -d"'" -f2)
  if curl -fsSL "https://statut-porte-default-rtdb.europe-west1.firebasedatabase.app/$TOPIC.json" -o /tmp/statut-fb.json \
     && python3 -c "import json,sys;d=json.load(open('/tmp/statut-fb.json'));json.dump({sys.argv[1]:d} if d else {},open(sys.argv[2],'w'),ensure_ascii=False)" "$TOPIC" "$DATA/data.json"; then
    echo "Statuts et bibliothèques repris depuis Firebase."
  else
    warn "reprise depuis Firebase impossible : on démarre avec des bureaux vides."
  fi
  rm -f /tmp/statut-fb.json
fi

say "3/7 Compte de service et mots de passe"
id statut >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin statut
[ -s "$CONF/admin.pass" ] || rnd 10 > "$CONF/admin.pass"
[ -s "$CONF/wifi.pass" ]  || rnd 12 > "$CONF/wifi.pass"
chown root:statut "$CONF/admin.pass"; chmod 640 "$CONF/admin.pass"
chown root:root "$CONF/wifi.pass";    chmod 600 "$CONF/wifi.pass"
chown -R statut:statut "$APP" "$DATA"

say "4/7 Service web (démarre tout seul à chaque allumage)"
cat > /etc/systemd/system/statut-porte.service <<EOF
[Unit]
Description=Statut de porte (serveur local)
After=network.target

[Service]
User=statut
ExecStart=/usr/bin/python3 $APP/server.py --port 80 --root $APP --data $DATA/data.json --admin-pass-file $CONF/admin.pass
AmbientCapabilities=CAP_NET_BIND_SERVICE
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable statut-porte >/dev/null
systemctl restart statut-porte

say "5/7 Portable toujours allumé, même écran fermé"
mkdir -p /etc/systemd/logind.conf.d
printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
  > /etc/systemd/logind.conf.d/statut-porte.conf
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1

say "6/7 Wi-Fi privé « $SSID » (sans internet)"
# Aucun accès internet ne passe par le portable : on bloque tout transfert entre réseaux.
cat > /etc/nftables.conf <<'EOF'
#!/usr/sbin/nft -f
flush ruleset
table inet statut_porte {
  chain forward { type filter hook forward priority 0; policy drop; }
}
EOF
systemctl enable nftables >/dev/null
systemctl restart nftables
echo 'options cfg80211 ieee80211_regdom=FR' > /etc/modprobe.d/statut-porte-regdom.conf
iw reg set FR 2>/dev/null || true
if grep -rqs "wifis:" /etc/netplan/*.yaml 2>/dev/null; then
  warn "une connexion Wi-Fi a été configurée pendant l'installation d'Ubuntu ; elle risque de gêner le réseau privé."
fi
cat > /etc/netplan/99-statut-porte.yaml <<'EOF'
network:
  version: 2
  renderer: NetworkManager
EOF
chmod 600 /etc/netplan/99-statut-porte.yaml
systemctl enable --now NetworkManager >/dev/null
netplan apply 2>/dev/null || true
sleep 4
IF=$(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2=="wifi"{print $1; exit}')
[ -n "$IF" ] || die "aucune carte Wi-Fi détectée sur ce portable"
MODES=$(iw list 2>/dev/null | grep -A 12 'Supported interface modes' || true)
if ! grep -q '\* AP$' <<<"$MODES"; then
  warn "la carte Wi-Fi ne semble pas savoir créer de réseau (mode AP absent)"
fi
nmcli connection delete statut-ap >/dev/null 2>&1 || true
nmcli connection add type wifi ifname "$IF" con-name statut-ap autoconnect yes ssid "$SSID" \
  802-11-wireless.mode ap 802-11-wireless.band bg 802-11-wireless.channel 6 \
  ipv4.method shared ipv4.addresses 10.42.0.1/24 ipv6.method disabled \
  wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$(cat "$CONF/wifi.pass")" \
  wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp >/dev/null
nmcli connection modify statut-ap connection.autoconnect-priority 100
nmcli connection up statut-ap >/dev/null || die "impossible de démarrer le Wi-Fi « $SSID »"

say "7/7 Vérification"
sleep 2
curl -fsS http://127.0.0.1/sante >/dev/null || die "le serveur ne répond pas (voir : journalctl -u statut-porte)"
INFOS=/root/statut-porte-infos.txt
cat > "$INFOS" <<EOF
STATUT DE PORTE — informations de ce portable ($(date '+%d/%m/%Y %H:%M'))

Wi-Fi à configurer sur les iPad (profil Wi-Fi Jamf) :
  Nom (SSID)    : $SSID
  Sécurité      : WPA2 Personnel
  Mot de passe  : $(cat "$CONF/wifi.pass")

Adresses des Web Clips :
  Bureau SNE     porte : http://10.42.0.1/#porte              télécommande : http://10.42.0.1/#bureau
  M. Trastour    porte : http://10.42.0.1/#porte-direction    télécommande : http://10.42.0.1/#bureau-direction
  M. Rue         porte : http://10.42.0.1/#porte-adjoint      télécommande : http://10.42.0.1/#bureau-adjoint

Mettre à jour l'application (depuis un appareil connecté à ce Wi-Fi) :
  Adresse       : http://10.42.0.1/admin
  Mot de passe  : $(cat "$CONF/admin.pass")

Version installée : $VERSION
EOF
chmod 600 "$INFOS"
say "Installation terminée"
cat "$INFOS"
printf '\n\033[1;32mNote ces informations (elles sont aussi dans %s), puis redémarre : sudo reboot\033[0m\n' "$INFOS"
