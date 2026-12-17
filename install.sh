#!/usr/bin/env bash
# =====================================================================================
#  Installation du serveur « Statut de porte » sur un PC portable (Ubuntu Server)
#  Le portable crée son propre Wi-Fi privé, SANS internet, et sert l'application aux iPad.
#
#  Une seule commande (portable branché en Ethernet, avec internet) :
#    curl -fsSL https://autinfabian-maker.github.io/statut-porte/install.sh | sudo bash
#  Le script pose ensuite ses questions (nom et mot de passe du Wi-Fi, adresse IP fixe).
#  Relancer la même commande plus tard met l'application à jour sans rien perdre.
# =====================================================================================
set -euo pipefail

SRC="${STATUT_SRC:-https://autinfabian-maker.github.io/statut-porte}"
APP=/opt/statut-porte
DATA=/var/lib/statut-porte
CONF=/etc/statut-porte
DRYRUN="${STATUT_DRYRUN:-}"

say(){ printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn(){ printf '\033[1;33mATTENTION : %s\033[0m\n' "$*"; }
die(){ printf '\n\033[1;31mERREUR : %s\033[0m\n' "$*"; exit 1; }
rnd(){ python3 -c "import secrets;a='ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';print(''.join(secrets.choice(a) for _ in range($1)),end='')"; }

# Les questions se lisent au clavier, même quand le script arrive par « curl | bash ».
TTY=/dev/tty
ask(){ # ask "Question" "valeur par défaut" -> REPLY
  local q="$1" def="${2:-}" a
  if [ -n "$def" ]; then printf '\033[1m%s\033[0m [%s] : ' "$q" "$def" >"$TTY"; else printf '\033[1m%s\033[0m : ' "$q" >"$TTY"; fi
  IFS= read -r a <"$TTY" || a=""
  REPLY="${a:-$def}"
}

[ "$(id -u)" -eq 0 ] || [ -n "$DRYRUN" ] || die "lance la commande avec sudo :  curl -fsSL $SRC/install.sh | sudo bash"

# Les messages « ACPI BIOS Error » des Dell ne s'affichent plus à l'écran (sans gravité).
[ -n "$DRYRUN" ] || dmesg -n 1 2>/dev/null || true

# ---------------------------------------------------------------- questions
printf '\n\033[1;36m=== Installation « Statut de porte » ===\033[0m\n' >"$TTY"
KEEP=n
if [ -s "$CONF/wifi.ssid" ] && [ -s "$CONF/wifi.pass" ]; then
  printf 'Ce portable est déjà installé (Wi-Fi « %s »).\n' "$(cat "$CONF/wifi.ssid")" >"$TTY"
  ask "Garder la configuration actuelle et juste mettre à jour ? (o/n)" "o"
  case "$REPLY" in o|O|oui|Oui) KEEP=o ;; esac
fi

if [ "$KEEP" = o ]; then
  SSID=$(cat "$CONF/wifi.ssid"); PASS=$(cat "$CONF/wifi.pass"); IPADDR=""
else
  while :; do
    ask "Nom du Wi-Fi à créer (lettres, chiffres, - et _)" "Statut-Direction"; SSID="$REPLY"
    [[ "$SSID" =~ ^[A-Za-z0-9_-]{1,32}$ ]] && break
    printf '  → nom invalide, recommence.\n' >"$TTY"
  done
  while :; do
    ask "Mot de passe du Wi-Fi (8 à 63 lettres ou chiffres, - et _ permis ; Entrée = en générer un)" ""; PASS="$REPLY"
    [ -z "$PASS" ] && { PASS=$(rnd 12); printf '  → mot de passe généré : %s\n' "$PASS" >"$TTY"; break; }
    [[ "$PASS" =~ ^[A-Za-z0-9_-]{8,63}$ ]] && break
    printf '  → mot de passe invalide (sans accent, sans espace, sans caractère spécial), recommence.\n' >"$TTY"
  done
  while :; do
    ask "Adresse IP fixe sur le réseau filaire, ex. 172.22.200.18/24 (Entrée = automatique)" ""; IPADDR="$REPLY"
    [ -z "$IPADDR" ] && break
    [[ "$IPADDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] && break
    printf '  → format attendu : 172.22.200.18/24\n' >"$TTY"
  done
  if [ -n "$IPADDR" ]; then
    GWDEF="$(echo "${IPADDR%/*}" | cut -d. -f1-3).1"
    while :; do ask "Passerelle" "$GWDEF"; GW="$REPLY"; [[ "$GW" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && break; done
    while :; do ask "Serveur DNS" "$GW"; DNS="$REPLY"; [[ "$DNS" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && break; done
  fi
fi

if [ -n "${IPADDR:-}" ]; then IPTXT="$IPADDR (passerelle $GW, DNS $DNS)"; else IPTXT="inchangée / automatique"; fi
printf '\nRécapitulatif :\n  Wi-Fi        : %s\n  Mot de passe : %s\n  IP filaire   : %s\n' "$SSID" "$PASS" "$IPTXT" >"$TTY"
ask "On lance l'installation ? (o/n)" "o"
case "$REPLY" in o|O|oui|Oui) ;; *) die "installation annulée" ;; esac
if [ -n "$DRYRUN" ]; then echo "[essai] SSID=$SSID PASS=$PASS IP=${IPADDR:-} GW=${GW:-} DNS=${DNS:-}"; exit 0; fi

# ---------------------------------------------------------------- installation
say "1/8 Heure et fuseau horaire"
timedatectl set-timezone Europe/Paris || true
timedatectl set-ntp true 2>/dev/null || true
if command -v chronyc >/dev/null; then chronyc -a makestep >/dev/null 2>&1 || true; sleep 3; fi
hwclock --systohc 2>/dev/null || true
date '+Il est %H:%M le %d/%m/%Y.'
[ "$(date +%Y)" -ge 2026 ] || warn "l'heure semble fausse : si la suite échoue, corrige-la avec  date -s \"AAAA-MM-JJ HH:MM\""

say "2/8 Installation des logiciels (internet nécessaire)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q network-manager wpasupplicant dnsmasq-base iw nftables python3 curl

say "3/8 Téléchargement de l'application depuis GitHub"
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

say "4/8 Compte de service et mots de passe"
id statut >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin statut
[ -s "$CONF/admin.pass" ] || rnd 10 > "$CONF/admin.pass"
printf '%s' "$PASS" > "$CONF/wifi.pass"
printf '%s' "$SSID" > "$CONF/wifi.ssid"
chown root:statut "$CONF/admin.pass"; chmod 640 "$CONF/admin.pass"
chmod 600 "$CONF/wifi.pass"; chmod 644 "$CONF/wifi.ssid"
chown -R statut:statut "$APP" "$DATA"

say "5/8 Service web (démarre tout seul à chaque allumage)"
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

say "6/8 Portable toujours allumé, capot fermé, écran éteint"
mkdir -p /etc/systemd/logind.conf.d
printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
  > /etc/systemd/logind.conf.d/statut-porte.conf
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1
systemctl mask systemd-networkd-wait-online.service >/dev/null 2>&1 || true      # démarrage rapide
echo 'kernel.printk = 3 4 1 3' > /etc/sysctl.d/99-sans-messages-acpi.conf        # messages ACPI masqués
if [ -f /etc/default/grub ] && ! grep -q 'consoleblank=' /etc/default/grub; then  # écran éteint après 1 min
  sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="/&consoleblank=60 /' /etc/default/grub
  update-grub >/dev/null 2>&1 || warn "update-grub a échoué (l'écran restera allumé capot fermé)"
fi

say "7/8 Réseau : Wi-Fi privé « $SSID » (sans internet)${IPADDR:+ et IP fixe $IPADDR}"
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
cat > /etc/netplan/99-statut-porte.yaml <<'EOF'
network:
  version: 2
  renderer: NetworkManager
EOF
if [ -n "${IPADDR:-}" ]; then
  # IP fixe sur n'importe quelle prise filaire (intégrée ou adaptateur USB)
  mkdir -p /root/netplan-avant-statut-porte
  for f in /etc/netplan/*.yaml; do
    case "$f" in */99-statut-porte.yaml) ;; *) mv -f "$f" /root/netplan-avant-statut-porte/ ;; esac
  done
  cat > /etc/netplan/60-ip-fixe.yaml <<EOF
network:
  version: 2
  ethernets:
    filaire:
      match:
        name: "en*"
      dhcp4: false
      addresses: [$IPADDR]
      routes:
        - to: default
          via: $GW
      nameservers:
        addresses: [$DNS]
EOF
fi
chmod 600 /etc/netplan/*.yaml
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
  802-11-wireless.mode ap 802-11-wireless.band bg 802-11-wireless.channel 6 802-11-wireless.powersave 2 \
  ipv4.method shared ipv4.addresses 10.42.0.1/24 ipv6.method disabled \
  wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$PASS" \
  wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp >/dev/null
nmcli connection modify statut-ap connection.autoconnect-priority 100
nmcli connection up statut-ap >/dev/null || die "impossible de démarrer le Wi-Fi « $SSID »"

say "8/8 Vérification"
sleep 2
curl -fsS http://127.0.0.1/sante >/dev/null || die "le serveur ne répond pas (voir : journalctl -u statut-porte)"
INFOS=/root/statut-porte-infos.txt
cat > "$INFOS" <<EOF
STATUT DE PORTE — informations de ce portable ($(date '+%d/%m/%Y %H:%M'))

Wi-Fi à configurer sur les iPad (profil Wi-Fi Jamf) :
  Nom (SSID)    : $SSID
  Sécurité      : WPA2 Personnel
  Mot de passe  : $PASS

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
printf '\n\033[1;32mPrends ces informations en photo (elles sont aussi dans %s).\033[0m\n' "$INFOS"
ask "Redémarrer maintenant ? (o/n)" "o"
case "$REPLY" in o|O|oui|Oui) printf 'Redémarrage…\n'; sleep 2; reboot ;; *) printf 'Pense à redémarrer plus tard : reboot\n' ;; esac
