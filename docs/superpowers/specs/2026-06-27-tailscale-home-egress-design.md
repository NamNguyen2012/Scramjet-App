# Home-network egress via Tailscale exit node — Design

**Date:** 2026-06-27
**Status:** Approved (pending spec review)

## Goal

Add a "home" egress option to Scramjet-App so that browsing through the proxy
exits to the internet via the user's **home public IP**. The home connection is
reached through a **Tailscale exit node** running on a Raspberry Pi Zero 2 W.

This is *egress via home IP* — normal internet browsing routed out through the
home connection — **not** reaching individual devices on the home LAN.

## Key finding: it fits the existing egress seam unchanged

The egress layer is already abstracted as "a list of SOCKS5 endpoints":

- `WIREPROXY_SOCKS` (env, comma-separated `host:port`) → `src/socksPool.js`
  parses it and round-robins; `src/socksTcpSocket.js` dials each outbound
  connection through the chosen SOCKS5 endpoint.
- Tailscale's daemon, in **userspace mode**, exposes its own SOCKS5 proxy
  (`tailscaled --socks5-server=`) whose traffic is routed through a selected
  exit node.

A Tailscale SOCKS5 endpoint (`tailscale-home:1055`) is therefore
indistinguishable, from the app's perspective, from a wireproxy sidecar
(`wireproxy1:25344`).

**No changes to `src/index.js`, `src/socksPool.js`, or `src/socksTcpSocket.js`.**

## Architecture

```
browser → SW → WASM → wisp → Fastify → RotatingSocksTCPSocket
                                              → tailscale-home:1055 (SOCKS5, userspace)
                                              → [WireGuard tunnel, Tailscale]
                                              → Pi Zero 2 W (approved exit node)
                                              → home internet → target site
```

The Tailscale node is a new docker-compose service on the existing
`scramjet-egress` network. `start.sh` gains a `home` option that writes
`WIREPROXY_SOCKS=tailscale-home:1055` into `.env`, exactly like the existing
egress choices.

### Userspace vs kernel — and the exit-node caveat

Our container only **consumes** an exit node (makes outbound connections through
it). That is the supported **userspace** SOCKS5 path:

- `TS_USERSPACE=true` (default), `TS_SOCKS5_SERVER=0.0.0.0:1055`.
- **No `NET_ADMIN`, no `/dev/net/tun`, not privileged.** Strictly less
  privileged than the wireproxy sidecars (which need `NET_ADMIN`).

> **Do NOT set `TS_USERSPACE=false` on this container.** The widely-documented
> "exit nodes need kernel networking / `TS_USERSPACE=false` / `privileged`"
> guidance applies to the machine that **advertises** the exit node — i.e. the
> **Pi**, configured natively (not in Docker) — not to a node that merely routes
> its own egress through one.

### Why not kernel mode for speed?

The userspace-vs-kernel performance difference lives on the **docker-host side**,
which is the fast end of the link. The actual bottleneck is the Pi Zero 2 W's
2.4 GHz-only WiFi (~20–40 Mbps real-world). For latency-sensitive **browsing**
(not bulk transfer) this ceiling is fine, and the host-side netstack cost is
imperceptible next to it. Userspace mode keeps the clean "just another SOCKS5
egress option" architecture and avoids privilege escalation, so it wins.

## Components

### 1. `docker-compose.yml` — new `tailscale-home` service

```yaml
  tailscale-home:
    image: tailscale/tailscale:v1.80.0   # pinned, matching repo's Node 18 / golang 1.26 convention
    container_name: tailscale-home
    hostname: scramjet-egress            # display name in TS admin console
    restart: unless-stopped
    profiles: ["home"]                   # only starts when the `home` profile is active
    environment:
      TS_AUTHKEY: ${TS_AUTHKEY:-}        # OAuth client secret (see runbook)
      TS_USERSPACE: "true"
      TS_SOCKS5_SERVER: "0.0.0.0:1055"
      TS_ACCEPT_DNS: "true"
      TS_AUTH_ONCE: "true"               # don't force re-login on every restart
      TS_STATE_DIR: "/var/lib/tailscale"
      TS_EXTRA_ARGS: "--advertise-tags=tag:scramjet --exit-node=${TS_EXIT_NODE:-} --exit-node-allow-lan-access=false"
    volumes:
      - tailscale-home-state:/var/lib/tailscale
    networks:
      - egress
```

And a named volume:

```yaml
volumes:
  tailscale-home-state:
```

Notes:
- **Exit node** is selected via `--exit-node=<pi>` inside `TS_EXTRA_ARGS`
  (no dedicated env var exists). `TS_EXIT_NODE` comes from `.env`.
- **`--advertise-tags=tag:scramjet`** is required because OAuth-client auth keys
  must be associated with a tag.
- The pinned version `v1.80.0` is a placeholder to be confirmed against the
  current stable tag at implementation time.

### 2. Compose profiles (scope-limiting change)

`tailscale-home` carries `profiles: ["home"]` so it only starts when explicitly
requested. Without this, an unauthenticated Tailscale container would try to run
(and error without `TS_AUTHKEY`) for every other egress choice.

`start.sh` passes `--profile home` to `docker compose up` only when the `home`
option is chosen; other options run compose without that profile, so behaviour
for `jp/us/nl/rotate/none` is unchanged. The wireproxy sidecars are left as-is
(no profile) to avoid altering existing behaviour beyond what this feature needs.

### 3. `start.sh` — new menu entry

Mirror the existing structure. Add to the interactive menu:

```
  6) home   Home network (Tailscale exit node via Pi)
```

Add to the `case`:

```sh
6|home)   socks="tailscale-home:1055"; profile="home" ;;
```

A `profile` shell var (empty for all existing choices) is appended to the
`docker compose up` invocation as `--profile "$profile"` only when non-empty.
This is the minimal change that keeps existing options byte-for-byte equivalent.

### 4. `.env` additions (gitignored)

```
TS_AUTHKEY=tskey-client-XXXXXXXXXXXX        # OAuth client secret
TS_EXIT_NODE=<pi-tailscale-ip-or-machine-name>
```

`.env` is already gitignored. `.env.example` gets documented placeholders.

## Latency tuning ("quickest")

1. **Direct path, not DERP relay.** Verify `tailscale status` inside the
   container shows a `direct` connection to the Pi (not `relay`). A relayed hop
   is the single biggest avoidable latency add. If the host is behind hard NAT,
   document accepting one relay hop as a fallback.
   **Codespaces caveat:** GitHub Codespaces runs behind hard Azure NAT, so the
   container→Pi path will most likely be **relayed via DERP**, not direct. This
   is expected and unavoidable in that environment; egress correctness (home IP)
   is unaffected, but browsing latency will be higher than a LAN-hosted stack.
   On a home/LAN docker host, a direct path should be achievable.
2. **DNS.** `TS_ACCEPT_DNS=true` uses tailnet DNS. For correct CDN/geo behaviour,
   resolution should reflect the home exit; document setting the exit node's DNS
   in the admin console. Fallback `1.1.1.1` (already used by wisp in
   `src/index.js`).
3. **Warm tunnel.** `restart: unless-stopped` plus Tailscale's own keepalive keep
   the WireGuard session to the Pi warm, avoiding a cold-handshake stall on the
   first request after idle.

## Tailscale admin & Pi runbook (one-time, manual)

The Pi has nothing installed yet. Steps:

### Tailnet ACL (admin console → Access controls)
- Add `tag:scramjet` under `tagOwners` (owned by your user or `autogroup:admin`).
- Grant tagged nodes permission to use the exit node (Pi).

### OAuth client (admin console → Settings → OAuth clients)
- Create a client with **`auth_keys`** write scope and the **`tag:scramjet`** tag.
- Its secret becomes `TS_AUTHKEY` in `.env`.

### Pi Zero 2 W (native install — NOT docker)
1. Install Tailscale:
   `curl -fsSL https://tailscale.com/install.sh | sh`
2. Bring up as exit node:
   `sudo tailscale up --advertise-exit-node`
3. Enable IP forwarding (required for exit-node function):
   set `net.ipv4.ip_forward=1` and `net.ipv6.conf.all.forwarding=1`.
4. **Approve the exit node** in the admin console: Machines → Pi →
   Edit route settings → enable "Use as exit node".
5. Note the Pi's Tailscale IP/name → `TS_EXIT_NODE` in `.env`.

## Verification (success criteria)

1. `docker compose --profile home up` → `tailscale-home` reaches `Running` and
   logs show it joined the tailnet (authenticated via OAuth key).
2. `docker compose exec tailscale-home tailscale status` shows the Pi as the exit
   node with a **`direct`** connection.
3. Host-side proxy check:
   `curl --socks5-hostname <docker-host>:<mapped> https://api.ipify.org`
   *(or run the curl inside a container on the `egress` network targeting
   `tailscale-home:1055`)* returns the **home public IP** — not the docker host's,
   not a wireproxy IP.
4. In the app: select `home`, browse to an IP-echo site → shows home IP; browse a
   normal site → loads correctly.
5. Switch to `jp` or `none` → egress IP changes accordingly, proving the seam
   still round-robins cleanly and the profile change didn't break existing paths.

## Deployment target: GitHub Codespaces

The stack runs inside a GitHub Codespace (not a home/LAN host). Implications:

- **Userspace mode is required, not just preferred.** Codespaces containers
  typically lack `/dev/net/tun` and the privileges kernel mode needs. The
  userspace SOCKS5 design works here unchanged; kernel mode would not.
- **Docker-in-Docker.** `./start.sh` runs `docker compose` *inside* the
  Codespace, so the devcontainer must provide a Docker daemon (the
  `docker-in-docker` devcontainer feature).
- **Port forwarding & secure context.** Codespaces forwards port 8080 over
  **HTTPS** (`https://<codespace>-8080.app.github.dev`), which satisfies
  Scramjet's secure-context / COOP-COEP requirement for service workers — no
  localhost-only caveat. The devcontainer should declare `forwardPorts: [8080]`.
- **DERP-relayed exit path.** See Latency tuning #1 — expect a relayed (not
  direct) path to the Pi from Azure-NAT'd Codespaces.
- **Secrets.** `TS_AUTHKEY` / `TS_EXIT_NODE` should be provided as **Codespaces
  secrets** rather than a committed `.env`; `start.sh` still writes
  `WIREPROXY_SOCKS` into `.env` at runtime as today.

A minimal `.devcontainer/devcontainer.json` (docker-in-docker feature +
`forwardPorts`) is added to support this. This is additive and does not change
the egress design.

## Out of scope

- Reaching individual home LAN devices (subnet-router use case).
- Rotating the home exit together with wireproxy peers (home is a distinct,
  single-endpoint choice).
- Kernel-mode networking for the consuming container.

## Files touched

| File | Change |
|------|--------|
| `docker-compose.yml` | Add `tailscale-home` service (profile `home`) + named volume |
| `start.sh` | Add `home` menu entry + conditional `--profile home` |
| `.env.example` | Document `TS_AUTHKEY`, `TS_EXIT_NODE` |
| `README.md` / `CLAUDE.md` | Document the home egress option + Pi runbook pointer |
| `.devcontainer/devcontainer.json` | New: docker-in-docker feature + `forwardPorts: [8080]` for Codespaces |

No application/source code (`src/`) changes.

## Sources

- [Tailscale — Docker configuration parameters](https://tailscale.com/docs/features/containers/docker/docker-params)
- [Tailscale — Userspace networking mode](https://tailscale.com/docs/concepts/userspace-networking)
- [containerboot command reference](https://pkg.go.dev/tailscale.com/cmd/containerboot)
