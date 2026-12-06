# Incident response on a running system

What to do when a secret file was exposed, when a rate limiter or an authentication check was bypassed, when an unexpected account appears on the host, and how to rotate credentials after any of them.

Related: [pre-deploy-checks.md](pre-deploy-checks.md) (permission checks and the audit harness), [mail-and-dns.md](mail-and-dns.md) (mail queue and jails), [SKILL.md](../SKILL.md) (the stop-and-ask rule).

---

## Scope

This procedure covers systems the owner is authorised to operate, after a credential exposure, a control bypass, or an unauthorised account or key on one of those systems. It covers containment, evidence collection, credential rotation, cleanup, and the incident record.

It does not authorise:

- **Rerouting or reshaping live traffic** — ingress rules, DNS, load balancing, firewall policy. Restricting access to reduce exposure is the opposite of widening it, but any change to what live requests are served still needs the incident owner's authorisation first.
- **Deploying a fix.** The response restores the host's known-good state. It does not change application behaviour, ship a release, or alter a configuration beyond what the exposure requires.
- **Notifying third parties.** Customer notification, regulator notification, law enforcement, and provider escalation are recommendations to the incident owner, carrying what was exposed, to whom, and over what window. The owner decides and makes the contact.
- **Touching a host, account, or provider the owner has not authorised.** Testing, scanning, or probing a system you are not authorised to operate is out of scope and is never a verification step here.

Every change this procedure makes is a production change and needs the owner or the incident owner to authorise it before it is made.

## 0. Contain, then preserve

### Phase order

Each phase states what it establishes and what it authorises.

1. **Contain.** Establishes that the attacker no longer has a live path in. Authorises isolating the host or account, blocking a source, stopping the abused process, and revoking a credential at the provider. Do this first whenever the compromise is active — a foothold left open while evidence is collected outruns the collection.
2. **Preserve.** Establishes the state that remediation will destroy, in a form that can later be shown unaltered. Authorises read-only collection, hashing, and transfer to the authorised destination. Preservation never delays urgent containment: when both cannot happen in the same minute, contain first and preserve immediately after.
3. **Investigate.** Establishes what was accessed, which credentials were reachable, and how they were used. Authorises read-only inspection of logs, dashboards, and history.
4. **Eradicate.** Establishes that the exposure is gone: credentials revoked, files corrected, unauthorised accounts and keys removed. Authorises changes to files, accounts, and permissions on the affected host.
5. **Recover.** Establishes that the service runs normally on the corrected state. Authorises service restarts and configuration reloads, which carry live traffic.
6. **Learn.** Establishes that the condition that allowed it is removed and the response is recorded. Authorises a written finding per issue, and a change to the audit harness so the next deployment catches it.

Never erase, truncate, rotate, or vacuum logs while responding. A log removed during an incident is evidence that can no longer be examined, and an attacker who still holds a foothold removes the logs that name them.

### Collect for a stated question, and bound it

State the question first — which accounts logged in during the exposure window, which processes were listening, which files are exposed — and collect only what answers it. An unbounded dump of shell history and the whole journal buries the signal in volume, trips secret detectors in the transfer path, and copies credential material into a file that carries no label.

| Question | Command | Bound |
|---|---|---|
| Time anchor for the record | `date -u` | — |
| What was running, and what was listening | `ps auxf`, `ss -tlnp`, `systemctl list-units --type=service --state=running --no-pager` | present state only, no history |
| Which accounts logged in | `last -50` | the last 50 records, not the whole log |
| Which remote logins, and when | `journalctl -u ssh --since '-7 days' --no-pager` | one unit, one window |
| What the affected service wrote around the exposure | `journalctl -u <service> --since '<timestamp>' --no-pager` | one unit, one window |
| Which secret files are exposed | `find /srv /opt -name '.env*' -not -name '*.example' -perm /o+r -ls` | listing only, no file contents |
| Which account holds UID 0 | `awk -F: '$3 == 0' /etc/passwd` | — |

`history` is not a collection source: it holds only the commands typed in the current interactive session, which is the responder's own, and says nothing about an earlier login. Use the login log or the authentication journal for that.

Every artifact collected is evidence and may carry credentials, tokens, customer data, and internal infrastructure detail. Treat the collected material as sensitive at rest, not as an attachment.

### Where the evidence goes

Evidence leaves the host only to a destination the owner has authorised for incident material. Confirm the destination before collecting anything:

- **Access** — a restricted store with named access for the incident owner and the responders. Not a shared drive, not a shared account, not a chat channel, not a group mailbox.
- **Retention** — an agreed retention period and a deletion date. Evidence held past that period is a second copy of the leaked material.
- **Integrity** — the material must be hashable, so it can later be shown unaltered. Hash each file as it lands and keep the manifest with the incident record:
  ```bash
  sha256sum <file> >> <evidence-dir>/manifest.sha256
  sha256sum -c <evidence-dir>/manifest.sha256
  ```
- **Transport** — an encrypted channel, because the transport is as sensitive as the content.

If no authorised destination exists, do not improvise one. The responder's own machine, a shared location, and a chat transcript are all second breaches of the same material, and none of them can be reliably deleted once copied. Instead:

- hold the material on the host in a root-owned directory outside every exposed path, mode 700, with the manifest beside it;
- record what could not be moved, and why;
- raise the missing destination as a finding for the incident owner and get it authorised before moving anything;
- if the host must be rebuilt first, take only the minimum evidence that defines scope, hash it, and record on the incident record that the rest was lost with the host — never delay the rebuild waiting for a destination to appear.

## 1. A secret file was world-readable at any point

Treat every secret that lived in that file as compromised. Fixing the permissions does not un-leak the keys, and deleting the file is not a rotation.

### Response order for a leaked secret

1. **Revoke or rotate the credential first.** Every credential that was in the file, not only the one you noticed. Deleting the file or correcting its mode leaves the credential live at the provider, and a live credential is still an incident. Establishes: the credential no longer authenticates anywhere. Authorises: a change at the provider's console.
2. **Remove the exposed copy.** The file that was world-readable, plus every backup, archive, image layer, export, and log that carries the same value — and only after step 1, so the service never reads a missing file. Establishes: the material is no longer readable on any path. Authorises: replacement of the affected file's contents with the new value, and deletion of the copies.
3. **Check where the credential was used.** The provider's sign-in and usage records across the exposure window, the host's authentication journal and login history, and every other system the same credential reached. Establishes: whether the credential was used by anyone but you. Authorises: read-only inspection.
4. **Report it.** Section 4. Establishes: the exposure window, the rotation timestamps, and the observed usage.

### Rotation mechanics

This order keeps the service up while it closes each window:

1. **Add the new key first** at the provider. Most providers allow two keys to be live at once, so the old key keeps working and nothing breaks.
2. **Deploy the new value** into the environment file on the host, set the mode immediately, and restart the service. If the changed variable has no effect after a restart, do a stop and a start — many supervisors re-read the environment only on a fresh start.
3. **Verify the new key works** end to end: one real request through the feature that uses it.
4. **Revoke the old key** at the provider.
5. **Re-check the dashboard** for usage after the revocation timestamp. Anything after it is evidence the key leaked and was used.

If a provider cannot hold two live keys, revoke first and accept a short downtime window. The service is already compromised; availability is the lesser risk.

### When the credential cannot be rotated now

Rotation can carry an outage, and the owner may not accept one. If rotation is deferred the credential stays live, so compensating controls have to do the work the rotation would have done:

- narrow the credential at the provider to the smallest scope it can hold — one resource, one permission, one source address — and confirm the narrowing took effect;
- disable or restrict the feature that consumes the credential, at the ingress, when that can be done without breaking other traffic;
- watch the provider's usage and spend continuously for the life of the deferral, and treat any use you cannot account for as a new incident;
- record the deferral as an open critical finding with an owner, a date, and the reason, and do not close the incident until the credential is dead.

Deferral is the incident owner's decision, not the responder's, and it is not a substitute for rotation. Say so in the report.

### Correcting permissions on the implicated files only

- **Establish the file list first.** The files implicated by this exposure, and nothing else. The host-wide sweep is a finder, not a fix target:
  ```bash
  find /srv /opt -name '.env*' -not -name '*.example' -perm /o+r -ls
  ```
  It lists candidates. It does not license changing them.
- **Correct each implicated file** with the owner and group the owning service runs as, and the mode that keeps it unreadable to other accounts:
  ```bash
  chown <service-account>:<group> /path/to/.env
  chmod 600 /path/to/.env
  ```
  The directory above it stays at 700 or 755.
- **Verify the owning service still reads it.** Restart or reload the service and make one real request through the feature that uses the credential. A file the service cannot read is an outage, and an outage caused by the response is still an outage.
- **Every other file the sweep lists is a separate finding.** Record its path, owner, mode, and which application it belongs to, and raise it to the incident owner. Do not chmod, chown, or move it as part of this response.
- **A broad sweep is a production change.** `chmod`, `chown`, or `find -exec` across a shared path alters files belonging to applications you were not asked about and can break a service that reads its secrets as a different user. It needs the same authorisation, and the same verification, as any other production change.

### Then check the host

- Check the login history and the authentication journal for access you cannot account for:
  ```bash
  last -50
  journalctl -u ssh --since '-7 days' --no-pager
  ```
- Verify no unexpected account holds UID 0: `awk -F: '$3 == 0' /etc/passwd`
- Check the brute-force jail for active bans — a ban on an address you do not recognise is an indicator, not noise:
  ```bash
  fail2ban-client status sshd
  ```

## 2. A rate limiter or an authentication check was bypassed

This is an incident, not a bug. The limiter is a security control, and a bypass means the control was never there in practice.

1. Establish the volume and the source. Check the mail queue and the mail journal for unusual volume, and check the application's own access log or journal for the endpoint.
2. Do not widen the limit — narrow it. Add a temporary jail or a tighter per-source limit while you investigate. This changes what live requests are accepted, so get the incident owner's authorisation first:
   ```bash
   cat >> /etc/fail2ban/jail.local <<'EOF'

   [postfix-sasl]
   enabled = true
   port    = smtp,submission,smtps
   filter  = postfix-sasl
   logpath = /var/log/mail.log
   maxretry = 3
   findtime = 600
   bantime  = 3600
   EOF
   systemctl restart fail2ban
   fail2ban-client status postfix-sasl
   ```
3. If the bypass is in the application rather than the host, find why the client address was not verified. A limiter that keys on a client-supplied header is bypassable by anyone; it must key on an address the proxy derives from the real peer.
4. Verify the recipient restriction map is correct — it limits who your relay may send to even with valid credentials:
   ```bash
   ls -la /etc/postfix/restricted_recipients /etc/postfix/restricted_recipients.db 2>/dev/null
   ```
5. Treat the exposure window as compromised time: rotate the credentials the bypassed endpoint could reach, and follow section 1.

## 3. An unexpected account or SSH key on the host

1. List the authorized keys for every account and for root:
   ```bash
   cat /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys 2>/dev/null
   ```
2. List accounts with a shell:
   ```bash
   awk -F: '$7 !~ /nologin|false/ {print}' /etc/passwd
   ```
3. List UID 0 accounts:
   ```bash
   awk -F: '$3 == 0 {print}' /etc/passwd
   ```
4. Remove the unknown keys and accounts, with the incident owner's authorisation. Then rotate every credential that account could read — including every key in an environment file on that host, because the account could read those too.
5. Establish what the account did: `last -50` and the authentication journal.
6. Re-run the full audit from [pre-deploy-checks.md](pre-deploy-checks.md) and confirm the SSH baseline, the sudo entries, the firewall, and the environment-file modes are still clean.

## 4. Reporting an incident

Record, for each rotated credential: what leaked, when it was exposed, when it was revoked, and what the provider dashboard showed. The dashboard check is the only evidence that the rotation actually closed the window — a rotation that was never verified against usage is not a rotation.

Never paste a secret value into the report. Name the credential, the provider, the exposure window, the rotation timestamps, and the observed usage. Values go in the vault, not in a ticket.

**Escalate to the incident owner before acting** on any of these: a change to a shared resource, a change that carries live traffic, a restart of a service another application depends on, a rotation that needs an outage window, and any notification of affected parties. Name the decision, the options, the recommendation, and the cost of waiting.

**Notification of affected parties is the owner's call.** Your part is to state what was exposed, to whom, over what window, and what you verified; the owner decides who is told and when.

Close the incident only when every credential in the exposure is dead and verified dead against usage, every unauthorised account and key is removed, the implicated files are corrected and their owning services still read them, and the evidence sits in the authorised destination with its manifest intact.
