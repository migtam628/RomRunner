# RomRunner Server

Host your own game library and download any game to your phone, tablet or TV from RomRunner, at home or away.

![The RomRunner Server web page](../docs/assets/img/server-web.png)

- **One small program** (about 3 MB, no dependencies) for Linux, macOS, Windows, a Raspberry Pi, a NAS or a VPS. Docker image too.
- **Web page** to upload games by drag and drop, browse by system with box art, search, rename, move to another system, and delete (deleted games go to a `.trash` folder, not gone).
- **Works with RomRunner out of the box:** add the server under **My servers** (the server icon in RomRunner's library) and your games show up in the app. Tap a game to download it into your library.
- **Downloads resume** when the connection drops (phone switching from Wi-Fi to mobile data, a tunnel, a sleeping router).
- **Accounts:** admins upload and organise; players browse and download. Passwords are stored as salted PBKDF2 hashes; sign-in attempts are rate-limited.
- **Sorts games like the app does:** by folder name (`GBA/`, `PS1/`, `Mega Drive/`…) and file extension, so a `.bin` in `Genesis/` is a cartridge and a `.chd` in `PS1/` is a disc.
- **Box art:** a picture next to the game with the same name (`Game.png`, or in a `covers/` folder), otherwise the libretro thumbnail for No-Intro style names.

RomRunner Server serves the games you put on it, nothing else. Use dumps of games you own.

## Quick start

### Download and run

Get `RomRunner-Server-<version>-<platform>` from the [latest release](https://github.com/migtam628/RomRunner/releases/latest), extract it and run:

```sh
./romrunner-server -roms /path/to/your/roms
```

On first run it creates an `admin` user and prints its password in the log. Open `http://<this-computer>:8686`, sign in, and change the password from the menu.

To choose the admin password yourself, set it before the first run:

```sh
ROMRUNNER_ADMIN_PASSWORD='something long' ./romrunner-server -roms /path/to/your/roms
```

### Docker

```sh
docker run -d --name romrunner-server --restart unless-stopped \
  -p 8686:8686 \
  -v /path/to/your/roms:/roms \
  -v romrunner-data:/data \
  -e ROMRUNNER_ADMIN_PASSWORD='something long' \
  ghcr.io/migtam628/romrunner-server:latest
```

The container runs as user 65532. If uploads fail with "permission denied", let that user write to your ROMs folder: `sudo chown -R 65532:65532 /path/to/your/roms`.

### Docker Compose, with HTTPS

`docker-compose.yml` and `Caddyfile` come with the server. At home:

```sh
ROMS=/path/to/your/roms ADMIN_PASSWORD='something long' docker compose up -d
```

On the internet, with a domain pointing at the machine and ports 80 and 443 open, Caddy gets the certificate:

```sh
DOMAIN=games.example.com ROMS=/srv/roms ADMIN_PASSWORD='something long' \
  docker compose --profile https up -d
```

### systemd (Linux, Raspberry Pi)

```sh
sudo useradd --system --home /var/lib/romrunner --create-home romrunner
sudo install -m 755 romrunner-server /usr/local/bin/
sudo cp romrunner-server.service /etc/systemd/system/
sudo systemctl enable --now romrunner-server
journalctl -u romrunner-server    # the first-run admin password is here
```

Games go in `/var/lib/romrunner/roms`. To use another folder, `sudo systemctl edit romrunner-server` and set `Environment=ROMRUNNER_ROMS=/your/folder` plus `ReadWritePaths=/your/folder`.

## Connect RomRunner

1. In RomRunner, tap the **server icon** at the top of the library to open **My servers**. (Versions before 0.1.21: the storefront icon, then the **My servers** tab.)
2. Tap **Add**.
3. Enter the server's address (for example `http://192.168.1.20:8686/` or `https://games.example.com/`), your user name and password.

The web page's **Connect the app** button shows the address to use. RomRunner lists the games for systems it plays on that device, with box art and sizes; tap one to download it into the library.

## Organising games

Put each system's games in its own folder. Any folder name the app recognises works: `GBA`, `Game Boy Advance`, `PS1`, `PSX`, `PlayStation`, `Genesis`, `Mega Drive`, `N64`, `SNES`… Uploads from the web page go into the right folder for you (it asks when a file type fits several systems, like `.iso` or `.zip`).

- Disc games: a single `.chd` file is best. Cue sheets with separate track files (`.cue` + `.bin`) show on the web page but not in the app, which downloads one file per game.
- Box art: put `Game Name.png` next to `Game Name.gba`, or in a `covers/` folder beside it.
- Changes made outside the web page (copying files in) show up within a minute, or right away with **Rescan library** in the menu.

## Away from home

Use HTTPS so your password and games travel encrypted: the Compose setup with Caddy above, your own reverse proxy (nginx, Caddy, Traefik), or a private network like Tailscale or WireGuard, where plain HTTP is fine because the tunnel is encrypted.

Behind a reverse proxy, pass the `Host` (or `X-Forwarded-Host`) and `X-Forwarded-Proto` headers so box-art links point at the right address, and don't limit the request body size or time out long requests, so big uploads work.

## Settings

| Flag | Environment | Default | |
|---|---|---|---|
| `-roms` | `ROMRUNNER_ROMS` | `./roms` | Your games |
| `-data` | `ROMRUNNER_DATA` | `./data` | Users and the signing key |
| `-addr` | `ROMRUNNER_ADDR` | `:8686` | Address and port to listen on |
| `-name` | `ROMRUNNER_NAME` | `RomRunner Server` | Name on the web page and in the app |
| `-max-upload-gb` | `ROMRUNNER_MAX_UPLOAD_GB` | `16` | Largest upload |
| | `ROMRUNNER_ADMIN` | `admin` | First admin's user name |
| | `ROMRUNNER_ADMIN_PASSWORD` | random, printed | First admin's password |

Lost the admin password? Stop the server and run:

```sh
ROMRUNNER_PASSWORD='new password' ./romrunner-server -data /path/to/data -set-password admin
```

## API

Everything the web page does is plain HTTP, so scripts can use it too. Sign in with HTTP Basic auth.

| | |
|---|---|
| `GET /index.json` | The library in RomRunner's index format (`tool/make_index.py` writes the same) |
| `GET /files/<path>` | Download a game; `Range` requests resume |
| `GET /api/library` | Games with sizes, systems and covers, plus disk space |
| `POST /api/upload?name=<file>[&system=<id>]` | Upload: the request body is the file (admins) |
| `POST /api/move` `{"id","name","system"}` | Rename or move to another system (admins) |
| `POST /api/delete` `{"id"}` | Move to `.trash` (admins) |
| `GET/POST /api/users`, `POST /api/users/delete` | Manage users (admins) |
| `GET /healthz` | `ok` |

```sh
# Upload a whole folder of GBA games (-T streams the file; -X POST is required)
read -rsp 'Password: ' PW; echo
for f in ~/dumps/gba/*.gba; do
  name=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$(basename "$f")")
  curl -fsS -u "admin:$PW" -X POST -T "$f" "https://games.example.com/api/upload?system=gba&name=$name"
done
```

## Building

Go 1.24 or newer, standard library only:

```sh
cd server
go test ./...
go build -o romrunner-server .
```

`systems.json` lists the systems, folder names and extensions; it's generated from the app so both sort games the same way. After changing `app/lib/models/console.dart`, run `python3 tool/gen_server_systems.py`.
