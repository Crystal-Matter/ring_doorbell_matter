# ring-doorbell-matter

A Matter bridge for Ring doorbells, built to run under
[matter-manager](https://github.com/Crystal-Matter/matter-manager). It uses
[`ring_doorbell`](https://github.com/stakach/ring_doorbell), which hears about a press from Ring
within a second or two, the way the Ring app does. Ring has no local API, so the bridge needs a
Ring login and an internet connection.

## What a home app sees

Every doorbell on the Ring account is two devices on the bridge. Doorbells are found by
themselves, and follow the account: one that's added, renamed or removed in Ring is added,
renamed or removed on the bridge the next time it's read.

**A doorbell**, with the doorbell's Ring name. This is how Matter 1.6 describes one: a button that
reports each press. Home apps don't show Matter doorbells yet. It's there for when they do.

**A motion sensor**, with "Motion" added to the name, for home apps today. A press triggers it for
30 seconds, and pressing again starts the time over, so an automation on "motion detected" runs
when somebody rings. An intercom's buzz counts as a press. For a battery doorbell the sensor also
reports the battery level, and whether it's low (20% and under) or critical (10% and under).

A doorbell that Ring says is offline shows as not responding. Motion seen by a doorbell's camera
doesn't trigger the sensor unless `motion_triggers` is on.

## Install with matter-manager

1. In matter-manager, add a bridge from `Crystal-Matter/ring_doorbell_matter` and start it.
2. Log in to Ring, one of two ways. Both ask for your Ring email, password and the verification
   code Ring sends you.

   On the server, in the bridge's directory (`bridges/ring-doorbell-matter` in the manager's
   home). This saves the login where the bridge keeps it, and the bridge finds it within 15
   seconds:

   ```shell
   docker compose run --rm ring-doorbell-matter login
   ```

   Or on any computer with Docker. This prints a login token, which you paste into **Ring login
   token** in the bridge's settings:

   ```shell
   docker run --rm -it stakach/ring-doorbell-matter login
   ```

3. Add the bridge to your home. The doorbells appear once the login works.

Ring replaces the login as it's used. The one in use is kept in `matter-data/ring.token`, and
the token in the settings is only read when it changes, so it can stay there after it has been
used. The login is as good as your password: keep `matter-data` private. matter-manager's
backups include it.

When Ring rejects the login, the bridge logs it, shows the doorbells as not responding and tries
again every 10 minutes. Log in again either way, then restart the bridge to skip the wait.

## Configuration

`config.yaml`, see [`config.example.yaml`](config.example.yaml) and
[`config.schema.json`](config.schema.json). Every setting is optional:

| Key | Default | |
|-----|---------|---|
| `refresh_token` | | The login token the `login` command printed. Not needed when the login was made on the server. |
| `motion_hold` | `30` | Seconds the motion sensor stays triggered after a press, 1 to 3600. |
| `battery_poll` | `3600` | Seconds between reads of the doorbells and their batteries, 60 to 86400. Ring limits how often it can be asked. |
| `motion_triggers` | `false` | Motion at a doorbell triggers its sensor too. |

The environment sets where things are kept:

| Variable | Default | |
|----------|---------|---|
| `RING_CONFIG_FILE` | `config.yaml` | The configuration |
| `MATTER_STORAGE_FILE` | `data/ring-doorbell-matter.yml` | The bridge's Matter state |
| `RING_TOKEN_FILE` | `ring.token` beside the Matter state | The Ring login |
| `MATTER_PORT` | `5540` | The Matter UDP port |
| `LOG_LEVEL` | `info` | |

## Running without matter-manager

```shell
cp config.example.yaml config.yaml
docker compose run --rm ring-doorbell-matter login
docker compose up -d
docker compose logs | grep "pairing code"
```

`network_mode: host` is required for Matter. The container runs as `MATTER_UID:MATTER_GID`,
1000:1000 unless set, which has to be able to write `./matter-data`.

Or from source, with Crystal 1.22 or later:

```shell
shards build ring-doorbell-matter
bin/ring-doorbell-matter login
bin/ring-doorbell-matter
```

## Upgrading from 0.1

0.1 was a single Matter device with one endpoint for each doorbell. 0.2 is a bridge with a
different layout, so:

1. Remove the old device from your home app.
2. Copy the old `data/ring.token` to `matter-data/ring.token` to keep the login.
3. `MOTION_HOLD`, `BATTERY_POLL` and `MOTION_TRIGGERS` are now `motion_hold`, `battery_poll` and
   `motion_triggers` in `config.yaml`.
4. Start the bridge and add it to your home with its new pairing code. The old Matter storage
   file isn't used.

## Development

```shell
shards install
crystal spec
crystal tool format
shards build ameba && bin/ameba
```

The specs run against a stand-in for Ring, no account is needed.
`scripts/publish-image.sh` builds and pushes `stakach/ring-doorbell-matter:latest` for amd64 and
arm64.

## Contributors

- [Stephen von Takach](https://github.com/stakach) - creator and maintainer
