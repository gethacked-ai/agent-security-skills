# Shared host — running more than one application on one machine

The isolation rules for a host that already serves other applications: a neighbour's stack is read-only, one of every resource per application, one certificate invocation per domain, a catch-all default site, and the commands that find cross-application interference.

Related: [nginx-tls.md](nginx-tls.md) (vhost mechanics and TLS), [pre-deploy-checks.md](pre-deploy-checks.md) (permissions, secrets, ports), [mail-and-dns.md](mail-and-dns.md) (the DNS half of a deployment).

---

## 1. Another application's stack is read-only

An application already on the host is read-only until its owner says otherwise. Do not change its mode, its ownership, its process, its ingress configuration, or its container project. A change made in passing is a change nobody reviewed, and on a shared host it is somebody else's outage.

The same applies to the shared resources around it: the default site, the firewall rules, the certificate store, the DNS zone.

## 2. Inventory before the change

```bash
ls /etc/nginx/sites-enabled/                        # the sites already claimed
docker ps --format 'table {{.Names}}\t{{.Ports}}'  # the containers and their published ports
ss -tlnp | grep LISTEN                               # the ports already held
certbot certificates                                 # the certificates already issued
```

Then:

- **Never remove or overwrite the shared default site.** It may be a neighbour's live virtual host, and removing it takes that application down. It is defensible only on a single-purpose host where the default site serves nothing but the installation landing page — and even there, replace it with a catch-all (§5) rather than leaving the hole.
- **Never run a container teardown that deletes volumes without naming the exact project.** `docker compose down -v` deletes the named volumes of the project it is pointed at, and the wrong project name deletes another application's data.

## 3. One of everything per application

| Resource | Rule |
|---|---|
| Ingress configuration | One file per application, in the site directory, symlinked into the enabled directory. Never edit another application's file. Every server block sets `server_name` explicitly. |
| Container project | One project name per application. Set it explicitly rather than inheriting the directory name, which changes when the checkout moves. |
| Container network | One user-defined network per application. A service only that application needs is not published at all — the sibling containers reach it by name on that network, and nothing is exposed on the host. |
| Published ports | Bind to `127.0.0.1` and proxy through the ingress. Never publish on a public address. |
| Secret files | One environment file per application, mode 600, inside a directory at mode 700 — or at 750 with a group holding only the runtime account, when the deploy account writes the secret and the runtime account reads it. See [pre-deploy-checks.md](pre-deploy-checks.md). |
| Ports | Allocate a dedicated port per application and never reuse one. Confirm the port is free before writing the ingress block or the service definition. |
| Container names | Unique across every project on the host. A name collision resolves to the wrong application. |

## 4. One certificate invocation per domain

```bash
certbot --nginx -d <domain> -d www.<domain>
```

Run it per domain, not per server, so the certificate directives land in that application's own ingress configuration and nowhere else.

**Never run the certificate client in its ingress mode without naming the domain.** Without `-d` it is interactive: it collects every `server_name`, alias and reverse-DNS name in the host's ingress configuration and offers all of them for selection onto a single certificate, so it can issue a certificate covering the wrong hosts. Non-interactively it refuses and asks for the domain to be named. Always pass `-d <domain>` explicitly, and give each certificate only the names it must cover.

Verify afterwards that each domain has its own certificate:

```bash
certbot certificates
```

## 5. Catch-all default server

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

## 6. Debugging cross-application interference

```bash
nginx -T | grep server_name            # which block is the default, and what each claims
ss -tlnp | grep <port>                 # who holds the port
docker ps -a --format '{{.Names}}'     # duplicate names across projects
```

An application that serves another application's certificate is almost always the default server block landing on the wrong virtual host — read the effective configuration first (`nginx -T`), before changing anything.

For a port that a container is supposed to hold, the host socket list is not enough: a container's sockets live in its own network namespace, and a published port may not appear on the host at all. Enumerate the publish mappings with `docker ps` and check each namespace ([pre-deploy-checks.md](pre-deploy-checks.md) §4e).
