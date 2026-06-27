# Tailscale Home-Network Egress Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `home` egress option to Scramjet-App that routes proxied browsing out through the user's home public IP via a Tailscale exit node (a Raspberry Pi Zero 2 W), running the whole stack in GitHub Codespaces.

**Architecture:** A new `tailscale-home` docker-compose service runs the official Tailscale image in **userspace** mode, exposing a SOCKS5 proxy on `:1055` whose traffic exits through the Pi. This slots into the existing `WIREPROXY_SOCKS` SOCKS5 seam, so **no application/`src/` code changes** are required. `start.sh` gains a `home` menu entry; a compose `home` profile keeps the Tailscale container from starting for other egress choices. A `.devcontainer` provides docker-in-docker + port forwarding for Codespaces.

**Tech Stack:** docker-compose (profiles, YAML anchors), Tailscale `containerboot` env vars, POSIX `sh` (`start.sh`), GitHub Codespaces devcontainer (`docker-in-docker` feature), existing Node/Fastify + `socks` egress layer (unchanged).

---

## Environment & Validation Notes

**Authoring vs execution environment.** This plan is authored on a Windows machine with **no Docker**. All `docker`/`docker compose` validation steps MUST be run **inside the GitHub Codespace** (the real execution target), not on the authoring machine. Shell-only steps (editing files, the `start.sh` logic harness using `sh`) can run anywhere with a POSIX shell.

**What "test" means here.** This feature is declarative config, not application code, so there is no unit-test framework to add. The verifiable checks are:
1. `docker compose config` — proves the YAML parses and the new service/profile/volume resolve.
2. A small `sh` harness around `start.sh`'s case logic — proves menu→`WIREPROXY_SOCKS`/profile mapping.
3. The live end-to-end check (real home IP) — requires the Pi + tailnet and is the **manual runbook** in Task 7. It cannot be automated in CI.

**Commit discipline.** Commit after each task. Each commit message ends with:
```
Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>
```

---

## File Structure

| File | Responsibility | Change |
|------|----------------|--------|
| `docker-compose.yml` | Declares the `tailscale-home` service (profile `home`), named state volume | Modify |
| `start.sh` | Maps `home` menu choice → `WIREPROXY_SOCKS=tailscale-home:1055` + activates `home` profile | Modify |
| `.env.example` | Documents `TS_AUTHKEY` / `TS_EXIT_NODE` (Codespaces secrets) | Modify |
| `.devcontainer/devcontainer.json` | docker-in-docker feature + `forwardPorts: [8080]` for Codespaces | Create |
| `README.md` | User-facing: the `home` option + pointer to Pi runbook | Modify |
| `CLAUDE.md` | Architecture note: `home` egress fits the same SOCKS5 seam | Modify |
| `docs/runbooks/tailscale-home-pi.md` | One-time manual Pi + tailnet admin setup | Create |

**No `src/` changes.** `src/socksPool.js` and `src/socksTcpSocket.js` consume `tailscale-home:1055` unchanged.

---

## Task 1: Add the `tailscale-home` compose service

**Files:**
- Modify: `docker-compose.yml`

- [ ] **Step 1: Add the `tailscale-home` service after `wireproxy3`**

In `docker-compose.yml`, after the `wireproxy3:` service block (currently ending at the `volumes` mount around line 50) and **before** the top-level `networks:` key, insert:

```yaml
  # Tailscale node that egresses through a home exit node (Pi Zero 2 W).
  # Userspace mode: exposes a SOCKS5 proxy on :1055 that the Scramjet server
  # consumes exactly like a wireproxy sidecar. Only starts under the `home`
  # profile so the other egress choices don't spin up an unauthenticated TS node.
  tailscale-home:
    image: tailscale/tailscale:v1.80.0
    container_name: tailscale-home
    hostname: scramjet-egress
    restart: unless-stopped
    profiles: ["home"]
    environment:
      TS_AUTHKEY: ${TS_AUTHKEY:-}
      TS_USERSPACE: "true"
      TS_SOCKS5_SERVER: "0.0.0.0:1055"
      TS_ACCEPT_DNS: "true"
      TS_AUTH_ONCE: "true"
      TS_STATE_DIR: "/var/lib/tailscale"
      TS_EXTRA_ARGS: "--advertise-tags=tag:scramjet --exit-node=${TS_EXIT_NODE:-} --exit-node-allow-lan-access=false"
    volumes:
      - tailscale-home-state:/var/lib/tailscale
    networks:
      - egress
```

- [ ] **Step 2: Add the named volume**

At the end of `docker-compose.yml`, the file currently ends with the `networks:` block. Add a top-level `volumes:` key (sibling to `services:` and `networks:`):

```yaml
volumes:
  tailscale-home-state:
```

- [ ] **Step 3: Validate compose parses (run in Codespace)**

Run: `docker compose --profile home config`
Expected: prints the fully-resolved config with no error; the output contains `tailscale-home`, `image: tailscale/tailscale:v1.80.0`, and the `tailscale-home-state` volume. With `TS_AUTHKEY`/`TS_EXIT_NODE` unset you'll see them resolve to empty strings — that's fine for a parse check.

- [ ] **Step 4: Confirm the profile gates the service**

Run: `docker compose config --services`
Expected: lists `scramjet`, `wireproxy1`, `wireproxy2`, `wireproxy3` but **NOT** `tailscale-home` (profile-gated services are hidden without `--profile home`).

Run: `docker compose --profile home config --services`
Expected: same list **plus** `tailscale-home`.

- [ ] **Step 5: Confirm the image tag is current (run in Codespace)**

Run: `docker pull tailscale/tailscale:v1.80.0`
Expected: pulls successfully. If `v1.80.0` is not found or is stale, run `docker pull tailscale/tailscale:latest`, then `docker image inspect tailscale/tailscale:latest --format '{{ index .Config.Labels "org.opencontainers.image.version" }}'` to read the real version, and replace `v1.80.0` in `docker-compose.yml` with that pinned tag. Do **not** leave it on `latest` (repo convention pins versions).

- [ ] **Step 6: Commit**

```bash
git add docker-compose.yml
git commit -m "Add tailscale-home egress service (userspace SOCKS5, home profile)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Wire the `home` option into `start.sh`

**Files:**
- Modify: `start.sh`

`start.sh` currently builds a `socks` string from the menu choice, writes `WIREPROXY_SOCKS=$socks` to `.env`, then runs `docker compose up --build`. We add a `home` choice that also sets a `profile` variable, and pass `--profile "$profile"` only when non-empty so existing choices are unchanged.

- [ ] **Step 1: Add the `home` line to the interactive menu**

In `start.sh`, find the menu block:

```sh
	echo "  4) rotate Round-robin JP+US+NL"
	echo "  5) none   No VPN (host IP)"
	printf "Choice [1-5 or jp|us|nl|rotate|none]: "
```

Replace it with:

```sh
	echo "  4) rotate Round-robin JP+US+NL"
	echo "  5) none   No VPN (host IP)"
	echo "  6) home   Home network (Tailscale exit node via Pi)"
	printf "Choice [1-6 or jp|us|nl|rotate|none|home]: "
```

- [ ] **Step 2: Initialize the `profile` variable and add the `home` case**

Find the `case` block:

```sh
case "$choice" in
	1|jp)     socks="wireproxy1:25344" ;;
	2|us)     socks="wireproxy2:25344" ;;
	3|nl)     socks="wireproxy3:25344" ;;
	4|rotate) socks="wireproxy1:25344,wireproxy2:25344,wireproxy3:25344" ;;
	5|none)   socks="" ;;
	*) echo "Invalid choice: $choice"; echo "Usage: $0 [jp|us|nl|rotate|none]"; exit 1 ;;
esac
```

Replace it with (adds `profile=""` default, a `home` case, and `home` in the usage string):

```sh
profile=""
case "$choice" in
	1|jp)     socks="wireproxy1:25344" ;;
	2|us)     socks="wireproxy2:25344" ;;
	3|nl)     socks="wireproxy3:25344" ;;
	4|rotate) socks="wireproxy1:25344,wireproxy2:25344,wireproxy3:25344" ;;
	5|none)   socks="" ;;
	6|home)   socks="tailscale-home:1055"; profile="home" ;;
	*) echo "Invalid choice: $choice"; echo "Usage: $0 [jp|us|nl|rotate|none|home]"; exit 1 ;;
esac
```

- [ ] **Step 3: Pass the profile to `docker compose up` only when set**

Find the final two lines:

```sh
docker compose down
docker compose up --build
```

Replace with:

```sh
if [ -n "$profile" ]; then
	docker compose --profile "$profile" down
	docker compose --profile "$profile" up --build
else
	docker compose down
	docker compose up --build
fi
```

(`down` also needs the profile so the Tailscale container is included when tearing down a previous `home` run.)

- [ ] **Step 4: Write a logic harness that proves the mapping (run anywhere with `sh`)**

Create a throwaway test script `/tmp/test_start_logic.sh`:

```sh
#!/bin/sh
# Exercises start.sh's choice->socks/profile mapping WITHOUT invoking docker.
# We source a trimmed copy: stub `docker` so the compose calls are no-ops and
# we can assert on the .env contents + chosen profile.
set -e
cd "$(dirname "$0")"
WORK="$(mktemp -d)"
cp /workspaces/Scramjet-App/start.sh "$WORK/start.sh"   # adjust path if needed
cd "$WORK"
# Stub docker so `docker compose ...` does nothing and succeeds.
mkdir bin
cat > bin/docker <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x bin/docker
export PATH="$WORK/bin:$PATH"

check() {
	choice="$1"; expect_socks="$2"
	./start.sh "$choice" >/dev/null 2>&1
	got="$(grep '^WIREPROXY_SOCKS=' .env | cut -d= -f2-)"
	if [ "$got" = "$expect_socks" ]; then
		echo "PASS $choice -> '$got'"
	else
		echo "FAIL $choice -> '$got' (expected '$expect_socks')"; exit 1
	fi
}

check jp     "wireproxy1:25344"
check us     "wireproxy2:25344"
check nl     "wireproxy3:25344"
check rotate "wireproxy1:25344,wireproxy2:25344,wireproxy3:25344"
check none   ""
check home   "tailscale-home:1055"
echo "ALL PASS"
```

- [ ] **Step 5: Run the harness and verify it fails BEFORE... wait, it should PASS now**

Run: `sh /tmp/test_start_logic.sh`
Expected: six `PASS` lines ending in `ALL PASS`. (Because this is config not TDD, the harness validates the just-written mapping rather than driving it red-first. If any line `FAIL`s, the `case` edit in Step 2 is wrong — fix and re-run.)

- [ ] **Step 6: Commit**

```bash
git add start.sh
git commit -m "start.sh: add 'home' egress choice + compose profile plumbing

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Document env vars in `.env.example`

**Files:**
- Modify: `.env.example`

- [ ] **Step 1: Append Tailscale section**

At the end of `.env.example` (after the `# PORT=8080` block), append:

```
# --- Home-network egress (Tailscale exit node) ---
# Only needed when using the `home` option in ./start.sh.
# In GitHub Codespaces, set these as Codespaces SECRETS (Settings -> Secrets ->
# Codespaces), NOT here -- this file is committed. start.sh still writes
# WIREPROXY_SOCKS into .env; these two are read from the environment by
# docker-compose.
#
# TS_AUTHKEY: a Tailscale OAuth client secret (scope auth_keys, tag tag:scramjet).
# TS_EXIT_NODE: the Pi's Tailscale IP or MagicDNS name (the approved exit node).
#
# TS_AUTHKEY=tskey-client-XXXXXXXXXXXXXXXX
# TS_EXIT_NODE=100.x.y.z
```

- [ ] **Step 2: Verify no real secret was committed**

Run: `grep -nE 'tskey-(auth|client)-[A-Za-z0-9]{8,}' .env.example`
Expected: matches only the commented `tskey-client-XXXX...` placeholder line — no real key. If a real key appears, remove it before committing.

- [ ] **Step 3: Commit**

```bash
git add .env.example
git commit -m "Document TS_AUTHKEY/TS_EXIT_NODE for home egress (Codespaces secrets)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Add the Codespaces devcontainer

**Files:**
- Create: `.devcontainer/devcontainer.json`

- [ ] **Step 1: Create the devcontainer**

Create `.devcontainer/devcontainer.json`:

```json
{
	"name": "Scramjet-App",
	"image": "mcr.microsoft.com/devcontainers/base:ubuntu",
	"features": {
		"ghcr.io/devcontainers/features/docker-in-docker:2": {},
		"ghcr.io/devcontainers/features/node:1": {
			"version": "18"
		}
	},
	"forwardPorts": [8080],
	"portsAttributes": {
		"8080": {
			"label": "Scramjet",
			"onAutoForward": "notify"
		}
	},
	"postCreateCommand": "corepack enable"
}
```

- [ ] **Step 2: Validate JSON (run anywhere with node)**

Run: `node -e "JSON.parse(require('fs').readFileSync('.devcontainer/devcontainer.json','utf8')); console.log('valid json')"`
Expected: `valid json`

- [ ] **Step 3: Sanity-check the docker-in-docker feature reference**

The feature id `ghcr.io/devcontainers/features/docker-in-docker:2` is the canonical published feature. Confirm spelling matches exactly (no typos like `docker-in-docker:1` or `dind`). Visual check only.

- [ ] **Step 4: Commit**

```bash
git add .devcontainer/devcontainer.json
git commit -m "Add Codespaces devcontainer (docker-in-docker, node 18, forward 8080)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: Write the one-time Pi + tailnet runbook

**Files:**
- Create: `docs/runbooks/tailscale-home-pi.md`

- [ ] **Step 1: Create the runbook**

Create `docs/runbooks/tailscale-home-pi.md`:

```markdown
# Home egress setup — Tailscale exit node on a Pi Zero 2 W

One-time manual setup so Scramjet's `home` option can egress through your home
public IP. You do these steps by hand; the repo only ships the docker/app side.

## 1. Tailnet ACL (admin console -> Access controls)

Add the tag and allow tagged nodes to use the exit node:

```jsonc
{
  "tagOwners": {
    "tag:scramjet": ["autogroup:admin"]
  }
  // Ensure your ACL grants tag:scramjet the ability to route through the Pi.
  // Default "allow all" ACLs already permit this; tighten as desired.
}
```

## 2. OAuth client (admin console -> Settings -> OAuth clients)

- Create a client with the **`auth_keys`** write scope.
- Attach the tag **`tag:scramjet`**.
- Copy the client secret -> this is `TS_AUTHKEY`.
- In Codespaces: Settings -> Secrets -> Codespaces -> add `TS_AUTHKEY`.

## 3. Pi Zero 2 W (native install, NOT docker)

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --advertise-exit-node
```

Enable IP forwarding (required for exit-node function):

```bash
echo 'net.ipv4.ip_forward = 1'        | sudo tee /etc/sysctl.d/99-tailscale.conf
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee -a /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf
```

## 4. Approve the exit node

Admin console -> Machines -> (the Pi) -> Edit route settings ->
enable **"Use as exit node"**.

## 5. Record the exit node address

Note the Pi's Tailscale IP (`100.x.y.z`) or MagicDNS name -> set as
`TS_EXIT_NODE` (Codespaces secret).

## Notes

- The **Pi** uses kernel networking natively; this is the machine that
  *advertises* the exit node. The dockerized `tailscale-home` container only
  *consumes* it and stays in userspace mode (`TS_USERSPACE=true`). Do not set
  `TS_USERSPACE=false` on the container.
- From Codespaces (Azure NAT) the path to the Pi is usually **DERP-relayed**,
  not direct. Egress IP is still your home IP; latency is just higher than a
  LAN-hosted stack.
```

- [ ] **Step 2: Commit**

```bash
git add docs/runbooks/tailscale-home-pi.md
git commit -m "Add Pi/tailnet runbook for home egress setup

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 6: Update README and CLAUDE.md

**Files:**
- Modify: `README.md`
- Modify: `CLAUDE.md`

- [ ] **Step 1: Find where egress options are described in README**

Run: `grep -n -iE 'egress|start\.sh|jp\|us\|nl|wireproxy' README.md | head -20`
Expected: locates the section listing `./start.sh {jp|us|nl|rotate|none}`. Note the line range.

- [ ] **Step 2: Add the `home` option to that README section**

In the located section, add a `home` bullet alongside the existing options and a one-line pointer to the runbook. Use wording consistent with the surrounding text, e.g.:

```markdown
- `home` — route egress through your home public IP via a Tailscale exit node
  (Raspberry Pi). One-time setup: see
  [`docs/runbooks/tailscale-home-pi.md`](docs/runbooks/tailscale-home-pi.md).
  Requires `TS_AUTHKEY` and `TS_EXIT_NODE` (Codespaces secrets).
```

Also update any literal usage string `./start.sh {jp|us|nl|rotate|none}` in README to `./start.sh {jp|us|nl|rotate|none|home}`.

- [ ] **Step 3: Update the CLAUDE.md "Egress IP Rotation" section**

In `CLAUDE.md`, find the `## Egress IP Rotation` section. After the existing bullets (ending with the `start.sh` bullet), add:

```markdown
- **Home egress (`home` option):** `tailscale-home` compose service (profile
  `home`) runs Tailscale in userspace mode, exposing SOCKS5 on `:1055` routed
  through a home Tailscale exit node (Pi). It plugs into the same
  `WIREPROXY_SOCKS` seam as the wireproxy sidecars — no `src/` changes. Auth via
  `TS_AUTHKEY` (OAuth) + `TS_EXIT_NODE`. Runs the stack in GitHub Codespaces
  (`.devcontainer/`). Setup runbook: `docs/runbooks/tailscale-home-pi.md`.
```

Also update the `start.sh` description line near the top of CLAUDE.md (`./start.sh {jp|us|nl|rotate|none}`) to include `|home`.

- [ ] **Step 4: Verify both docs mention home and the runbook link resolves**

Run: `grep -rn 'tailscale-home-pi.md' README.md CLAUDE.md && test -f docs/runbooks/tailscale-home-pi.md && echo "link target exists"`
Expected: shows the link in both files (README at minimum) and prints `link target exists`.

- [ ] **Step 5: Commit**

```bash
git add README.md CLAUDE.md
git commit -m "Document home egress option in README and CLAUDE.md

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 7: End-to-end verification (manual, requires Pi + tailnet)

This task cannot be automated — it needs the live Pi exit node, a real tailnet,
and `TS_AUTHKEY`/`TS_EXIT_NODE` set as Codespaces secrets. Run it in the
Codespace after Tasks 1–6 are merged and the Pi runbook (Task 5 doc) is done.

- [ ] **Step 1: Bring up the home stack**

Run: `./start.sh home`
Expected: writes `WIREPROXY_SOCKS=tailscale-home:1055` to `.env`, then
`docker compose --profile home up --build` starts `scramjet` + the three
wireproxy sidecars + `tailscale-home`.

- [ ] **Step 2: Confirm the Tailscale node authenticated and picked the exit node**

Run: `docker compose --profile home exec tailscale-home tailscale status`
Expected: the node is logged in (tagged `tag:scramjet`); the Pi appears and is
selected as the exit node. Note whether the Pi connection is `direct` or
`relay` (DERP relay is expected/acceptable from Codespaces).

- [ ] **Step 3: Prove egress is the home IP (from inside the egress network)**

Run:
```bash
docker compose --profile home run --rm --entrypoint sh tailscale-home -c \
  "apk add --no-cache curl >/dev/null 2>&1 || true; \
   curl -s --socks5-hostname tailscale-home:1055 https://api.ipify.org"
```
Expected: prints your **home public IP** (the IP your home ISP shows), not the
Codespace/Azure IP and not a wireproxy provider IP.

> If the Tailscale image lacks `apk`/`curl`, instead run a tiny throwaway
> curl container on the same network:
> `docker run --rm --network scramjet-egress curlimages/curl:latest -s --socks5-hostname tailscale-home:1055 https://api.ipify.org`

- [ ] **Step 4: Browser check via the forwarded port**

Open the Codespaces-forwarded `8080` URL (`https://<codespace>-8080.app.github.dev`).
In the Scramjet UI, browse to an IP-echo site (e.g. `https://api.ipify.org` or
`https://ifconfig.me`).
Expected: shows the **home public IP**. Then browse a normal site (e.g. a news
homepage) → loads and renders correctly through the proxy.

- [ ] **Step 5: Prove the seam still rotates (regression check)**

Run: `./start.sh jp` then repeat the browser IP-echo check.
Expected: egress IP is now the JP wireproxy IP, **not** the home IP — proving the
`home` profile addition didn't break the existing wireproxy paths.

Run: `./start.sh none` and IP-echo again.
Expected: shows the Codespace/host IP (rotation disabled).

- [ ] **Step 6: Record results**

No code change. In the PR description, paste the observed IPs for steps 3/4/5
(redact to /16 if you prefer) and whether the Pi path was `direct` or `relay`.

---

## Self-Review

**Spec coverage** (checked against `2026-06-27-tailscale-home-egress-design.md`):

| Spec item | Task |
|-----------|------|
| `tailscale-home` userspace SOCKS5 service, profile `home`, named volume | Task 1 |
| Exit node via `--exit-node` in `TS_EXTRA_ARGS`, `--advertise-tags`, `TS_AUTH_ONCE` | Task 1 |
| Pinned image version (not `latest`) | Task 1 Step 5 |
| `start.sh` `home` menu entry + conditional `--profile home` | Task 2 |
| Existing choices unchanged (regression) | Task 2 harness + Task 7 Step 5 |
| `.env` additions documented, Codespaces secrets | Task 3 |
| `.devcontainer` (docker-in-docker, forwardPorts 8080) | Task 4 |
| Pi/tailnet runbook (ACL, OAuth, exit-node approval, IP forwarding) | Task 5 |
| README + CLAUDE.md docs | Task 6 |
| No `src/` changes | (enforced — no task touches `src/`) |
| Verification: container running, `direct`/relay, home-IP curl, browser, rotation | Task 7 |
| DERP-relay caveat / userspace-required for Codespaces | Task 5 doc + Task 7 Step 2 |
| Userspace-not-kernel for the consuming container | Task 1 env + Task 5 doc note |

No gaps found.

**Placeholder scan:** No "TBD/TODO/handle edge cases" left. The one intentionally
deferred value (`v1.80.0`) has an explicit resolution procedure in Task 1 Step 5.

**Type/name consistency:** `tailscale-home` (service), `tailscale-home:1055`
(socks endpoint), `tailscale-home-state` (volume), profile `home`, `TS_AUTHKEY`,
`TS_EXIT_NODE`, `tag:scramjet` — used identically across Tasks 1, 2, 3, 5, 6, 7.

**TDD-shape note:** This is declarative config, so Task 2's harness validates the
mapping rather than driving it red-first; this deviation from strict TDD is called
out in the step and is appropriate for non-code config changes.
```
