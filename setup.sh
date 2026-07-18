#!/bin/bash
#
# Idempotent macOS workstation setup in plain bash — no dependencies beyond a
# fresh macOS install. Safe to re-run; each step checks whether it is already
# done before acting, and sudo is only requested by steps that need it.
#
# Usage:
#   ./setup.sh                 run all steps in order
#   ./setup.sh [step ...]      run only the named steps
#   ./setup.sh --upgrade       also update Homebrew and upgrade all packages
#   ./setup.sh --help          list steps and options
set -euo pipefail

# --- configuration -----------------------------------------------------------

REPO_DIR="$HOME/repo"
DOTFILES_REPO="https://github.com/revan/dotfiles.git" # initial clone; works without ssh keys
DOTFILES_ORIGIN="git@github.com:revan/dotfiles.git"   # origin is switched to ssh after clone
STOW_PACKAGES=(fish vim karabiner sketchybar aerospace ghostty)
TRUSTED_TAPS=(felixkratz/formulae nikitabobko/tap)
PYTHON_VERSION="3.14"
NODE_VERSION="24"

BREW_PREFIX="/opt/homebrew" # Apple Silicon assumed throughout
BREWFILE="$(cd "$(dirname "$0")" && pwd)/Brewfile"
SKETCHYBAR_FONT_URL="https://github.com/kvndrsslr/sketchybar-app-font/releases/download/v2.0.62/sketchybar-app-font.ttf"

ALL_STEPS=(rosetta xcode-clt homebrew etc-paths brew-packages dotfiles fish-shell mise macos-defaults sketchybar)

# --- logging -----------------------------------------------------------------

if [ -t 1 ]; then
  C_RUN=$'\033[36m' C_OK=$'\033[32m' C_SKIP=$'\033[90m' C_WARN=$'\033[33m'
  C_ERR=$'\033[31m' C_HEAD=$'\033[1m' C_OFF=$'\033[0m'
else
  C_RUN='' C_OK='' C_SKIP='' C_WARN='' C_ERR='' C_HEAD='' C_OFF=''
fi

log_head() { printf '\n%s==> %s%s\n' "$C_HEAD" "$*" "$C_OFF"; }
log_run() { printf '%s  ~ %s%s\n' "$C_RUN" "$*" "$C_OFF"; }
log_ok() { printf '%s  + %s%s\n' "$C_OK" "$*" "$C_OFF"; }
log_skip() { printf '%s  - %s%s\n' "$C_SKIP" "$*" "$C_OFF"; }
log_warn() { printf '%s  ! %s%s\n' "$C_WARN" "$*" "$C_OFF"; }
log_err() { printf '%s  x %s%s\n' "$C_ERR" "$*" "$C_OFF" >&2; }

# Request sudo only when a step actually has root-requiring work to do.
need_sudo() {
  if ! sudo -n true 2>/dev/null; then
    log_warn "sudo needed: $1"
  fi
  sudo -v
}

# set_default [-currentHost] <domain> <key> <bool|float|int|string> <value>
# Writes only when the current value differs; sets DEFAULTS_CHANGED=1 on write.
DEFAULTS_CHANGED=0
set_default() {
  local host=""
  if [ "$1" = "-currentHost" ]; then
    host="-currentHost"
    shift
  fi
  local domain=$1 key=$2 type=$3 value=$4 current want
  want=$value
  if [ "$type" = bool ]; then
    case "$value" in true | TRUE | yes | 1) want=1 ;; *) want=0 ;; esac
  fi
  # $host is intentionally unquoted: empty means no extra argument.
  current=$(defaults $host read "$domain" "$key" 2>/dev/null) || current='(unset)'
  if [ "$current" = "$want" ]; then
    log_skip "$domain $key is $value"
  else
    log_run "defaults ${host:+$host }write $domain $key -$type $value (was $current)"
    defaults $host write "$domain" "$key" "-$type" "$value"
    DEFAULTS_CHANGED=1
  fi
}

# --- steps -------------------------------------------------------------------

step_rosetta() {
  if arch -x86_64 /usr/bin/true >/dev/null 2>&1; then
    log_skip "Rosetta 2 already installed"
  else
    log_run "installing Rosetta 2"
    /usr/sbin/softwareupdate --install-rosetta --agree-to-license
    log_ok "Rosetta 2 installed"
  fi
}

step_xcode_clt() {
  if xcode-select -p >/dev/null 2>&1; then
    log_skip "Xcode command line tools already installed"
  else
    log_run "requesting Xcode command line tools"
    xcode-select --install
    log_err "finish the Command Line Tools install in the dialog, then re-run this script"
    exit 1
  fi
}

step_homebrew() {
  if [ -x "$BREW_PREFIX/bin/brew" ]; then
    log_skip "Homebrew already installed"
  else
    log_run "installing Homebrew (its installer handles sudo itself)"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    log_ok "Homebrew installed"
    eval "$("$BREW_PREFIX/bin/brew" shellenv)"
  fi
}

step_etc_paths() {
  if grep -qxF "$BREW_PREFIX/bin" /etc/paths; then
    log_skip "$BREW_PREFIX/bin already in /etc/paths"
  else
    need_sudo "append $BREW_PREFIX/bin to /etc/paths"
    printf '%s\n' "$BREW_PREFIX/bin" | sudo tee -a /etc/paths >/dev/null
    log_ok "added $BREW_PREFIX/bin to /etc/paths"
  fi
}

step_brew_packages() {
  local tap
  for tap in "${TRUSTED_TAPS[@]}"; do
    if brew tap | grep -qxF "$tap"; then
      log_skip "tap $tap already present"
    else
      log_run "brew tap $tap"
      brew tap "$tap"
      log_ok "tapped $tap"
    fi
    # An untrusted tap fails every brew operation once HOMEBREW_REQUIRE_TAP_TRUST
    # is set, so trust must happen before brew bundle. Cheap and idempotent.
    brew trust --tap "$tap" >/dev/null 2>&1 || log_warn "brew trust --tap $tap failed"
  done

  if [ "$UPGRADE" -eq 1 ]; then
    log_run "brew update && brew upgrade"
    brew update
    brew upgrade
    log_ok "brew packages upgraded"
  fi

  if HOMEBREW_BUNDLE_NO_UPGRADE=1 brew bundle check --file="$BREWFILE" >/dev/null 2>&1; then
    log_skip "Brewfile already satisfied"
  else
    log_run "brew bundle install"
    # A single failing cask should not abort the run; bundle keeps going and
    # reports failures at the end.
    if HOMEBREW_BUNDLE_NO_UPGRADE=1 brew bundle install --file="$BREWFILE"; then
      log_ok "Brewfile installed"
    else
      log_warn "brew bundle reported failures for some packages (continuing)"
    fi
  fi
}

step_dotfiles() {
  local dotfiles_dir="$REPO_DIR/dotfiles" pkg current_origin
  if [ -d "$dotfiles_dir/.git" ]; then
    log_skip "dotfiles already cloned at $dotfiles_dir"
  else
    log_run "cloning $DOTFILES_REPO"
    mkdir -p "$REPO_DIR"
    git clone "$DOTFILES_REPO" "$dotfiles_dir"
    log_ok "dotfiles cloned"
  fi

  current_origin=$(git -C "$dotfiles_dir" remote get-url origin)
  if [ "$current_origin" = "$DOTFILES_ORIGIN" ]; then
    log_skip "dotfiles origin already uses ssh"
  else
    log_run "switching dotfiles origin to ssh"
    git -C "$dotfiles_dir" remote set-url origin "$DOTFILES_ORIGIN"
    log_ok "dotfiles origin set to $DOTFILES_ORIGIN"
  fi

  for pkg in "${STOW_PACKAGES[@]}"; do
    log_run "stow $pkg"
    stow --dir="$dotfiles_dir" --target="$HOME" --restow "$pkg"
  done
  log_ok "dotfiles stowed"
}

step_fish_shell() {
  local fish_path="$BREW_PREFIX/bin/fish" current_shell
  if grep -qxF "$fish_path" /etc/shells; then
    log_skip "fish already in /etc/shells"
  else
    need_sudo "append $fish_path to /etc/shells"
    printf '%s\n' "$fish_path" | sudo tee -a /etc/shells >/dev/null
    log_ok "added $fish_path to /etc/shells"
  fi

  current_shell=$(dscl . -read "/Users/$USER" UserShell | awk '{print $2}')
  if [ "$current_shell" = "$fish_path" ]; then
    log_skip "default shell is already fish"
  else
    log_run "chsh -s $fish_path (asks for your login password)"
    chsh -s "$fish_path"
    log_ok "default shell set to fish"
  fi
}

step_mise() {
  local mise_bin fish_config="$HOME/.config/fish/config.fish" activate_line
  mise_bin="$(brew --prefix mise)/bin/mise"
  activate_line="$mise_bin activate fish | source"

  if [ ! -f "$fish_config" ]; then
    log_err "$fish_config missing — run the dotfiles step first"
    return 1
  fi
  if grep -qxF "$activate_line" "$fish_config"; then
    log_skip "mise activation already in config.fish"
  else
    log_run "adding mise activation to config.fish"
    printf '%s\n' "$activate_line" >>"$fish_config"
    log_ok "mise activation added to config.fish"
  fi

  install_mise_tool "$mise_bin" python "$PYTHON_VERSION"
  install_mise_tool "$mise_bin" node "$NODE_VERSION"
}

# install_mise_tool <mise-bin> <tool> <version>
install_mise_tool() {
  local mise_bin=$1 tool=$2 version=$3 cfg="$HOME/.config/mise/config.toml"
  # Done = pinned to this version in the global config and actually installed.
  if [ -f "$cfg" ] &&
    grep -qE "^${tool} *= *\"${version}\"" "$cfg" &&
    "$mise_bin" ls --installed "$tool" 2>/dev/null | grep -qF " ${version}."; then
    log_skip "$tool $version already installed and global"
  else
    log_run "mise use --global $tool@$version"
    "$mise_bin" use --global "$tool@$version"
    log_ok "$tool $version installed and set as global"
  fi
}

step_macos_defaults() {
  # Finder
  DEFAULTS_CHANGED=0
  set_default NSGlobalDomain AppleShowAllExtensions bool true
  set_default com.apple.finder AppleShowAllFiles bool true
  set_default com.apple.finder ShowPathbar bool true
  set_default com.apple.finder DisableAllAnimations bool true
  set_default com.apple.finder FXPreferredViewStyle string Nlsv # list view
  if [ "$DEFAULTS_CHANGED" -eq 1 ]; then
    log_run "restarting Finder"
    killall Finder || true
  fi

  # Dock behavior and Spaces (Dock *contents* are intentionally not managed)
  DEFAULTS_CHANGED=0
  set_default com.apple.dock autohide bool true
  set_default com.apple.dock autohide-delay float 0.2
  set_default com.apple.dock autohide-time-modifier float 0.4
  set_default com.apple.dock orientation string left
  set_default com.apple.dock mineffect string scale
  set_default com.apple.dock mru-spaces bool false
  set_default com.apple.dock expose-group-apps bool true
  set_default com.apple.dock wvous-br-corner int 1 # disable bottom-right Quick Note hot corner
  set_default NSGlobalDomain AppleSpacesSwitchOnActivate bool false
  set_default com.apple.Accessibility ReduceMotionEnabled bool true
  if [ "$DEFAULTS_CHANGED" -eq 1 ]; then
    log_run "restarting Dock"
    killall Dock || true
  fi

  # Window management (takes effect at next login)
  set_default com.apple.WindowManager EnableStandardClickToShowDesktop bool false
  set_default com.apple.WindowManager EnableTiledWindowMargins bool false

  # Keyboard
  set_default NSGlobalDomain ApplePressAndHoldEnabled bool false
  set_default NSGlobalDomain InitialKeyRepeat int 25
  set_default NSGlobalDomain KeyRepeat int 2
  set_default NSGlobalDomain NSAutomaticSpellingCorrectionEnabled bool false
  set_default NSGlobalDomain NSAutomaticCapitalizationEnabled bool false
  set_default NSGlobalDomain NSAutomaticPeriodSubstitutionEnabled bool false
  set_default NSGlobalDomain NSAutomaticQuoteSubstitutionEnabled bool false
  set_default NSGlobalDomain NSAutomaticDashSubstitutionEnabled bool false
  set_default com.apple.HIToolbox AppleFnUsageType int 0 # fn key does nothing
  set_default com.apple.Accessibility KeyRepeatDelay float 0.4
  set_default com.apple.Accessibility KeyRepeatInterval float 0.03
  clear_text_replacements

  # Trackpad
  set_default NSGlobalDomain com.apple.trackpad.forceClick bool false
  set_default NSGlobalDomain com.apple.trackpad.scaling float 1

  # Menu bar
  set_default -currentHost com.apple.controlcenter BatteryShowPercentage bool true
}

clear_text_replacements() {
  local current
  current=$(defaults read NSGlobalDomain NSUserDictionaryReplacementItems 2>/dev/null | tr -d '[:space:]') || current='(unset)'
  if [ "$current" = "()" ]; then
    log_skip "text replacements already empty"
  else
    log_run "clearing text replacements"
    defaults write NSGlobalDomain NSUserDictionaryReplacementItems -array
    DEFAULTS_CHANGED=1
    log_ok "text replacements cleared"
  fi
}

step_sketchybar() {
  local font="$HOME/Library/Fonts/sketchybar-app-font.ttf"
  if [ -f "$font" ]; then
    log_skip "sketchybar app font already installed"
  else
    log_run "downloading sketchybar app font"
    curl -fsSL "$SKETCHYBAR_FONT_URL" -o "$font"
    log_ok "sketchybar app font installed"
  fi

  if brew services list | awk '$1 == "sketchybar" && $2 == "started" { found = 1 } END { exit !found }'; then
    log_skip "sketchybar service already running"
  else
    log_run "brew services start sketchybar"
    brew services start sketchybar
    log_ok "sketchybar service started"
  fi
}

# --- main --------------------------------------------------------------------

usage() {
  cat <<EOF
Usage: ./setup.sh [--upgrade] [step ...]

Runs all steps in order when no step names are given.

Steps:
  ${ALL_STEPS[*]}

Options:
  --upgrade   also run brew update && brew upgrade
  -h, --help  show this help
EOF
}

main() {
  UPGRADE=0
  local requested=() name
  while [ $# -gt 0 ]; do
    case $1 in
    --upgrade) UPGRADE=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      log_err "unknown option: $1"
      usage
      exit 1
      ;;
    *) requested+=("$1") ;;
    esac
    shift
  done
  if [ ${#requested[@]} -eq 0 ]; then
    requested=("${ALL_STEPS[@]}")
  fi

  for name in "${requested[@]}"; do
    if ! declare -f "step_${name//-/_}" >/dev/null; then
      log_err "unknown step: $name"
      usage
      exit 1
    fi
  done

  # Make brew usable regardless of which subset of steps runs.
  if [ -x "$BREW_PREFIX/bin/brew" ]; then
    eval "$("$BREW_PREFIX/bin/brew" shellenv)"
  fi

  for name in "${requested[@]}"; do
    log_head "$name"
    "step_${name//-/_}"
  done
  printf '\n%sDone.%s\n' "$C_OK" "$C_OFF"
}

main "$@"
