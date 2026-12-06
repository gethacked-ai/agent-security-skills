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

- store secrets only in environment files, mode 600, inside a directory at mode 700 — or at 750 with a group holding only the runtime account, when the deploy account writes the secret and the runtime account reads it
- reference the file from compose with `env_file:`, not with inline values
- exclude the secret file and its variants from the version-control ignore file (`.gitignore`) and the container build ignore file (`.dockerignore`) — a secret excluded from only one of the two still ships in an image layer
- create the file under `umask 077` and move it into place, so it is never readable by another account, not even briefly

### 1a. Creating a secret file so it is never readable by anyone else

A file's mode comes from the creation mode — 0666 for `>` and for `touch` — masked by the process umask. Three consequences decide how the file must be written:

- **An existing file keeps its mode.** `O_TRUNC` changes the content and never the permissions, so `cat > file` over a 0644 file leaves it 0644, and no umask setting repairs that afterwards.
- **A default ACL on the parent directory replaces the umask's role.** The new object inherits the directory's default ACL as its access ACL, limited only by the creation mode, so a default ACL can grant 0644 where `umask 077` alone would have produced 0600.
- **The umask is per process.** A systemd unit defaults to `UMask=0022`, so a supervised daemon that re-creates the file writes it at 0644 whatever the shell's umask was.

SSH contributes only the inherited umask: the server sets the session umask to the daemon's own umask with group and other write masked off (`new_umask = umask(0077) | 0022`), so a session on a host whose daemon runs at 022 creates files at 0644.

Write the file under a restrictive umask and move it into place:

```bash
umask 077 && cat > /srv/app/.env.new && mv -f /srv/app/.env.new /srv/app/.env
chmod 700 /srv/app
```

- `umask 077` makes the new inode 0600 at creation — the mode is correct before any content exists.
- `mv` between two paths in the same directory is `rename(2)`: atomic, and it carries the source inode's mode, so it also replaces a pre-existing 0644 file with a 0600 one. The destination is never briefly readable.
- `chmod 700` closes the directory that holds the secret.

`cat > /srv/app/.env` alone is wrong: it truncates the existing file, which preserves the old mode, so a 0644 file stays 0644 and the secret is exposed for as long as the file lives.

`umask 077` on its own is not enough: it does not repair an existing file, a default ACL on the parent directory overrides it, and it does not reach a supervised process.

For a single file, `install -m 600 <source> <destination>` is exact and umask-independent: GNU coreutils states that the umask has no effect on the mode `install` sets.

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

# User-supplied markup written into the page without escaping?
grep -rnE 'dangerouslySetInnerHTML|innerHTML|v-html' src/

# Build configured to ignore type errors, so a broken contract ships?
grep -rnE 'ignoreBuildErrors|ignoreTypeErrors|@ts-nocheck' src/ *.config.* 2>/dev/null
```

Findings and their fixes:

- **Rate limiter trusts the forwarded client IP.** Derive the client address from the header the proxy sets from the real peer address, and only accept a forwarded chain when a trusted-proxy flag is on.
- **Framework fingerprint header.** Disable it in the framework configuration; it narrows an attacker's target list.
- **Server-side fetch of a user-supplied URL.** Validate the destination against an allowlist before the request leaves the host.
- **Secret as an environment fallback.** A literal fallback ships the value inside the built artifact. Fail fast instead.
- **User-supplied markup rendered without escaping.** Render the value as text, or pass it through a vetted sanitiser before it reaches a raw-HTML sink. An unescaped value is script execution in the victim's session.
- **Build configured to ignore type errors.** Remove the override and fix the underlying errors. A build that ignores type errors cannot fail on a broken contract, so the compiler stops being a check at all.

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

**The rule: no application port may be reachable from a public interface except through the ingress.** A host socket bound to a wildcard address — IPv4 `0.0.0.0`, IPv6 `[::]`, or the dual-stack `*` — is the usual way that happens: it offers the port on every interface instead of on loopback alone, so a client can reach it without passing the ingress.

A wildcard string in a socket listing is not the test. Exposure is set by four things together — the publish mapping, the bind address, the network mode, and the firewall path (§4f) — and a socket listing settles none of them.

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
run "PUBLISHED PORTS ON A PUBLIC ADDRESS (must be empty)" "
  docker ps --format '{{.Ports}}' | grep -E '0\.0\.0\.0:|\[::\]:'
"
run "CONTAINER NETWORK MODE AND SOCKETS, PER NAMESPACE (the host socket list cannot see them)" "
  for c in \$(docker ps -q); do
    pid=\$(docker inspect -f '{{.State.Pid}}' \$c)
    echo \"--- \$(docker inspect -f '{{.Name}}' \$c) network=\$(docker inspect -f '{{.HostConfig.NetworkMode}}' \$c) pid=\$pid\"
    nsenter -t \$pid -n ss -tlnp 2>/dev/null || echo '(nsenter or ss unavailable in this namespace)'
  done
"
```

### 4f. Container exposure

A container's port reaches the host through the **publish mapping**, not through the container's own bind address. `-p 8080:8080` binds the host port on every interface; `-p 127.0.0.1:8080:8080` binds it on loopback only. The bind address inside the container decides what the container itself listens on, and the two are independent.

- **The host firewall is not in the published path.** When a container's ports are published, the traffic to and from that container is diverted before it reaches the host's firewall settings, so `ufw` and `firewalld` rules on the INPUT path do not filter it. Filter published ports in the `DOCKER-USER` chain, or in the `firewalld` zone named `docker`, which the container engine creates with an accept target.
- **`--network host` publishes nothing.** The container shares the host's network namespace, so there is no publish mapping and no port to expose. Bind the application to `127.0.0.1` on the host and no proxy is needed. The engine creates no firewall rules for host networking.
- **A service only a sibling container needs must not be published.** Put both containers on one user-defined network and address the service by its name; the name resolves only inside that network, and nothing is exposed on the host.
- **An application bound to `127.0.0.1` inside the container is unreachable through `-p`.** The published mapping and the loopback bind do not meet, so the connection is refused. That is a safe configuration, and it is also a silent outage if it was meant to be reachable.
- **The host socket list cannot see container sockets.** Each container has its own network namespace, and a published port does not necessarily appear on the host at all — in the default NAT-only mode there is no host socket to list. Enumerate the publish mappings with `docker ps`, and run the socket check inside each namespace as above.

The verification is therefore four checks, not one: the publish mapping, the bind address, the firewall path, and the network mode. No application port may be reachable from a public interface except through the ingress.

## 5. Common findings and fixes

**World-readable environment files:**

The sweep lists candidates; it does not license changing them.

```bash
find /srv /opt -name '.env*' -not -name '*.example' -perm /o+r -ls
```

Correct only the files implicated by the finding, each with the owner and group the owning service runs as:

```bash
chown <service-account>:<group> /path/to/.env
chmod 600 /path/to/.env
```

Verify the owning service still reads the file: restart or reload it and make one real request through the feature that uses the credential. A file the service cannot read is an outage, and an outage caused by the fix is still an outage.

Every other file the sweep lists belongs to an application you were not asked about. Record its path, owner, mode, and application as a separate finding and raise it; do not chmod, chown, or move it as part of this change. A host-wide sweep is a production change: it touches files belonging to other applications and can break a running service whose process reads the file as a different user, turning a credential exposure into an outage. The full procedure is in [incident-response.md](incident-response.md).

`chmod` repairs the mode but not the exposure. A secret file that was readable by another account is a credential-compromise event: rotate the credentials in it. Replace the file with the pattern in §1a, not with `cat >` followed by a `chmod`.

**Application running as root:** create a dedicated account, give it ownership of the application directory, and point the supervisor unit at that account. Root execution turns any code execution into full-host takeover.

**Application bound to a wildcard address instead of loopback:** change the bind address in the service definition and confirm it:

```bash
ss -tlnp | grep -E '<app-port>'
```

The output must show the loopback address, not a wildcard address. Then restart the service and re-check. For a container, check the publish mapping and the network mode as well (§4f).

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

The ordering inside the script is the point, and four of its steps are easy to get wrong:

- the archive carries only the declared outputs, so nothing in the source tree can transit — not a secret, not a private key, not version-control metadata, not editor state
- ownership is re-asserted after the extract, because the extracting account is not the owner of the archived files
- the secret is written on the host by its own step, under `umask 077` and moved into place (§1a), so its mode never depends on the archive or on the extract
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

echo "▸ Packaging (declared outputs only — never the tree minus exclusions)..."
tar -czf "$ARTIFACT" \
  <build-output-dir>/ \
  <lockfile> \
  <migration-dir>/ \
  <config-template>

echo "▸ Uploading..."
scp_run "$ARTIFACT" "$HOST:/tmp/app-build.tar.gz"

echo "▸ Installing on the host..."
ssh_run "$HOST" bash -s -- "$APP_DIR" "$DEPLOY_USER" <<'REMOTE'
set -e
APP="$1"; USER="$2"
tar -xzf /tmp/app-build.tar.gz -C "$APP"
chown -R "$USER" "$APP"
chmod 700 "$APP"
# The secret is not in the archive. It is written separately, under umask 077,
# and moved into place (§1a), so its mode never depends on the extract.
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

### 7a. Build the artifact from an explicit output set

An archive built from the project directory minus an exclusion list is a denylist, and a denylist fails open: everything not named in it is included. The environment file, the private key, the credentials directory, the version-control metadata, the editor state, the token a continuous-integration job dropped into the tree — each one ships unless someone remembered to list it. The failure is silent, because the archive looks exactly as it always did.

Build the archive from an explicit list of the outputs the deployment needs:

- **the built artifact** — the compiled output directory or the packaged bundle
- **the lockfile** — the exact dependency versions the build resolved to
- **the migration set** — the ordered schema changes this release applies
- **the configuration templates** — files with no values in them, so the deployment step can fill them in

An exclusion list is a belt-and-braces addition on top of that explicit selection, never the selection itself. Exclusions catch what is already known to be dangerous; they cannot catch what nobody thought of. The version-control ignore file and the container build ignore file are exclusion lists, and they belong here for the same reason — as a second line of defence under an explicit selection, not as the selection.

An explicit output set is also what makes the build checkable. A consistent build process must let others form expectations about what a correct build looks like (SLSA Build L1), and "the tree minus four exclusions" gives nobody an expectation to check against. A named output list states what the artifact is, and the archive can be compared against that statement:

```bash
tar -tzf "$ARTIFACT"
```

The same ordering applies in CI: build, package, ship, extract, re-assert ownership, restart with a refreshed environment, smoke test, then the audit. Never let the pipeline skip the re-assertion, because a checkout or an extract resets it.

## 8. Anti-patterns this audit catches

| Anti-pattern | Consequence | Where it is checked |
|---|---|---|
| Environment file at 644 instead of 600 | Every account on the host reads the secrets | §4a |
| Application running as root | Code execution becomes full-host takeover | §4b |
| Passwordless sudo for a privileged account | Silent privilege escalation on any foothold | §4b |
| Application bound to a wildcard address | The port may be reachable without the ingress, so traffic never passes the ingress's TLS, HSTS and access rules | §4c, §4f |
| Container port published on a public address | The application's port is reachable directly, and the host firewall does not filter it | §4e, §4f |
| Rate limiter trusting a forwarded client header | Attacker-controlled bypass of the limit | §2 |
| Server-side fetch of a user-supplied URL | The server is made to call an address of the caller's choosing | §2 |
| Secret as an environment fallback | The secret ships inside the built artifact | §2 |
| Unescaped user-supplied markup rendered into the page | Script runs in the victim's session | §2 |
| Build configured to ignore type errors | A broken contract ships; the compiler stops being a check | §2 |
| Archive built from the tree minus an exclusion list | An unlisted secret or key file ships with every deploy | §7a |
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
