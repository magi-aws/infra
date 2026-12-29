#!/bin/bash
set -euo pipefail
umask 077
mkdir -p /opt/trial
cd /opt/trial
until dnf install -y docker nginx diffutils e2fsprogs util-linux-core; do sleep 20; done
plugins=/usr/local/lib/docker/cli-plugins
mkdir -p "$plugins"
fetch() {
    until curl -fsSL --proto '=https' --retry 8 --retry-all-errors "$1" -o "$2.tmp"; do sleep 20; done
}
fetch https://github.com/docker/compose/releases/download/v2.40.3/docker-compose-linux-aarch64 "$plugins/docker-compose"
echo "d26373b19e89160546d15407516cc59f453030d9bc5b43ba7faf16f7b4980137  $plugins/docker-compose.tmp" | sha256sum -c -
chmod 755 "$plugins/docker-compose.tmp"
mv "$plugins/docker-compose.tmp" "$plugins/docker-compose"
fetch https://truststore.pki.rds.amazonaws.com/ap-southeast-1/ap-southeast-1-bundle.pem rds.pem
chmod 644 rds.pem.tmp
mv rds.pem.tmp rds.pem
systemctl enable --now docker
%{ for name, data in files ~}
echo '${data}' | base64 -d > ${name}
%{ endfor ~}
chmod 700 operate
cat > settings <<'SETTINGS'
export AWS_DEFAULT_REGION=ap-southeast-1
export PGHOST='${db}' REPO='${repo}'
export POOL='${pool}' PREFIX='${prefix}'
SETTINGS
cat > start <<'START'
#!/bin/bash
set -euo pipefail
umask 077
cd /opt/trial
source ./settings
disk=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${volume}
until test -b "$disk"; do sleep 5; done
if ! mountpoint -q /srv/trial; then
    if ! blkid "$disk"; then
        # Never format a disk with existing data or a damaged superblock.
        cmp -n "$(blockdev --getsize64 "$disk")" "$disk" /dev/zero
        mkfs.ext4 -q "$disk"
    fi
    mount -o nodev,nosuid,noexec "$disk" /srv/trial
fi
param() { aws ssm get-parameter --name "/trial/$1" --with-decryption --query Parameter.Value --output text; }
until hosts=$(param hosts); do sleep 15; done
read -r APP_HOST ADMIN_HOST CLIENT <<< "$hosts"
[[ $APP_HOST =~ ^[A-Za-z0-9.-]+$ && $ADMIN_HOST =~ ^[A-Za-z0-9.-]+$ && $CLIENT =~ ^[A-Za-z0-9]+$ ]]
printf 'export APP_HOST=%s ADMIN_HOST=%s CLIENT=%s\n' "$APP_HOST" "$ADMIN_HOST" "$CLIENT" > hosts
edge=$(param edge)
[[ $edge =~ ^[a-f0-9]{64}$ ]]
chmod 600 /etc/nginx/nginx.conf
cat > /etc/nginx/nginx.conf <<NGINX
user nginx;
events {}
http {
map \$http_x_trial_site \$port { app 18080; admin 18082; default 0; }
map \$http_x_trial_site \$site { app $APP_HOST; admin $ADMIN_HOST; }
server {
    listen 80 default_server;
    access_log off;
    add_header Strict-Transport-Security "max-age=31536000" always;
    client_max_body_size 10m;
    if (\$http_x_trial_key != "$edge") { return 403; }
    if (\$port = 0) { return 403; }
    location / {
        proxy_set_header Host \$site;
        proxy_set_header X-Trial-Key "";
        proxy_set_header X-Forwarded-For "";
        proxy_set_header X-Forwarded-Proto https;
        proxy_pass http://127.0.0.1:\$port;
    }
}
}
NGINX
nginx -t
./operate resume
START
chmod 700 start
mkdir -p /srv/trial
cat > /etc/systemd/system/trial.service <<'UNIT'
[Unit]
After=network-online.target docker.service
Requires=docker.service
[Service]
Type=oneshot
TimeoutStartSec=900
ExecStart=/opt/trial/start
RemainAfterExit=yes
Restart=on-failure
RestartSec=20
[Install]
WantedBy=multi-user.target
UNIT
cat > /etc/systemd/system/trial-backup.service <<'UNIT'
[Unit]
After=trial.service
Requires=trial.service
[Service]
Type=oneshot
ExecStart=/opt/trial/operate backup
UNIT
cat > /etc/systemd/system/trial-backup.timer <<'UNIT'
[Timer]
OnCalendar=*-*-* 09:00:00 UTC
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now trial-backup.timer
systemctl enable --now trial.service
