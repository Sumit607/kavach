#!/usr/bin/env bash
#
# Kavach VPN - your own private, Proton-style VPN server (WireGuard)
#
#   * Encrypted WireGuard tunnel + a pre-shared key on every device (extra layer)
#   * Built-in ad & tracker blocking DNS (like Proton's NetShield)
#   * No DNS query logs, no connection logs, system logs kept in RAM only
#   * DNS + IPv6 leak protection; works with the WireGuard kill switch
#   * One command to add / remove devices (laptop, phone) - with QR codes
#
# Run on a fresh Ubuntu 22.04 / 24.04 or Debian 12 server, as root:
#
#   sudo bash kavach.sh install     set up the server + first device "laptop"
#   sudo kavach add phone           add another device (prints a QR code)
#   sudo kavach list                list devices and when they last connected
#   sudo kavach show laptop         print a device's config + QR code again
#   sudo kavach remove phone        revoke a device
#   sudo kavach update-blocklist    refresh the ad/tracker list (auto: weekly)
#   sudo kavach status              is everything running?
#   sudo kavach uninstall           remove Kavach completely
#
# Install options (environment variables):
#   PORT=51820          UDP port (try 443 if a Wi-Fi network blocks 51820)
#   ENDPOINT=1.2.3.4    public IP or domain of this server (auto-detected)
#   BLOCKLIST=1         set to 0 to turn off ad/tracker blocking (saves RAM)
#   FIRST_DEVICE=laptop name of the first device to create
#
#   example:  sudo PORT=443 bash kavach.sh install
#
# Note: this server is meant to be used only as your VPN. "No logs" mode
# keeps ALL system logs in RAM only (wiped on reboot).

set -euo pipefail

KAVACH_BIN=/usr/local/bin/kavach
STATE_DIR=${KAVACH_STATE_DIR:-/etc/kavach}
WG_DIR=${KAVACH_WG_DIR:-/etc/wireguard}
CLIENT_DIR=${KAVACH_CLIENT_DIR:-/root/kavach-clients}
WG_IF=wg0
WG_CONF="$WG_DIR/$WG_IF.conf"
ENV_FILE="$STATE_DIR/kavach.env"

NET4=10.66.66            # VPN IPv4 network: 10.66.66.0/24 (server = .1)
NET6=fd66:66:66::        # VPN IPv6 network: fd66:66:66::/64 (server = ::1)

UNBOUND_CONF=/etc/unbound/unbound.conf.d/kavach.conf
BLOCKLIST_CONF=/etc/unbound/unbound.conf.d/kavach-blocklist.conf
BLOCKLIST_URL=https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts

# ---------------------------------------------------------------- helpers ---

die()  { echo "Error: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "Warning: $*" >&2; }

need_root() { [[ $EUID -eq 0 ]] || die "run this as root (put sudo in front)"; }

load_env() {
  [[ -f $ENV_FILE ]] || die "Kavach is not installed yet. Run: sudo bash kavach.sh install"
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}

# Home folder of the user who ran sudo (empty if run directly as root).
user_home() {
  [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]] || return 0
  getent passwd "$SUDO_USER" | cut -d: -f6
}

valid_name() { [[ ${1:-} =~ ^[A-Za-z0-9_-]{1,32}$ ]]; }

has_device() { grep -Fqx "### kavach-client $1" "$WG_CONF"; }

detect_wan() {
  ip -4 route show default | awk '{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}'
}

detect_endpoint() {
  local url ip
  for url in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
    ip=$(curl -4 -fsS --max-time 6 "$url" 2>/dev/null | tr -d '[:space:]') || true
    if [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then echo "$ip"; return; fi
  done
  ip -4 route get 1.1.1.1 | awk '{for (i=1;i<=NF;i++) if ($i=="src") {print $(i+1); exit}}'
}

# Apply new peer list to the running tunnel without dropping connections.
sync_wg() {
  if wg show "$WG_IF" >/dev/null 2>&1; then
    wg syncconf "$WG_IF" <(wg-quick strip "$WG_CONF")
  fi
}

# Lowest free host number (2-254) in the VPN network.
next_free_host() {
  local used i
  used=$(grep -oE "${NET4//./\\.}\.[0-9]+/32" "$WG_CONF" | cut -d. -f4 | cut -d/ -f1 || true)
  for i in $(seq 2 254); do
    grep -qx "$i" <<<"$used" || { echo "$i"; return 0; }
  done
  return 1
}

# Convert a hosts-format blocklist into unbound "local-zone" lines.
build_blocklist() {
  echo "server:"
  awk '($1=="0.0.0.0" || $1=="127.0.0.1") && NF>=2 {
         d = tolower($2)
         if (d ~ /^[a-z0-9_-]+(\.[a-z0-9_-]+)+$/ && d != "0.0.0.0" && d != "localhost.localdomain")
           print d
       }' "$1" \
    | sort -u \
    | awk '{printf "    local-zone: \"%s.\" always_nxdomain\n", $1}'
}

# --------------------------------------------------------------- firewall ---
# Called by wg-quick on tunnel up (-I) and down (-D).

fw_rules() {
  local a=$1
  load_env

  r() {  # IPv4 rule: must succeed on "up"; ignore errors on "down"
    if ! "$@" 2>/dev/null; then
      [[ $a == -D ]] || die "firewall rule failed: $*"
    fi
  }
  r6() { "$@" 2>/dev/null || true; }  # IPv6 rules are best effort

  r iptables $a INPUT -p udp --dport "$PORT" -j ACCEPT
  r iptables $a INPUT -i "$WG_IF" -p udp --dport 53 -j ACCEPT
  r iptables $a INPUT -i "$WG_IF" -p tcp --dport 53 -j ACCEPT
  r iptables $a FORWARD -i "$WG_IF" -o "$WAN" -j ACCEPT
  r iptables $a FORWARD -i "$WAN" -o "$WG_IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  r iptables $a FORWARD -i "$WG_IF" -o "$WG_IF" -j DROP          # devices can't see each other
  r iptables -t nat $a POSTROUTING -s "$NET4.0/24" -o "$WAN" -j MASQUERADE
  # Force every DNS query through Kavach's private resolver (stops DNS leaks)
  r iptables -t nat $a PREROUTING -i "$WG_IF" -p udp --dport 53 -j DNAT --to-destination "$NET4.1:53"
  r iptables -t nat $a PREROUTING -i "$WG_IF" -p tcp --dport 53 -j DNAT --to-destination "$NET4.1:53"
  r iptables -t mangle $a FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

  if [[ $V6 == 1 ]]; then
    r6 ip6tables $a INPUT -p udp --dport "$PORT" -j ACCEPT
    r6 ip6tables $a INPUT -i "$WG_IF" -p udp --dport 53 -j ACCEPT
    r6 ip6tables $a INPUT -i "$WG_IF" -p tcp --dport 53 -j ACCEPT
    r6 ip6tables $a FORWARD -i "$WG_IF" -o "$WAN" -j ACCEPT
    r6 ip6tables $a FORWARD -i "$WAN" -o "$WG_IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    r6 ip6tables $a FORWARD -i "$WG_IF" -o "$WG_IF" -j DROP
    r6 ip6tables -t nat $a POSTROUTING -s "${NET6}/64" -o "$WAN" -j MASQUERADE
    r6 ip6tables -t nat $a PREROUTING -i "$WG_IF" -p udp --dport 53 -j DNAT --to-destination "[${NET6}1]:53"
    r6 ip6tables -t nat $a PREROUTING -i "$WG_IF" -p tcp --dport 53 -j DNAT --to-destination "[${NET6}1]:53"
    r6 ip6tables -t mangle $a FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
  fi
}

# ---------------------------------------------------------------- install ---

cmd_install() {
  need_root
  local self
  self=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || true)
  [[ -f $self ]] || die "save this script as a file first, then run: sudo bash kavach.sh install"
  [[ -f $WG_CONF ]] && die "$WG_CONF already exists - Kavach (or another WireGuard VPN) is already set up."

  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in
    ubuntu|debian) ;;
    *) die "only Ubuntu and Debian are supported (found: ${PRETTY_NAME:-unknown})" ;;
  esac

  local port=${PORT:-51820}
  [[ $port =~ ^[0-9]+$ ]] && (( port > 0 && port < 65536 )) || die "PORT must be a number from 1 to 65535"

  # A brand-new cloud VM may still be finishing its own first-boot setup.
  if command -v cloud-init >/dev/null 2>&1; then
    info "Waiting for the server's first-boot setup to finish..."
    cloud-init status --wait >/dev/null 2>&1 || true
  fi

  info "Installing WireGuard, Unbound DNS and tools..."
  export DEBIAN_FRONTEND=noninteractive
  local apt_opts=(-o DPkg::Lock::Timeout=600 -q)
  apt-get "${apt_opts[@]}" update
  apt-get "${apt_opts[@]}" install -y wireguard wireguard-tools qrencode unbound iptables curl ca-certificates

  local wan endpoint v6=0
  wan=$(detect_wan)
  [[ -n $wan ]] || die "could not find the server's internet interface"
  endpoint=${ENDPOINT:-$(detect_endpoint)}
  [[ -n $endpoint ]] || die "could not detect the public IP - rerun with ENDPOINT=your.server.ip"
  if [[ -e /proc/net/if_inet6 && $(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 1) == 0 ]]; then
    v6=1
  fi
  info "Internet interface: $wan   Public address: $endpoint   Port: $port/udp   IPv6: $v6"

  info "Enabling packet forwarding..."
  {
    echo "net.ipv4.ip_forward = 1"
    if [[ $v6 == 1 ]]; then
      echo "net.ipv6.conf.all.forwarding = 1"
      echo "net.ipv6.conf.$wan.accept_ra = 2"   # keep the server's own IPv6 working
    fi
  } > /etc/sysctl.d/99-kavach.conf
  sysctl -q -p /etc/sysctl.d/99-kavach.conf >/dev/null 2>&1 || true
  [[ $(cat /proc/sys/net/ipv4/ip_forward) == 1 ]] || die "could not enable IP forwarding"

  info "Generating server keys..."
  umask 077
  mkdir -p "$STATE_DIR" "$CLIENT_DIR" "$WG_DIR"
  local priv pub
  priv=$(wg genkey)
  pub=$(printf '%s' "$priv" | wg pubkey)
  {
    printf 'PORT=%q\n' "$port"
    printf 'WAN=%q\n' "$wan"
    printf 'ENDPOINT=%q\n' "$endpoint"
    printf 'SERVER_PUB=%q\n' "$pub"
    printf 'V6=%q\n' "$v6"
  } > "$ENV_FILE"

  local addr="$NET4.1/24"
  [[ $v6 == 1 ]] && addr+=", ${NET6}1/64"
  cat > "$WG_CONF" <<EOF
# Managed by Kavach VPN - use 'kavach add' / 'kavach remove' to manage devices.
[Interface]
Address = $addr
ListenPort = $port
PrivateKey = $priv
PostUp = $KAVACH_BIN fw-up
PostDown = $KAVACH_BIN fw-down
EOF

  [[ $self == "$KAVACH_BIN" ]] || install -m 755 "$self" "$KAVACH_BIN"

  info "Setting up private DNS resolver (no query logs)..."
  {
    echo "server:"
    echo "    interface: $NET4.1"
    [[ $v6 == 1 ]] && echo "    interface: ${NET6}1"
    echo "    ip-freebind: yes"
    echo "    access-control: $NET4.0/24 allow"
    [[ $v6 == 1 ]] && echo "    access-control: ${NET6}/64 allow"
    cat <<'EOF'
    verbosity: 0
    log-queries: no
    log-replies: no
    log-servfail: no
    hide-identity: yes
    hide-version: yes
    qname-minimisation: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    prefetch: yes
EOF
  } > "$UNBOUND_CONF"
  chmod 644 "$UNBOUND_CONF"

  info "Turning on no-logs mode (system logs kept in RAM only)..."
  mkdir -p /etc/systemd/journald.conf.d
  cat > /etc/systemd/journald.conf.d/kavach-nolog.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=32M
MaxRetentionSec=1day
ForwardToSyslog=no
EOF
  systemctl restart systemd-journald || true

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    info "Opening port $port/udp in ufw..."
    ufw allow "$port"/udp >/dev/null
  fi

  info "Starting the VPN..."
  systemctl enable --now "wg-quick@$WG_IF"

  if [[ ${BLOCKLIST:-1} == 1 ]]; then
    cat > /etc/systemd/system/kavach-blocklist.service <<EOF
[Unit]
Description=Kavach VPN - refresh ad/tracker blocklist
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$KAVACH_BIN update-blocklist
EOF
    cat > /etc/systemd/system/kavach-blocklist.timer <<'EOF'
[Unit]
Description=Kavach VPN - weekly blocklist refresh

[Timer]
OnCalendar=weekly
RandomizedDelaySec=6h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now kavach-blocklist.timer >/dev/null 2>&1 || true
    cmd_update_blocklist || warn "blocklist download failed - VPN works, blocking is off for now"
  fi

  systemctl enable unbound >/dev/null 2>&1 || true
  systemctl restart unbound

  cmd_add "${FIRST_DEVICE:-laptop}"

  cat <<EOF

=====================================================================
 Kavach VPN is running.

 IMPORTANT: in your cloud provider's dashboard (Security Group /
 Firewall / Security List), allow INBOUND  UDP  port $port.

 Laptop config file:  $CLIENT_DIR/${FIRST_DEVICE:-laptop}.conf
                      (copy in ~/kavach-clients/ of your login user)
 Add your phone:      sudo kavach add phone   (then scan the QR code)
=====================================================================
EOF
}

# ---------------------------------------------------------------- devices ---

cmd_add() {
  need_root
  load_env
  local name=${1:-}
  valid_name "$name" || die "device name must be 1-32 letters, numbers, - or _  (e.g. laptop, phone)"
  has_device "$name" && die "a device named '$name' already exists"

  local n
  n=$(next_free_host) || die "no free addresses left (maximum 253 devices)"

  umask 077
  local priv pub psk
  priv=$(wg genkey)
  pub=$(printf '%s' "$priv" | wg pubkey)
  psk=$(wg genpsk)

  local allowed="$NET4.$n/32" addr="$NET4.$n/32" dns="$NET4.1"
  if [[ $V6 == 1 ]]; then
    allowed+=", ${NET6}$n/128"
    addr+=", ${NET6}$n/128"
    dns+=", ${NET6}1"
  fi

  printf '\n### kavach-client %s\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s\n' \
    "$name" "$pub" "$psk" "$allowed" >> "$WG_CONF"
  sync_wg

  local ep=$ENDPOINT
  [[ $ep == *:* ]] && ep="[$ep]"
  mkdir -p "$CLIENT_DIR"
  cat > "$CLIENT_DIR/$name.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = $addr
DNS = $dns
MTU = 1380

[Peer]
PublicKey = $SERVER_PUB
PresharedKey = $psk
Endpoint = $ep:$PORT
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
  chmod 600 "$CLIENT_DIR/$name.conf"

  # Also give a copy to the normal login user (e.g. "ubuntu" on Oracle Cloud)
  # so it can be downloaded with scp without root.
  local uhome
  uhome=$(user_home)
  if [[ -n $uhome ]]; then
    install -d -m 700 -o "$SUDO_USER" "$uhome/kavach-clients"
    install -m 600 -o "$SUDO_USER" "$CLIENT_DIR/$name.conf" "$uhome/kavach-clients/$name.conf"
    info "Copy for download: $uhome/kavach-clients/$name.conf"
  fi

  info "Added device '$name' (VPN address $NET4.$n)"
  show_client "$name"
}

show_client() {
  local f="$CLIENT_DIR/$1.conf"
  [[ -f $f ]] || die "no config found for '$1'"
  echo
  echo "----- $f -----"
  cat "$f"
  echo "--------------------------------------------"
  if command -v qrencode >/dev/null 2>&1; then
    echo "Scan with the WireGuard app on your phone:"
    qrencode -t ansiutf8 < "$f"
  fi
}

cmd_show() {
  need_root
  load_env
  [[ -n ${1:-} ]] || die "usage: kavach show NAME"
  show_client "$1"
}

cmd_remove() {
  need_root
  load_env
  local name=${1:-}
  [[ -n $name ]] || die "usage: kavach remove NAME"
  has_device "$name" || die "no device named '$name' (see: kavach list)"

  local tmp
  tmp=$(mktemp)
  awk -v tag="### kavach-client $name" '
    $0 == tag                 { skip = 1; next }
    /^### kavach-client /     { skip = 0 }
    !skip' "$WG_CONF" > "$tmp"
  cat "$tmp" > "$WG_CONF"
  rm -f "$tmp"
  sync_wg
  rm -f "$CLIENT_DIR/$name.conf"
  local uhome
  uhome=$(user_home)
  [[ -n $uhome ]] && rm -f "$uhome/kavach-clients/$name.conf"
  info "Removed '$name'. That device can no longer connect."
}

cmd_list() {
  need_root
  load_env
  local now handshakes
  now=$(date +%s)
  handshakes=$(wg show "$WG_IF" latest-handshakes 2>/dev/null || true)
  printf '%-20s %-14s %s\n' "DEVICE" "VPN ADDRESS" "LAST CONNECTED"
  awk '/^### kavach-client / { name = $3 }
       /^PublicKey/ && name != "" { pk = $3 }
       /^AllowedIPs/ && name != "" { split($3, a, "/"); print name, pk, a[1]; name = "" }' "$WG_CONF" |
  while read -r name pk ip; do
    hs=$(awk -v k="$pk" '$1 == k { print $2 }' <<<"$handshakes")
    if [[ -z $hs || $hs == 0 ]]; then
      seen="never / not right now"
    else
      age=$(( now - hs ))
      if   (( age < 180 ));  then seen="connected now"
      elif (( age < 3600 )); then seen="$(( age / 60 )) min ago"
      elif (( age < 86400 )); then seen="$(( age / 3600 )) h ago"
      else seen="$(( age / 86400 )) days ago"; fi
    fi
    printf '%-20s %-14s %s\n' "$name" "$ip" "$seen"
  done
}

# -------------------------------------------------------------- blocklist ---

cmd_update_blocklist() {
  need_root
  local tmp
  tmp=$(mktemp -d)
  info "Downloading ad/tracker blocklist..."
  if ! curl -fsSL --max-time 90 "$BLOCKLIST_URL" -o "$tmp/hosts"; then
    rm -rf "$tmp"
    die "could not download $BLOCKLIST_URL"
  fi
  build_blocklist "$tmp/hosts" > "$tmp/blocklist.conf"
  local count
  count=$(grep -c 'local-zone' "$tmp/blocklist.conf" || true)
  (( count > 1000 )) || { rm -rf "$tmp"; die "blocklist looks wrong ($count entries) - keeping the old one"; }

  [[ -f $BLOCKLIST_CONF ]] && cp "$BLOCKLIST_CONF" "$tmp/old.conf"
  install -m 644 "$tmp/blocklist.conf" "$BLOCKLIST_CONF"
  if unbound-checkconf >/dev/null 2>&1; then
    systemctl restart unbound
    info "Blocking $count ad & tracker domains."
  else
    if [[ -f $tmp/old.conf ]]; then cp "$tmp/old.conf" "$BLOCKLIST_CONF"; else rm -f "$BLOCKLIST_CONF"; fi
    rm -rf "$tmp"
    die "new blocklist was rejected by unbound - kept the previous one"
  fi
  rm -rf "$tmp"
}

# ----------------------------------------------------------------- status ---

cmd_status() {
  need_root
  load_env
  echo "VPN tunnel : $(systemctl is-active "wg-quick@$WG_IF" 2>/dev/null || true)"
  echo "DNS        : $(systemctl is-active unbound 2>/dev/null || true)"
  if [[ -f $BLOCKLIST_CONF ]]; then
    echo "Blocking   : $(grep -c local-zone "$BLOCKLIST_CONF" || true) ad/tracker domains"
  else
    echo "Blocking   : off"
  fi
  echo "Endpoint   : $ENDPOINT:$PORT/udp"
  echo
  cmd_list
}

cmd_uninstall() {
  need_root
  local ans
  read -rp "This removes Kavach VPN and ALL device keys. Type 'yes' to continue: " ans
  [[ $ans == yes ]] || die "cancelled"
  systemctl disable --now "wg-quick@$WG_IF" >/dev/null 2>&1 || true
  systemctl disable --now kavach-blocklist.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/kavach-blocklist.service /etc/systemd/system/kavach-blocklist.timer
  rm -f "$WG_CONF" "$UNBOUND_CONF" "$BLOCKLIST_CONF" /etc/sysctl.d/99-kavach.conf
  rm -f /etc/systemd/journald.conf.d/kavach-nolog.conf
  rm -rf "$STATE_DIR" "$CLIENT_DIR"
  systemctl daemon-reload || true
  systemctl restart systemd-journald || true
  systemctl disable --now unbound >/dev/null 2>&1 || true
  rm -f "$KAVACH_BIN"
  info "Kavach VPN removed. (Packages wireguard/unbound are still installed.)"
}

usage() {
  sed -n '2,35p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# ------------------------------------------------------------------- main ---

case "${1:-}" in
  install)           cmd_install ;;
  add)               cmd_add "${2:-}" ;;
  remove|rm)         cmd_remove "${2:-}" ;;
  list|ls)           cmd_list ;;
  show|qr)           cmd_show "${2:-}" ;;
  update-blocklist)  cmd_update_blocklist ;;
  status)            cmd_status ;;
  uninstall)         cmd_uninstall ;;
  fw-up)             need_root; fw_rules -I ;;
  fw-down)           need_root; fw_rules -D ;;
  *)                 usage ;;
esac
