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

## 5. Ingress audit checks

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

```bash
echo "Response headers:"
curl -sSI https://<domain>/ | grep -iE '^(server|x-powered|strict-transport|content-security|x-frame|x-content-type|referrer|permissions|cross-origin)'

echo "TLS protocols:"
for proto in ssl3 tls1 tls1.1 tls1.2 tls1.3; do
  echo -n "  $proto: "
  timeout 3 openssl s_client -connect <domain>:443 -$proto </dev/null 2>&1 | grep -q 'Cipher is' && echo "ACCEPTED" || echo "rejected"
done

echo "Cipher negotiated:"
echo | openssl s_client -connect <domain>:443 -servername <domain> 2>&1 | grep -E 'Protocol|Cipher is'

echo "OCSP stapling:"
echo | openssl s_client -connect <domain>:443 -servername <domain> -status 2>&1 | grep -i 'OCSP Response'

echo "Sensitive paths (must all be 404):"
for path in /.env /.git /server-status /admin /wp-admin /phpmyadmin /backup.zip /.well-known/security.txt; do
  code=$(curl -s -o /dev/null -w '%{http_code}' https://<domain>$path)
  echo "  $path -> $code"
done
```

Expected results: no server version in the header, no framework fingerprint header, HSTS present, the older protocols rejected and 1.2 and 1.3 accepted, a stapled OCSP response where the chain supports it, and every sensitive path returning 404.

A 200 on any sensitive path is an incident, not a finding to file later: the file was served, so treat it as exposed and follow [incident-response.md](incident-response.md).
