# Pre-deploy checks, secret hygiene, and host audit

Command detail for the secure-deployment workflow: the pre-deploy code greps, the secret-handling rules, the host inventory, the audit harness, the fixes for common findings, and the anti-pattern list.

Related: [nginx-tls.md](nginx-tls.md) (ingress and TLS checks), [mail-and-dns.md](mail-and-dns.md) (mail and DNS checks), [incident-response.md](incident-response.md) (credential compromise).

---

## 1. Secret-handling rules

Never:

- put a key in a configuration file that is committed or shipped — secrets belong in the environment file only
- create an environment file or configuration file with default 644 permissions
- embed a secret in a compose `environment:` block
- log a key or token in application output
- commit an environment file to version control, even temporarily

Always:

- store secrets only in environment files, mode 600, inside a directory at mode 700
- reference the file from compose with `env_file:`, not with inline values
- exclude the secret file and its variants from the version-control ignore file (`.gitignore`) and the container build ignore file (`.dockerignore`) — a secret excluded from only one of the two still ships in an image layer
- re-assert the mode after every deployment: extraction, copying, and archive tools reset it

## 2. Code-level pre-deploy greps

Run these against the source before it ships:

```bash
# Secrets committed in code?
grep -rEi 'sk_|pk_|sb_|whsec_|password|secret|token|api[_-]?key' src/ | grep -v '\.test\.'

# Is the environment file ignored?
grep -E '^\.env' .gitignore

# Production dependencies with known advisories?
npm audit --omit=dev

# Rate limiter or client-IP logic trusting a forwarded header without a verified proxy chain?
grep -rE 'x-forwarded-for|x-real-ip' src/

# Framework version or identity header leaking?
grep -rn 'X-Powered-By\|poweredByHeader' src/ *.config.* 2>/dev/null

# Server-side fetch of a user-supplied URL (SSRF)?
grep -rnE 'fetch\(|axios\(|got\(|node-fetch|request\(' src/lib/ src/app/api/ 2>/dev/null

# A secret as an environment fallback, which ships a live value in the bundle?
grep -rEn 'process\.env\.[A-Z_]+ *\?\? *"' src/
```

Findings and their fixes:

- **Rate limiter trusts the forwarded client IP.** Derive the client address from the header the proxy sets from the real peer address, and only accept a forwarded chain when a trusted-proxy flag is on.
- **Framework fingerprint header.** Disable it in the framework configuration; it narrows an attacker's target list.
- **Server-side fetch of a user-supplied URL.** Validate the destination against an allowlist before the request leaves the host.
- **Secret as an environment fallback.** A literal fallback ships the value inside the built artifact. Fail fast instead.

## 3. Host inventory (read-only, Phase 0)

```bash
ssh <user>@<host> "
  echo '=== OS ==='; uname -a; cat /etc/os-release | head -3
  echo '=== services ==='
  systemctl list-units --type=service --state=running --no-pager
  echo '=== containers ==='; docker ps --format '{{.Names}}: {{.Ports}}'
  echo '=== ingress configs ==='; ls -la /etc/nginx/sites-enabled/ 2>/dev/null
  echo '=== listening sockets ==='; ss -tlnp
  echo '=== certificates ==='; certbot certificates 2>/dev/null
  echo '=== capacity ==='; df -h / | tail -1; free -h | head -2
"
```

Read the inventory before changing anything. Every application already on the host is read-only until the owner says otherwise.

## 4. The audit harness

There is no bundled audit script; this file is the specification. Write it once and re-run it after every deploy, and quarterly.

```bash
#!/usr/bin/env bash
# host-audit.sh — post-deploy security check
# Usage: ./host-audit.sh user@host
set -u
HOST="${1:?usage: host-audit.sh user@host}"
SSH="ssh $HOST"
run() { echo; echo "=== $1 ==="; shift; $SSH "$@"; }
```

### 4a. File permissions

```bash
run "ENV FILE PERMISSIONS (must be 600)" "
  find /srv /opt -name '.env*' -not -name '*.example' -exec ls -la {} \; 2>/dev/null
"
run "WORLD-READABLE ENV FILES (must be empty)" "
  find /srv /opt -name '.env*' -not -name '*.example' -perm /o+r 2>/dev/null
"
run "APP DIRECTORY PERMISSIONS (must be 700/755, not 777)" "
  ls -la /srv/ 2>/dev/null
"
```

### 4b. Users and access

```bash
run "USERS WITH SHELL (excluding nologin/false)" "
  awk -F: '\$7 !~ /nologin|false/ {print}' /etc/passwd
"
run "ROOT-EQUIVALENT USERS (UID 0)" "
  awk -F: '\$3 == 0 {print}' /etc/passwd
"
run "SUDO NOPASSWD ENTRIES (review each)" "
  grep -r NOPASSWD /etc/sudoers /etc/sudoers.d/ 2>/dev/null
"
run "SSH HARDENING (explicit PermitRootLogin, no password auth)" "
  grep -E 'PermitRootLogin|PasswordAuthentication|MaxAuthTries|ClientAlive|X11Forwarding' \
    /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null
"
```

On cloud images, cloud-init writes drop-ins into `/etc/ssh/sshd_config.d/`, and a drop-in overrides the main file. An sshd change that "did nothing" is usually overridden there — check that directory before editing the main configuration.

### 4c. Firewall and ports

```bash
run "FIREWALL STATUS" "ufw status verbose"
run "OPEN PORTS (flag wildcard binds for application ports)" "
  ss -tlnp | grep LISTEN
"
```

The ingress proxy should hold the only public ports. Any application socket bound to a wildcard address — IPv4 `0.0.0.0`, IPv6 `[::]`, or the dual-stack `*` — bypasses TLS, HSTS, and every ingress rule.

### 4d. Services and patch level

```bash
run "RUNNING SERVICES (active state)" "
  for s in nginx postfix opendkim fail2ban ssh; do
    systemctl is-active \$s 2>/dev/null | tr -d '\n'
    echo \" \$s\"
  done
"
run "PENDING PACKAGE UPDATES" "apt list --upgradable 2>/dev/null | wc -l"
```

### 4e. Containers

```bash
run "RUNNING CONTAINERS" "docker ps --format '{{.Names}}: {{.Status}}: {{.Ports}}'"
run "CONTAINER NAMES (must be unique across projects)" "docker ps -a --format '{{.Names}}'"
run "PUBLISHED PORTS ON A WILDCARD BIND (must be empty)" "
  docker ps --format '{{.Ports}}' | grep -E '0\.0\.0\.0:|\[::\]:'
"
```

## 5. Common findings and fixes

**World-readable environment files:**

```bash
find /srv /opt -name '.env*' -not -name '*.example' -exec chmod 600 {} \;
```

**Application running as root:** create a dedicated account, give it ownership of the application directory, and point the supervisor unit at that account. Root execution turns any code execution into full-host takeover.

**Application bound to a wildcard address instead of loopback:** change the bind address in the service definition and confirm it:

```bash
ss -tlnp | grep -E '<app-port>'
```

The output must show the loopback address, not a wildcard address. Then restart the service and re-check.

**Permissive sudo entry:** read what the rule does before changing it, edit the drop-in rather than the main file, and validate the syntax:

```bash
cat /etc/sudoers.d/<drop-in>
visudo -c
```

**A certificate expiring soon:** renew and confirm, then confirm the renewal timer is active:

```bash
certbot renew --dry-run
systemctl status certbot.timer
```

## 6. SSH key management

- Document which key authenticates to which host. A key comment naming the project and the host makes an unfamiliar key on a host obvious at a glance: `ssh-keygen -C "<project>@<host>"`.
- Some providers accept a public key only at instance creation, with no later flow to add one. If the key was missed, the provider's serial console is the fallback — and pasting a long key into a serial console mangles it, so add the key in short chunks or fetch it from a location the host can reach.
- Keep a backup of each host's authorized-keys file, and of the private key that owns it, somewhere the host itself cannot read.
- If an sshd change appears to do nothing, check the drop-in directory first: cloud-init writes overrides there, and a drop-in beats the main configuration file.

## 7. The deploy command sequence

A single command that runs the phases in order removes the chance of a future session re-deriving the steps and dropping one. Save it in the project root, fill in the four placeholders, and run it from the project root.

The ordering inside the script is the point, and three of its steps are easy to get wrong:

- the archive excludes the secret file, so the secret on the host is never overwritten and never transits
- extraction resets modes, so ownership and the secret file's mode are re-asserted after the extract, not before
- the service is restarted with a command that re-reads the environment; if the supervisor does not do that on restart, use its stop-then-start instead

```bash
#!/usr/bin/env bash
# deploy.sh — build, ship, install, restart, verify one application on one host.
set -euo pipefail

: "${HOST:?set HOST=user@host}"
KEY="${KEY:-}"
APP_DIR="${APP_DIR:-/srv/app}"
DEPLOY_USER="${DEPLOY_USER:-deploy}"
ARTIFACT="/tmp/app-build.tar.gz"

ssh_run() { if [ -n "$KEY" ]; then ssh -i "$KEY" "$@"; else ssh "$@"; fi; }
scp_run() { if [ -n "$KEY" ]; then scp -i "$KEY" "$@"; else scp "$@"; fi; }

echo "▸ Building locally..."
<build-command>

echo "▸ Packaging (dependencies, VCS metadata, caches and secrets excluded)..."
tar --exclude='./node_modules' --exclude='./.git' --exclude='./.env*' --exclude='./.cache' -czf "$ARTIFACT" .

echo "▸ Uploading..."
scp_run "$ARTIFACT" "$HOST:/tmp/app-build.tar.gz"

echo "▸ Installing on the host..."
ssh_run "$HOST" bash -s -- "$APP_DIR" "$DEPLOY_USER" <<'REMOTE'
set -e
APP="$1"; USER="$2"
tar -xzf /tmp/app-build.tar.gz -C "$APP"
chown -R "$USER" "$APP"
chmod 700 "$APP"
[ -f "$APP/.env" ] && chmod 600 "$APP/.env"
<install-production-dependencies>
REMOTE

echo "▸ Restarting — use the supervisor's stop-then-start if it does not re-read the environment on restart."
ssh_run "$HOST" "<stop-and-start-command>"

echo "▸ Verifying..."
curl -fsS -o /dev/null -w 'HTTP %{http_code}\n' "https://<domain>/"

echo "▸ Re-running the host audit before the deploy is called done."
./host-audit.sh "$HOST"

rm -f "$ARTIFACT"
```

The same ordering applies in CI: build, package, ship, extract, re-assert modes, restart with a refreshed environment, smoke test, then the audit. Never let the pipeline skip the mode re-assertion because a checkout or an extract resets it.

## 8. Anti-patterns this audit catches

| Anti-pattern | Consequence | Where it is checked |
|---|---|---|
| Environment file at 644 instead of 600 | Every account on the host reads the secrets | §4a |
| Application running as root | Code execution becomes full-host takeover | §4b |
| Passwordless sudo for a privileged account | Silent privilege escalation on any foothold | §4b |
| Application bound to a wildcard address | Bypasses the ingress, TLS, HSTS, and every ingress rule | §4c |
| Rate limiter trusting a forwarded client header | Attacker-controlled bypass of the limit | §2 |
| Server-side fetch of a user-supplied URL | The server is made to call an address of the caller's choosing | §2 |
| Secret as an environment fallback | The secret ships inside the built artifact | §2 |
| Missing HSTS | Downgrade to plain HTTP | [nginx-tls.md](nginx-tls.md) |
| Server version in the response header | Narrows the attacker's choice of exploit | [nginx-tls.md](nginx-tls.md) |
| TLS older than 1.2 accepted | Known protocol attacks | [nginx-tls.md](nginx-tls.md) |
| OCSP stapling off | Extra round trip to the CA and a privacy leak | [nginx-tls.md](nginx-tls.md) |
| DKIM in a mode that signs every message | Forged mail carries your signature | [mail-and-dns.md](mail-and-dns.md) |
| SPF ending in a soft fail | Spoofed mail is only marked, not rejected | [mail-and-dns.md](mail-and-dns.md) |
| DMARC without an aggregate reporting address | No signal on failures | [mail-and-dns.md](mail-and-dns.md) |
| No reverse DNS | Receiver-side reputation flags | [mail-and-dns.md](mail-and-dns.md) |
| No brute-force jail for SSH | Password guessing is unlimited | [mail-and-dns.md](mail-and-dns.md) |
| Floating image tag | The running version is unknown after a restart | SKILL.md, container hardening |
