---
name: secure-deployment
description: >-
  Use when deploying an application to a server or container host, hardening or auditing a Linux host, configuring TLS and ingress, the outbound mail stack, DNS records, or responding to a security incident on a running system. Carries the phase-ordered deploy workflow and the pre-deploy and post-deploy verification checks.
metadata:
  version: "1.0"
---

# Secure deployment

## When to use

Use when:

- deploying an application to a server, VPS, or container host
- hardening or auditing a Linux host
- configuring an ingress reverse proxy, TLS certificates, or the outbound mail stack
- setting or verifying DNS records (A, MX, TXT, CNAME)
- responding to a security incident on a running system
- auditing drift on a host already in production

Do not use when:

- a routine code change carries no deployment, release, or infrastructure component
- the question is about one application's behaviour (framework, API, bug) and touches no server
- a single application question would otherwise pull in a full host audit — audit the application, not the host

## Two rules that never bend

**1. Set the mode where the file is created.** The mode of a new file is its creation mode (`0666` for `>` and `touch`) masked by the process umask; a default ACL on the parent directory overrides the umask; an existing file keeps the mode it already has — truncating it changes content, never permissions. SSH contributes only the inherited umask: it masks group and other write on the daemon side, but it does not set the mode. Write to a temporary name and rename it into place, so the wrong mode never exists at all:

```
WRONG  cat .env | ssh deploy@host "cat > /srv/app/.env"
RIGHT  cat .env | ssh deploy@host "umask 077 && cat > /srv/app/.env.new && mv -f /srv/app/.env.new /srv/app/.env"
```

`mv` inside one filesystem is `rename(2)`: atomic, it carries the mode of the source file, and it replaces a pre-existing file whose mode is wrong. `umask 077` alone does not repair a file that already exists, and it is ignored where the parent directory carries a default ACL. For a single file, `install -m 600 <source> <path>` sets the mode explicitly.

A supervised daemon writes under its own umask: a systemd unit defaults to `UMask=0022`, so the files it re-creates land at 0644 whatever umask the starting shell had. Set `UMask=0077` in the unit.

Set the containing directory to 700 as well, so no other account can reach the secret by another path. When the deploy account writes a secret the runtime account reads, the directory is 750 with a group that holds only the runtime account, and the secret is 600 owned by the runtime account — no other account can traverse the directory either way. Secrets must never transit through a location another account can read.

**2. Stop and ask.** Before any of these, stop and ask:

- a change to a shared resource's behaviour (an ingress vhost, a shared default site, a firewall rule, a service another application depends on)
- anything destructive to something you did not create (removing a configuration, deleting a volume, dropping a database)
- a restart or reconnect of a service carrying live traffic
- a DNS or provider-console change you cannot verify yourself

Surface the trade-off in two sentences, list the alternatives, let the operator choose. "Fix it" never means "do the aggressive thing".

## The deploy workflow

Run the phases in order. Each has an entry condition; do not start a phase before its entry condition is met.

| Phase | Entry condition |
|---|---|
| 0. Inventory the host | Always, before any change |
| 1. Build the artifact | Source builds and its checks pass |
| 2. Accounts and directories | Host inventoried; neither account exists |
| 3. Transfer the artifact | Directories exist and are owned correctly |
| 4. Stage the release | Artifact transferred; previous release still on disk |
| 5. Install configuration and secrets | Release staged; no secret on disk yet |
| 6. Activate the release | Configuration and secrets in place with correct mode |
| 7. Ingress and TLS | Process running and answering on loopback |
| 8. Mail and DNS | Domain confirmed to resolve to this host |
| 9. Verify | Every phase above complete |

**Why the order matters.** You cannot configure TLS for a virtual host you have not confirmed exists — a name collision silently routes another application's traffic to yours. You must not overwrite a co-tenant's vhost, so the inventory comes first. Secrets must never transit through a world-readable location, so the mode is set at write time rather than corrected afterwards. The DNS precondition for a certificate depends on the challenge type — a `http-01` certificate needs the name to resolve to this host, a `dns-01` certificate does not — so the challenge type is confirmed before Phase 7 and the records are published by a human in Phase 8. A release is only known-good if nothing in it changed, so the new release is staged beside the old one and activated by a switch rather than over the top of it. Each phase's output is the next phase's input; skipping one leaves a gap that only shows up in production.

### Phase 0 — Inventory the host (read-only)

Entry: always, before touching anything.

```bash
ssh <user>@<host> "
  uname -a; cat /etc/os-release | head -3
  systemctl list-units --type=service --state=running --no-pager
  docker ps --format '{{.Names}}: {{.Ports}}'
  ls /etc/nginx/sites-enabled/; ss -tlnp; certbot certificates 2>/dev/null
  df -h / | tail -1; free -h | head -2
"
```

Treat every other application on the host as read-only. Do not chmod, chown, restart, or reconfigure anything the inventory found.

Never in this phase: install anything, change a service, or open a firewall port.

### Phase 1 — Build the artifact

Entry: source builds and its own checks pass.

Build the artifact from an explicit list of selected outputs — the built artifact, the lockfile, the migration set, the configuration templates. Never archive the project directory minus an exclusion list: a denylist fails open, so anything nobody remembered to exclude ships. A selection list fails closed: anything nobody listed is not in the artifact.

```bash
tar -czf /tmp/app-build.tar.gz -C <project-dir> \
    dist/ \
    package-lock.json \
    migrations/ \
    config/*.example
```

List every path the release needs and nothing else. Read the archive back before shipping it, because the list is the only control on what travels:

```bash
tar -tzf /tmp/app-build.tar.gz
```

Never in this phase: put a secret in the artifact, name a secret path in the selection list, or unpack it on a shared host before the accounts and directories exist.

### Phase 2 — Accounts and directories

Entry: host inventoried; neither account exists yet.

Two accounts, two jobs. The **runtime account** runs the service and never logs in. The **deploy account** transfers and activates releases and never runs the service.

```bash
# Runtime account — runs the service, never logs in
useradd -r -s /usr/sbin/nologin -d /srv/<app> <runtime-user>
usermod -L <runtime-user>

# Deploy account — real shell, key-only authentication
useradd -m -s /bin/bash -d /home/<deploy-user> <deploy-user>

# Layout
install -d -m 755 -o <deploy-user> -g <group> /srv/<app>
install -d -m 750 -o <deploy-user> -g <group> /srv/<app>/releases
install -d -m 750 -o <deploy-user> -g <runtime-group> /srv/<app>/etc
```

The runtime account holds no usable password (`usermod -L`) and no authorized key. With no credential it cannot log in at all.

**Login is decided by the credential and the sshd configuration, not by the shell.** `sshd_config(5)` has no directive keyed on the login shell. A `nologin` shell makes every session fail once it is attempted, but it is not an authentication gate; a real shell does not by itself grant an interactive login. What decides is whether the account holds a usable credential (a password or an authorized key) and the sshd directives — `PasswordAuthentication`, `PubkeyAuthentication`, `PermitRootLogin`, `AllowUsers`/`DenyUsers`/`AllowGroups`/`DenyGroups`, `Match` blocks, `ForceCommand`, `PermitTTY` — plus PAM (`pam_nologin` blocks non-root sessions while `/etc/nologin` exists).

Restrict the deploy account in sshd itself, so the restrictions live in the authentication layer rather than in the account's shell:

```
AllowUsers <deploy-user>
PasswordAuthentication no
PubkeyAuthentication yes

Match User <deploy-user>
    PermitTTY no
    ForceCommand internal-sftp
```

`Match` applies only to the named user, `PermitTTY no` denies a terminal, and `ForceCommand internal-sftp` confines the session to file transfer, so a stolen deploy key cannot open a shell. Drop the `Match` block when the account must also run deploy commands; keep it when the account only moves files. With `ForceCommand internal-sftp` in force the transfer runs over the SFTP subsystem — the legacy remote-shell copy does not work. Add the deploy account to an existing `AllowUsers` list rather than replacing it, or every other administrator locks themselves out.

The audit's shell-account rule must report no account beyond the reviewed deploy account and the base system accounts. A runtime account holding a shell is a finding, not a format difference.

Never in this phase: give the runtime account a real shell, a usable password, or an authorized key; give the deploy account sudo; run the application as root; use mode 777; or reuse an account or directory that belongs to another application.

### Phase 3 — Transfer the artifact

Entry: Phase 2 complete.

```bash
scp -i <key> /tmp/app-build.tar.gz <deploy-user>@<host>:/tmp/
```

Never in this phase: transfer a secret file — secrets are configured on the host in Phase 5.

### Phase 4 — Stage the release

Entry: the artifact is transferred and the previous release is still on disk.

Extract into a new versioned release directory. Never extract over the live tree: an in-place extraction mutates the running application, so a failure leaves a half-deployed service serving traffic.

```bash
RELEASE="/srv/<app>/releases/<release-id>"
install -d -m 750 -o <runtime-user> -g <group> "$RELEASE"
tar -xzf /tmp/app-build.tar.gz -C "$RELEASE"
chown -R <runtime-user>:<group> "$RELEASE"
chmod -R go-w "$RELEASE"
rm -f /tmp/app-build.tar.gz
```

**The release directory is the unit, not the file.** A staged release is immutable: never edit one in place, because the previous release is only known-good if nothing in it changed. Keep the previous release directory on disk and record its id — it is the rollback target.

Never in this phase: extract over the live directory, edit a staged release in place, or delete the previous release before the new one passes its checks.

### Phase 5 — Install configuration and secrets

Entry: release staged; no secret is on disk yet.

Write the secret under a temporary name and rename it into place, so no window exists in which it carries the wrong mode:

```bash
ssh <deploy-user>@<host> "umask 077 && cat > /srv/<app>/etc/.env.new && \
  mv -f /srv/<app>/etc/.env.new /srv/<app>/etc/.env && \
  chown <runtime-user>:<group> /srv/<app>/etc/.env && \
  chmod 600 /srv/<app>/etc/.env"
```

`chown` and `chmod` after the rename change the owner and the mode of an existing file; they never change its content, so the secret is never truncated by a mode fix.

Never in this phase: create the secret file at its final name and fix the mode afterwards — the wrong mode exists in between; inline a secret into a compose `environment:` block; or print a secret value into a log, a command transcript, or a report.

### Phase 6 — Activate the release

Entry: the release is staged, its configuration and secrets are in place with the correct mode, and the previous release is still on disk.

Activate by switching a symlink. `mv` within one directory is `rename(2)`, so the switch is atomic: a request either reaches the previous release or the new one, never a mixture of the two.

```bash
cd /srv/<app>
ln -sfn "releases/<new-release>" current.tmp
mv -T current.tmp current          # rename(2): atomic switch
systemctl restart <service>
```

The process runs as the runtime account, binds to loopback, and takes its environment from the secret file rather than from a shell.

Verify the environment reload semantics of your supervisor: many re-read the environment only on a fresh start, not on a restart, so a changed variable silently stays stale. If a changed variable has no effect after a restart, do a stop and a start.

**Rollback.** When the health check or the smoke test fails, switch back to the known-good release and restart. The failed release stays on disk for inspection — the evidence of what broke is what makes the next attempt different.

```bash
cd /srv/<app>
ln -sfn "releases/<known-good-release>" current.tmp
mv -T current.tmp current
systemctl restart <service>
```

Never in this phase: run the process as root, bind it to a public address, let the application and the ingress both hold a public port, or delete the previous release before the new one has passed its checks.

### Phase 7 — Ingress and TLS

Entry: the process is running and answering on loopback; the DNS precondition for the chosen certificate challenge is met.

**The DNS precondition depends on the challenge type** (RFC 8555 §8.3 and §8.4; RFC 8737):

| Challenge | What the authority does | What must be true |
|---|---|---|
| `http-01` | Fetches `http://<domain>/.well-known/acme-challenge/<token>` on port 80 | The domain must publicly resolve to this host |
| `dns-01` | Queries a TXT record in the domain's DNS zone and compares it with the token | Control of the DNS zone; no route to the host |
| `tls-alpn-01` | Completes a handshake carrying a special certificate on port 443 | The domain must resolve to this host |

When the host is not publicly reachable — behind a port forward, on a private address, or behind a firewall that admits only the authority's probe — use `dns-01`: it needs DNS-zone control, not a route to the host. It is also the only challenge that can issue a wildcard certificate.

One configuration file per domain, an explicit `server_name` on every block, a catch-all default server that refuses unknown hosts, TLS 1.2 or newer with a modern cipher set, HSTS, OCSP stapling where available, and no server version in the response headers. Run the configuration syntax test before every reload.

Never in this phase: run the certificate client without naming the domain — a bare invocation offers every name in the host's ingress configuration for selection onto one certificate, so it can cover the wrong hosts. Never overwrite another application's configuration, and never remove a shared default site without confirming what it serves.

Details and the external probe matrix: [references/nginx-tls.md](references/nginx-tls.md).

### Phase 8 — Outbound mail and DNS

Entry: the domain resolves to this host and the ingress serves it.

Configure the mail stack, sign outbound mail, publish the DNS records. SPF ends in a hard fail once the sending sources are known; DKIM signs with the correct selector and a signing mode; DMARC starts in reporting-only mode with an aggregate reporting address, then stages the enforcement through `p` and the `t` tag; reverse DNS matches the sending hostname.

One address has one reverse-DNS record, so on a host running several applications, mail sending is a host-level decision, not a per-application one.

The DNS zone is usually managed in a different console from the server. The deliverable of this phase is a precise, verifiable list of the records a human must set — type, name, value, priority, TTL — with the command that confirms each one.

Details: [references/mail-and-dns.md](references/mail-and-dns.md).

### Phase 9 — Verify

Entry: all previous phases complete.

Run the post-deploy checks: the secret and permission checks again, the port-exposure check again, the service and container inventory, certificate expiry, the ingress syntax test, and the external TLS probes. Every finding must flip to clean before the deploy is called done.

Details: [references/pre-deploy-checks.md](references/pre-deploy-checks.md).

## Pre-deploy checks

Run these before the deploy touches the host. Every command is expected to produce empty or correct output.

```bash
# World-readable secret files — must be empty
find /srv /opt -name '.env*' -not -name '*.example' -perm /o+r

# Likely keys in configuration files — must be empty
find /srv /opt \( -name '*.json' -o -name '*.yml' -o -name '*.yaml' \) \
  -exec grep -lE 'api[_-]?key|secret|token|BEGIN [A-Z ]*PRIVATE KEY' {} \; 2>/dev/null

# Wildcard-bound sockets — the ingress may hold these; every application port must be loopback
ss -tlnp | grep -E '(0\.0\.0\.0|\[::\]|\*):[^ *]'

# Running services and containers
systemctl list-units --type=service --state=running --no-pager
docker ps --format '{{.Names}}: {{.Status}}: {{.Ports}}'

# Certificate expiry
certbot certificates 2>/dev/null | grep -E 'Certificate Name|Expiry Date'

# Ingress configuration syntax — before any reload
nginx -t
```

Also confirm on the host before deploying: the application directory mode is 700 or 755 and never 777, the process does not run as root, SSH denies root login with a password, and the only account holding a shell is the reviewed deploy account. The full audit harness, the code-level greps, and the fixes for common findings are in [references/pre-deploy-checks.md](references/pre-deploy-checks.md).

## Container hardening

Apply to every container in the deployment:

```yaml
services:
  app:
    image: <registry>/<image>@sha256:<digest>
    user: "<uid>:<gid>"
    read_only: true
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    cap_add:
      - NET_BIND_SERVICE
    mem_limit: 512m
    cpus: 1.0
    env_file:
      - .env
    ports:
      - "127.0.0.1:<host-port>:<container-port>"
```

- Run as a non-root user; `user:` overrides the image's own.
- Drop all capabilities and add back only the one the container actually needs.
- Set `no-new-privileges` so a process cannot gain privileges through a setuid binary.
- Set resource limits so one container cannot exhaust the host.
- Keep secrets in files referenced by `env_file`, never inline in the compose file.
- No application port may be reachable from a public interface except through the ingress. Exposure is set by four things together — the publish mapping, the bind address, the network mode, and the firewall path — not by the bind address alone. `--network host` publishes nothing and hands the container the host's interfaces, so the container's own bind address is the whole exposure. A container bound to 127.0.0.1 inside its own network namespace is unreachable through `-p` at all. A published port is translated to the container address before the host's input-path firewall sees the packet, so the filter belongs in the container forwarding chain or the firewall's container zone, not in the host's input rules.
- Pin the digest in production: `<registry>/<image>@sha256:<digest>`. A digest is a content identifier and is immutable by construction. A tag is a re-pointable pointer — one manifest may carry zero, one, or many tags — so a tag can be moved to different content under the same name with no change on your side.
- A specific version tag is acceptable in development; `:latest` is not acceptable anywhere, because it is a moving pointer and a restart can change the running code with no change in the configuration.
- Pinning a digest forgoes security patches until the digest is bumped. Automate the bump — resolve the digest for the same tag on a schedule, update the pin, deploy — or schedule the bumps by hand. A digest that never moves is a digest that never receives a patch.
- Keep both ignore files covering the secret files: the version-control ignore file (`.gitignore`) and the container build ignore file (`.dockerignore`) must exclude the secret file and its variants. A secret left in the version-control ignore file but not in the build ignore file ends up baked into an image layer.

## Ingress and TLS

- One server block per domain, in its own configuration file, with an explicit `server_name` on every block.
- A catch-all default server that refuses unknown hosts by closing the connection, so a request with a wrong or absent Host header never reaches an application.
- TLS 1.2 and 1.3 only, with a modern cipher set; HSTS with a long max-age.
- OCSP stapling on where the chain supports it.
- No server version in the response headers.
- Certificate renewal automated, and expiry monitored before it becomes an outage.
- Never run the certificate client without naming the domain.
- The protocol probe classifies each version as accepted, rejected, or inconclusive. A probe that never reached the server is inconclusive, not a rejection: a modern client cannot offer TLS 1.0 or 1.1 at the default security level, and a line reading "TLS 1.0 rejected" must come from a probe that saw the server's alert.
- The negotiated protocol, cipher and key-exchange group come from a completed handshake — the `New, TLSv...` line and `Server Temp Key:`. A verify code other than 0 is a trust result, not a protocol failure: re-run against the anchor that signed the chain before calling it a finding.

Configuration, renewal, and the external probe matrix: [references/nginx-tls.md](references/nginx-tls.md).

## Mail and DNS

- SPF ends in a hard fail (`-all`), not a soft fail, once the sending sources are known. While unsure, keep the soft fail and run DMARC in reporting-only mode, then flip both.
- DKIM: the signer's `Mode` accepts only `s` (sign) and `v` (verify), and the default is `sv`. `Mode v` is verify-only — it never signs — so a sending host must keep signing enabled. Bind the key to the sending domain so only that domain's mail carries the signature: a signer that signs every message also signs forged mail.
- DMARC starts in reporting-only mode with a `rua` aggregate reporting address, then stages the enforcement: `p=none` → `p=quarantine` with `t=y` → `p=quarantine` with `t=n` → `p=reject`. The `t` tag is the test mode: `t=y` asks the receiver to apply the policy one level below the one declared, `t=n` (the default) applies it as written, and it has no effect on a `p=none` policy. `pct` no longer exists — RFC 9989 (May 2026) obsoletes RFC 7489 and removed it, and `t` replaces it. Receivers ignore an unknown tag, so a record still carrying `pct` is enforced at full strength: `p=quarantine; pct=10` quarantines every failing message, not a tenth of them.
- Reverse DNS (PTR) matches the sending hostname. One address has one PTR, so on a shared host the sending hostname is a host-level decision.
- Record types: MX routes mail, TXT carries SPF, DKIM, DMARC and provider verification tokens, CNAME aliases one name to another.
- TTL governs propagation, not the provider's "saved" confirmation. Only a query against a public recursive resolver shows the record as the world sees it.
- The DNS zone is usually in a different console from the server. Produce the exact record list for the human, and confirm it with a resolver query after they set it.

Details: [references/mail-and-dns.md](references/mail-and-dns.md).

Read [references/registrars.md](references/registrars.md) when DNS records must be set by a human in a different console from the server.

## Running more than one app on a host

- One ingress configuration, one compose project, and one network per application.
- Allocate a dedicated port per application and never reuse one. Confirm the port is free before writing the ingress block or the service definition.
- Unique container names across every project on the host; a name collision breaks the wrong application.
- Never remove or overwrite a shared default site. First find what is linked to it and confirm it serves nothing; then replace it with a catch-all rather than leaving the hole.
- Never run a compose teardown that deletes volumes without naming the exact project.

Debugging a cross-application problem:

```bash
nginx -T | grep server_name          # which block is the default, and what each claims
docker ps -a --format '{{.Names}}'   # duplicate names across projects
ss -tlnp                             # who holds the port
```

An application serving another application's certificate is almost always the default server block landing on the wrong vhost — check the effective configuration first.

Read [references/shared-vps.md](references/shared-vps.md) when more than one application shares the host.

## Drift and periodic audit

Re-run the audit quarterly even if nothing was deployed; drift is silent. Check accounts and sudo entries, the SSH configuration, the firewall, running services, the patch level, and the difference between the running state and the intended state.

What drifts without a deploy: pending package updates, DNS records changed elsewhere, expiring certificates, ban-list rules that no longer match the traffic, ports reopened by a package upgrade, and cloud-init re-applying a permissive sudo rule on an image rebuild.

## Incident response on a running system

1. Contain, then preserve. While the compromise is still active, contain first and preserve immediately after — preservation never delays containment. Then investigate, eradicate, recover, learn.
2. A secret file that was world-readable at any point is a credential-compromise event. Rotate every credential in it — fixing the mode does not un-leak the keys, and deleting the file is not a rotation.
3. An exposed rate limiter or an authentication bypass is an incident, not a bug. Treat it with the same containment-and-preservation discipline.
4. Identify the owner: which application, which account, which provider. An incident without an owner cannot be closed.
5. Never paste a secret value into a report. Report credential names, the exposure window, and revocation timestamps.

Procedure and rotation order: [references/incident-response.md](references/incident-response.md).

## Finish

A deploy is done only when all of the following have run and returned clean:

- the pre-deploy checks, before the change
- the same checks after the change
- the ingress syntax test before every reload
- the external TLS probes: protocol and cipher matrix, HSTS present, stapling, no version header, sensitive paths not served
- the service and container inventory showing the expected processes and nothing unexpected
- certificate expiry checked and renewal confirmed
- the rollback target identified and still on disk: the previous release directory, intact and unmodified

A deploy is not finished until the post-deploy checks pass. Say so explicitly rather than reporting success.

Report as evidence: what changed, which checks ran and their result, what was deliberately not done and why, and any item that needs a human — a DNS record, a console change, a credential to rotate.

## Example

Phase 7, one domain, on a host that already serves another application:

```bash
# Precondition: the inventory showed no block claiming this server_name.
cat > /etc/nginx/sites-available/<app> <<'NGINX'
server {
    listen 80;
    server_name <domain> www.<domain>;
    return 301 https://$host$request_uri;
}
NGINX
ln -sf /etc/nginx/sites-available/<app> /etc/nginx/sites-enabled/<app>
nginx -t                    # must pass before any reload: a bad block takes every app down
systemctl reload nginx

# Only after the name publicly resolves to this host: the http-01 challenge fetches
# the token over port 80. Behind a port forward or a private address, use dns-01
# instead, which needs control of the DNS zone and no route to the host.
certbot --nginx -d <domain> -d www.<domain> --non-interactive --agree-tos -m <email>

# Verify before calling the phase complete:
certbot certificates | grep -E 'Certificate Name|VALID:'
curl -sSI https://<domain>/ | grep -i strict-transport
```
