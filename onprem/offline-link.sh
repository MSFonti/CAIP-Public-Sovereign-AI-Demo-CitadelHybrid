#!/usr/bin/env bash
# =============================================================================================
# Simulated WAN outage of the hospital data centre (Linux Docker hosts, e.g. the optional VM).
# Blocks every connection that containers on the "wan" bridge INITIATE towards the outside
# (API Management configuration endpoint, Application Insights, Azure OpenAI ...), including
# connections that are already open. Replies to inbound calls (clinic app -> gateway :8080)
# keep working, so the local gateway stays reachable and keeps serving C3 from its last config.
#
#   sudo ./offline-link.sh cut       # link down
#   sudo ./offline-link.sh restore   # link up again
#   sudo ./offline-link.sh status
#
# Docker Desktop (Windows/macOS): use "docker network disconnect" instead (see scripts/demo.*)
# or simply switch off the laptop's Wi-Fi.
# =============================================================================================
set -euo pipefail

BRIDGE="${CITADEL_WAN_BRIDGE:-br-citadel-wan}"
RULE=(-i "$BRIDGE" ! -o "$BRIDGE" -m conntrack --ctdir ORIGINAL -j REJECT)

if [[ $EUID -ne 0 ]]; then
  echo "Bitte mit sudo ausführen." >&2
  exit 1
fi
if ! iptables -nL DOCKER-USER >/dev/null 2>&1; then
  echo "Chain DOCKER-USER nicht gefunden (läuft Docker mit iptables?)." >&2
  exit 1
fi

case "${1:-status}" in
  cut)
    iptables -C DOCKER-USER "${RULE[@]}" 2>/dev/null || iptables -I DOCKER-USER 1 "${RULE[@]}"
    echo "WAN-Link GETRENNT (Bridge ${BRIDGE})."
    ;;
  restore)
    while iptables -C DOCKER-USER "${RULE[@]}" 2>/dev/null; do
      iptables -D DOCKER-USER "${RULE[@]}"
    done
    echo "WAN-Link wiederhergestellt."
    ;;
  status)
    if iptables -C DOCKER-USER "${RULE[@]}" 2>/dev/null; then echo "offline"; else echo "online"; fi
    ;;
  *)
    echo "Verwendung: $0 cut|restore|status" >&2
    exit 1
    ;;
esac
