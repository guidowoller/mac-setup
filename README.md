# mac-setup

Personal macOS bootstrap and maintenance for several Macs.

What the repo covers:

- Homebrew packages (`Brewfile`)
- dotfiles (zsh, git, tmux, vim, nano) and configs (Neovim, Starship, iTerm2)
- helper scripts in `scripts/`, linked to `~/bin` (mode, vpn, ms365, drift, ...)
- 1Password SSH agent, SSH alias, WireGuard and LDAP via templates (no infrastructure data, see below)
- VS Code settings and extensions
- macOS preference restore
- Apache Directory Studio configuration
- Claude Code (CLI) including permission rules (`claude/settings.json`)

---

## 🚀 Bootstrap a new Mac

After a fresh macOS install, sign in to iCloud and run the script from the
iCloud Drive folder `bootstrap`:

    bash ~/Library/Mobile\ Documents/com~apple~CloudDocs/bootstrap/mac-bootstrap.sh

(`get_mac-setup.sh` in the same folder only clones the repo, for manual use.)

This will:

1. install the Xcode Command Line Tools (if missing; run the script again afterwards)
2. clone this repository shallow (`--depth 1`) to `~/mac-setup`, or pull it if it already exists
3. run `bootstrap.sh` from the repo: installs Homebrew
4. run `setup.sh`: installs all tools and configuration

The folder `bootstrap` also holds `wallpaper.jpg`, which `setup.sh` uses as a
fallback default wallpaper (the repo contains no image).

Afterwards work through [`POST-INSTALL.md`](POST-INSTALL.md).

---

## ⚙️ What setup.sh does

`setup.sh` is idempotent and can be rerun at any time. It

- asks for the Mac role once (see below)
- installs all Homebrew packages
- links the dotfiles and scripts (`~/bin`)
- configures the 1Password SSH agent
- fills the templates from 1Password (WireGuard, LDAP, SSH alias)
- sets up VS Code, Neovim and iTerm2
- restores macOS preferences and the default wallpaper
  (`~/Documents/wallpaper/wallpaper-freizeit.jpg` from iCloud Drive; skipped if not synced yet)
- restores the Apache Directory Studio (LDAP) configuration
- installs Claude Code and links its settings (see below)
- installs the git pre-commit hook
- installs the LaunchAgents from `launchagents/` (depending on the Mac role)

Problems that do not stop the run (locked 1Password, missing field, existing
file) are collected and listed at the end. Rerun `./setup.sh` after fixing them.

### Interactive steps

- **Mac role:** `u` = university, `p` = private (asked only once)
- **1Password:** enable `Settings → Developer → Use SSH Agent` and
  `Integrate with 1Password CLI`, then press ENTER
- **Apache Directory Studio:** `Help → Install New Software`,
  `https://directory.apache.org/studio/update/`, install *LDAP Browser*, then press ENTER

---

## 🏷️ Mac role

The role is stored in `~/.mac-role` (`uni` or `privat`) and controls:

- which 1Password WireGuard items are used
- which LaunchAgents are installed: the downloads watcher on every Mac, the
  calendar sync (`com.guido.ms365sync`), the Planner sync
  (`com.guido.plannersync`) and the GitLab sync (`com.guido.gitlabsync`) only
  on the private Mac, so that only one machine writes to the shared iCloud
  calendar and reminders

---

## 🧠 Commands

| Command | Purpose |
| --- | --- |
| `mode arbeit\|freizeit\|alles\|ich\|status` | Focus mode, wallpaper, running apps, VPN state (aliases `mu`, `mf`, `ma`, `mi`) |
| `mode wallpaper u\|f\|a\|i` | only set the wallpaper of a mode (aliases `wu`, `wf`, `wa`, `wi`) |
| `vpn start\|stop\|status` | WireGuard tunnels |
| `ms365.sh run\|check` | calendar sync (private Mac only) |
| `planner_sync.py login\|test\|sync` | Planner → Reminders (private Mac only, run with `uv run --script`) |
| `gitlab_sync.py test\|sync` | GitLab issues/to-dos → Reminders (private Mac only, run with `uv run --script`) |
| `drift` | differences between this Mac and GitHub |
| `brewcheck [--add]` | compare installed packages with the `Brewfile` |
| `histsync status` | shell history sync via iCloud |
| `upgrade [--check]` | pull the repo and update software |
| `update` | commit and push local changes |
| `doctor.sh` | health check of the whole setup |

### MS365 / calendar sync (private Mac only)

`sync_calendars.py` (run via `uv`) mirrors the BDV and DDV calendars into the
iCloud calendar "Guido". `ms365sync-run.sh` wraps it for launchd and writes a
status line for `ms365.sh check`.

### Planner → Reminders (private Mac only)

`planner_sync.py` (run via `uv`, hourly via launchd `com.guido.plannersync`)
mirrors the Microsoft Planner tasks assigned to me in the BDV and DDV tenants
into Apple Reminders (lists configured in `~/.config/planner-sync/config.json`,
default "Planner BDV" / "Planner DDV"). It uses Microsoft Graph with a one-time
sign-in per tenant (`planner_sync.py login BDV --browser`); config and token
cache live in `~/.config/planner-sync/`, not in the repo. With
`"zwei_wege": true` a reminder ticked off in Reminders is set to done in Planner.
Log: `~/Library/Logs/plannersync.out.log`. Tags cannot be set via the public
EventKit API; smart lists can filter by list instead.

### GitLab → Reminders (private Mac only, for now)

`gitlab_sync.py` (run via `uv`, hourly via launchd `com.guido.gitlabsync`)
mirrors open issues assigned to me (list "Uni Issues") and pending to-dos
(list "Uni ToDos") from the GitLab instance configured in
`~/.config/gitlab-sync/config.json` (the URL is not stored in the repo). The
token is a fine-grained personal access token (tab *User*: Work Item Read,
Todo Read + Update) stored in the login keychain (service `gitlab-sync`);
`setup.sh` copies it there from 1Password (item "FIM woller", field
`gitlab-sync`) if the keychain entry is missing.
Items closed or done in GitLab are ticked off, never deleted. With
`"zwei_wege": true` a to-do ticked off in Reminders is marked done in GitLab;
issues are never changed in GitLab. Log: `~/Library/Logs/gitlabsync.out.log`.

### Downloads watcher

`watch_downloads.sh` (fswatch, via launchd) moves finished files from
`~/Downloads` to iCloud Drive/Downloads (`sync_downloads.sh`). Log:
`~/Library/Logs/downloads-sync.log`.

---

## 🔐 WireGuard, LDAP, SSH alias (data from 1Password)

The repository contains no university infrastructure data (no endpoints,
AllowedIPs, peer keys, LDAP host, SSH host). Only templates with
`{{ op://... }}` references live in `templates/`; `setup.sh` fills them with
`op inject` while 1Password is unlocked:

| Template | Result |
| --- | --- |
| `templates/wg-*.conf.tpl` | `/opt/homebrew/etc/wireguard/wg-*.conf` |
| `templates/ldap-connections.xml.tpl` | Directory Studio `connections.xml` in `~/eclipse-workspace` |
| `templates/ssh-uni.conf.tpl` | `~/.ssh/config.d/uni.conf` (alias `uni`) |

Shared item for both Macs: Secure Note `Mac-Setup Uni` in vault `University`,
section `uni`, fields (type Text): `wg_fim5_peer_public_key`,
`wg_fim5_endpoint`, `wg_fim5_allowed_ips`, `wg_faith_peer_public_key`,
`wg_faith_endpoint`, `wg_faith_allowed_ips`, `ldap_host`, `ldap_port`,
`ldap_bind_dn`, `uni_ssh_host`, `uni_ssh_user`.

Per-Mac items (role `uni` / `privat`) with the fields `private` and `address`:
`WG-FIM5 Neu Guido Mac Uni|Privat` and `WG-FAITH Neu Guido Mac Uni|Privat`.
Each of these fields must exist exactly once; otherwise setup skips the config
and reports why.

The generated files are never synced back into the repo (`sync.sh` skips them
on purpose). `doctor.sh` reports missing or unfilled files.

---

## 🛡️ Pre-commit hook (no infrastructure data in the repo)

`hooks/pre-commit` runs before every commit and checks only the lines you add:

- against a list of forbidden terms (hostnames, IPs, peer keys, bind DN, ...)
  in `~/.config/mac-setup/forbidden.txt` - **outside** the repo, generated from
  the 1Password item `Mac-Setup Uni` by `hooks/update-forbidden.sh`
  (`setup.sh` runs it and sets `core.hooksPath` to `hooks`)
- against generic patterns (WireGuard `PrivateKey` with a real key, PEM private
  keys, 1Password service tokens)

Extra terms can be added by hand, one per line, in
`~/.config/mac-setup/forbidden-extra.txt`. Mark a single line deliberately with
`pre-commit:allow` to skip it. Do not bypass the hook with `--no-verify`.
`doctor.sh` checks the setup and runs a self-test.

See also [`SECURITY.md`](SECURITY.md).

---

## 🤖 Claude Code

`setup.sh` installs the Claude Code CLI with Anthropic's native installer
(`https://claude.ai/install.sh`, updates itself) unless `claude` is already
present. The `Brewfile` additionally lists the Claude desktop app.

**`claude/settings.json`** is linked to `~/.claude/settings.json` (user-wide
settings for every project). It contains permission rules that matter because
this repo is public:

- **deny** - Claude may never run `op read`, `op item get`, `op item list`,
  `op inject`, and may not read `~/.ssh/**`, `~/.config/mac-setup/**`
  (forbidden list) or the installed WireGuard configs
- **ask** - confirmation required for `git push`, `rm`, `sudo`,
  `git reset --hard` and `git filter-repo`

If a different `~/.claude/settings.json` already exists, setup does not replace
it and prints a warning; merge the rules by hand or remove the file and rerun
`./setup.sh`. Because it is a symlink, changes made through `/config` or
`/permissions` land directly in the repo and show up in `git status` - review
them before committing. `doctor.sh` checks that the CLI is installed and the
settings are linked.

**`CLAUDE.md`** (in the repo root) holds the project instructions Claude Code
reads in this repo: Mac roles, the hard rules for the public repo, bash 3.2
constraints and the commit routine.

---

## 📡 Drift display

With several Macs, `mac-setup` easily drifts apart. `scripts/drift.sh`
(alias `drift`) shows uncommitted local changes, commits not pushed and new
commits not pulled yet.

- `drift` - full report with a fresh query (exit code 1 on drift)
- iTerm shells run `drift.sh --prompt` at startup (from `dotfiles/.zshrc.iterm`):
  quiet unless there is something to do; the GitHub query (`git ls-remote` over
  HTTPS, hard timeout, no SSH agent / 1Password prompt) runs in the background at
  most every 30 minutes, so a warning appears in the next shell after the query
- `doctor.sh` includes the same check as a warning

It only displays; it never pulls or pushes by itself.

---

## 🍺 Brewfile check

`scripts/brewcheck.sh` (alias `brewcheck`) compares this Mac with the `Brewfile`:

- in the Brewfile but not installed here (`brew bundle check`)
- installed here but not in the Brewfile (`brew bundle cleanup`, dry run only)

`brewcheck --add` offers each unlisted package interactively for the Brewfile
(`y`/`N`/`q`); it never uninstalls anything. Packages that should deliberately
exist on one Mac only go into `~/.config/mac-setup/brew-ignore.txt` (one name
per line, not part of the repo). `doctor.sh` shows the result as a warning.

---

## 📂 Favorites (`fav` / `f`)

Quick directory jumps in iTerm, e.g. to the PARA folders and cloud drives.

```bash
f            # menu (fzf) with preview
f p          # shortcut or name, case-insensitive; a unique name prefix is enough (f proj)
f list       # all favorites
f add [-s] <name> [key]   # save the current directory
f edit       # edit your own list
```

The lists are **not in the repo** (they hold personal paths) but in iCloud Drive:
`bootstrap/favorites.txt` (general) and `bootstrap/favorites-local.txt` (own entries, override
the general ones). Template: `config/favorites.example.txt`. Line format:
`key[/key];name[/alias];path[;modes]`. Paths may use `~` and `*` (e.g. `GoogleDrive-*`).
The optional 4th field restricts an entry to certain modes (from `~/.mac-mode`, e.g.
`arbeit,alles`) in the menu; a direct `f <key>` works in every mode. Logic: `scripts/fav-resolve.sh`,
shell function: `dotfiles/favorites.zsh`. `doctor` warns if the list is missing (iCloud not synced yet).

## 📜 Shell history sync (iCloud)

The zsh history is shared between the Macs through iCloud Drive without a
file that two Macs write to (which causes conflict copies and lost lines):

- each Mac publishes only its **own** file:
  `iCloud Drive/shell-history/<computer name>.zsh_history`
- when an iTerm shell starts, `scripts/histsync.sh start` merges the files of the
  other Macs into the local `~/.zsh_history` (deduplicated by timestamp and
  command, sorted by time, at most 50000 entries) and publishes the own file;
  a shell exit publishes it again
- needs `EXTENDED_HISTORY` (set in `dotfiles/.zshrc.iterm`); before the first
  merge `~/.zsh_history.pre-histsync` is saved as a backup
- `histsync status` shows files, entry counts and age

Limits: the history lies unencrypted in iCloud. `HISTORY_IGNORE` skips commands
with obvious secrets (`PASSWORD=`, `TOKEN=`, ...) and commands starting with a
space are never stored - still, do not type secrets on the command line. Entries
from the other Mac appear in the next new shell after iCloud has delivered the
file. A merge replaces the history file, so a command written in the same
millisecond by another tab can get lost (very rare).

---

## 📝 Docs workflow (MkDocs + VS Code) and Git repos

All Git repos (docs and programming projects) live in `~/git` and are cloned/updated by
`scripts/repos-sync.sh` (also run by `setup.sh`). The list with the URLs is **not in the repo**
but in iCloud Drive: `bootstrap/repos.txt`. Template: `config/repos.example.txt`.
Line format: `name|url|type` (type optional).

```bash
repos-sync.sh           # clone missing repos, pull clean ones (--ff-only), apply the docs template
repos-sync.sh --check   # status only
docs-serve.sh           # MkDocs preview at http://127.0.0.1:8000 (dependencies via uv, nothing global)
```

`c` (function `repo`, `dotfiles/repos.zsh`, loaded in iTerm) opens a cloned repo in VS Code without
changing the directory: `c` shows an fzf menu (mouse works) of the repos from the list that exist
in `~/git`, `c <name>` opens directly (a name prefix is enough), `c list` shows them.

`g` (function `repocd`, same file) uses the same list but changes into the repo directory (`cd`)
instead of opening VS Code: `g` shows the fzf menu, `g <name>` jumps directly (a name prefix is enough).

`p` (function `proj`, `dotfiles/projects.zsh`, loaded in iTerm) changes into a folder inside the
projects directory: `p` shows an fzf menu of its subfolders, `p <name>` jumps directly (name, prefix or
unique part of the name), `p list` lists them, `p .` goes to the projects directory itself. The projects
directory is `$PROJ_DIR`, otherwise the `projekte` entry of the favorites list, otherwise `~/Documents/Projekte`.

Repos with type `mkdocs` get the template from `vscode/workspace/` as `.vscode/settings.json`
and `.vscode/tasks.json` — **local only** (`.vscode/` is added to `.git/info/exclude`, the team
repo stays untouched; a tracked `.vscode/settings.json` in the repo is never overwritten):

- **Auto commit on save, push by hand** via the GitDoc extension, only in these workspaces (never in
  the user settings, otherwise it would commit in every project). Commit 5 s after saving;
  `gitdoc.autoPush` and `autoPull` are `off`, so nothing reaches the shared GitLab repo until you run
  `dpush`. Push mode stays explicitly `push` — GitDoc's default is `forcePush`.
- **`dpush`** (`scripts/docs-push.sh`, run inside the repo): squashes all local commits that are not on
  the server yet into ONE commit with your message, rebases it onto the server state and pushes once.
  A backup branch `dpush-backup/<time>` is kept (last 5). Conflicts are resolved file by file (mine /
  server / merge in VS Code / abort); `dpush --check` only shows what would be pushed, `dpush --abort`
  cancels an unfinished rebase.
- **Screenshots**: copy a screenshot to the clipboard and paste (Cmd+V) into a Markdown file in
  `docs/`; VS Code saves the image to `images/<page name>/` next to the page and inserts the link.
- **Preview**: Cmd+Shift+B runs the task "MkDocs: Vorschau" (`docs-serve.sh`).

`doctor` checks the repo list, the GitDoc installation and that every `gitdoc.*` key of the
template exists in the installed extension version. The template is managed: local edits to
`.vscode/settings.json` of a docs repo are overwritten by the next `repos-sync.sh`.

## 🔄 Keeping Macs in sync

Two directions:

**Repo → this Mac:** `upgrade` (`scripts/upgrade.sh`)

1. `git pull --ff-only` (skipped if tracked files have local changes)
2. `brew update`, `brew upgrade`, `brew upgrade --cask`, `brew cleanup -s`
3. `brew bundle --no-upgrade`: installs packages other Macs added to the Brewfile
4. links new scripts from `scripts/` into `~/bin`
5. shows pending macOS updates (installing stays manual: `sudo softwareupdate -ia`)

At the end it lists what worked, what needs attention and hints such as
"run `./setup.sh` again". `upgrade --check` only reports and changes nothing.
It never runs `setup.sh`, installs macOS updates or uninstalls packages.

**This Mac → repo:**

    update

`update.sh` runs `backup.sh` (macOS preferences + `sync.sh`, which copies
local configs that are not symlinked), shows the changes, asks for
confirmation, commits, then `git pull --rebase` and `git push`.

Dotfiles, Starship, Neovim and the Claude Code settings are symlinks into the
repo, so changes to them are already in the working tree. SSH, WireGuard and
LDAP configs are never synced back. Before committing: `bash -n` on changed
scripts, `./doctor.sh`, `git status`.

---

## 📁 Repository structure

    mac-setup/
    ├── Brewfile              Homebrew packages
    ├── bootstrap.sh          installs Homebrew
    ├── setup.sh              first-time setup / rerun
    ├── doctor.sh             health check
    ├── sync.sh               local configs → repo
    ├── update.sh             commit + push
    ├── backup.sh             macOS preferences + sync.sh
    ├── CLAUDE.md             instructions for Claude Code
    ├── SECURITY.md           security notes
    ├── POST-INSTALL.md       manual checklist after setup
    ├── scripts/              helper scripts (linked to ~/bin)
    ├── dotfiles/             zsh, git, tmux, vim, nano
    ├── config/               Neovim, Starship, iTerm2 profiles
    ├── claude/               Claude Code settings.json
    ├── templates/            1Password templates (WireGuard, LDAP, SSH)
    ├── hooks/                git pre-commit hook
    ├── launchagents/         launchd jobs
    ├── macos/                preference backup / restore
    ├── apache-directory-studio/
    ├── 1password/            SSH agent config
    ├── vscode/               settings, keybindings, extensions, workspace/ (docs template)
    └── ssh/                  base SSH config
