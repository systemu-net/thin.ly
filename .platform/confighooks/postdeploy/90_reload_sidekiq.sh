#!/usr/bin/env bash
# EB refreshes the environment file for config-only deployments, but not
# our systemd worker. Keep scheduled posts on the same flags as the web app.
set -euo pipefail

systemctl restart sidekiq.service
exec bash /var/app/current/.platform/hooks/postdeploy/99_verify_sidekiq.sh
