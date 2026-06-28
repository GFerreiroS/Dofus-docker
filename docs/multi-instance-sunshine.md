# Multi-instance Sunshine — launcher isolation, input isolation, audio

This documents the work to run **multiple containers each streaming Dofus over
Sunshine at the same time**, without their Ankama launchers interfering.

TigerVNC (and the other browser backends) already multibox cleanly — each
container runs in a normal bridged network namespace, so nothing here is needed
for them. **Everything below applies only to `VNC_BACKEND=sunshine`.**

## The root conflict

Two requirements fight each other:

| Component | Needs | Why |
|---|---|---|
| Ankama launcher ↔ game IPC | a **private `127.0.0.1`** | the launcher's Zaap server binds **hardcoded** `127.0.0.1:26116` + `26117`. `ZAAP_PORT` only moves the *game's* `--port`, **not** the server (verified). |
| Sunshine input (Xorg hot-plug) | udev uevents delivered to the container | kernel uevents are delivered **per network namespace**. |

Sunshine input is satisfied with `network_mode: host`. But that drops every
container's launcher — and any launcher running **natively on the host** — into
the *host's* loopback, so they all collide on `26116/26117`:

```
[TEXTSOCKETSERVER] starting server on port 26117
error: server error Error: listen EADDRINUSE: address already in use 127.0.0.1:26116
```

The game then connects to `26116`, finds no server, and shows **"can't connect
to the launcher."** (Confirmed: with the host-native launcher closed, the
container's launcher binds `26116/26117` fine and the game connects.)

## Phase 1 — launcher network-namespace isolation (implemented, opt-in)

Run **only the launcher (+ its child game)** in a private network namespace via
[`pasta`](https://passt.top/) (the `passt` package), which also NATs its
outbound traffic so login/patching still work. `localhost` becomes
per-instance, so `26116/26117` never collide — across instances *or* with a host
launcher. Sunshine stays in the container's host netns, so input hot-plug is
unaffected. X11 and PulseAudio reach the game over their `/tmp` and `/run` UNIX
sockets, which cross the netns boundary unchanged; the game's input still
arrives via X (Xorg/evdev), not the network.

**Enable it:** set `ZAAP_ISOLATE=1` (sunshine backend only). `setup.sh` provides
`/dev/net/tun` and `cap_add: NET_ADMIN` in the full-input override. The launcher
wrapper does a `pasta` **preflight** and silently falls back to a normal launch
if pasta / `/dev/net/tun` / caps are missing — so it can never FATAL the
launcher or affect TigerVNC.

**Default is OFF.** Before defaulting it on, verify the launcher's OAuth login
still works inside the private netns: login redirects to
`http://127.0.0.1:9001/authorized`, and the Chromium that opens it **must** run
inside the launcher's netns (as a child) to reach that loopback. If your client
desktop opens the login in a browser that's outside the netns, the redirect
can't be reached. Test login end-to-end with `ZAAP_ISOLATE=1` before relying on
it for daily use.

Files: `core/launcher/ankama-launcher.sh` (wrapper), `core/supervisor/launcher.conf`
(env), `entrypoint.sh` (`ZAAP_ISOLATE` default), `Dockerfile` (`passt`),
`setup.sh` (`/dev/net/tun` + `NET_ADMIN`).

## Phase 2 — per-instance INPUT isolation (BLOCKED upstream)

Even with Phase 1, `/dev/uinput` is a **global** kernel device, so virtual input
devices created by instance A's Sunshine are visible to instance B's Xorg and to
the host seat (the desktop-hijack problem). Wolf (games-on-whales) solves this
by tagging each device with a unique `UNIQ` attribute so it only attaches to its
originating container.

**Sunshine does not expose `UNIQ` yet** — it's an open feature request
([LizardByte discussion #793](https://github.com/orgs/LizardByte/discussions/793)).
Until upstream adds it (or we run a patched Sunshine / the Wolf input stack),
true cross-instance input isolation cannot be guaranteed. Practical stance:
multi-instance Sunshine is **headless-host only**, and simultaneous independent
control of several instances is gated on that upstream feature.

References: [Wolf fake-udev](https://games-on-whales.github.io/wolf/stable/dev/fake-udev.html),
[Faking udev for containers](https://abeltra.me/blog/docker-hotplug/).

## Audio — what Sunshine actually records

`audio_sink = dofus_null` (in `sunshine.conf`) makes Sunshine's recorder capture
**`dofus_null.monitor`** — verified live: the `sunshine-record` source-output
reads `dofus_null.monitor`, and a tone played into `dofus_null` is heard in
Moonlight. So the game stays pinned to **`dofus_null`** for every backend
(`core/launcher/ankama-launcher.sh`: `export PULSE_SINK=dofus_null`).

The confusing part: during a session Sunshine *also* creates
`sink-sunshine-stereo` and makes it the PulseAudio **default** sink
(`sunshine.log`: `Setting default sink to: sink-sunshine-stereo`). That's a red
herring — Sunshine does **not** record the default sink, it records `audio_sink`.
Pinning the game *off* `dofus_null` (onto the default) is what breaks audio.

So "no audio in Moonlight" almost always means **the game isn't actually
producing sound** — i.e. it exited on the launcher-IPC error and never ran. Fix
that (close the host launcher, or `ZAAP_ISOLATE=1`) and audio follows.

## setup.sh guard: one Sunshine per host

Because Sunshine↔Sunshine input can't be isolated yet (Phase 2), **`setup.sh`
refuses to configure a second Sunshine instance.** When you pick the `sunshine`
backend it runs `pgrep -x sunshine`; if any Sunshine is already running on the
host — a dofus-docker container *or* a native install — it prints an error and
**exits without writing `.env`/the override**:

```
✖ A Sunshine instance is already running on this host (pid(s): …).
  Two Sunshine instances would cross-drive each other's mouse and keyboard …
  Stop the running one first:
      docker compose down            # if it's a dofus-docker container
      (or quit your native Sunshine)
  To run several Dofus at once, use the TigerVNC backend instead.
```

This guard only triggers for the **sunshine** backend. It also fires if you
re-run `setup.sh` while your own Sunshine container is still up — stop it first
(`docker compose down`) then re-run. VNC backends are never blocked.

## Quick reference

- Single instance, desktop test: leave `ZAAP_ISOLATE=0`; **close any host-native
  Ankama launcher** first (it owns `26116/26117`).
- Multiple instances: separate clones/dirs, unique `SUNSHINE_PORT` (base +
  index×100) and `INSTANCE_NAME`/`COMPOSE_PROJECT_NAME`, **`ZAAP_ISOLATE=1`** in
  each `.env`. Headless host only (Phase 2 caveat).
