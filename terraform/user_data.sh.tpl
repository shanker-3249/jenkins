#!/bin/bash
# user_data.sh.tpl — runs once on first boot (cloud-init)
# Templated by Terraform; variables: app_name, app_port, app_version, environment
set -euo pipefail
exec > >(tee /var/log/user-data.log | logger -t user-data) 2>&1

echo "=== Starting bootstrap for ${app_name} v${app_version} ==="

###############################################################################
# 1. System update & dependencies
###############################################################################
dnf update -y
dnf install -y git curl unzip amazon-cloudwatch-agent

# Install Node.js 20 LTS via NodeSource
curl -fsSL https://rpm.nodesource.com/setup_20.x | bash -
dnf install -y nodejs

# Install PM2 globally (process manager — keeps app alive, handles restarts)
npm install -g pm2

###############################################################################
# 2. Application setup
###############################################################################
APP_DIR="/opt/${app_name}"
APP_USER="appuser"

# Create dedicated non-root user
id -u "$APP_USER" &>/dev/null || useradd -r -s /bin/false -d "$APP_DIR" "$APP_USER"

mkdir -p "$APP_DIR"

# Clone the repository (replace with your actual repo URL)
# In CI/CD, the deploy step uses rsync/scp instead — this is just for bootstrap.
if [ -f /tmp/app.tar.gz ]; then
  tar -xzf /tmp/app.tar.gz -C "$APP_DIR" --strip-components=1
fi

cd "$APP_DIR"
npm ci --omit=dev

chown -R "$APP_USER:$APP_USER" "$APP_DIR"

###############################################################################
# 3. Environment file
###############################################################################
cat > "$APP_DIR/.env" <<EOF
NODE_ENV=${environment}
PORT=${app_port}
APP_VERSION=${app_version}
EOF

###############################################################################
# 4. Start application with PM2
###############################################################################
sudo -u "$APP_USER" pm2 start "$APP_DIR/server.js" \
  --name "${app_name}" \
  --env production \
  --log /var/log/${app_name}/app.log \
  --error /var/log/${app_name}/error.log

mkdir -p /var/log/${app_name}
chown -R "$APP_USER:$APP_USER" /var/log/${app_name}

# Save PM2 process list so it restores on reboot
pm2 save
pm2 startup systemd -u "$APP_USER" --hp "$APP_DIR" | bash

###############################################################################
# 5. nginx reverse proxy (port 80 → app port)
###############################################################################
dnf install -y nginx

cat > /etc/nginx/conf.d/${app_name}.conf <<'NGINX'
server {
    listen 80;
    server_name _;

    location /health {
        proxy_pass http://127.0.0.1:${app_port}/health;
        access_log off;
    }

    location / {
        proxy_pass         http://127.0.0.1:${app_port};
        proxy_http_version 1.1;
        proxy_set_header   Upgrade $http_upgrade;
        proxy_set_header   Connection 'upgrade';
        proxy_set_header   Host $host;
        proxy_set_header   X-Real-IP $remote_addr;
        proxy_set_header   X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_cache_bypass $http_upgrade;
    }
}
NGINX

systemctl enable nginx
systemctl start nginx

###############################################################################
# 6. CloudWatch Agent config (basic metrics)
###############################################################################
cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'CWA'
{
  "metrics": {
    "append_dimensions": { "InstanceId": "$${aws:InstanceId}" },
    "metrics_collected": {
      "mem":  { "measurement": ["mem_used_percent"], "metrics_collection_interval": 60 },
      "disk": { "measurement": ["disk_used_percent"], "metrics_collection_interval": 60, "resources": ["/"] }
    }
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          { "file_path": "/var/log/${app_name}/app.log",   "log_group_name": "/${app_name}/app",   "log_stream_name": "{instance_id}" },
          { "file_path": "/var/log/${app_name}/error.log", "log_group_name": "/${app_name}/error", "log_stream_name": "{instance_id}" }
        ]
      }
    }
  }
}
CWA

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json -s

echo "=== Bootstrap complete for ${app_name} ==="
