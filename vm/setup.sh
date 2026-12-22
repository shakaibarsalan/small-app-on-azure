#!/usr/bin/env bash
# Turns a fresh Ubuntu 24.04 machine into the server. Safe to run again: it changes only what is missing.
# Needs /etc/register/server.env with DOMAIN and BACKUP_ACCOUNT, and this repository in /opt/register.
set -euo pipefail

cd "$(dirname "$0")/.."
root=$PWD
settings=/etc/register/server.env
[ "$(id -u)" = 0 ] || { echo "run this as root" >&2; exit 1; }
[ -f "$settings" ] || { echo "missing $settings" >&2; exit 1; }
[ "$root" = /opt/register ] || { echo "the repository must be in /opt/register, not $root" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
if ! command -v docker >/dev/null; then
  apt-get update -q
  apt-get install -qy docker.io docker-compose-v2
fi
if ! command -v pwsh >/dev/null; then
  deb=$(mktemp --suffix=.deb)
  curl -fsSL https://packages.microsoft.com/config/ubuntu/24.04/packages-microsoft-prod.deb -o "$deb"
  dpkg -i "$deb"
  rm "$deb"
  apt-get update -q
  apt-get install -qy powershell
fi
# Looks only where the services will look, not in this shell's own module path.
# shellcheck disable=SC2016
env -u PSModulePath HOME=/root pwsh -NoProfile -Command '
  $ErrorActionPreference = "Stop"
  foreach ($name in "Az.Accounts", "Az.Storage") {
    if (-not (Get-Module -ListAvailable $name)) { Install-Module $name -Scope AllUsers -Force }
  }'

# The database password never leaves this machine.
chmod 600 "$settings"
grep -q '^DB_PASSWORD=' "$settings" || echo "DB_PASSWORD=$(openssl rand -hex 24)" >>"$settings"

# Seen once in testing: Docker calls a port taken when nothing is using it. A second try is harmless.
for try in 1 2 3; do
  docker compose --env-file "$settings" -f app/compose.yaml up -d --build --wait && break
  [ "$try" -lt 3 ] || { echo "the app did not start" >&2; exit 1; }
  echo "the app did not start, trying again" >&2
  sleep 5
done

for unit in vm/systemd/*; do
  install -m 644 "$unit" /etc/systemd/system/
done
systemctl daemon-reload
systemctl enable --now register-backup.timer register-health.timer register-restore-test.timer
echo "server is ready"
