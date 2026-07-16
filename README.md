# macos-setup

Idempotent macOS workstation provisioning in plain bash — no dependencies beyond
a fresh macOS install. A dependency-free port of my old Ansible setup
([ansible-macos-setup](https://github.com/revan/ansible-macos-setup)).

- Each step checks whether it is already done before acting, and logs
  run/skip/warn status with colors.
- Packages are managed with `brew bundle` and the [`Brewfile`](Brewfile).
- sudo is only requested by the specific steps that need it (`/etc/paths`,
  `/etc/shells`), and only when they actually have work to do.

## Usage

```sh
./setup.sh                 # run all steps in order
./setup.sh dotfiles mise   # run only specific steps
./setup.sh --upgrade       # also brew update && brew upgrade
./setup.sh --help          # list steps and options
```

On a brand-new machine, run `./setup.sh` and follow the prompts; if the Xcode
Command Line Tools dialog appears, finish it and re-run.

## Steps

| Step | What it does |
| --- | --- |
| `rosetta` | Installs Rosetta 2 |
| `xcode-clt` | Ensures Xcode Command Line Tools (git etc.) |
| `homebrew` | Installs Homebrew |
| `etc-paths` | Adds `/opt/homebrew/bin` to `/etc/paths` |
| `brew-packages` | Taps + trusts third-party taps, then `brew bundle` |
| `dotfiles` | Clones [dotfiles](https://github.com/revan/dotfiles) into `~/repo/dotfiles` (origin switched to ssh) and symlinks with `stow` |
| `fish-shell` | Adds fish to `/etc/shells`, sets it as the login shell |
| `mise` | Wires mise into fish, installs global python/node |
| `macos-defaults` | Finder/Dock/Spaces/keyboard `defaults write` settings |
| `sketchybar` | Installs the sketchybar app font, starts the brew service |

Versions, package lists, and stow packages are configured at the top of
[`setup.sh`](setup.sh) and in the [`Brewfile`](Brewfile).

Apple Silicon is assumed throughout (`/opt/homebrew`).
