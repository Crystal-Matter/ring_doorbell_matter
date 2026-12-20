# ring-doorbell-matter: matter-manager bridge (0.2.0)

Decisions (confirmed 2026-12-20):
- Ring login reaches the bridge both ways: a `login` command that writes
  `matter-data/ring.token` when run on the server, and an optional secret
  `refresh_token` setting that seeds that file.
- Each doorbell is two bridged devices: a Matter Doorbell, and the motion
  sensor with battery that home apps show today.

## Plan

- [x] Packaging: matter-bridge.yml, config.example.yaml, config.schema.json,
      compose, static multi-arch Dockerfile, CI, publish script
- [x] `config.cr`: refresh_token (secret, optional), motion_hold,
      battery_poll, motion_triggers
- [x] `login.cr`: login token (refresh token + hardware ID), seeding the
      token file from settings once per token, the interactive `login` command
- [x] `controller.cr`: Control interface over RingDoorbell::Client
- [x] `account.cr`: worker that discovers doorbells, listens for presses and
      reads batteries, off the protocol lock
- [x] `bridge.cr`: aggregator, a Doorbell and a sensor per Ring device, bound
      by Ring ID so they survive renames and other doorbells coming and going
- [x] `cli.cr`: env contract, `--help`, `--version`, `login`
- [x] Specs: config, login, bridge and worker against a stand-in for Ring
- [x] README
- [x] Checks: format, ameba, specs, build, local run, image build

## Review (2026-12-20)

- Each Ring device is two bridged devices under an aggregator: a Matter 1.6
  Doorbell (momentary switch, press then release on each ding) and an
  occupancy sensor named "<name> Motion". A battery doorbell's sensor is also
  a Power Source.
- Doorbells are discovered from the account and follow it at run time. They
  are bound by Ring ID (kept as the serial number), and endpoint numbers are
  never reused. An empty list from Ring removes nothing.
- The bridge starts and prints its pairing code without a login, and picks
  one up within 15 seconds. Ring is asked only from the worker fiber, never
  under the protocol lock.
- The occupancy HoldTime attribute is no longer exposed: controllers could
  write it, and the hold is a bridge setting.
- Checked: 33 specs, format, ameba, build, local run (pairing code stable
  across restarts, no-login warning, Ring rejecting a dummy token), amd64
  image build and run.
- Not checked: a real Ring login, a real press, pairing with a home app.
