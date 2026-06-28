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
