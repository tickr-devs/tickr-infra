#!/bin/bash
# First boot of the bot server. Holds no secret: tickr-secrets.service reads the bot's
# credentials from Secrets Manager into memory (/run/tickr/env) at each boot. Re-running this
# script is safe.
# Terraform ignores changes to it on a running server (main.tf); apply a change through SSM.
set -eu

apt-get update -q
apt-get install -y -q docker.io docker-compose-v2 chrony unzip curl caddy python3
# Caddy stays off until the API is exposed (README, "Expose the API"); the package starts it.
systemctl disable --now caddy.service

# Clock: Amazon Time Sync, the link-local NTP server of every EC2 host. The bot refuses quotes
# more than [risk] max_clock_skew_seconds away from its clock.
cat > /etc/chrony/sources.d/amazon-time-sync.sources <<'NTP'
server 169.254.169.123 prefer iburst minpoll 4 maxpoll 4
NTP
systemctl restart chrony

# AWS CLI: pinned version, refused unless its sha256 matches (variable "installers").
if ! command -v aws >/dev/null; then
  curl -sSfL https://awscli.amazonaws.com/awscli-exe-linux-x86_64-${aws_cli_version}.zip -o /tmp/awscli.zip
  echo "${aws_cli_sha256}  /tmp/awscli.zip" | sha256sum -c -
  unzip -q /tmp/awscli.zip -d /tmp
  /tmp/aws/install
fi

# Service account that runs the containers and owns the data (docs/deploy-server.md).
# Fixed uid and gid: the release image is built with the same ones (TICKR_UID/TICKR_GID in
# .github/workflows/server-image.yml), so the container user can read /run/tickr/env (mode 600).
getent group tickr >/dev/null || groupadd --gid ${service_uid} tickr
id tickr >/dev/null 2>&1 || useradd --uid ${service_uid} --gid ${service_uid} --create-home --shell /usr/sbin/nologin tickr
usermod -aG docker tickr
install -d -m 755 /srv/tickr
install -d -m 700 -o tickr -g tickr /srv/tickr/etc

# Data disk: found by its volume id, formatted only when it holds no filesystem yet (first boot
# of a new disk), mounted by UUID. An existing filesystem is never formatted.
DEV=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_$(echo ${data_volume_id} | tr -d -)
for _ in $(seq 1 60); do [ -e "$DEV" ] && break; sleep 5; done
[ -e "$DEV" ] || { echo "data disk ${data_volume_id} not attached"; exit 1; }
if ! blkid "$DEV" >/dev/null; then
  mkfs.ext4 -q -L tickr-data "$DEV"
fi
UUID=$(blkid -s UUID -o value "$DEV")
install -d -m 755 /srv/tickr/data
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID /srv/tickr/data ext4 defaults,nofail 0 2" >> /etc/fstab
mountpoint -q /srv/tickr/data || mount /srv/tickr/data
chown tickr:tickr /srv/tickr/data
chmod 700 /srv/tickr/data

# Runtime files (files/ in the repo): one gzipped bundle (main.tf), each file after a line
# "#==> NAME", unpacked to /run/tickr-files and installed from there.
install -d -m 700 /run/tickr-files
echo '${files}' | base64 -d | gunzip | awk '/^#==> /{f="/run/tickr-files/" $2; next} {print > f}'
put() { install -m "$3" "/run/tickr-files/$2" "$1"; }
put /usr/local/bin/tickr-secrets tickr-secrets 755
put /etc/systemd/system/tickr-secrets.service tickr-secrets.service 644
put /usr/local/bin/tickr-heartbeat tickr-heartbeat 755
put /usr/local/bin/tickr-image-pull tickr-image-pull 755
put /etc/systemd/system/tickr-heartbeat.service tickr-heartbeat.service 644
put /etc/systemd/system/tickr-heartbeat.timer tickr-heartbeat.timer 644
put /etc/caddy/Caddyfile Caddyfile 644
install -d /etc/systemd/system/caddy.service.d
put /etc/systemd/system/caddy.service.d/tickr.conf caddy-tickr.conf 644
put /etc/systemd/system/tickr-imds-block.service tickr-imds-block.service 644
# Only the first server has tickr-auth: a further one is given no volume for it and gets none of its
# units, so Docker's drop-in, which wants them, finds nothing to start.
if [ -n "${auth_volume_id}" ]; then
  put /usr/local/bin/tickr-auth-setup tickr-auth-setup 755
  put /usr/local/bin/tickr-auth-firewall tickr-auth-firewall 755
  put /etc/systemd/system/tickr-auth-firewall.service tickr-auth-firewall.service 644
  put /etc/systemd/system/tickr-auth-guard.service tickr-auth-guard.service 644
  put /etc/systemd/system/tickr-auth-guard.timer tickr-auth-guard.timer 644
  put /etc/systemd/system/tickr-auth-secrets.service tickr-auth-secrets.service 644
  put /etc/systemd/system/tickr-auth-mail.socket tickr-auth-mail.socket 644
  put /etc/systemd/system/tickr-auth-mail.service tickr-auth-mail.service 644
fi
put /usr/local/bin/tickr-keys-setup tickr-keys-setup 755
put /usr/local/bin/tickr-keys-firewall tickr-keys-firewall 755
put /etc/systemd/system/tickr-keys-firewall.service tickr-keys-firewall.service 644
put /etc/systemd/system/tickr-keys-guard.service tickr-keys-guard.service 644
put /etc/systemd/system/tickr-keys-guard.timer tickr-keys-guard.timer 644
put /etc/systemd/system/tickr-keys-secrets.service tickr-keys-secrets.service 644
install -d /etc/systemd/system/docker.service.d
put /etc/systemd/system/docker.service.d/tickr.conf docker-tickr.conf 644
# The service account's uid, for tickr-imds-block.service (not a secret).
echo "TICKR_SERVICE_UID=${service_uid}" > /srv/tickr/etc/uid.env
chmod 644 /srv/tickr/etc/uid.env
# tickr-auth's uid and ports (not secrets), for tickr-imds-block, its firewall and Caddy; written
# again, with the same values, by tickr-auth-setup. A further server keeps the file, without which
# Caddy does not start; nothing listens on the port there, so /auth/v1 answers 502.
printf 'TICKR_AUTH_UID=%s\nTICKR_AUTH_PORT=%s\nTICKR_AUTH_REVOKE_PORT=%s\n' \
  ${auth_uid} ${auth_port} ${auth_revoke_port} > /srv/tickr/etc/auth.env
chmod 644 /srv/tickr/etc/auth.env
echo "TICKR_DOMAIN=${bot_domain}" > /srv/tickr/etc/domain.env
chmod 644 /srv/tickr/etc/domain.env
# Region for tickr-secrets, tickr-heartbeat and tickr-auth-guard, so it never depends on a lookup.
# The suffix ends the names of this server's secrets and metrics; empty on the first server.
printf 'AWS_DEFAULT_REGION=%s\nTICKR_SERVER_SUFFIX=%s\n' "${region}" "${suffix}" > /srv/tickr/etc/aws.env
chmod 644 /srv/tickr/etc/aws.env
# tickr-heartbeat's off-server alarm copy (offsite.tf).
printf 'TICKR_OFFSITE_BUCKET=%s\nTICKR_OFFSITE_FILE=%s\nTICKR_OFFSITE_MAX_BYTES=%s\n' \
  "${offsite_bucket}" "${offsite_file}" ${offsite_max_bytes} > /srv/tickr/etc/offsite.env
# Where release images come from (not a secret); tickr-image-pull and deploy-server.sh read it.
echo "TICKR_IMAGE_REPOSITORY=${image_repository}" > /srv/tickr/etc/registry.env
chmod 644 /srv/tickr/etc/registry.env

systemctl daemon-reload
systemctl enable --now tickr-imds-block.service
# tickr-auth's account, disk, uid and ports file, firewall and secret unit (files/tickr-auth-setup).
# A failure here must not stop the bot's own setup below: tickr-auth simply stays unprepared.
if [ -n "${auth_volume_id}" ]; then
  /usr/local/bin/tickr-auth-setup ${auth_uid} ${auth_port} ${auth_revoke_port} ${auth_volume_id} \
    || echo "tickr-auth-setup failed: tickr-auth stays off; rerun it through SSM (README)"
else
  # The bot's API mounts this folder and refuses to start without it: empty, root's, no socket.
  install -d -m 755 /srv/tickr/auth/sync
fi
# The credentials worker's account, folders and secret unit (files/tickr-keys-setup); a failure
# leaves only the worker unprepared.
/usr/local/bin/tickr-keys-setup ${keys_uid} \
  || echo "tickr-keys-setup failed: broker keys cannot be entered on the site; rerun it through SSM (README)"
# Docker started at install, before its drop-in and both fences existed. On a first boot no
# container runs yet, so restart it under the drop-in; a rerun of this script on a running server
# leaves the bot's containers alone (the drop-in takes effect at the next boot).
if [ -z "$(docker ps -q)" ]; then
  systemctl restart docker.service
fi
# The heartbeat needs /srv/tickr/etc/ports.env, written by the first deploy (render-systemd);
# until then it fails and the heartbeat alarm stays on, as it should. It runs on the host,
# not in a container, so it reaches the instance role with the metadata hop limit of 1.
systemctl enable --now tickr-heartbeat.timer
# On the first boot the secret is still empty (the owner fills it after the apply), so
# tickr-secrets fails and the bot's jobs refuse to start (Requires=). That must not end this
# script: it is started last and its failure only noted. After filling the secret the owner
# runs `sudo systemctl restart tickr-secrets` once (README).
systemctl enable tickr-secrets.service
systemctl start tickr-secrets.service || echo "tickr-secrets: secret not filled yet"

