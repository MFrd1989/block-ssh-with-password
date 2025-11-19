#!/usr/bin/env bash
set -euo pipefail

# Run as: sudo bash harden_ssh_key_only.sh

if [[ "$EUID" -ne 0 ]]; then
  echo "[-] Please run this script as root, e.g.: sudo bash $0"
  exit 1
fi

echo "[+] Backing up SSH configs to /root/ssh-backup-$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="/root/ssh-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
cp -a /etc/ssh/* "$BACKUP_DIR" 2>/dev/null || true

# 1) Remove cloud-init override (common culprit on Ubuntu)
CLOUD_INIT="/etc/ssh/sshd_config.d/50-cloud-init.conf"
if [[ -f "$CLOUD_INIT" ]]; then
  echo "[+] Removing cloud-init override: $CLOUD_INIT"
  rm -f "$CLOUD_INIT"
fi

# 2) Fix all drop-in configs that enable password/keyboard-interactive auth
for f in /etc/ssh/sshd_config.d/*.conf; do
  [ -e "$f" ] || continue
  echo "[+] Checking $f"
  
  # Force PasswordAuthentication no
  if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' "$f"; then
    echo "    -> Disabling PasswordAuthentication in $f"
    sed -i 's/^[[:space:]]*PasswordAuthentication[[:space:]]\+yes/PasswordAuthentication no/' "$f"
  fi
  
  # Force KbdInteractiveAuthentication no (THIS IS KEY!)
  if grep -qE '^[[:space:]]*KbdInteractiveAuthentication[[:space:]]+yes' "$f"; then
    echo "    -> Disabling KbdInteractiveAuthentication in $f"
    sed -i 's/^[[:space:]]*KbdInteractiveAuthentication[[:space:]]\+yes/KbdInteractiveAuthentication no/' "$f"
  fi
  
  # Handle legacy ChallengeResponseAuthentication
  if grep -qE '^[[:space:]]*ChallengeResponseAuthentication[[:space:]]+yes' "$f"; then
    echo "    -> Disabling ChallengeResponseAuthentication in $f"
    sed -i 's/^[[:space:]]*ChallengeResponseAuthentication[[:space:]]\+yes/ChallengeResponseAuthentication no/' "$f"
  fi
done

# 3) Create final override drop-in with MAXIMUM priority
CONF_DIR="/etc/ssh/sshd_config.d"
CONF_FILE="${CONF_DIR}/99-hard-disable-password.conf"
echo "[+] Creating final override: $CONF_FILE"

mkdir -p "$CONF_DIR"
cat > "$CONF_FILE" <<'CONF'
# Enforce key-only SSH authentication (final override)
# This file is processed LAST due to 99- prefix

PubkeyAuthentication yes
PasswordAuthentication no

# CRITICAL: Disable keyboard-interactive to prevent PAM password bypass
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no

# Only allow public key authentication
AuthenticationMethods publickey

# Keep UsePAM enabled for session management (account/session modules)
# but with KbdInteractiveAuthentication=no, PAM cannot do password auth
UsePAM yes
CONF

# 4) Validate configuration before applying
echo "[+] Testing SSH configuration syntax..."
if ! sshd -t; then
  echo "[!] SSH config has syntax errors! Restoring backup..."
  cp -a "$BACKUP_DIR"/* /etc/ssh/
  echo "[!] Backup restored. Fix errors manually."
  exit 1
fi

# 5) Restart SSH daemon
echo "[+] Restarting SSH daemon..."
if systemctl restart sshd 2>/dev/null; then
  echo "[+] Restarted sshd"
elif systemctl restart ssh 2>/dev/null; then
  echo "[+] Restarted ssh"
else
  echo "[!] Could not restart ssh/sshd. Check manually: systemctl status ssh"
  exit 1
fi

# 6) Verify effective configuration
echo
echo "[+] Effective SSH authentication settings:"
sshd -T | grep -E 'passwordauthentication|kbdinteractiveauthentication|challengeresponseauthentication|pubkeyauthentication|authenticationmethods|usepam' | sort

echo
echo "[✓] Done. SSH is now configured for KEY-ONLY authentication."
echo
echo "TEST from another terminal (DO NOT close current session!):"
echo "  ssh user@HOST                                          # Should work with key"
echo "  ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no user@HOST"
echo "                                                          # Must fail: Permission denied (publickey)"
echo
echo "Expected failure output: 'Permission denied (publickey).'"
