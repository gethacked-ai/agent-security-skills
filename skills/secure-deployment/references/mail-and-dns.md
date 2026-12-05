# Mail stack and DNS

The outbound mail stack (transfer agent, DKIM signer, brute-force jail), the DNS record set that authenticates the sending domain, the reverse-DNS rule for a shared host, and the DNS half of the post-deploy audit.

Related: [nginx-tls.md](nginx-tls.md) (TLS), [pre-deploy-checks.md](pre-deploy-checks.md) (audit harness), [incident-response.md](incident-response.md) (compromise response).

---

## 1. Mail stack

The mail stack exists so an application can send mail. A transfer agent relays outbound to a smart host; a DKIM signer signs what it sends; a brute-force jail blocks repeated authentication failures.

### 1a. DKIM signer mode must be `v`, not `sv`

```bash
sed -i 's/^Mode sv$/Mode v/' /etc/opendkim.conf
systemctl restart opendkim
```

`v` signs only when the From domain matches. `s` signs everything, `sv` does both. A mode that signs every message signs forged mail with your key.

The public key is published as a TXT record at the selector name — commonly `default._domainkey.<domain>` — and must match the private key and the selector configured in the signer.

### 1b. Brute-force jail for SSH

```bash
cat >> /etc/fail2ban/jail.local <<'EOF'

[sshd]
enabled = true
port    = ssh
filter  = sshd
logpath = /var/log/auth.log
maxretry = 3
findtime = 600
bantime  = 3600
EOF
systemctl restart fail2ban
fail2ban-client status sshd
```

On a systemd host with no traditional auth log, point `logpath` at the journal with a backend override, or use the distribution's packaged jail instead.

### 1c. Transfer agent hardening checks

```bash
run "TRANSFER AGENT TRUSTED NETWORKS (must be 127.0.0.0/8 only)" "postconf mynetworks"
run "TRANSFER AGENT INTERFACES (must be 127.0.0.1)" "postconf inet_interfaces"
run "VRFY COMMAND DISABLED (must be yes)" "postconf disable_vrfy_command"
run "SMTP TLS LEVEL (encrypt preferred)" "postconf smtpd_tls_security_level"
run "RESTRICTED RECIPIENTS (must exist and be postmapped)" "
  ls -la /etc/postfix/restricted_recipients /etc/postfix/restricted_recipients.db 2>/dev/null
"
run "SMTP AUTH DATABASE PERMISSIONS (must be 640, group postfix)" "
  ls -la /etc/sasl2/ 2>/dev/null
"
run "DKIM PRIVATE KEY PERMISSIONS (must be 600, owner the signer user)" "
  ls -la /etc/dkimkeys/ 2>/dev/null
"
run "BRUTE-FORCE JAILS" "fail2ban-client status"
run "DKIM SIGNER MODE (must be v)" "grep ^Mode /etc/opendkim.conf"
```

`restricted_recipients` limits **who you may send to**, even with valid authentication credentials. It is the backstop against a compromised account using your relay for spam.

## 2. SPF — soft fail to hard fail

A soft fail (`~all`) tells receivers the mail is not authorised but lets them accept it anyway. A hard fail (`-all`) tells them to reject it. Move to a hard fail only once the sending sources are known and the smart host is confirmed to be the only sender.

The record is a TXT record on the apex:

```
v=spf1 include:<smart-host> ~all     # before: soft fail
v=spf1 include:<smart-host> -all     # after: hard fail
```

**If you are unsure, run them in parallel rather than guessing.** Keep the soft fail while DMARC runs in reporting-only mode, read the aggregate reports for a week, then flip the SPF qualifier and move DMARC to its first enforcement stage.

## 3. DMARC — stage the enforcement

The record is a TXT record at `_dmarc.<domain>`:

```
v=DMARC1; p=none; rua=mailto:<reports-address>; ruf=mailto:<forensics-address>; adkim=s; aspf=s
```

- `p=none` — reporting only, no action taken on failing mail. `p=quarantine` then `p=reject` are the enforcement stages, in that order, each after the reports have been reviewed.
- `rua=` — aggregate reports. Always present.
- `ruf=` — forensic per-message failure reports. Optional but recommended; without it there is no per-message signal.
- `pct=` — the percentage of messages the policy is applied to. It limits enforcement, not reporting.

**`pct` does not reduce report volume.** It is the share of mail the policy is *enforced* on, so it has no effect at all while `p=none` requests no action, and it never reduces the reports received: a receiver reports every failing message regardless of `pct`. Reporting is governed by the `rua` and `ruf` addresses, and the DMARC policy is not applied to the DMARC-generated reports themselves (RFC 7489 §6.3, §6.6.4).

Stage the enforcement in this order, leaving the reporting addresses in place throughout:

```
p=none                      # collect only
p=quarantine; pct=10        # enforce on a tenth of the failing mail
p=quarantine; pct=100       # enforce on all of it
p=reject                    # reject
```

Messages outside the `pct` sample are not subject to the policy: a `quarantine` policy excluded from the sample gets ordinary local classification, and a `reject` policy excluded from the sample is treated as `quarantine` (RFC 7489 §6.6.4). That is what makes a staged rollout safe to run.

## 4. Reverse DNS (PTR) — the biggest deliverability lever

The reverse DNS record for the sending address must match the sending hostname. Where you set it depends on the hosting provider — usually a "reverse DNS" or "networking" panel in the provider console, not in the DNS zone. Propagates in minutes, not seconds.

Verify:

```bash
dig +short -x <address>
```

**The shared-host rule:** an address has exactly one PTR record. If several applications share the host and only one sends mail, point the PTR at that application's hostname. If more than one sends, point it at a neutral hostname and give that hostname an A record. Mail sending is a host-level decision, not a per-application one.

## 5. Record types and what each one carries

| Type | Carries | Typical use |
|---|---|---|
| A / AAAA | The address of the host | Apex and subdomain routing to this server |
| MX | Mail routing, with a priority | Where inbound mail is delivered |
| TXT | Free-form text, verified by the owner | SPF, DKIM public key, DMARC policy, provider verification tokens |
| CNAME | An alias to another name | Subdomain pointing at a canonical host or a managed service |
| CAA | Which certificate authorities may issue | Restrict issuance to one CA |

TTL governs how long a resolver caches the record. Propagation follows the TTL, not the provider's "saved" confirmation, and cached copies persist after you change a record. **The only ground truth is a query against a public recursive resolver**, not against the provider's own nameservers.

```
dig +short MX <domain> @<public-resolver>
dig +short TXT <domain> @<public-resolver>
dig +short TXT _dmarc.<domain> @<public-resolver>
```

### Where each record type may be placed

| Type | Apex name | Subdomain name |
|---|---|---|
| A / AAAA | Yes | Yes |
| MX | Yes | Yes |
| TXT | Yes | Yes |
| CNAME | No — conflicts with other apex records | Yes |
| CAA | Yes | Yes |

The DKIM key lives under a selector name, conventionally `default._domainkey.<domain>`. The DMARC policy lives at `_dmarc.<domain>`. Both are TXT records under a subdomain, not at the apex.

### Field conventions that differ between DNS consoles

- The apex is written as `@` in some consoles and as the empty name in others.
- MX priority is a separate column in some consoles and part of the value (`10 <mail-host>`) in others. Check the form before typing it.
- Some consoles reject a CNAME at the apex; use an A or AAAA record or an alias provider's flattening.
- Some consoles auto-create parking, forwarding, or "synthetic" records for empty subdomains. Delete them before adding your own.
- A proxy toggle that routes traffic through a CDN must be OFF for MX and for mail-related records; a proxied MX breaks mail delivery.
- Trailing dots are usually hidden in the input and stored internally. Either form works if the console is consistent.

Confirm the record you set with a resolver query before assuming it took effect.

## 6. Managed records — who owns what

When mail is routed through a managed provider, some records belong to them and are edited in their console, not yours:

| Record | Owner | Editable by you |
|---|---|---|
| MX | Mail provider | Often no — managed in their panel |
| SPF (when they publish it) | Mail provider | Often no — reverts if you edit |
| DKIM under their selector | Mail provider | No |
| DKIM under your own selector | You | Yes |
| DMARC | You | Yes |
| A / AAAA / CAA | You | Yes |

Ask the provider before assuming you can edit their records. They may revert within minutes, and the fix is sometimes "ask their support to change it on their side".

## 7. Receive-only hosts

When the mail stack exists only to receive form submissions and never sends to the major consumer providers, the priorities change:

- DKIM signing is belt-and-braces — it matters only to receivers that check strictly.
- The SPF qualifier matters less, because it defends against forgery and a receive-only host forges nothing.
- Reverse DNS still matters, and it still is the biggest single deliverability lever.

Do not skip reverse DNS on the assumption that a receive-only host does not need reputation.

## 8. DNS and email-auth audit checks

Run from the operator's machine:

```bash
echo "A records:"
dig +short A <domain> @<public-resolver>
dig +short A www.<domain> @<public-resolver>

echo "MX records:"
dig +short MX <domain> @<public-resolver>

echo "SPF (must end in a hard fail once sources are known):"
dig +short TXT <domain> @<public-resolver> | tr -d '"' | grep spf1

echo "DMARC (must be present, must carry an aggregate reporting address):"
dig +short TXT _dmarc.<domain> @<public-resolver> | tr -d '"'

echo "DKIM public key present?"
dig +short TXT default._domainkey.<domain> @<public-resolver> | head -c 80

echo "Reverse DNS for the sending address:"
dig +short -x <address> @<public-resolver>

echo "CAA records (which authorities may issue):"
dig +short CAA <domain> @<public-resolver>

echo "DNSSEC signed?"
dig +dnssec <domain> @<public-resolver> | grep -E 'ad=|RRSIG' | head -2
```

## 9. The DNS handoff — a human action

DNS changes are the operator's action, not yours. Produce a handoff document containing, for every record:

1. **Why it matters** — one sentence, in terms of what the receiving system does with it.
2. **Current state** — what the query returns today.
3. **Action** — which console, and the exact field values.
4. **Verify after** — the query that must flip from failing to passing.

```markdown
| Type | Name | Value | Priority | TTL | Why |
|------|------|-------|----------|-----|-----|
| A    | @    | <address> | - | 300 | Routes the apex to this host |
| MX   | @    | <mail-host> | 10 | 3600 | Routes inbound mail |
| TXT  | @    | v=spf1 ... -all | - | 3600 | Authorises this host to send |
| TXT  | default._domainkey.<domain> | <public-key> | - | 3600 | DKIM verification key |
| TXT  | _dmarc.<domain> | v=DMARC1; p=none; rua=mailto:<address> | - | 3600 | Reports spoofing attempts |
```

Never put a secret value in the handoff. Verification tokens are not secrets, but a credential is.
