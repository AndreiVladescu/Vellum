# Deploying the Vellum server

The server is **optional**. The app is local-first and works fully offline
without one; a server exists to share one library across devices and people.

It is a single static binary plus one directory. Everything is configured by
environment variables — there is no config file, and there won't be one.

---

## Which option is yours

| Situation | Use |
|---|---|
| A domain name, reachable from the internet | [Docker Compose with Caddy](#docker-compose-with-automatic-tls) — automatic Let's Encrypt TLS |
| A machine on your LAN, no domain | [The binary or the image with `VELLUM_TLS=1`](#lan-only-self-signed-tls) — self-signed cert you import into the app |
| A Linux box you already manage | [systemd unit](#systemd) |
| Just trying it out | `cargo run` in `server/`, or `docker run` below |

The Android app **refuses cleartext HTTP** to anything but localhost, so a phone
needs one of the TLS options.

---

## Docker

```sh
docker run -d --name vellum \
  -p 3000:3000 \
  -v vellum-data:/var/lib/vellum \
  -e VELLUM_PUBLIC_URL=http://localhost:3000 \
  ghcr.io/andreivladescu/vellum-server
```

The image is published for `linux/amd64` and `linux/arm64` (a Raspberry Pi 4/5
pulls the right one by itself) on both registries, with the same tags:

| Registry | Image |
|---|---|
| GitHub Container Registry | `ghcr.io/andreivladescu/vellum-server` |
| Docker Hub | `<account>/vellum-server` |

Tags are `X.Y.Z` (exactly that release), `X.Y` (the newest patch of it) and
`latest` (the newest non-prerelease). Pin an exact version for anything you
would be unhappy to see change under you — the server's migrations are
forward-only, so an unattended jump to a newer release is not undoable:

```sh
docker pull ghcr.io/andreivladescu/vellum-server:1.2.3
```

To build the image yourself instead, `docker build -t vellum-server .` from the
repository root (the Dockerfile cross-compiles, so building `arm64` on an
`amd64` machine needs `--platform linux/arm64` but no emulated Rust build).

The image runs as an unprivileged user (uid 10001) and keeps the database *and*
the blobs under one volume, `/var/lib/vellum` — they must be backed up together,
since a database referencing files that aren't in the same snapshot is exactly
the inconsistency the app's library health check exists to find.

It is built on `debian-slim` rather than `scratch` on purpose: the server's PDF
cover rendering and text extraction are a best-effort shell-out to
`pdftoppm`/`pdftotext` (see `DESIGN.md`), and an image with no userland would
silently lose that. `poppler-utils` is installed for exactly that reason.

`/health` is unauthenticated and cheap; the image's `HEALTHCHECK` uses it.

### Docker Compose

One `docker-compose.yml`, two shapes. Which you want depends on whether you
already run a reverse proxy. It pulls the published image from GHCR — which
needs no account and is not subject to Docker Hub's pull limits — so there is
nothing to build. To pin a release, put `VELLUM_VERSION=1.2.3` in `.env`
(unset means `latest`). To use the Docker Hub copy instead, change the
`image:` line.

To build from a checkout rather than pull — for unreleased changes — add the
override file:

```sh
docker compose -f docker-compose.yml -f docker-compose.build.yml up -d --build
```

**Just the server, behind your own proxy** — nginx, HAProxy, Traefik, a Caddy
you manage yourself:

```sh
printf 'VELLUM_PUBLIC_URL=https://books.example.com\n' > .env
docker compose up -d
```

That publishes **127.0.0.1:3000 and nothing else**, so only something on the
same host can reach it. Point your proxy there.
`packaging/nginx.conf.example` is a working server block; the two settings in it
that are not boilerplate are `client_max_body_size` (nginx rejects a large book
long before `VELLUM_MAX_UPLOAD_MB` is consulted) and `X-Forwarded-For` (without
it every request looks like it came from the proxy, so one impatient client
throttles everybody).

`VELLUM_BIND` is the whole left-hand side of the ports mapping, so it sets both
the interface and the port you reach the container on: `127.0.0.1:3200` moves it
to 3200 on loopback, `0.0.0.0:3000` exposes it to a proxy on another machine.
Only do the latter on a network you trust — that port is unencrypted.

Note that `VELLUM_PORT` is the wrong knob here: the mapping fixes the port
*inside* the container at 3000, and that variable is deliberately not passed
through, so setting it in `.env` does nothing under Docker.

**With Caddy, for automatic TLS** — a public domain and no existing proxy:

```sh
printf 'DOMAIN=books.example.com\nACME_EMAIL=you@example.com\n' > .env
docker compose --profile caddy up -d
```

Caddy obtains and renews a Let's Encrypt certificate by itself. Its config
(`packaging/Caddyfile`) gets the same two details right.

Either way Vellum never sees a certificate — whatever is in front terminates
TLS. Don't also set `VELLUM_TLS`; running two certificate stories at once means
debugging both.

`VELLUM_PUBLIC_URL` is what public share links embed, so it has to be the
address people actually reach. Setting `DOMAIN` derives it as
`https://$DOMAIN`; set `VELLUM_PUBLIC_URL` directly for anything else — a
non-standard port, a subpath, or plain http on a LAN. With neither set the
server starts on `http://localhost:3000` and says so at boot with a warning —
every link it hands out then works only for someone sitting on that machine.

Compose used to refuse to parse instead, via a `${DOMAIN:?…}` guard. That is
gone: some versions interpolate the whole file up front, including the default
branch that is not taken, so the guard fired with *"required variable DOMAIN is
missing a value"* even for people who had correctly set `VELLUM_PUBLIC_URL` and
never wanted `DOMAIN` at all.

### LAN-only, self-signed TLS

No domain, no ACME. The server generates and reuses its own certificate:

```sh
docker run -d --name vellum \
  -p 3000:3000 -v vellum-data:/var/lib/vellum \
  -e VELLUM_TLS=1 \
  -e VELLUM_TLS_SANS=192.168.1.50 \
  -e VELLUM_PUBLIC_URL=https://192.168.1.50:3000 \
  ghcr.io/andreivladescu/vellum-server
```

Put every address you'll connect from in `VELLUM_TLS_SANS`. The certificate is
written under the data dir and **persists across restarts**, so the fingerprint
the app pinned stays valid; delete `cert.pem`/`key.pem` to rotate. The app's
server screen shows the fingerprint and offers to import the certificate.

#### Making the certificate yourself, with openssl

`VELLUM_TLS=1` already generates one, and that is the easy path. Do this instead
when the certificate has to outlive the data directory, cover names the server
was never told about, or be signed by a CA your devices already trust. An
existing `cert.pem`/`key.pem` pair is always preferred over generating one, so
putting your own in place is the whole installation step.

```sh
openssl req -x509 -newkey rsa:2048 -sha256 -days 397 -nodes \
  -keyout key.pem -out cert.pem \
  -subj "/CN=vellum.lan" \
  -addext "subjectAltName=DNS:vellum.lan,DNS:localhost,IP:127.0.0.1,IP:192.168.1.50" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth"
```

- **`subjectAltName` is the part that matters.** Every current client ignores the
  common name entirely and matches only against the SANs, so a certificate
  without them fails everywhere for reasons that look like nothing at all. List
  every address you will actually type — the LAN IP, the hostname, `localhost`
  — because adding one later means issuing a new certificate.
- **`-days 397`** rather than something comfortable: Apple platforms reject a
  server certificate whose lifetime exceeds 398 days, and they reject it at
  connection time, months after you made it.
- **`-nodes`** leaves the key without a passphrase, which is what lets the server
  start unattended.
- Elliptic curve works too — `-newkey ec -pkeyopt ec_paramgen_curve:P-256`.
  PKCS#8 (`BEGIN PRIVATE KEY`), PKCS#1 (`BEGIN RSA PRIVATE KEY`) and SEC1 keys
  all load, so no conversion step is needed whichever way you generated it.

Point the server at the pair:

```sh
VELLUM_TLS=1 \
VELLUM_TLS_CERT=/var/lib/vellum/cert.pem \
VELLUM_TLS_KEY=/var/lib/vellum/key.pem \
vellum-server
```

The key must be readable by the user the server runs as, and by nobody else —
under systemd that is `vellum`:

```sh
sudo install -o vellum -g vellum -m 600 key.pem  /var/lib/vellum/key.pem
sudo install -o vellum -g vellum -m 644 cert.pem /var/lib/vellum/cert.pem
```

Check what you made, and what the app is about to be asked to trust:

```sh
openssl x509 -in cert.pem -noout -subject -dates -ext subjectAltName
openssl x509 -in cert.pem -noout -fingerprint -sha256
```

That fingerprint is the one the server prints at startup and the one the app's
server screen shows before you import — three places that must agree. Replacing
the certificate changes it, so every app that pinned the old one asks again.

**A private CA** is worth the extra step once more than one device is involved:
trust `ca.pem` once per device and every certificate you sign with it is
accepted, including future ones.

```sh
# 1. The CA. Once, and keep ca-key.pem somewhere safe — it can sign anything.
openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
  -keyout ca-key.pem -out ca.pem -subj "/CN=Vellum home CA" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"

# 2. A key and a signing request for the server.
openssl req -newkey rsa:2048 -sha256 -nodes \
  -keyout key.pem -out server.csr -subj "/CN=vellum.lan"

# 3. Sign it. The extensions go here, not in the request: openssl drops a CSR's
#    own extensions unless told otherwise, which is how CA-signed certificates
#    end up with no SANs.
cat > ext.cnf <<'EOF'
subjectAltName=DNS:vellum.lan,DNS:localhost,IP:127.0.0.1,IP:192.168.1.50
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
EOF
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca-key.pem -CAcreateserial \
  -sha256 -days 397 -out cert.pem -extfile ext.cnf

openssl verify -CAfile ca.pem cert.pem      # says: cert.pem: OK
```

Serve `cert.pem`/`key.pem` as above and install `ca.pem` on each device — the
system trust store on a desktop, *Settings → Security → Install a certificate →
CA certificate* on Android. `ca-key.pem` never leaves your machine.

---

## systemd

For a bare-metal install:

```sh
sudo useradd --system --home /var/lib/vellum --create-home vellum
sudo install -m755 vellum-server /usr/local/bin/
sudo install -m644 packaging/vellum-server.service /etc/systemd/system/
sudo systemctl enable --now vellum-server
```

The unit runs as a dedicated user with `ProtectSystem=strict`,
`NoNewPrivileges`, a syscall filter, and write access to `/var/lib/vellum` only.
Put overrides in
`/etc/systemd/system/vellum-server.service.d/override.conf` rather than editing
the unit, so an upgrade doesn't clobber them — at minimum:

```ini
[Service]
Environment=VELLUM_PUBLIC_URL=https://books.example.com
```

---

## Configuration

`vellum-server --help` prints this list too, so the binary is always the
authority if this table drifts. To configure a server by editing a file rather
than by exporting variables one at a time, copy **`server/.env.example`** — the
same list, commented out at its defaults — to `server/.env` and source it.

| Variable | Default | Meaning |
|---|---|---|
| `VELLUM_PORT` | `3000` | Port to listen on |
| `VELLUM_DB` | `./vellum.db` | SQLite file; migrations run at startup |
| `VELLUM_DATA_DIR` | `./data` | Covers, book files, photos of copies and profile photos |
| `VELLUM_PUBLIC_URL` | `http://localhost:3000` | Base URL embedded in public share links |
| `VELLUM_BASE_PATH` | — | Public path prefix when a proxy serves Vellum under one, e.g. `/vellum` (see [Under a path prefix](#under-a-path-prefix)) |
| `VELLUM_MAX_UPLOAD_MB` | `2048` | Per-file upload cap |
| `VELLUM_TLS` | off | `1`/`true` serves HTTPS with a self-signed certificate |
| `VELLUM_TLS_CERT` | `<data>/cert.pem` | PEM certificate |
| `VELLUM_TLS_KEY` | `<data>/key.pem` | PEM key |
| `VELLUM_TLS_SANS` | — | Extra comma-separated SANs for the generated certificate |
| `VELLUM_BOOTSTRAP_TOKEN` | — | Secret the **first** (master) registration must present |
| `VELLUM_LOGIN_MAX_FAILURES` | `10` | Failed logins per email/IP per 15 minutes before throttling; `0` disables it |
| `RUST_LOG` | `info` | Log filter, e.g. `vellum_server=debug` |

### Content search (optional)

Off unless switched on. When enabled, the server extracts the text of every
uploaded PDF and EPUB into an FTS5 index and serves `GET /api/search`; the app
grows an "In book contents" tab and the console a "Search inside books" button,
both revealed by `GET /api/capabilities`.

| Variable | Default | Meaning |
|---|---|---|
| `VELLUM_INDEX_TEXT` | off | `1`/`true` indexes book contents for search |

What it costs, plainly: **the index is roughly the size of the text it holds** —
a few megabytes per thousand-page technical book, far less for novels — on top
of the blobs themselves. It can be dropped and rebuilt at any time
(`POST /api/admin/reindex`, master only); nothing in it is a source of truth.
Extraction runs in a background worker, one file at a time, so it never competes
with serving requests, and a server restarted mid-run resumes where it stopped.

Switching it on is **retroactive**: the backlog is queued at the next startup,
so an existing library is indexed rather than only future uploads.

A scanned PDF with no text layer records `no_text` and is simply not searchable.
There is **no OCR** and there will not be — a tesseract dependency contradicts
the single-binary story the rest of this server is built around.

### Reading in the browser

Always on, no configuration. `/read/<book id>` reads a book from the console (an
EPUB as sanitised HTML, a PDF as rendered page images); `/r/<share token>` does
the same for anyone with a public link, **read-only** — a public reader may read
the book but not take the file.

Page images are cached under `<data>/pages/`, so the directory grows with how
much of your PDFs people actually read. It is pure cache: delete it whenever you
like and pages re-render on demand.

Reading a share link does **not** consume its `max_uses`. That counts downloads —
a one-time link exists so a file can be handed over once, and spending it on a
page turn would destroy the link the moment someone opened the book.

### E-readers (OPDS) and app passwords

Always on, no configuration. The server publishes an OPDS catalogue at
`/opds` (OPDS 1.2, with search, paging and an OPDS 2.0 alternate at
`/opds/v2`), which KOReader, Kobo with an OPDS add-on, PocketBook, Thorium,
Moon+ Reader, Librera and most other reading apps can browse and download from.
Each account sees exactly the books it can see in the console.

**Use an app password, not your account password.** An e-reader keeps whatever
it is given, often in the clear, on a device that gets lent and lost. An app
password is a separate secret per device that only opens the catalogue:

1. In the console, open **People and sharing → App passwords** and choose
   **New app password…**. Name it after the device ("Kobo Clara").
2. Copy the secret it shows — `k3m9-x2qa-…`, six groups of four. **It is shown
   once**; the server keeps only a hash. Lose it, revoke it, make another.
3. On the device, add an OPDS catalogue with:
   - **URL:** `https://<your host>/opds`
   - **Username:** your account's email address
   - **Password:** the app password. Capitals, spaces and dashes don't matter.

What an app password can and cannot do:

- **Can:** browse the OPDS feeds, fetch covers, download book files — GETs
  only, on `/opds/*`, `/api/books/<id>/cover` and `/api/files/<id>` (and their
  `/api/v1` twins).
- **Cannot:** anything else. Every other endpoint answers **403** to it — the
  console, the JSON API, every write, every admin endpoint, and the app
  password endpoints themselves, so a leaked one cannot mint a successor.
- **Revoking** one (same page) locks that device out on its very next request.
  The list shows when each was last used, to the minute, which is how to spot
  the one you no longer have.
- **A password reset revokes all of them**, as it signs out every session: an
  account you thought was compromised should not leave a working secret behind.
  Removing an account removes its app passwords.

The account password still works over Basic auth on the same routes, so a
reader set up before app passwords existed keeps working after an upgrade —
but it carries everything the account can do, so replace it when convenient.
**Once an account turns on two-factor sign-in, its account password stops
working over Basic auth altogether** (a device cannot type a code), so its
e-readers need app passwords from then on.

### Two-factor sign-in

Each person can turn on a second factor for their own account in the console:
**People and sharing → Account security**. It uses any authenticator app
(RFC 6238 TOTP: SHA-1, 6 digits, 30 seconds — the defaults of Google
Authenticator, Aegis, 2FAS, 1Password and the rest).

1. **Set up two-factor…**, confirm your password, and scan the QR code (or type
   the key shown under it).
2. Type the six-digit code the app now shows. That turns it on and shows ten
   **recovery codes**, once — each signs you in once in place of a code, for
   the day the phone is lost. Keep them somewhere that is not the phone.

From then on, signing in — in the console and in the Vellum app — asks for a
code after the password. Codes are accepted for 30 seconds either side of now
and only once each. Wrong codes count against the same throttle as wrong
passwords (`VELLUM_LOGIN_MAX_FAILURES`, default 10 per 15 minutes), and signing
in with the right password again does not reset that count.

What it does and does not cover:

- **Sessions already signed in stay signed in** when it is turned on.
- **App passwords are not subject to it.** That is deliberate: an e-reader
  cannot show a code prompt. Each app password is minted from a signed-in
  session (so after the second factor), can only read the catalogue, and can be
  revoked on its own.
- **Turning it off, or making new recovery codes,** asks for your password or a
  current code, so a session left open somewhere cannot remove it.
- **A password reset does not turn it off.** The reset link arrives by email,
  and someone who can read your mail should still need your phone.
- **Lost the phone and the recovery codes?** An owner can clear it for you:
  **People → Clear 2FA** on your row. An owner cannot clear their own that way.
  A sole owner locked out of their own account clears it on the server itself:

  ```sh
  sqlite3 vellum.db "DELETE FROM user_totp WHERE user_id =
    (SELECT id FROM app_user WHERE email = 'you@example.com')"
  ```

- **The secret is stored readable in the database** (`user_totp.secret`), not
  hashed: checking a code needs it, and the server has no key store to encrypt it
  with that would not sit in the same backup. Anyone with a copy of the database
  can generate your codes — guard backups accordingly. Two-factor protects
  against a phished, reused or guessed password, not a stolen database.

The API: `GET /api/auth/2fa`, `POST /api/auth/2fa/{setup,enable,disable,
recovery-codes}`; signing in is `POST /api/auth/login`, which answers **401**
with `"two_factor_required": true` and a five-minute `challenge`, then
`POST /api/auth/login/2fa` with `{challenge, code}` (a recovery code goes in
`code` too). An owner clears someone's with `DELETE /api/users/<id>/2fa`.

Basic auth sends the password on every request, readable by anyone on the path:
serve the catalogue over **HTTPS** (TLS above, or a reverse proxy) whenever the
device is not on a network you trust. The API is `GET/POST /api/app-passwords`
and `DELETE /api/app-passwords/<id>`, each scoped to the signed-in caller.

### Signed cover and download links

The console shows covers in plain `<img>` tags and saves books from plain
links, which cannot send an `Authorization` header. Rather than put the session
token in the URL (it would reach proxy logs and browser history), it asks
`POST /api/links` with `{"paths": ["/api/books/<id>/cover", "/api/files/<id>"]}`
and gets back URLs carrying `?u=<user>&exp=<unix>&sig=<HMAC-SHA256>`. A link
names one path and one person, and expires: **6 hours** for covers (a page of
them is re-requested as you scroll), **5 minutes** for downloads (used once,
straight away). Nothing is stored per link, and a link grants nothing by
itself: each request still checks that the person can see the book, so
revoking a share stops its links at once.

The HMAC key is generated on first use and kept in the `server_setting` table
(`link_signing_key`). To invalidate every outstanding link, call
`POST /api/links/rotate` as the owner, or delete that row.

#### Under a path prefix

Serving Vellum at `https://host/vellum/` from a reverse proxy works for the
API, OPDS and signed links, with one setting. (The web console's own pages and
scripts are addressed from the site root, so give the console a host of its own
rather than a prefix.)

Set **`VELLUM_BASE_PATH=/vellum`** to the prefix people see in the address bar.
Leave it unset, and nothing changes, when Vellum is at the root of its host.

A signed link covers one resource, so what is signed has to be the same on the
way out and on the way back in, whatever the proxy does to the path in between.
Vellum signs the **canonical path**: the path relative to the API root
(`/api/files/<id>`), with the configured prefix removed. Both sides compute it
with the same function, and `POST /api/links` returns the finished URL, prefix
included (`/vellum/api/files/<id>?u=…`), so clients use it as given and never
build a path themselves. The signature check then gives the same answer whether
your proxy

- **strips** the prefix (the server sees `/api/files/<id>`), or
- **keeps** it (the server sees `/vellum/api/files/<id>`).

nginx, stripping (the trailing slashes do it):

```nginx
location /vellum/ {
    proxy_pass http://127.0.0.1:3000/;
}
```

nginx, keeping it:

```nginx
location /vellum/ {
    proxy_pass http://127.0.0.1:3000;
}
```

Caddy, stripping: `handle_path /vellum/* { reverse_proxy 127.0.0.1:3000 }`.
Caddy, keeping it: `handle /vellum/* { reverse_proxy 127.0.0.1:3000 }`.

What this does not do, on purpose: it does not read `X-Forwarded-Prefix` or any
other header. Any client can send one, so honouring it would let the sender
choose which path a signature is checked against. The prefix is configuration,
and only that exact prefix, only as whole path segments, and only once, is
removed; a link made for one file, cover or deployment prefix opens nothing
else. Set `VELLUM_PUBLIC_URL` to the full prefixed address
(`https://host/vellum`) too, so share links and e-mails point at it.

The session token in a `?token=` query is **not** accepted, and there is no
setting to turn that back on: it has been refused since the L1 fix in
`docs/SECURITY_AUDIT.md`. Old e-readers should use an app password (above).

### KOReader

Always on, no configuration. The server speaks KOReader's own progress-sync
protocol (the one `koreader-sync-server` serves) at `/koreader`, so KOReader
keeps your place in the same per-device reading-position channel the Vellum
app uses. Each page turn KOReader reports reaches the app as another device:
*"You were on chapter 12 on KOReader on Kobo Libra 2 (43%)"*.

1. In the console, open **People and sharing → App passwords**, choose
   **New app password…**, and set **Used for** to *OPDS and KOReader progress
   sync*. This can only be chosen at creation: KOReader logs in with an MD5 of
   the password, which can only be worked out while the server still has the
   secret. An existing app password cannot be switched on later; make a new one.
2. In KOReader, open a book, then **Tools → Progress sync → Custom sync
   server** and enter `https://<your host>/koreader`.
3. **Progress sync → Login**: your account's email, and the app password.
   Type it **exactly as shown**, or without the dashes, or all in capitals —
   unlike OPDS, other variations (a letter `o` for a zero) are not forgiven.
   Do not use **Register**: accounts are made in the console, and it says so.
4. Leave **Document matching method** on *Binary* (the default). Vellum works
   out KOReader's partial MD5 of every stored file, so a book downloaded from
   this server — or the same file copied over by cable — is recognised. The
   *Filename* method cannot be matched to a book, because the server keeps
   files by content, not by name.

What it does and does not do:

- **KOReader's own position comes back exactly as KOReader sent it.** It is an
  xpointer into the EPUB or a PDF page number, and the latest one from any of
  your KOReader devices is what a sync returns — unless the Vellum app has a
  newer one (next point).
- **Vellum → KOReader lands at the start of the chapter.** When you have read
  the book in the Vellum app *more recently* than any KOReader reported, a sync
  from KOReader gets the app's place instead, from a device called *Vellum on
  <the app's device name>*:
  - a **PDF** gets the exact page;
  - an **EPUB** gets the **start of the chapter** you were in, not the
    paragraph. The app remembers a chapter and how far down it you scrolled;
    KOReader needs a pointer into its own layout of the chapter, which the
    server cannot work out safely, and a wrong one would send KOReader to the
    first page of the book. So you land at the chapter heading and page on
    from there. The percentage KOReader shows in its prompt is the app's own.

  The newer one wins, by time; a tie goes to KOReader. KOReader's default is
  to *ask* before jumping forward ("Sync to latest location 43% from device
  'Vellum on desktop'?") and to never jump back, and **Pull progress from
  other devices now** always jumps — those are KOReader's settings under
  *Progress sync*, and they apply to Vellum's position like any other
  device's. Nothing is sent when the app's position cannot be put into
  KOReader's terms: a book that has both a PDF and an EPUB (the app keeps one
  position per book and the server cannot tell which file it was in), or an
  EPUB the server cannot open.

  **Per app password, and switchable.** The console's app passwords list
  shows *Sends Vellum's position to KOReader* on each KOReader one, with a
  button to switch it. New KOReader app passwords start with it on. App
  passwords made before this existed start with it **off**, so a device
  already set up keeps doing exactly what it did until you switch it on —
  turning on "the server may move you" mid-book is your call, not an
  upgrade's.
- **The app sees KOReader's position** once *Preferences → Sync reading
  position* is on there. A PDF reports its page, an EPUB its chapter (KOReader's
  `DocFragment[N]` is the N-th spine item; the server counts the EPUB's spine
  the way the app does, so a spine item the app skips — one whose file is
  missing from the archive — does not shift the chapter number), and the
  percentage in both cases.
- **A book KOReader reads before it is on the server** is still recorded. When
  the file is imported later, the positions waiting for it attach to the book.
- **Per person.** The position belongs to the account whose app password sent
  it, like every other reading position: someone a book is shared with never
  sees where you are in it, and a position never attaches to a book its owner
  cannot see.
- **Revoking** the app password stops the device at once. `DELETE
  /api/mine/koreader` forgets every position KOReader devices have reported for
  the caller, including those it fed to the app.

The app password's KOReader key is only valid on `/koreader`; it is not a
password anywhere else. Like Basic auth, the key is sent with every request, so
use **HTTPS** off a trusted network.

Checking it on a real device (the tests drive the protocol, not KOReader):

1. **PDF.** Read a PDF to page 40 in the app and let it sync. In KOReader, open
   the same file, **Progress sync → Pull progress from other devices now**:
   it should go to page 40, and the message should name *Vellum on …*.
2. **EPUB.** Read into the middle of a chapter in the app, sync, and pull in
   KOReader: it should land on the **first page of that chapter** — not the
   start of the book (that would mean the xpointer did not resolve) and not a
   neighbouring chapter (that would mean the chapter count disagrees). Try an
   EPUB with a cover page or a title page as its own spine item, since that is
   where a miscount would show.
3. **Without pulling by hand.** Turn a page in KOReader, close the book, read
   on in the app, reopen in KOReader: it should *ask* to sync to the app's
   position (its default for a newer position). Then turn a page in KOReader
   and pull again — KOReader's own position should now win.
4. **Switched off.** Use **Stop sending Vellum's position** in the console and
   pull again: KOReader should report its own last position, or *No progress
   found*.
5. **An EPUB first opened in a KOReader older than v2024.01.** KOReader keeps
   a book's rendering version from when it first opened it, and before that
   version its spine skipped items that are not XHTML (an SVG or an image as
   a page of its own). For such a book KOReader can land that many chapters
   *later* than the app's. Most EPUBs have none. KOReader keeps that version in
   the book's own settings, so resetting them in KOReader re-renders it at the
   current version — at the cost of what else they hold, such as KOReader's
   highlights in that book.

### Activity log (optional)

Off unless switched on. When enabled, every mutation (book create/update/delete,
file upload, user creation, share create/revoke) writes a row naming the actor,
the action, the target and a short label — never a payload. The console's
**Activity** button reads it; only the master account can.

| Variable | Default | Meaning |
|---|---|---|
| `VELLUM_AUDIT` | off | `1`/`true` records who changed what |

Bounded on purpose: the oldest rows are trimmed beyond 50,000, so an unattended
server cannot fill its disk with a log. Writes are best-effort — a failed audit
row is logged and ignored rather than failing the request the user asked for.

### Scheduled backups (optional)

Off unless `VELLUM_BACKUP_DIR` is set. The server then writes the same archive
as the console's **Download a backup** (a consistent database copy plus
covers, book files and photos) into that folder on a schedule, and deletes the oldest ones
beyond a limit.

| Variable | Default | Meaning |
|---|---|---|
| `VELLUM_BACKUP_DIR` | off | Folder to write `vellum-backup-YYYYMMDD-HHMMSS.tar` files to |
| `VELLUM_BACKUP_INTERVAL` | `24` | Hours between backups |
| `VELLUM_BACKUP_KEEP` | `7` | How many to keep (minimum 1) |

- The interval counts from the newest backup in the folder, not from boot, so
  restarting the server does not trigger or postpone backups. With an empty
  folder the first one runs a minute after start.
- Files are written under a `.part` name and renamed when complete. Rotation
  touches only files matching the naming pattern above; anything else in the
  folder is left alone.
- In Docker the folder is *inside the container*: mount a host folder (see the
  commented volume in `docker-compose.yml`) and set `VELLUM_BACKUP_DIR=/backups`.
  A backup on the same disk as the library does not survive that disk failing;
  point it at another drive or a network share.
- The console's **Server** page shows the schedule, the newest backup and how
  the last run went; failures are also logged.

### Email (optional)

Off unless configured — a LAN server needs no mailer, and the app hides the
features that would need one (it learns this from `GET /api/capabilities`).

| Variable | Default | Meaning |
|---|---|---|
| `VELLUM_SMTP_HOST` | — | SMTP server; setting it turns mail on |
| `VELLUM_SMTP_PORT` | `587` | Submission port, STARTTLS |
| `VELLUM_SMTP_USER` | — | Username, if the relay wants one |
| `VELLUM_SMTP_PASS` | — | Password |
| `VELLUM_MAIL_FROM` | — | Sender address; **required** once the host is set |

For Gmail: `smtp.gmail.com`, port 587, and an **App Password** — which needs
2-step verification on the account, and is not your normal password. A
misconfiguration (bad port, missing `VELLUM_MAIL_FROM`) stops the server at
startup rather than surfacing later as a password reset that silently fails.

**In Docker, setting these in `.env` is not enough on its own.** Compose reads
that file only to substitute `${...}` inside `docker-compose.yml`; the container
gets exactly the variables the compose file names under `environment:`. All five
are named there, so an ordinary `.env` works — but a *modified* compose file that
drops one will silently disable mail, and `server/tests/compose_env.rs` exists to
fail the build when that happens. After editing `.env`, recreate the container
(`docker compose up -d`) rather than restarting it: a restart keeps the
environment the container was created with.

Once it is running, check it from the console rather than by inviting somebody:
**People → Send me a test** sends to your own address and shows the relay's own
refusal if there is one — `535 5.7.8 Username and Password not accepted` names
the variable to fix, where "could not send the email" does not. The same strip
says *Email is off* with a summary of these variables when nothing is set.

#### Sending books to an e-reader

With mail configured, the server also advertises `send_to_device` and the app's
book toolbar gains **Send to a device** (plan 5 #53). One step is easy to miss
and is not something Vellum can do for you:

> **The recipient service must approve your sender address.** Amazon only
> accepts a document from an address on the account's *Approved Personal
> Document E-mail List* — add whatever `VELLUM_MAIL_FROM` is, at
> *Manage Your Content and Devices → Preferences → Personal Document Settings*.
> Kobo and PocketBook have the same idea under different names. Until that is
> done, every send is refused **by the recipient**, not by Vellum, and the app
> shows the relay's refusal.

Two other limits worth knowing:

- **25 MB per book.** Enforced by Vellum before anything is sent, because
  base64 inflates an attachment by about a third and most services stop at
  50 MB. A larger book is refused with its size rather than accepted and lost.
- **The file's extension decides the conversion.** Send-to-Kindle reads the
  suffix, so books are attached as `Title.epub` / `Title.pdf`. EPUB is offered
  first where a book has both — Kindle has accepted EPUB since 2022, and a PDF
  arrives unconverted and is usually unreadable on a small screen.

Sends are rate-limited per user, like metadata lookups: outbound mail is a
shared, quota'd resource, and a loop over a whole library looks like abuse from
the relay's side.

**`VELLUM_PUBLIC_URL` matters.** Public share links embed it; if it says
`localhost`, that is what the links will say.

**`VELLUM_BOOTSTRAP_TOKEN` matters on a public host.** The first account to
register becomes the master. Without a bootstrap token, whoever reaches a fresh
server first gets it.

---

## First run

1. Start the server.
2. Open `http://<host>:<port>/` — the web console.
3. Register. A server with no accounts opens on the *Create the master account*
   form rather than a login box (and asks for the bootstrap token when one is
   set). **The first account is the master**; afterwards registration is closed,
   the console goes back to logging in, and the master provisions member
   accounts.
4. In the app: *Library server* → the same URL → sign in. On a self-signed
   setup, import the certificate when prompted.

---

## Backups

**The supported way is one request** (plan 5 #12). `GET /api/admin/snapshot`
streams a `.tar` containing a consistent copy of the database plus every cover,
book file, photo of a copy and profile photo:

```sh
curl -fL -H "Authorization: Bearer $TOKEN" \
     -o "vellum-$(date +%F).tar" \
     https://books.example.com/api/admin/snapshot
```

As a cron line:

```cron
17 3 * * * curl -fsSL -H "Authorization: Bearer $VELLUM_TOKEN" \
  -o /backups/vellum-$(date +\%F).tar https://books.example.com/api/admin/snapshot
```

It is master-only, and it uses SQLite's `VACUUM INTO` — which produces a
consistent single-file copy **without touching the live WAL**. That is exactly
the trap in doing it by hand: copying a `.db` while it is being written restores
to a database that is subtly wrong rather than obviously broken. The archive is
assembled on disk before streaming, so the host needs transient free space of
roughly the library's size.

To check what a running server thinks of its own storage first:

```sh
curl -H "Authorization: Bearer $TOKEN" .../api/admin/sweep -X POST
```

reports rows whose blobs are missing and blobs no row references, and **deletes
nothing** unless you add `?delete_orphans=true`.

Stopping the container and archiving the volume also works, and needs no token:

```sh
docker compose stop vellum
docker run --rm -v vellum-data:/data -v "$PWD:/out" debian:stable-slim \
  tar czf /out/vellum-backup.tar.gz -C /data .
docker compose start vellum
```

### Restoring

The archive holds `vellum.db` and the folders `covers/`, `files/`,
`copy-photos/` and `avatars/` (a folder is left out when the server never had
one). To restore:

1. Stop the server.
2. Unpack the archive into an empty folder.
3. Put `vellum.db` where `VELLUM_DB` points. Delete any `vellum.db-wal` and
   `vellum.db-shm` left there by the old database.
4. Put the folders inside `VELLUM_DATA_DIR`.
5. Start the server. It must be the version that made the backup, or a newer
   one.
6. Run the storage check above: it lists anything the database expects and the
   disk lacks.

Archives made before photos were included hold only `covers/` and `files/`, so
the check will list the photos as missing.

The **app** also exports a complete archive (Preferences → Backup), which is the
easier route for a single-user library.

---

## Upgrading

Migrations run automatically at startup and are forward-only:

```sh
docker compose pull && docker compose up -d   # compose (pulls the new image)
sudo systemctl restart vellum-server          # systemd
```

Back up first. There is no downgrade path — an older binary will not understand
a newer schema.

---

## Releases

Tagging `v*` builds server binaries for Linux (`x86_64`/`aarch64`, musl-static),
Windows and macOS, plus the Android app bundle and per-ABI APKs, and attaches
them to a GitHub Release with SHA-256 checksums
(`.github/workflows/release.yml`).

### Publishing

The same tag also builds the server image for `linux/amd64` and `linux/arm64`
and pushes it to GHCR and, when configured, Docker Hub (the `image` job). The
arm64 half is cross-compiled rather than emulated. Running the workflow by hand
(`workflow_dispatch`) builds both platforms and pushes nothing.

One-time setup by the repository owner:

1. Create a Docker Hub account (or use an existing one) and a repository named
   `vellum-server` in it.
2. Create a Docker Hub access token. Read/write scope is enough to push; the
   repository description is only synced if the token may also delete (Docker
   Hub's API requires it), and a token without that still publishes the image,
   with a warning on that one step.
3. Add repository secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`
   (*Settings → Secrets and variables → Actions*). Until both exist the job
   still succeeds, pushes to GHCR only, and says so in the log and job summary.
   If the token has expired the job fails, but only after the GHCR image is out:
   renew the token and re-run the job.
4. After the first push, make the GHCR package public (*your profile →
   Packages → vellum-server → Package settings → Change visibility*). A package
   created by a workflow starts private, so `docker pull` fails for everybody
   else until this is done.

The Linux desktop app is still built from source
(`flutter build linux`, then `scripts/install-dev.sh`); Flatpak/AppImage/MSIX
packaging is not done yet.

---

## Working on the server

Some queries are **compile-checked** against the schema (plan 5 #46): they use
`sqlx::query!`-family macros, verified at build time from the committed
`server/.sqlx/` data. That means no database is needed to build.

After editing or adding such a query, regenerate the data:

```sh
cd server
export DATABASE_URL="sqlite://$PWD/prepare.db?mode=rwc"
sqlx database create && sqlx migrate run
cargo sqlx prepare -- --lib
rm -f prepare.db*
```

CI fails if `.sqlx/` is out of date. Queries composed with `format!` (the
visibility predicate, the dynamic-table helpers) can't use the macros — they take
a string literal — so the migration is deliberately incremental, module by
module.
