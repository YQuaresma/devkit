#!/usr/bin/env bash
# Minimum requirements to clone this repo on a brand-new machine. Download
# standalone to $HOME and run — it installs git, gnupg and the gh CLI,
# authenticates with GitHub (no SSH key needed — auth and the devkit install below
# both go over HTTPS via gh), installs the devkit with its npx installer (which links its bin/ and
# install/ into ~/.devkit), then offers to run install/run-manifest.sh --install. It does not
# touch the dotfiles repo: clone it and run its sys-symlinks.sh separately. Deletes itself when done.
#
# Usage:
#   bash ~/initialise.sh
#
# Non-interactive auth: write the PAT to a file and point GH_TOKEN_FILE at it.
# The token is typed at a silent prompt, so it never lands on a command line
# or in shell history, and the file is created 0600 (umask 077).
#   (umask 077; IFS= read -rs pat && printf '%s' "$pat" > ~/.gh-token; unset pat)
#   GH_TOKEN_FILE=~/.gh-token bash ~/initialise.sh; rm -f ~/.gh-token
# (`;` not `&&`: delete the token file whether or not the run succeeded.)
#
# Do NOT pass the token itself on the command line (GH_TOKEN=<pat> bash …):
# it lands in shell history and is readable in /proc/<pid>/environ and `ps eww`
# by every process this user owns, for the whole run.
#
# functions.sh isn't on disk yet at any point this script runs (that's the whole
# reason it exists), so every stage below uses $OSTYPE//etc/debian_version
# directly instead of detect_os().
set -euo pipefail

# ---------------------------------
# Update APT Metadata (Debian)
# ---------------------------------
install_apt_metadata() {
    [[ -f /etc/debian_version ]] || return 0

    echo "--------------------------------"
    echo "Updating system packages..."
    echo "--------------------------------"
    # Remove broken ubuntu-virt apt hook before any apt operation (functions.sh not available yet)
    if [[ -f /etc/apt/apt.conf.d/99-ubuntu-virt.conf ]] && [[ ! -f /usr/bin/apt_hook_ubuntu_virt ]]; then
        echo "Removing broken apt hook: 99-ubuntu-virt.conf"
        sudo rm -f /etc/apt/apt.conf.d/99-ubuntu-virt.conf
    fi
    sudo apt-get update < /dev/null
}

# ---------------------------------
# Command Line Tools check (macOS)
# ---------------------------------
# Homebrew's installer installs the Command Line Tools itself, headlessly
# (softwareupdate through sudo), and only falls back to the xcode-select GUI
# popup when that fails — which can't be answered over SSH. Stop with a message
# instead of carrying on without them.
require_command_line_tools() {
    xcode-select -p &>/dev/null && return 0
    echo "The Xcode Command Line Tools are not installed, and Homebrew needs them." >&2
    echo "Homebrew installs them headlessly through sudo; over SSH run this script in a tty (ssh -t) so sudo can prompt." >&2
    echo "Finish the Command Line Tools install on the machine (or via a screen-share session), then re-run this script." >&2
    return 1
}

# ---------------------------------
# Install Homebrew (macOS)
# ---------------------------------
install_homebrew() {
    [[ "$OSTYPE" == darwin* ]] || return 0

    echo "--------------------------------"
    echo "Installing Homebrew..."
    echo "--------------------------------"

    if ! command -v brew &>/dev/null; then
        # Third-party installer fetched from Homebrew's mutable HEAD, deliberately
        # NOT pinned to a commit (Homebrew's official path; avoids bump upkeep).
        # Controls are transport-only: https for the request and every redirect,
        # and download to a file first so a truncated transfer isn't half-executed.
        echo "WARNING: Homebrew's install.sh is third-party code fetched at HEAD and not checksum-verified — review it if that matters to you." >&2
        local brew_installer rc=0
        brew_installer="$(mktemp)"
        # Explicit cleanup, not `trap ... RETURN`: that trap outlives this call
        # and would hit an unbound $brew_installer under `set -u` on later returns.
        curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL \
            https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$brew_installer" \
            && /bin/bash "$brew_installer" || rc=1
        rm -f "$brew_installer"
        if [[ "$rc" -ne 0 ]]; then
            require_command_line_tools || true
            return 1
        fi
    else
        echo "Homebrew already installed."
    fi

    # Homebrew's installer doesn't touch this shell's PATH, so a fresh install
    # isn't found until its bin directory is added here.
    if [ -d "/opt/homebrew/bin" ]; then
        export PATH="/opt/homebrew/bin:$PATH"
    elif [ -d "/usr/local/bin" ]; then
        export PATH="/usr/local/bin:$PATH"
    fi
    command -v brew &>/dev/null || return 1

    require_command_line_tools
}

# ---------------------------------
# Bootstrap Base Tools
# ---------------------------------
# macOS: git, gnupg and node come from Homebrew (the Command Line Tools git lags, and
# install/macos.cli.manifest lists both as brew formulae that the bootstrap already
# satisfies). curl is already satisfied by the system copy (install_homebrew above
# already relied on it), and zsh ships built into macOS (5.9+), no need for
# Homebrew's either. Debian: git, curl (not guaranteed present on minimal/cloud
# images), zsh (Debian doesn't ship it, and the manifest's default-shell row sets it as the
# default shell later), gnupg (verifies the GitHub CLI apt key), nodejs + npm (npx runs the devkit installer).
# build-essential/ca-certificates/software-properties-common aren't needed just
# to clone — they are Debian manifest rows, installed post-clone.
install_bootstrap() {
    if [[ "$OSTYPE" == darwin* ]]; then
        local formula
        for formula in git gnupg node; do
            if [[ -n "$(brew list --formula --versions "$formula" 2>/dev/null)" ]]; then
                echo "$formula already installed (Homebrew)."
            else
                echo "Installing $formula..."
                brew install "$formula"
            fi
        done

    elif [[ -f /etc/debian_version ]]; then
        local pkgs=()
        command -v git  &>/dev/null && echo "git already installed: $(git --version)" || pkgs+=(git)
        command -v curl &>/dev/null && echo "curl already installed." || pkgs+=(curl)
        command -v zsh  &>/dev/null && echo "zsh already installed."  || pkgs+=(zsh)
        # gpg verifies the GitHub CLI apt key in install_gh; minimal/cloud
        # Debian images don't ship it.
        command -v gpg  &>/dev/null && echo "gpg already installed."  || pkgs+=(gnupg)
        # npx runs the devkit installer (install_devkit); Debian packages npm apart from nodejs.
        command -v npx  &>/dev/null && echo "npx already installed."  || pkgs+=(nodejs npm)
        if [[ ${#pkgs[@]} -gt 0 ]]; then
            sudo apt install -y "${pkgs[@]}" < /dev/null
        fi

    else
        echo "Unsupported OS. Install git (and curl, zsh on Linux) manually and re-run."
        exit 1
    fi
}

# ---------------------------------
# Install & Authenticate GitHub CLI
# ---------------------------------
install_gh() {
    if command -v gh &>/dev/null; then
        echo "gh already installed: $(gh --version | head -1)"
    else
        echo "Installing gh CLI..."

        if [[ "$OSTYPE" == darwin* ]]; then
            brew install gh
        elif [[ -f /etc/debian_version ]]; then
            # Download as the user, verify, and only then install as root — never
            # pipe a network stream into a root-owned trust anchor.
            # Fingerprints: GitHub CLI's official Linux install docs
            # (https://github.com/cli/cli/blob/trunk/docs/install_linux.md) list two
            # signing keys, and the served keyring contains exactly those two
            # primaries (the older one is expired but still shipped).
            local gh_key
            gh_key="$(mktemp)"
            curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL \
                https://cli.github.com/packages/githubcli-archive-keyring.gpg -o "$gh_key"
            local found expected
            found="$(gpg --show-keys --with-colons "$gh_key" \
                | awk -F: '/^pub:/ { p=1; next } /^fpr:/ { if (p) { print $10; p=0 } }' | sort)"
            expected="$(printf '%s\n' \
                2C6106201985B60E6C7AC87323F3D4EA75716059 \
                7F38BBB59D064DBCB3D84D725612B36462313325 | sort)"
            if [[ -z "$found" || "$found" != "$expected" ]]; then
                echo "GitHub CLI apt key fingerprint mismatch — refusing to trust it." >&2
                echo "Expected exactly:" >&2; echo "$expected" | sed 's/^/  /' >&2
                echo "Got:" >&2; echo "$found" | sed 's/^/  /' >&2
                rm -f "$gh_key"
                exit 1
            fi
            sudo mkdir -p -m 755 /etc/apt/keyrings
            # Keyring stays binary (not armored), as the signed-by path expects.
            sudo install -m 0644 "$gh_key" /etc/apt/keyrings/githubcli-archive-keyring.gpg
            rm -f "$gh_key"
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
                | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
            sudo apt-get update < /dev/null
            sudo apt-get install -y gh < /dev/null
        else
            echo "Unsupported OS. Install gh manually and re-run."
            exit 1
        fi
    fi

    # gh auth status already reports success (and the account source, e.g.
    # "(GH_TOKEN)") when GH_TOKEN/GITHUB_TOKEN is set — no need to special-case it.
    if gh auth status &>/dev/null; then
        echo "gh already authenticated."
        return 0
    fi

    if [[ -n "${GH_TOKEN_FILE:-}" ]]; then
        [[ -r "$GH_TOKEN_FILE" ]] || { echo "GH_TOKEN_FILE not readable: $GH_TOKEN_FILE" >&2; return 1; }
        # Refuse a token file other users could read or have planted. BSD stat
        # (macOS) and GNU stat (Linux) take different flags.
        local mode owner
        if [[ "$OSTYPE" == darwin* ]]; then
            mode="$(stat -f %Lp "$GH_TOKEN_FILE")"
            owner="$(stat -f %u "$GH_TOKEN_FILE")"
        else
            mode="$(stat -c %a "$GH_TOKEN_FILE")"
            owner="$(stat -c %u "$GH_TOKEN_FILE")"
        fi
        if [[ "$owner" != "$(id -u)" ]]; then
            echo "GH_TOKEN_FILE is not owned by you: $GH_TOKEN_FILE" >&2
            return 1
        fi
        if (( (8#$mode & 8#077) != 0 )); then
            echo "GH_TOKEN_FILE is accessible by group/others (mode $mode): $GH_TOKEN_FILE — run: chmod 600 \"$GH_TOKEN_FILE\"" >&2
            return 1
        fi
        echo "Authenticating with GitHub from ${GH_TOKEN_FILE}..."
        # Token reaches gh over stdin only — never argv, never the environment.
        # The file is the user's, so it isn't deleted here — just remind them.
        local rc=0
        gh auth login --with-token < "$GH_TOKEN_FILE" || rc=$?
        echo "Reminder: delete the token file now: rm -f \"$GH_TOKEN_FILE\""
        return "$rc"
    fi

    echo "Authenticating with GitHub..."
    gh auth login
}

# ---------------------------------
# Install The Devkit (npx)
# ---------------------------------
# Runs the devkit's npx installer: it clones this repo to ~/Developer/Repos/devkit at the latest release and links its
# bin/ and install/ into ~/.devkit. Skipped when ~/.devkit already has run-manifest.sh.
# git reaches GitHub through gh's credential helper, set through git's environment so no config file is written;
# that is what lets the clone work when the repo is private. Needs Node 18+, which install_bootstrap installs.
install_devkit() {
    if [[ -f "$HOME/.devkit/install/run-manifest.sh" ]]; then
        echo "~/.devkit already installed — skipping."
        return 0
    fi

    local major
    major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)"
    if ! command -v npx &>/dev/null || (( major < 18 )); then
        echo "The devkit installer needs Node 18 or later with npx (found: $(node --version 2>/dev/null || echo none)). Install it and re-run." >&2
        return 1
    fi

    echo "Installing the devkit (npx)..."
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0="credential.https://github.com.helper" \
    GIT_CONFIG_VALUE_0='!gh auth git-credential' \
        npx --yes 'github:YQuaresma/devkit#semver:*' install
}

# ---------------------------------
# Hand Off To run-manifest.sh
# ---------------------------------
# Offers to run install/run-manifest.sh --install, the idempotent installer for everything else: the CLI tier, the
# Debian build toolchain and the default shell are rows of the OS manifest.
# Default is No, and it fails closed without a tty (same gate style as the dotfiles repo's sys-update.sh). confirm comes from the
# devkit's functions.sh — it only exists now that the devkit is installed, so it's sourced here, in a subshell, not
# at the top.
offer_install() {
    local install_cmd='bash ~/.devkit/install/run-manifest.sh --install'
    local manifest="$HOME/.devkit/install/run-manifest.sh"
    local functions="$HOME/.devkit/bin/functions.sh"

    echo "--------------------------------"
    echo "Bootstrap complete."
    echo "--------------------------------"
    echo "The dotfiles repo is separate: clone it, link ~/.dotfiles to it and run its sys-symlinks.sh."

    if [[ ! -f "$manifest" || ! -f "$functions" ]]; then
        echo "~/.devkit doesn't contain install/run-manifest.sh — run it from your clone once it's in place."
        echo
        return 0
    fi

    if [[ ! -t 0 ]]; then
        echo "Not an interactive shell — skipping the install. Run it yourself:"
        echo
        echo "  $install_cmd"
        echo
        return 0
    fi

    # shellcheck disable=SC1090  # path is the user's clone, not known statically
    if ( source "$functions" && confirm "Run install/run-manifest.sh --install now?" ); then
        bash "$manifest" --install
        echo
        echo "Restart your terminal (or run 'source ~/.zshrc') to apply the changes."
        echo "Optional, not run automatically — the GUI apps (incl. Docker):"
        echo
        echo "  bash ~/.devkit/install/run-manifest.sh --gui --install"
        echo
        echo "The OS-wide package upgrade is a separate step: sys-update.sh, from the dotfiles repo"
    else
        echo "Skipped. Run it when you're ready:"
        echo
        echo "  $install_cmd"
        echo
    fi
}

# ---------------------------------
# Remove the standalone download
# ---------------------------------
# Deletes this script only when it is a file somebody downloaded just to run it: named
# initialise.sh, not inside a git work tree and not under ~/.devkit. Run from the
# checkout (bash ~/.devkit/install/initialise.sh) it would dirty the tree and block every
# later devkit upgrade; piped (curl | bash) $0 is "bash", which may be an unrelated file.
remove_standalone_copy() {
    [[ -f "$0" && ! -L "$0" && "$(basename -- "$0")" == "initialise.sh" ]] || return 0
    local dir logical d
    dir="$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P)" || return 0
    logical="$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)" || return 0
    git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 && return 0
    case "$logical" in
        "$HOME/.devkit"|"$HOME/.devkit"/*) return 0 ;;
    esac
    # ~/.devkit/{bin,install} are links into the checkout: its real folders count as ~/.devkit too.
    for d in "$HOME/.devkit"/*; do
        [[ -d "$d" ]] || continue
        d="$(cd -- "$d" && pwd -P)"
        [[ "$dir" == "$d" || "$dir" == "$d"/* ]] && return 0
    done
    rm -- "$0"
}

# ---------------------------------
# Main
# ---------------------------------
main() {
    install_apt_metadata
    install_homebrew
    install_bootstrap
    install_gh
    install_devkit || exit 1

    # Downloaded standalone to run once — remove it now that its job is done.
    # Before the hand-off, so it is gone even if run-manifest.sh fails or is
    # declined (bash has already parsed everything up to the `main` call, and
    # run-manifest.sh is the re-run entry point from here on).
    remove_standalone_copy

    offer_install
}

main "$@"
