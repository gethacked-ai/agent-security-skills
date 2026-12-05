# Incident response on a running system

What to do when a secret file was exposed, when a rate limiter or an authentication check was bypassed, when an unexpected account appears on the host, and how to rotate credentials after any of them.

Related: [pre-deploy-checks.md](pre-deploy-checks.md) (permission checks and the audit harness), [mail-and-dns.md](mail-and-dns.md) (mail queue and jails).

---

## 0. Evidence first

Before remediating anything, capture the state that remediation will destroy:

```bash
date -u
ss -tlnp
ps auxf
systemctl list-units --type=service --state=running --no-pager
journalctl --since '-24 hours' --no-pager | tail -500
last -50
history
find /srv /opt -name '.env*' -not -name '*.example' -exec ls -la {} \; 2>/dev/null
```

Save the output outside the host. The scope of an incident is defined by what the evidence shows; remediating first destroys the evidence that defines it.

## 1. A secret file was world-readable at any point

Treat every secret that lived in that file as compromised. Fixing the permissions does not un-leak the keys, and deleting the file is not a rotation.

1. Rotate **every** credential that was in the file — not only the one you noticed.
2. Check each provider's dashboard for unauthorized usage: the provider that issued each key shows sign-ins, request volume, and spend.
3. Fix the mode immediately:
   ```bash
   find /srv /opt -name '.env*' -not -name '*.example' -exec chmod 600 {} \;
   ```
4. Check the login history and the authentication journal for access you cannot account for:
   ```bash
   last -50
   journalctl -u ssh --since '-7 days' --no-pager
   ```
5. Verify no unexpected account holds UID 0: `awk -F: '$3 == 0' /etc/passwd`
6. Check the brute-force jail for active bans — a ban on an address you do not recognise is an indicator, not noise:
   ```bash
   fail2ban-client status sshd
   ```

### Rotation order

This order keeps the service up while it closes each window:

1. **Add the new key first** at the provider. Most providers allow two keys to be live at once, so the old key keeps working and nothing breaks.
2. **Deploy the new value** into the environment file on the host, set the mode immediately, and restart the service. If the changed variable has no effect after a restart, do a stop and a start — many supervisors re-read the environment only on a fresh start.
3. **Verify the new key works** end to end: one real request through the feature that uses it.
4. **Revoke the old key** at the provider.
5. **Re-check the dashboard** for usage after the revocation timestamp. Anything after it is evidence the key leaked and was used.

If a provider cannot hold two live keys, revoke first and accept a short downtime window. The service is already compromised; availability is the lesser risk.

## 2. A rate limiter or an authentication check was bypassed

This is an incident, not a bug. The limiter is a security control, and a bypass means the control was never there in practice.

1. Establish the volume and the source. Check the mail queue and the mail journal for unusual volume, and check the application's own access log or journal for the endpoint.
2. Do not widen the limit — narrow it. Add a temporary jail or a tighter per-source limit while you investigate:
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
4. Remove the unknown keys and accounts. Then rotate every credential that account could read — including every key in an environment file on that host, because the account could read those too.
5. Establish what the account did: `last -50` and the authentication journal.
6. Re-run the full audit from [pre-deploy-checks.md](pre-deploy-checks.md) and confirm the SSH baseline, the sudo entries, the firewall, and the environment-file modes are still clean.

## 4. Reporting an incident

Record, for each rotated credential: what leaked, when it was exposed, when it was revoked, and what the provider dashboard showed. The dashboard check is the only evidence that the rotation actually closed the window — a rotation that was never verified against usage is not a rotation.

Never paste a secret value into the report. Name the credential, the provider, the exposure window, the rotation timestamps, and the observed usage. Values go in the vault, not in a ticket.
