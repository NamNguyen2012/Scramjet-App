#!/bin/sh
# Scramjet launcher.
#
# Interactive:    ./start.sh
# Non-interactive: ./start.sh {jp|us|mx|rotate|none|home}
#
# Either way, picks an egress profile, writes WIREPROXY_SOCKS into .env,
# then brings up the docker-compose stack (Scramjet on :8080). The egress
# sidecars start per compose profile: jp/us/mx/rotate -> "vpn" (WireGuard
# sidecars), home -> "home" (Tailscale exit node), none -> Scramjet only.

set -e

cd "$(dirname "$0")"

choice="$1"

if [ -z "$choice" ]; then
	echo "Pick egress:"
	echo "  1) jp     JP (peer1)"
	echo "  2) us     US (peer2)"
	echo "  3) mx     MX (peer3)"
	echo "  4) rotate Round-robin JP+US+MX"
	echo "  5) none   No VPN (host IP)"
	echo "  6) home   Home network (Tailscale exit node via Pi)"
	printf "Choice [1-6 or jp|us|mx|rotate|none|home]: "
	read -r choice
fi

profile=""
case "$choice" in
	1|jp)     socks="wireproxy1:25344"; profile="vpn" ;;
	2|us)     socks="wireproxy2:25344"; profile="vpn" ;;
	3|mx)     socks="wireproxy3:25344"; profile="vpn" ;;
	4|rotate) socks="wireproxy1:25344,wireproxy2:25344,wireproxy3:25344"; profile="vpn" ;;
	5|none)   socks="" ;;
	6|home)   socks="tailscale-home:1055"; profile="home" ;;
	*) echo "Invalid choice: $choice"; echo "Usage: $0 [jp|us|mx|rotate|none|home]"; exit 1 ;;
esac

echo "WIREPROXY_SOCKS=$socks" > .env
echo "==> Egress: ${socks:-host IP (no VPN)}"
echo "==> Bringing up stack (Scramjet on http://localhost:8080)"

# Tear down every profile so switching egress (e.g. home -> jp) doesn't leave
# the previous choice's containers running. Then bring up only the selected one.
docker compose --profile vpn --profile home down

if [ -n "$profile" ]; then
	docker compose --profile "$profile" up --build
else
	docker compose up --build
fi
