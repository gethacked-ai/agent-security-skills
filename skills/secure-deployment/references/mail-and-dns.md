# Mail stack and DNS

The outbound mail stack (transfer agent, DKIM signer, brute-force jail), the DNS record set that authenticates the sending domain, the reverse-DNS rule for a shared host, and the DNS half of the post-deploy audit.

Related: [nginx-tls.md](nginx-tls.md) (TLS), [pre-deploy-checks.md](pre-deploy-checks.md) (audit harness), [incident-response.md](incident-response.md) (compromise response).

---

## 1. Mail stack

The mail stack exists so an application can send mail. A transfer agent relays outbound to a smart host; a DKIM signer signs what it sends; a brute-force jail blocks repeated authentication failures.

### 1a. DKIM signer mode — signing must stay enabled

`Mode` selects what the signer is capable of, not what it signs. The only legal values are `s` (signer) and `v` (verifier); the default is `sv`, and the shipped configuration file leaves `Mode` commented out, so `sv` applies. Any other character is a hard configuration error (`opendkim.conf(5)`, `Mode`). One exception to the default: in test mode the default is `v` alone, so a signer exercised in test mode signs nothing until `Mode` is set explicitly.

**`Mode v` on a sending host stops outbound DKIM signing.** In verifier-only mode a signing request is accepted unsigned, so outbound mail goes out with no signature, fails DMARC alignment, and is trivially spoofable. A sending host runs `Mode s`, or the default `sv`.

Scope signing to your own domains with `KeyTable`/`SigningTable`, or with `Domain`/`KeyFile`/`Selector` — never with `Mode`. There is no selective-signing behaviour in `Mode`: a signer in `s` mode signs every message it handles, so a signer that signs everything also signs forged mail with your key.

The public key is published as a TXT record at the selector name — commonly `default._domainkey.<domain>` — and must match the private key and the selector configured in the signer.

Verify on real outbound mail, not from the config alone: send one message to a mailbox you control and read the received headers. They must carry `DKIM-Signature:` with `d=` set to the domain you send for. No `DKIM-Signature` header means the host is not signing, whatever the `Mode` line says.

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
run "DKIM SIGNER MODE (signing must be enabled: s or sv, never v alone)" "
  m=\$(grep -E '^[[:space:]]*Mode[[:space:]]' /etc/opendkim.conf | awk '{print \$2}')
  if [ -z \"\$m\" ]; then echo 'Mode not set - default sv applies (sign and verify)'
  elif echo \"\$m\" | grep -q 's'; then echo \"Mode=\$m - signing enabled\"
  else echo \"Mode=\$m - SIGNING DISABLED: outbound mail will not be signed\"; fi
"
```

The mode line alone does not prove signing works: an absent or commented `Mode` line means the default `sv` applies, and a host that emits no signature still passes this check. Confirm a real outbound message carries a `DKIM-Signature:` header before calling signing verified.

`restricted_recipients` limits **who you may send to**, even with valid authentication credentials. It is the backstop against a compromised account using your relay for spam.

## 2. SPF — soft fail to hard fail

SPF is specified by RFC 7208 (April 2014), which remains current — it is not obsoleted, and is updated by RFC 7372, RFC 8553 and RFC 8616. As of December 2026 it carries 12 open errata (2 verified, 10 reported), the newest reported 2025-10-10.

A soft fail (`~all`) tells receivers the mail is not authorised but lets them accept it anyway. A hard fail (`-all`) tells them to reject it. Move to a hard fail only once the sending sources are known and the smart host is confirmed to be the only sender.

The record is a TXT record on the apex:

```
v=spf1 include:<smart-host> ~all     # before: soft fail
v=spf1 include:<smart-host> -all     # after: hard fail
```

**Why `-all` is the end state.** A record that ends in `-all` is what lets a receiver make a definitive negative authorization determination; without it "no definitive determination of authorization can be made" (RFC 7208 §2.1). A soft fail is deliberately weaker — it says the publishing domain has not committed to a stronger policy, and receivers "SHOULD NOT reject the message based solely on this result" (§8.5). So `~all` is the monitoring period, and `-all` is where you stay.

**If you are unsure, run them in parallel rather than guessing.** Keep the soft fail while DMARC runs in reporting-only mode, read the aggregate reports for a week, then flip the SPF qualifier and move DMARC to its first enforcement stage. Changing an SPF record needs a transition period in which the old policy stays valid until all legitimate mail has been checked (§2.1).

## 3. DMARC — stage the enforcement

The current specification is RFC 9989 (Standards Track, May 2026), which obsoletes RFC 7489 and RFC 9091. Reporting was split out of it: aggregate reporting is RFC 9990 and failure reporting is RFC 9991. Anything below citing RFC 7489 for tag semantics is stale.

The record is a TXT record at `_dmarc.<domain>`:

```
v=DMARC1; p=none; rua=mailto:<reports-address>; ruf=mailto:<forensics-address>; adkim=s; aspf=s
```

- `p=none` — reporting only, no action taken on failing mail. `p=quarantine` then `p=reject` are the enforcement stages, in that order, each after the reports have been reviewed.
- `rua=` — aggregate reports (RFC 9990). Always present.
- `ruf=` — forensic per-message failure reports (RFC 9991). Optional but recommended; without it there is no per-message signal.
- `t=` — policy test mode. `t=y` asks the receiver to apply the policy one level below the one declared; `t=n` (the default) applies it as written (RFC 9989 §4.7).

### 3a. Stage the enforcement

Leave the reporting addresses in place throughout:

```
p=none                # collect only
p=quarantine; t=y     # quarantine one level down - treated as none
p=quarantine; t=n     # quarantine as written
p=reject              # reject
```

RFC 9989 Appendix B.2.5 gives this as the canonical rollout: publish `p=quarantine` with `t=y`, then move to `p=reject` and remove `t=y`.

**What `t=y` does, and does not do.** It lowers the policy by one level — `p=quarantine` is applied as `none`, `p=reject` as `quarantine` — so the domain is still discovering what its legitimate mail looks like without the receivers acting on it yet. It does not reduce report volume: the tag "does not affect the generation of DMARC reports" (RFC 9989 §4.7), and it has no effect at all on a `p=none` policy. Report volume is governed by the `rua` and `ruf` addresses, not by the enforcement stage.

### 3b. `pct` is gone — a staged rollout on `pct` enforces at full strength

`pct` was removed from the specification. RFC 9989 Appendix A.6 records why: operational experience showed it "was usually not accurately applied, unless the value specified was either 0 or 100", and the `pct=0` case that some intermediaries used to rewrite the From header became the `t` tag instead. The tag registry lists `pct` as **historic** — "deprecated and not expected to be in use in any current implementation" (RFC 9989 §9.3) — and receivers ignore unknown tags.

**The hazard:** a record still carrying `pct` is now enforced at full strength, because the tag is ignored. `p=quarantine; pct=10` quarantines every failing message, not a tenth of them, and `p=reject; pct=10` rejects every failing message. A rollout that looks gradual enforces from the first publish. Remove `pct` from every record and use `t=y` for a gradual step.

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
