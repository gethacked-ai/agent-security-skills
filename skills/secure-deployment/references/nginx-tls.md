# Ingress and TLS

Ingress vhost mechanics, TLS hardening, HTTP-to-HTTPS redirect, certificate issuance and renewal, and the external probe half of the post-deploy audit.

Related: [pre-deploy-checks.md](pre-deploy-checks.md) (audit harness), [mail-and-dns.md](mail-and-dns.md) (the DNS records the certificate depends on).

---

## 1. One configuration file per site

A file in the site directory, symlinked into the enabled directory:

```bash
cat > /etc/nginx/sites-available/<app> << 'NGINX'
server {
    listen 80;
    listen [::]:80;
    server_name <domain> www.<domain>;

    location / {
        proxy_pass http://127.0.0.1:<app-port>;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;
    }
}
NGINX
ln -sf /etc/nginx/sites-available/<app> /etc/nginx/sites-enabled/<app>
nginx -t && systemctl reload nginx
```

**Always run the configuration syntax test before reloading.** One bad block takes the whole server down, and on a host with several applications that takes every co-tenant application with it.

The application behind the proxy binds to the loopback address or a unix socket. The ingress proxy is the only thing that should hold a public port.

## 2. TLS hardening

Add to the site's configuration file:

```nginx
ssl_protocols TLSv1.2 TLSv1.3;
ssl_prefer_server_ciphers off;
ssl_ciphers ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256;
ssl_stapling on;
ssl_stapling_verify on;
ssl_session_timeout 1d;
ssl_session_cache shared:SSL:50m;
ssl_session_tickets off;
server_tokens off;
add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;
```

Then validate and reload:

```bash
nginx -t && systemctl reload nginx
```

Redirect plain HTTP to HTTPS by keeping a port-80 server block that redirects, so plain HTTP never reaches the application.

`server_tokens off` removes the version from the response header. `ssl_stapling` needs the chain resolvable; if stapling fails to validate, fix the chain rather than leaving stapling on with a broken verify.

## 3. Catch-all default server

A request with an unknown or missing Host header must not land on a real application. Add a catch-all that closes the connection:

```nginx
server {
    listen 80 default_server;
    listen 443 ssl default_server;
    server_name _;
    ssl_certificate /etc/ssl/certs/<catch-all-certificate>;
    ssl_certificate_key /etc/ssl/private/<catch-all-key>;
    return 444;
}
```

Point it at any certificate, including a self-signed one. On Debian-family images the `ssl-cert` package can generate a default one with `make-ssl-cert generate-default-snakeoil --force-overwrite`.

Never delete or overwrite an existing default site without checking what it serves and what links to it. Replace it with this catch-all rather than leaving the hole.

## 4. Certificate issuance — always name the domain

Run once DNS points at the host:

```bash
certbot --nginx -d <domain> -d www.<domain> --non-interactive --agree-tos -m <email>
```

**Never run the certificate client in its nginx mode without naming the domain.** Without `-d` it is interactive: it collects every `server_name`, alias and reverse-DNS name in the host's nginx configuration and offers all of them for selection onto a single certificate, so it can issue a certificate covering the wrong hosts. Non-interactively it refuses and asks for the domain to be named. Always pass `-d <domain>` explicitly, and give each certificate only the names it must cover.

Verify after issuance:

```bash
certbot certificates 2>/dev/null | grep -E 'Certificate Name|Expiry Date|VALID'
```

Renewal must be automated and the timer verified:

```bash
systemctl status certbot.timer
certbot renew --dry-run
```

## 5. Configuration intent

The greps below read the configuration files. They establish what the server is configured to do, not what it does. A directive can be overridden by a later block or an include, a file can sit unlinked in the sites directory, and a process that was never reloaded still matches every grep. Treat this section as intent; establish behaviour with the handshakes in section 6.

```bash
run "HSTS (must be present in every HTTPS vhost)" "
  grep -l 'Strict-Transport-Security' /etc/nginx/sites-enabled/* 2>/dev/null
"
run "TLS PROTOCOLS (must be 1.2 and 1.3, nothing older)" "
  grep -h ssl_protocols /etc/nginx/sites-enabled/* 2>/dev/null
"
run "OCSP STAPLING (must be on)" "
  grep -h ssl_stapling /etc/nginx/sites-enabled/* 2>/dev/null
"
run "SERVER TOKENS (must be off)" "
  grep -h server_tokens /etc/nginx/nginx.conf /etc/nginx/sites-enabled/* 2>/dev/null
"
run "SERVER NAME ON EVERY BLOCK (no block without one)" "
  nginx -T 2>/dev/null | grep -A3 'server {' | grep -c server_name
"
```

`run` is the helper defined in the audit harness in [pre-deploy-checks.md](pre-deploy-checks.md).

## 6. External probes

Run these from the operator's machine, not from the server, so the result is what the public sees.

### Response headers

```bash
echo "Response headers:"
curl -sSI https://<domain>/ | grep -iE '^(server|x-powered|strict-transport|content-security|x-frame|x-content-type|referrer|permissions|cross-origin)'
```

### TLS protocol probes

Each probe answers one of three questions: did the server accept the protocol, did the server refuse it, or did the probe fail before it reached the server. A probe that never reached the server says nothing about the server, and it is never recorded as a rejection.

The protocol options are `-tls1`, `-tls1_1`, `-tls1_2` and `-tls1_3` — underscore, not a dot. `-ssl3` was removed in OpenSSL 1.1.0 and is rejected as an unknown option, so SSLv3 cannot be tested from a current client at all; its absence from the matrix is a property of the client, not of the server.

```bash
echo "TLS protocol probes:"
acc=0; rej=0; inc=0
for opt in tls1 tls1_1 tls1_2 tls1_3; do
  out=$(timeout 5 openssl s_client -connect <domain>:443 -servername <domain> "-$opt" </dev/null 2>&1); rc=$?
  # ACCEPTED     handshake completed; "New, TLSv1.2, Cipher is <suite>" is printed only on success
  # REJECTED     the server answered with a protocol failure (alert protocol version, handshake failure)
  # INCONCLUSIVE the probe failed on this side: unknown option, no protocols available, DNS or TCP failure, timeout
  if [ "$rc" -eq 124 ]; then
    res=INCONCLUSIVE
  elif printf '%s' "$out" | grep -qiE 'unknown option|no protocols available|no ciphers available'; then
    res=INCONCLUSIVE
  elif printf '%s' "$out" | grep -qE '^New, *TLSv[0-9.]+, *Cipher is [^ ]'; then
    res=ACCEPTED
  elif printf '%s' "$out" | grep -qiE 'alert protocol version|alert handshake failure|alert no appropriate protocol|alert inappropriate fallback|alert unsupported protocol|no shared cipher'; then
    res=REJECTED
  else
    res=INCONCLUSIVE
  fi
  case "$res" in
    ACCEPTED) acc=$((acc+1)) ;;
    REJECTED) rej=$((rej+1)) ;;
    *)        inc=$((inc+1)) ;;
  esac
  printf '  -%-7s %s\n' "$opt" "$res"
done
printf '  accepted=%d rejected=%d inconclusive=%d\n' "$acc" "$rej" "$inc"
```

A modern client usually cannot offer TLS 1.0 or 1.1 at all: at the default security level `openssl s_client` fails locally with "no protocols available" and never contacts the server. That is inconclusive, not a rejection. To test the legacy protocols against the server, add `-cipher 'DEFAULT:@SECLEVEL=0'` to the probe for those two versions only and read the result from the same three-way classification. If the client still refuses, the protocol remains untested.

A line that reads "TLS 1.0 rejected" must come from a probe that saw the server's alert. Never derive it from a probe the client could not run.

### Handshake facts

The protocol probe says which versions the endpoint answers to. These commands establish what one live handshake actually produced: the negotiated protocol, the cipher suite and key-exchange group, the certificate presented for the expected hostname, the chain, and the trust result. Read them from a handshake that completed — the `New, TLSv...` line is the marker for that.

```bash
echo "Handshake facts:"
echo | timeout 8 openssl s_client -connect <domain>:443 -servername <domain> \
  -verify_hostname <domain> 2>&1 \
  | grep -E '^New,|^Server Temp Key:|Verified peer ?name|Verification|Verify return code'

echo "Chain presented:"
echo | timeout 8 openssl s_client -connect <domain>:443 -servername <domain> -showcerts 2>&1 \
  | grep -E 'Certificate chain|^ *[0-9]+ s:|^ *i:|^depth='

echo "Leaf certificate:"
echo | timeout 8 openssl s_client -connect <domain>:443 -servername <domain> 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates -ext subjectAltName
```

How to read them:

- `New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384` — the negotiated protocol version and cipher suite. This line is printed only when a cipher was actually negotiated. The `Protocol :` line in the optional session block reflects the client's request when the handshake failed, so never read it as the negotiated version on its own.
- `Server Temp Key: X25519, 253 bits` — the negotiated key-exchange group.
- `Verified peer name: <domain>` (OpenSSL 1.1.x) or `Verified peername: <domain>` (OpenSSL 3.x) — the certificate presented covers the expected hostname (printed only when `-verify_hostname` was given). A `Verify return code: 62 (hostname mismatch)` is a different failure: the endpoint served a certificate that does not cover the name.
- `Verification: OK` with `Verify return code: 0 (ok)` — the chain validated. The trust anchor is the CA store of the machine running the probe: the system store, unless `-CAfile` or `-CApath` names another.
- `Certificate chain` with the `0 s:` / `i:` lines — the leaf subject and its issuer, then each issuer up the chain.
- `notAfter=` — the expiry of the leaf that was presented.

A verify code other than 0 is a trust result, not a protocol failure and not proof the server is misconfigured: a private or internal CA is simply not in the operator's store. Re-run with `-CAfile <bundle>` naming the anchor that is supposed to have signed the chain, and treat it as a finding only when the chain fails against that anchor. A self-signed result against the system store is a trust-store question, not a server failure.

### OCSP stapling

```bash
echo "OCSP stapling:"
echo | openssl s_client -connect <domain>:443 -servername <domain> -status 2>&1 | grep -i 'ocsp'
```

- `OCSP Response Status: successful (0x0)` — the server sent a stapled response and the client validated it.
- `OCSP response: no response sent` — the server did not staple. That is a finding where the chain supports stapling; it is not a reason to switch stapling off.
- a verify error mentioning OCSP — a staple was sent but did not validate. Fix the chain rather than leaving stapling on with a broken verify.

### Sensitive paths

```bash
echo "Sensitive paths (must all be 404):"
for path in /.env /.git /server-status /admin /wp-admin /phpmyadmin /backup.zip /.well-known/security.txt; do
  code=$(curl -s -o /dev/null -w '%{http_code}' https://<domain>$path)
  echo "  $path -> $code"
done
```

Expected results: no server version in the header, no framework fingerprint header, HSTS present, a stapled OCSP response where the chain supports it, and every sensitive path returning 404.

For the protocol matrix: TLS 1.2 and TLS 1.3 accepted; each older protocol either rejected by the server or inconclusive. Record the inconclusive results as inconclusive. A matrix that shows no accepted version and nothing but rejections means the client could not run the probes, not that the server refused them.

A 200 on any sensitive path is an incident, not a finding to file later: the file was served, so treat it as exposed and follow [incident-response.md](incident-response.md).
