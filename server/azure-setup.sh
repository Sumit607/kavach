#!/usr/bin/env bash
#
# Kavach VPN - one-command server setup on Microsoft Azure (Azure for Students works).
#
# Open https://shell.azure.com (choose "Bash"), then paste:
#
#   curl -fsSL https://raw.githubusercontent.com/Sumit607/kavach/main/server/azure-setup.sh | bash
#
# It will:
#   1. create a small Ubuntu VM (tries Central India, South India, Southeast Asia, ...)
#   2. open only the VPN port (UDP 51820) - SSH stays closed
#   3. install Kavach VPN on it (WireGuard + ad/tracker blocking + no logs)
#   4. show your laptop config and a QR code for your phone
#
# Running it again is safe: if your Kavach server exists it just shows the configs again.
# To delete everything later:   az group delete -n <the resource group it prints>

set -euo pipefail

VM=${VM:-kavach-vpn}
PORT=${PORT:-51820}
REGIONS=${REGIONS:-"centralindia southindia southeastasia westindia eastasia uaenorth eastus"}
SIZES=${SIZES:-"Standard_B1s Standard_B2ats_v2"}
KAVACH_URL=https://raw.githubusercontent.com/Sumit607/kavach/main/server/kavach.sh
APPS="https://github.com/Sumit607/kavach/releases/latest"

say()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die()  { printf '\n\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }

# Run a shell command on the VM as root and print its stdout.
on_vm() {
  az vm run-command invoke -g "$RG" -n "$VM" --command-id RunShellScript \
     --scripts "$1" -o json 2>/dev/null |
  python3 -c '
import json, sys
msg = json.load(sys.stdin)["value"][0]["message"]
out = msg.split("[stdout]\n", 1)[-1].split("\n[stderr]", 1)[0]
print(out.strip("\n"))'
}

main() {
az account show -o none 2>/dev/null || die "you're not signed in to Azure. Open https://shell.azure.com and run this there."
say "Using Azure subscription: $(az account show --query name -o tsv)"

for p in Microsoft.Compute Microsoft.Network; do
  az provider register -n "$p" -o none 2>/dev/null || true
done

RG=$(az vm list --query "[?name=='$VM'].resourceGroup | [0]" -o tsv 2>/dev/null || true)

if [[ -n $RG ]]; then
  say "Found your existing Kavach server in resource group $RG"
else
  created=""
  for region in $REGIONS; do
    for size in $SIZES; do
      RG="kavach-$region"
      say "Trying to create the server in $region ($size)..."
      az group create -n "$RG" -l "$region" -o none
      if az vm create -g "$RG" -n "$VM" -l "$region" \
           --image Ubuntu2404 --size "$size" \
           --admin-username kavach --generate-ssh-keys \
           --public-ip-sku Standard --nsg-rule NONE \
           --os-disk-size-gb 64 --storage-sku Premium_LRS \
           -o none 2>/tmp/kavach-az.err; then
        created=yes
        break 2
      fi
      echo "  not available there: $(grep -m1 -oE '(Code|code)[^,]*|[A-Za-z]+Disallowed[A-Za-z]*|SkuNotAvailable' /tmp/kavach-az.err || head -c 200 /tmp/kavach-az.err)"
      az group delete -n "$RG" --yes --no-wait -o none 2>/dev/null || true
    done
  done
  [[ -n $created ]] || die "Azure wouldn't create a VM in any region. Your subscription may restrict regions - see https://portal.azure.com > Policy, or run with REGIONS=\"<allowed region>\"."

  say "Opening the VPN port (UDP $PORT)..."
  az network nsg rule create -g "$RG" --nsg-name "${VM}NSG" -n kavach-wireguard \
     --priority 1010 --direction Inbound --access Allow --protocol Udp \
     --destination-port-ranges "$PORT" -o none
fi

IP=$(az vm show -d -g "$RG" -n "$VM" --query publicIps -o tsv)
[[ -n $IP ]] || die "couldn't read the server's public IP"
say "Server public IP: $IP"

if [[ $(on_vm "test -f /etc/kavach/kavach.env && echo yes || echo no") != yes ]]; then
  say "Installing Kavach VPN on the server (takes 2-4 minutes)..."
  on_vm "curl -fsSL $KAVACH_URL -o /root/kavach.sh && ENDPOINT=$IP PORT=$PORT bash /root/kavach.sh install >/root/kavach-install.log 2>&1; tail -n 3 /root/kavach-install.log" || true
  [[ $(on_vm "test -f /etc/kavach/kavach.env && echo yes || echo no") == yes ]] ||
    die "install failed. Details: run   az vm run-command invoke -g $RG -n $VM --command-id RunShellScript --scripts 'cat /root/kavach-install.log'"
fi

on_vm "test -f /root/kavach-clients/phone.conf || /usr/local/bin/kavach add phone >/dev/null 2>&1; echo ok" >/dev/null

LAPTOP=$(on_vm "cat /root/kavach-clients/laptop.conf" || true)
PHONE=$(on_vm "cat /root/kavach-clients/phone.conf" || true)
[[ $LAPTOP == *"[Interface]"* && $PHONE == *"[Interface]"* ]] || die "couldn't read the device configs from the server"

printf '%s\n' "$LAPTOP" > ~/kavach-laptop.conf
printf '%s\n' "$PHONE"  > ~/kavach-phone.conf

say "PHONE: open the Kavach app > Scan QR, and scan this:"
python3 -m pip install --user -q qrcode >/dev/null 2>&1 || true
if ! KAVACH_PHONE="$PHONE" python3 - <<'EOF' 2>/dev/null
import os, qrcode
q = qrcode.QRCode(border=2, error_correction=qrcode.constants.ERROR_CORRECT_L)
q.add_data(os.environ["KAVACH_PHONE"])
q.print_ascii(invert=True)
EOF
then
  echo "(Couldn't draw the QR here - use the file ~/kavach-phone.conf with 'Import file' instead.)"
fi

say "LAPTOP: copy everything between the lines, then in the Kavach app click 'Paste config':"
echo "-------------------------------------------------------------"
cat ~/kavach-laptop.conf
echo "-------------------------------------------------------------"
echo "(Or download it: Cloud Shell toolbar > Manage files > Download > kavach-laptop.conf)"

cat <<EOF

=============================================================
 Kavach VPN server is ready:  $IP  (UDP $PORT)
 Resource group:              $RG

 Apps (always the latest version):
   Windows: $APPS/download/Kavach.exe
   Android: $APPS/download/Kavach.apk

 Show these configs again:  run this same command again.
 Delete the server:         az group delete -n $RG
=============================================================
EOF
}

# Everything runs inside main() so "curl ... | bash" reads the whole script first.
main "$@"
