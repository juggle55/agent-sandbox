# agent-sandbox

Run desktop AI agents for Linux in containers, so the agent and the code it runs can only
see what you hand it: one working folder, no access to your home directory, your keyring,
your host's D-Bus or (optionally) your home network.

Supported agents:

| Agent | Folder | Comes from |
|---|---|---|
| [Claude Desktop](https://claude.com/download) | `agents/claude` | Anthropic's apt repository (GPG-signed) |
| [Abacus AI Desktop](https://desktop.abacus.ai) | `agents/abacus` | Abacus's update feed (size and SHA-512 checked) |
| [ChatGPT Desktop](https://learn.chatgpt.com/codex/linux/linux-app) with Codex (preview) | `agents/chatgpt` | OpenAI's apt repository (GPG-signed) |
| [Google Antigravity](https://antigravity.google) | `agents/antigravity` | Google's apt repository (GPG-signed) |
| [OpenCode Desktop](https://opencode.ai/desktop) | `agents/opencode` | OpenCode's GitHub releases (SHA-256 checked) |

Each agent gets its own container, data folder, network and launcher, so one agent can't
read another's login or files. The apps show up as normal windows on your Wayland desktop,
with their own icons.

> **Unofficial.** This is a community project, not affiliated with or endorsed by Anthropic,
> Abacus.AI, OpenAI, Google or OpenCode's makers. The apps are downloaded from their makers while the images are built; they
> aren't redistributed here, and their own terms apply.

## Why

Desktop agents run tools (Claude Code, MCP servers, scripts, a browser) that execute commands
on your machine. If a web page, a dependency or a prompt injection makes one of them do
something harmful, it runs with your user's rights: it can read your SSH keys and browser
profiles, talk to your keyring, or reach every device on your network.

agent-sandbox limits that:

| | On the host | In agent-sandbox |
|---|---|---|
| Your home directory | everything | only the agent's data folder (see below) |
| Keyring, host D-Bus | yes | no; a private D-Bus and keyring inside |
| Home network, the host's own services, other agents | yes | blocked (optional) |
| Internet | yes | yes |
| Root or capabilities | – | none for the app (`cap_drop: ALL`, `no-new-privileges`) |
| Tools the agent installs | land on your system | stay in the container |

## Requirements

- Linux with a **Wayland** session (GNOME works best; X11 isn't supported)
- **Podman** (rootless, nothing runs as root) with `podman-compose`. Docker isn't supported.
- x86_64 or arm64, about 3 GB of disk space for the base image plus 1 to 2 GB per agent

## Install

```bash
git clone <this repository> ~/agent-sandbox
cd ~/agent-sandbox
./install.sh
```

It asks which agent to install, then, on the first run, a few questions for all agents
(Enter keeps the default):

| Question | Default |
|---|---|
| Color scheme | dark |
| Window buttons | close only (GNOME default) |
| Language of the apps (only if yours isn't English) | same as your computer |
| Block the home network | yes |
| Sandboxes inside the container (Chromium, the agents' own) | yes |
| Containers for tests (Podman inside the sandbox) | no |
| Chromium for browser tests | yes |
| GPU rendering | no |
| Extra Debian packages | none |
| Data folder, per agent | `~/container/<agent>-sandbox` |

It then builds the shared base image and the agent's image, checks the sandbox in a
throwaway container and adds the agent to your app menu ("Claude Sandbox", "Abacus AI
Sandbox", "ChatGPT Sandbox", "Antigravity Sandbox",
"OpenCode Sandbox"). Answers are saved in `~/.config/agent-sandbox/config` and
`~/.config/<agent>-sandbox/config`.

Keep the project folder outside every data folder: the launchers read `compose.yaml` from
it on every start, and no container may be able to change that file. `install.sh` refuses
to run from inside a data folder.

```bash
./install.sh --agent abacus           # install or update one agent (repeatable)
./install.sh --yes                    # no questions: update all installed agents
./install.sh --reconfigure            # ask the questions again
./install.sh --uninstall --agent abacus   # remove launcher, container, image, settings
./install.sh --uninstall              # the same for all agents (data folders stay)
```

## Use

- **Start:** the agent's entry in the app menu. Starting it again brings the window to the
  front.
- **Sign in:** the sign-in page opens in your normal browser; the link at the end
  (`claude://`, `abacusai-desktop://`) comes back to the sandbox.
- **Files for the agent:** put them into `<data folder>/workspace`. In the container that
  folder is `~/workspace`.
- **Drag and drop:** works for files from the workspace, and for content that the source app
  sends directly (e.g. an image from a web page). From any other folder only the path arrives,
  which the container can't open. Copy the file into the workspace first.
- **Links** from the app open in your host browser (http and https only).
- **Terminal:** the app's own terminal panel runs inside the container.

### Data folder

```
<data folder>/
├── home/        the container's home: app settings, login, history, caches
└── workspace/   your projects and files for the agent
```

Empty `home/` to sign out and reset everything. The login sits in a keyring in `home/`
whose password is stored next to it, so whoever can read that folder can use the login.

## Update

Run `./install.sh` again (or `./install.sh --yes` for all installed agents). The first build
of a day fetches the latest apps, Debian packages, Node patch release, uv and corepack; later
builds that day use the cache. The apps quit during the update; your data stays.

Updates offered inside the apps don't work in the container (Abacus AI Desktop would install
its package with root rights). Use `install.sh` instead.

## What's in the images

The base image is Debian 13 slim with Node.js 26 (nvm) with npm, corepack (pnpm, yarn),
Python 3 with venv, pip and uv/uvx, git and git-lfs, ripgrep, fd, jq, build-essential,
pkg-config, sqlite3, unzip/zip/xz/bzip2/zstd, less, nano, tree, file, patch, the libraries
Electron apps need and Chromium (optional). Each agent adds its app. Add more Debian packages
with `./install.sh --reconfigure`, e.g. `openssh-client gh shellcheck rsync`.

Tools that an agent installs at runtime (`npm i -g`, `apt` isn't possible) are lost when the
container is recreated, which happens on every update. Put permanent tools into the image.

The sandbox user is called `claudeuser` for every agent: the project started with Claude,
and apps store absolute paths (`/home/claudeuser/...`) that must keep working.

### SSH and git over SSH

Add `openssh-client` as an extra package. Keys then live in the container home, readable by
the agent, so create a key just for the sandbox (on GitHub, a deploy key per repository is
the safest choice) rather than copying your usual one. With the network block, only hosts on
the internet are reachable.

## How it works

- **Images:** `base/Dockerfile` holds everything the agents share and is built once;
  `agents/<name>/Dockerfile` builds on it and adds the app. Layers are shared on disk.
- **Display:** only the host's Wayland socket is mounted, as a single file.
- **D-Bus and keyring:** `agent-sandbox-start` starts a private D-Bus and gnome-keyring in
  the container, unlocks the keyring with a random password stored in the container home,
  then starts the app named by `SANDBOX_APP` in the agent's image. If that password doesn't
  open an existing keyring, it tries the one from older versions; if none fits, the keyring is
  moved aside (`keyrings.old-<date>`), never deleted, and you sign in again.
- **File chooser:** the Electron apps are built with GTK 3 and open dialogs through
  xdg-desktop-portal. Nautilus is registered as the portal's FileChooser backend, which gives
  the current GTK 4 dialog.
- **Links:** `xdg-open` in the container writes http(s) links into a pipe in the container
  home; the launcher on the host reads it and opens only well-formed http(s) URLs.
- **Network block:** private (RFC 1918), link-local and CGNAT ranges get no usable route.
  Each agent has a network of its own (`<agent>-sandbox-net`) whose routes for those ranges
  point to a gateway that doesn't exist. The agents' networks lie in 10.0.0.0/8 too, so they
  can't reach each other. The container's own network stays reachable, so DNS works.
  `agent-sandbox-selftest` checks the result on every install; the install stops if it fails.
- **Sandboxes inside the container:** Chromium (and with it the Electron apps), bubblewrap
  (Claude Code's command sandbox) and Landlock (Abacus AI's sandbox) isolate their own
  processes. Two container defaults stop the first two, and install.sh relaxes exactly those:
  - `seccomp.json` is Podman's default seccomp profile with two changes: `chroot` is allowed
    without `CAP_SYS_CHROOT`, and `sethostname`/`setdomainname` without `CAP_SYS_ADMIN`. The
    kernel still demands those capabilities in the caller's user namespace, so the calls only
    work inside a namespace the process created itself: `chroot` is what Chromium's sandbox
    does, the host name is for containers for tests (see there).
  - `/proc` is unmasked (`unmask=/proc/*`), because the kernel refuses a fresh `/proc` for
    bubblewrap while parts of the container's `/proc` are hidden. The container can then read
    kernel information such as `/proc/interrupts` that any process on your host can read;
    files for root stay closed to the sandbox user.

  The apps check on every start whether Chromium's sandbox works and otherwise run with
  `--no-sandbox`. Answer no to the question to keep Podman's defaults.
- **Users:** the sandbox user has your UID/GID, so files in the data folders belong to you.
  `userns_mode: keep-id` maps your user to it; nothing runs as root.

### Agent notes

- **Claude Desktop** comes from Anthropic's apt repository; the build stops unless the
  repository key has Anthropic's fingerprint.
- **Abacus AI Desktop** comes from the update feed the app itself uses
  (`abacus.ai/api/v0/_getDesktopAgentVersion`). It names the current version with download
  address, size and SHA-512; `agents/abacus/install-abacus-desktop` stops the build if the
  package doesn't match. Abacus doesn't sign its packages, so this is only as trustworthy as
  the HTTPS connection to abacus.ai. Its main window has a native frame, which Electron draws
  itself on GNOME, with GTK 3 (Electron links GTK 3, so `--gtk-version=4` has no effect).
  Its voice assistant is turned off before every start: while it is on, closing the window only
  hides it and the container keeps running, and without microphone, tray and global shortcuts
  it can't work in the container anyway.
- **ChatGPT Desktop** (with Codex) comes from OpenAI's apt repository. The repository key is
  part of this project (`agents/chatgpt/openai-chatgpt.asc`), because OpenAI has no lasting
  address for it; its fingerprint is the one in OpenAI's `install-arch.sh`. If OpenAI changes
  the key, the build stops. OpenAI calls the Linux app a preview and its native Wayland support
  experimental. Elsewhere the app can fall back to XWayland; the container has none.
  The normal sign-in ends at `127.0.0.1:1455`, which your browser looks for on the host, so it
  can't get back into the container. Sign in with a device code instead, while the app is open,
  then restart the app (not tested with an account yet; ChatGPT may first want device codes
  allowed in its security settings):
  `podman exec -it chatgpt-sandbox /usr/lib/chatgpt/resources/codex login --device-auth`
- **Google Antigravity** is the desktop app (`antigravity-app`), not the separate IDE. It comes
  from Google's apt repository; the build stops unless the repository key has the expected
  fingerprint. Google uses that key for all repositories on its Artifact Registry.
  Sign in with "Continue with Google", then "Trouble signing in? Enter authorization code": the
  page that opens then shows a code to paste into the app. The first page returns to a port on
  `localhost`, which your browser can't reach in the container (not tested with an account yet).
- **OpenCode Desktop** comes from the project's GitHub releases, which name the package's
  SHA-256; `agents/opencode/install-opencode-desktop` stops the build if the package doesn't
  match. Neither is signed, so this is only as trustworthy as the HTTPS connection to GitHub.
  The app isn't built with Electron: it gets no Chromium switches, and a second start reaches
  it through a socket (`SANDBOX_APP_SOCKET`). It draws in software; for GPU rendering it also needs the extra package `mesa-vulkan-drivers` (not tested).
  On its first start it downloads its browser engine into the container home. Its default project
  lies there too, so open `~/workspace` as the project. Signing in to model providers isn't
  tested yet.

### Adding an agent

Create `agents/<name>/` with an `agent.conf` (label, menu title, comment and a `NET_PREFIX`
not used by another agent, optionally the window's `APP_ID`) and a `Dockerfile` that starts
`FROM ${BASE_IMAGE}`, installs the app as root, switches back to `claudeuser` and sets
`SANDBOX_APP` to the program name (and, if needed, `SANDBOX_APP_ARGS` to extra switches for
it). If the app isn't built with Electron, also set `SANDBOX_APP_SOCKET` to the name (or a
pattern) of the socket in `XDG_RUNTIME_DIR` through which a second start reaches the running
app. An executable
`/usr/local/lib/agent-sandbox/pre-start` in the image runs before every start of the app. The
app's own `.desktop` file provides the icon and the app's own link types (such as `claude://`;
`http`, `https` and file types are left out). `./install.sh --agent <name>` then
does the rest.

### Containers for tests

Off by default. Turn it on with `./install.sh --reconfigure`.
The agent can then use `podman`, `docker`, `podman-compose` and the Docker API (`DOCKER_HOST`
is set, e.g. for Testcontainers) to run databases or build images. These containers run
inside the sandbox: they see only its files, the home network stays blocked for them, and they
stop when the app quits. Your host's Podman and its containers stay out of reach; the host's
Podman or Docker socket is never mounted, because that would give the agent your whole home.

It needs more rights than the rest, which is why you are asked:

- The container gets the capabilities `SETUID` and `SETGID`, so that Podman inside can use more
  than one user ID (databases switch to their own user). `agent-sandbox-init` hands them to a
  Podman service only; the app itself starts without any and talks to the service's socket.
  `no-new-privileges` stays on. If an agent got hold of them, it could become root in its
  container. On your host that is an unprivileged ID from your `/etc/subuid` range, and it
  can't change the network block. It opens more kernel code to the container, though.
- `/dev/net/tun`, for the containers' own networks.
- An agent's own sandbox (bubblewrap, Landlock) doesn't cover what it starts through Podman.
  The container around it still does.

Good to know:

- Images and volumes are in `<data folder>/home/.local/share/containers`. Files there can
  belong to other IDs; delete them with
  `podman unshare rm -rf <data folder>/home/.local/share/containers` while the app is closed.
- No memory or CPU limits for these containers, and no systemd inside them.
- Published ports (`-p`) are reachable inside the sandbox, not from your host.

### Letting an agent reach another container

Containers on an agent's network stay reachable by name:

```bash
podman network connect claude-sandbox-net my-database
```

The agent can then reach every port of that container, and that container keeps its own
network access, so only connect containers you'd trust with that.

## Limitations

- **Data can still leave over the internet.** The sandbox protects your host, not the data
  you put into the workspace. Don't keep secrets there that must not leave your machine.
- **Wayland only.** The apps can read the clipboard while they have focus, as any app can.
- **DNS uses your host's resolver**, so local host names still resolve, but connections to
  them are blocked.
- **IPv4 only** for the network block; the container networks are created without IPv6.
- **Without the network block the agents aren't kept apart** on the network.
- **Sandboxes inside the container need user namespaces** (and Landlock for Abacus AI's). If
  your host disables them for normal users, or AppArmor restricts them (Ubuntu 23.10 and
  later), the apps fall back to `--no-sandbox` and the agents'
  sandboxes aren't available; the container still isolates your host. The install check
  says which ones work.
- **No `sudo`/`apt` at runtime**, and containers inside the container only if you turn them on
  (see Containers for tests).
- **Not available:** computer use (screen capture and mouse/keyboard control of the host),
  global shortcuts, Claude's Cowork (needs a VM) and Abacus AI's Listener (macOS/Windows
  only), updates from inside the apps.
- **Files from outside the workspace** can't be opened or dropped (see Use).
- **Podman only.** With Docker, root in the container would be root on the host.
- **SELinux labeling is disabled** for these containers (`label=disable`), because SELinux
  would block the Wayland socket.
- **GPU rendering is optional** and lightly tested; software rendering is the default.

## Troubleshooting

| Problem | What to do |
|---|---|
| Nothing happens when starting | see `~/.cache/<agent>-sandbox/launcher.log` |
| `podman network create` fails: subnet in use | change `NET_PREFIX` in `agents/<agent>/agent.conf` |
| The sandbox check fails | read its message; for Podman, other containers on `<agent>-sandbox-net` keep an old network alive |
| Abacus build stops at "SHA-512 doesn't match" | try again later (the feed and the package can briefly disagree during a release); never skip the check |
| File dialog takes about 25 s to open | report it; the portal and Nautilus waited for each other |
| "containers for tests don't work" during the install | the lines below it say why; `/dev/net/tun` missing: `sudo modprobe tun`, then run `install.sh` again |
| Wrong icon in the dock | `APP_ID=<app id> ./install.sh --agent <agent>`; to keep it, set `APP_ID` in `agents/<agent>/agent.conf` |
| Logged out / start over | quit the app, empty `<data folder>/home` |

App logs are in `<data folder>/home/.config/<app name>/logs/`.

## Files

| File | Purpose |
|---|---|
| `install.sh` | questions, builds, self test, launchers, uninstall |
| `compose.yaml` | container settings shared by all agents |
| `seccomp.json` | seccomp profile for the sandboxes inside the container (see How it works) |
| `base/Dockerfile` | the shared base image |
| `base/agent-sandbox-init` | entrypoint: Podman service for tests (optional), then the app without any rights |
| `base/agent-sandbox-start` | private D-Bus and keyring, then the agent's app |
| `base/agent-sandbox-selftest` | checks capabilities, the network block and the sandboxes inside |
| `base/xdg-open` | hands links to the host browser |
| `base/containers.conf` | settings of the Podman inside (containers for tests) |
| `agents/<name>/agent.conf` | name in the menu, network of the agent |
| `agents/<name>/Dockerfile` | adds the app to the base image |
| `agents/abacus/install-abacus-desktop` | downloads and checks Abacus AI Desktop |
| `agents/opencode/install-opencode-desktop` | downloads and checks OpenCode Desktop |
| `agents/chatgpt/openai-chatgpt.asc` | key of OpenAI's apt repository |
| `agents/abacus/pre-start` | turns off Abacus's voice assistant, so closing the window ends the app |

Generated by `install.sh`: `~/.config/agent-sandbox/config` (shared settings),
`~/.config/<agent>-sandbox/config` and `compose.override.yaml` (per agent),
`~/.local/bin/<agent>-sandbox` (launcher) and
`~/.local/share/applications/<agent>-sandbox.desktop`.

## License

[MIT](LICENSE), except for `seccomp.json`: it is derived from the default profile of
[containers/common](https://github.com/containers/common/blob/main/pkg/seccomp/seccomp.json)
and stays under the [Apache License 2.0](LICENSES/Apache-2.0.txt). It was modified: `chroot` is
allowed without `CAP_SYS_CHROOT`, and `sethostname` and `setdomainname` without
`CAP_SYS_ADMIN`; nothing else was changed.

The apps aren't part of this repository; their makers' terms apply to them.
