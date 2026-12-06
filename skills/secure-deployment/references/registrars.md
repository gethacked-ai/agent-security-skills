# DNS zones and registrar consoles

The transferable technique for getting DNS right: which record type carries which job, how a console names the apex, whether the MX priority is a field or part of the value, the trailing dot, the synthetic and parking records a console invents for you, the proxy toggle that breaks mail, and how the TTL governs propagation. The console screens change; the rules do not.

Related: [mail-and-dns.md](mail-and-dns.md) (the records themselves and the mail stack), [nginx-tls.md](nginx-tls.md) (the certificate that depends on them), [pre-deploy-checks.md](pre-deploy-checks.md) (the rest of the host audit).

---

## 1. The zone is in another console

The DNS zone is managed in a different console from the server, under a different account, usually by a different person. The deployment therefore produces a deliverable, not an action: a precise, verifiable list of the records a human must set.

Every record in that list carries six fields, because every console asks for the same six:

| Field | Why it is in the list |
|---|---|
| Type | The record type decides which job the record does. |
| Name | The exact host name, written the way the console writes it. |
| Value | The target, verbatim, with nothing abbreviated. |
| Priority | Only an MX record has one, but the field must be present and correct. |
| TTL | The propagation window the human has to wait out. |
| Why | What the receiving system does with the record. |

A list without the priority field or the TTL produces a follow-up question. A list with all six produces one action.

## 2. Which record type carries which job

| Type | Carries | Use it for |
|---|---|---|
| A / AAAA | An address | Pointing a name at this host |
| MX | A mail host and a priority | Routing inbound mail |
| TXT | Free-form text | SPF, the DKIM public key, the DMARC policy, provider verification tokens |
| CNAME | Another name | Aliasing a subdomain onto a canonical host |
| CAA | Which certificate authorities may issue | Restricting issuance to one authority |

A CNAME cannot sit at the apex beside the other apex records, so the apex carries A, AAAA, MX, TXT and CAA, and a subdomain carries all five plus CNAME. The DKIM key lives under a selector name and the DMARC policy under `_dmarc`, both as TXT records under a subdomain.

## 3. How the apex is written

The apex is the zone's own name, and consoles write it three ways: as `@`, as an empty name field, or as the zone name written out in full. A subdomain is written as the label alone — `www`, `mail`, `_dmarc`, `default._domainkey`.

A console that expects the full name and is given a label creates the record one level deeper than intended, and it resolves for nobody. A console that expects a label and is given the full name creates it one level deeper as well.

**Write the name in the console's own notation.** The record list must use that notation, or the human retypes it and gets it wrong.

## 4. MX priority: a field, or part of the value

Two layouts exist:

- **A separate priority column.** The value is the mail host alone.
- **Priority inside the value.** The value is `<priority> <mail-host>`, for example `10 mail.<domain>`.

The same record entered under the wrong layout is either rejected or silently stored as a host name that begins with a number, and mail stops arriving without any error on the console. Read the form before typing it, and note in the handoff which layout the console uses.

Lower numbers are tried first. One host listed at two priorities is a failover pair: the second entry receives mail only when the first is unavailable.

## 5. The trailing dot

A fully qualified name ends in a dot. Most consoles hide the dot in the input and store it internally, so either form works when the console is consistent. Two failure modes:

- Typing the dot into a value field that also carries a priority, in a console that does not expect it, breaks the parse.
- A console that appends the zone name to whatever it is given turns a fully qualified value into `mail.<domain>.<domain>`.

Type the value in the form the console's own examples show, and confirm it with a resolver query after setting it.

## 6. Synthetic, parking and managed records

Consoles create records that nobody asked for:

- **Synthetic records** — an address record auto-created for an empty subdomain. It exists before yours does and can keep serving the old target after you publish a new one. Delete it before you add yours.
- **Parking records** — an alias on the apex used to show a placeholder page. It outranks the address record you add, so the placeholder keeps serving. Delete it.
- **Managed records** — records a mail or hosting provider owns, often locked in the console. They cannot be edited, and an edit that appears to succeed reverts within minutes. Ask the provider to change them on their side.

List the records that already exist, and the ones that must be removed, in the handoff. "Add these three records" is a different instruction from "add these three and delete that one".

## 7. The proxy toggle

Some consoles offer a proxy that accepts the traffic and re-originates it. It changes what the record means:

- **Off for mail.** A proxied name resolves to the proxy, and the proxy does not accept mail for that domain, so inbound mail is never delivered.
- **Off for verification tokens.** A provider that reads a token record has to see the record itself.
- **Off for a name whose certificate is issued for that name**, unless the proxy is configured to present that certificate.

Where a proxy is required for the site, the mail records and the verification tokens still live outside it.

## 8. TTL and propagation

The TTL governs how long a resolver caches a record. Propagation follows the TTL, not the panel's "saved" confirmation, and a cached copy survives the change until its TTL expires.

- Lower the TTL before a planned change, and raise it again afterwards.
- The only ground truth is a query against a public recursive resolver, not against the zone's own nameservers.

```bash
dig +short MX <domain> @<public-resolver>
dig +short TXT <domain> @<public-resolver>
dig +short CNAME <subdomain> @<public-resolver>
```

## 9. The handoff

Produce the list, do not perform the change. A DNS change in a console nobody can verify afterwards is a change nobody can roll back.

The filled example, with the mail records in full, is in [mail-and-dns.md](mail-and-dns.md). The shape of the deliverable:

```markdown
| Type | Name | Value | Priority | TTL | Why |
|------|------|-------|----------|-----|-----|
| A    | @    | <address> | - | 300 | Routes the apex to this host |
| MX   | @    | <mail-host> | 10 | 3600 | Routes inbound mail |
| TXT  | @    | v=spf1 ... -all | - | 3600 | Authorises this host to send |
| TXT  | default._domainkey.<domain> | <public-key> | - | 3600 | DKIM verification key |
| TXT  | _dmarc.<domain> | v=DMARC1; p=none; rua=mailto:<address> | - | 3600 | Reports spoofing attempts |

Delete first: the apex parking alias, and the synthetic address record on <subdomain>.
```

Never put a secret value in the handoff. A verification token is not a secret; a credential is.
