#!/usr/bin/env bash
# Tests for `install/run-manifest.sh --gui`, the GUI apps of both OSes: macos.gui.manifest (Homebrew casks; macOS is
# simulated with `uname` and `brew` stubs) and debian.gui.manifest (the real apt, app-tarball and
# vendor-script channels). The Debian tests need a Debian-like /etc/os-release, which detect_os reads, and skip
# elsewhere; `bash tests/run.sh --debian` runs them in a container. They stub sudo, dpkg, apt-cache, gpg, curl and sh, so
# apt, the network and /etc are never touched: repo and key files land under the sandbox. The channels have their own
# tests (test-manifest-apt-npm-asdf.sh, test-manifest-download.sh, test-manifest-vendor-clone.sh).
# Run: bash tests/test-install-gui.sh [name-substring...]
# shellcheck disable=SC2034,SC2016
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
INSTALL_DIR="${REPO_ROOT}/install"
RUN_CLI="${INSTALL_DIR}/run-manifest.sh"

# gui ARG... — run-manifest.sh --gui ARG...
gui() { bash "${RUN_CLI}" --gui "$@"; }

# casks — the macOS rows installed through Homebrew; mac_apps / debian_apps — every row name of
# install/macos.gui.manifest / install/debian.gui.manifest.
casks() { sed -n 's/^\([^#|]*\)|brew|.*/\1/p' "${INSTALL_DIR}/macos.gui.manifest"; }
cask_pkgs() { sed -n 's/^[^#|]*|brew|--cask \([^;]*\).*/\1/p' "${INSTALL_DIR}/macos.gui.manifest"; }
mac_apps() { sed -e '/^#/d' -e '/^$/d' -e 's/|.*//' "${INSTALL_DIR}/macos.gui.manifest"; }
debian_apps() { sed -e '/^#/d' -e '/^$/d' -e 's/|.*//' "${INSTALL_DIR}/debian.gui.manifest"; }

# stub_pinned_tap — the third-party tap row (orca) checks its tap out at tap-ref= first: `brew --repo` (answered by
# the brew stubs below) names a tap dir, and git reports that dir already at the manifest's pin.
stub_pinned_tap() {
    local ref
    ref="$(sed -n 's/.*;tap-ref=\([0-9a-f]\{40\}\).*/\1/p' "${INSTALL_DIR}/macos.gui.manifest")"
    stub git 'case "$*" in *"rev-parse HEAD") echo '"${ref}"' ;; *) exit 0 ;; esac'
}

# Debian GUI apps in run order: the apt rows by name, then the other channels by channel name (app-tarball:
# jetbrains-toolbox, postman; jetbrains-plugin: atom-material-icons-rider, atom-material-icons-webstorm; vendor-script: herdr-app, zed).
DEBIAN_ORDER=$'1password\nclaude\ndocker-desktop\ndocker-engine\nfirefox\nflameshot\nghostty\ngitkraken\ngoogle-chrome\nhelium-browser\nsolaar\nvisual-studio-code\njetbrains-toolbox\npostman\natom-material-icons-rider\natom-material-icons-webstorm\nherdr-app\nzed'
# What a fresh install installs: everything but the Rider and WebStorm plugins, skipped while the IDE was never started.
DEBIAN_INSTALLED="$(printf '%s\n' "${DEBIAN_ORDER}" | grep -vx -e atom-material-icons-rider -e atom-material-icons-webstorm)"

# -------------------------------------------------------------- macOS

t_macos_install_adopts_only_the_missing_casks() {
    stub uname 'echo Darwin'
    stub_pinned_tap
    stub brew '[[ "$1" == --repo ]] && { echo /tap; exit 0; }; [[ "$1 $2" == "list --cask" ]] && printf "firefox\nzed\n"; exit 0'
    run gui --install
    assert_status 0
    assert_out_cols firefox "Already installed" "firefox"
    assert_out_cols zed "Already installed" "zed"
    assert_out_has "GUI apps installation complete."
    local installs want
    installs="$(calls brew | grep '^install --cask' | sed 's/^install --cask --adopt //')"
    want="$(cask_pkgs | grep -vx -e firefox -e zed)"
    assert_eq "${want}" "${installs}" "casks passed to brew install"
    [[ "$(calls brew | grep -c -- '--adopt')" -eq "$(printf '%s\n' "${want}" | wc -l | tr -d ' ')" ]] || fail "every install must use --adopt"
}

t_macos_install_matches_whole_names_survives_one_failure_and_reports_it() {
    stub uname 'echo Darwin'
    stub_pinned_tap
    stub brew '
[[ "$1" == --repo ]] && { echo /tap; exit 0; }
[[ "$1 $2" == "list --cask" ]] && { printf "visual-studio-code-insiders\n"; exit 0; }
[[ "${@: -1}" == rectangle ]] && exit 1
exit 0'
    run gui --install
    assert_status 1
    assert_out_row rectangle "Failed to install - continuing..."
    assert_out_has "finished with failures: rectangle"
    assert_out_row zed Installed
    calls brew | grep -qx 'install --cask --adopt visual-studio-code' \
        || fail "a cask whose name merely starts like an installed one must still be installed"
}

t_macos_remove_uninstalls_only_what_is_installed() {
    stub uname 'echo Darwin'
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "firefox\nzed\nsomething-else\n"; exit 0'
    run gui --uninstall
    assert_status 0
    assert_eq $'uninstall --cask firefox\nuninstall --cask zed' "$(calls brew | grep '^uninstall')"
    assert_out_row ghostty "Not installed"
    assert_out_has "GUI apps removal complete."
    assert_out_lacks "autoremove"
}

t_macos_remove_keeps_going_after_a_failed_uninstall() {
    stub uname 'echo Darwin'
    stub brew '
[[ "$1 $2" == "list --cask" ]] && { printf "firefox\nzed\n"; exit 0; }
[[ "$3" == firefox ]] && exit 1
exit 0'
    run gui --uninstall
    assert_status 1
    assert_out_row firefox "Failed to remove - continuing..."
    assert_out_has "finished with failures: firefox"
    assert_out_row zed Removed
}

t_macos_only_limits_install_and_uninstall_to_the_named_casks() {
    stub uname 'echo Darwin'
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "zed\n"; exit 0'
    run gui --install --only notion --only zed --only firefox
    assert_status 0
    assert_eq $'install --cask --adopt firefox\ninstall --cask --adopt notion' "$(calls brew | grep '^install')"
    assert_out_cols zed "Already installed" "zed"
    : > "${TEST_TMP}/calls-brew"
    run gui --uninstall --only zed --only notion
    assert_eq "uninstall --cask zed" "$(calls brew | grep '^uninstall')"
    assert_out_row notion "Not installed"
    assert_out_lacks "firefox"
}

t_macos_tells_a_vanished_cask_apart_from_a_failed_install() {
    stub uname 'echo Darwin'
    stub brew '
[[ "$1 $2" == "list --cask" ]] && exit 0
[[ "$1" == install && "${@: -1}" == rectangle ]] && exit 1
[[ "$1" == info && "$3" == rectangle ]] && exit 1
[[ "$1" == install && "${@: -1}" == zed ]] && exit 1
exit 0'
    run gui --install --only rectangle --only zed
    assert_status 1
    assert_out_has "Cask not found in Homebrew: rectangle"
    assert_out_lacks "Cask not found in Homebrew: zed"
    assert_out_row zed "Failed to install - continuing..."
    assert_out_has "finished with failures: rectangle zed"
}

t_macos_upgrade_runs_brew_only_for_outdated_casks_and_lists_once() {
    stub uname 'echo Darwin'
    stub brew '
[[ "$1 $2" == "list --cask" ]] && printf "zed\nnotion\n"
[[ "$1" == outdated ]] && printf "notion\n"
exit 0'
    run gui --upgrade --only zed --only notion
    assert_status 0
    assert_eq "upgrade --cask notion" "$(calls brew | grep '^upgrade')"
    assert_eq 1 "$(calls brew | grep -c '^outdated')" "brew outdated must run once, not per cask"
}

t_macos_dry_run_reports_and_changes_nothing_and_upgrade_skips_what_is_not_installed() {
    stub uname 'echo Darwin'
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "zed\n"; [[ "$1" == outdated ]] && printf "zed\n"; exit 0'
    run gui --install --dry-run --only zed --only notion
    assert_status 0
    assert_out_cols zed "Already installed" "zed"
    assert_out_has "Would run: brew install --cask --adopt notion"
    assert_out_has "Dry run: nothing was changed."
    ! calls brew | grep -q '^install' || fail "a dry run installed something: $(calls brew)"
    run gui --uninstall --dry-run --only zed
    assert_out_has "Would run: brew uninstall --cask zed"
    ! calls brew | grep -q '^uninstall' || fail "a dry run uninstalled something"
    run gui --upgrade --only zed --only notion
    assert_eq "upgrade --cask zed" "$(calls brew | grep '^upgrade')"
    assert_out_row notion "Not installed - skipping"
}

t_macos_list_prints_the_cask_names() {
    stub uname 'echo Darwin'
    run gui --list
    assert_status 0
    assert_eq "$(casks)"$'\natom-material-icons-rider\natom-material-icons-webstorm' "${OUT}"
}

t_macos_an_app_that_brew_does_not_list_is_reported_as_not_adopted_not_as_missing() {
    stub uname 'echo Darwin'
    mkdir -p "${HOME}/Applications/Zed.app"
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "firefox\n"
[[ "$1" == info ]] && printf "{\"casks\":[{\"artifacts\":[{\"app\":[\"Zed.app\"]},{\"zap\":[]}]}]}\n"; exit 0'
    run gui --upgrade --only zed
    assert_status 0
    assert_out_cols zed "Installed but not adopted - run --install to adopt it"
    assert_out_lacks "Not installed - skipping"
    run gui --uninstall --only zed --dry-run
    assert_out_cols zed "Installed but not adopted"
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "firefox\n"; exit 0'
    run gui --upgrade --only zed
    assert_out_cols zed "Not installed - skipping"
}

t_macos_docker_desktop_is_the_docker_desktop_cask() {
    stub uname 'echo Darwin'
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "zed\n"; exit 0'
    run gui --list
    printf '%s\n' "${OUT}" | grep -qx docker-desktop || fail "docker-desktop is not listed: ${OUT}"
    run gui --install --only docker-desktop
    assert_status 0
    assert_out_row docker-desktop Installed
    assert_eq "install --cask --adopt docker-desktop" "$(calls brew | grep '^install')"
    stub brew '[[ "$1 $2" == "list --cask" ]] && printf "docker-desktop\nzed\n"; [[ "$1" == outdated ]] && printf "docker-desktop\n"; exit 0'
    : > "${TEST_TMP}/calls-brew"
    run gui --install --only docker-desktop
    assert_out_cols docker-desktop "Already installed" "docker-desktop"
    assert_eq "" "$(calls brew | grep '^install')"
    run gui --install --only docker-desktop --dry-run
    assert_status 0
    assert_eq "" "$(calls brew | grep '^install')"
    run gui --upgrade --only docker-desktop --dry-run
    assert_out_has "Would run: brew upgrade --cask docker-desktop"
    run gui --upgrade --only docker-desktop
    assert_eq "upgrade --cask docker-desktop" "$(calls brew | grep '^upgrade')"
    run gui --uninstall --only docker-desktop --dry-run
    assert_out_has "Would run: brew uninstall --cask docker-desktop"
    run gui --uninstall --only docker-desktop
    assert_status 0
    assert_eq "uninstall --cask docker-desktop" "$(calls brew | grep '^uninstall')"
}

t_a_missing_homebrew_gives_a_clear_error_before_any_work() {
    stub uname 'echo Darwin'
    local bare="${TEST_TMP}/bare"; mkdir -p "${bare}"
    local t; for t in bash env dirname sed cat grep tr awk sort; do ln -s "$(command -v "${t}")" "${bare}/${t}"; done
    ln -s "${STUB_DIR}/uname" "${bare}/uname"
    run env PATH="${bare}" "${bare}/bash" "${RUN_CLI}" --gui --install
    assert_status 1
    assert_out_has "Homebrew is not installed"
}

# -------------------------------------------------------------- command line (any OS)

t_option_combinations_are_validated() {
    stub uname 'echo Darwin'
    run gui --only notion;                      assert_status 1; assert_out_has "Usage: "
    run gui --list --only notion;               assert_status 1
    run gui --install --only;                  assert_status 1; assert_out_has "--only needs"
    run gui --install --only not-an-app;       assert_status 1; assert_out_has "Unknown"
    run gui --list --install;                  assert_status 1
}

t_a_gui_run_needs_exactly_one_known_mode() {
    stub uname 'echo Darwin'
    stub brew 'exit 0'; stub sudo 'exit 0'
    run gui;                         assert_status 1; assert_out_has "Usage: "
    run gui --bogus;                 assert_status 1; assert_out_has "Unknown option: --bogus"
    run gui install;                 assert_status 1; assert_out_has "Usage: "
    run gui --install --uninstall;   assert_status 1; assert_out_has "Usage: "
    run gui --help;                  assert_status 0; assert_out_has "--uninstall"
    assert_not_called brew
    assert_not_called sudo
}

t_refresh_keys_is_rejected_on_macos_and_documented_in_the_help() {
    stub uname 'echo Darwin'
    stub brew 'exit 0'
    run gui --install --refresh-keys
    assert_status 1
    assert_out_has "Usage: "
    assert_not_called brew
    run gui --help
    assert_out_has "--refresh-keys"
    assert_out_has "debian.gui.manifest"
}

t_help_works_on_an_unsupported_os_but_a_real_run_is_refused() {
    stub uname 'echo FreeBSD'
    run gui --help
    assert_status 0
    assert_out_has "--uninstall"
    run gui --install
    assert_status 1
    assert_out_has "Unsupported OS: FreeBSD"
}

# -------------------------------------------------------------- Debian

as_debian() {
    [[ -r /etc/os-release ]] && grep -Eq '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release \
        || skip "needs a Debian-like /etc/os-release"
    stub uname 'if [[ "${1:-}" == -m ]]; then [[ "${DEB_ARCH:-amd64}" == arm64 ]] && echo aarch64 || echo x86_64; else echo Linux; fi'
}

# sha256_of FILE — the sha256 of FILE with whichever tool the host has.
sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'; }

# debian_fixture — a Debian host whose external tools are stubs. State: a package counts as installed when
# $DPKG_STATE/<pkg> exists (it holds the version). curl serves vendor keys (the file holds the fingerprint the stubbed gpg
# reports), a .deb, JetBrains' feed/tarball/checksum, Postman's tarball and zed.dev's installer. Knobs, all exported
# by the test: FAIL_PKG (apt-get install fails for it), FAIL_REMOVE, FAIL_URL (curl fails for urls containing it),
# BAD_KEY (the key of that repo has another fingerprint), DEB_ARCH, and the file $TEST_TMP/no-ghostty (no candidate).
debian_fixture() {
    need_cmd jq
    as_debian
    export CLI_APT_SOURCES_DIR="${TEST_TMP}/etc/sources.list.d" CLI_APT_KEYRINGS_DIR="${TEST_TMP}/usr/keyrings" \
           CLI_APT_PREFS_DIR="${TEST_TMP}/etc/preferences.d" DPKG_STATE="${TEST_TMP}/dpkg" CLI_ASSUME_YES=1 \
           CLI_OS_RELEASE="${TEST_TMP}/os-release" USER=tester
    # The stubbed downloads are "DEB": run against copies of the manifests whose deb rows pin that content's sha256
    # (the shipped pins are those of the vendors' real packages).
    local deb_sha manifests="${TEST_TMP}/manifests" f
    printf 'DEB\n' > "${TEST_TMP}/ref.deb"
    deb_sha="$(sha256_of "${TEST_TMP}/ref.deb")"
    mkdir -p "${manifests}"
    for f in "${INSTALL_DIR}"/*.manifest; do cp "${f}" "${manifests}/"; done
    export CLI_MANIFEST_DIR="${manifests}"
    # a zed (or any tool) in the real ~/.local/bin must not look installed inside the sandbox
    PATH="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v '/\.local/bin$' | paste -sd: -)"
    printf 'ID=ubuntu\nVERSION_CODENAME=noble\n' > "${CLI_OS_RELEASE}"
    mkdir -p "${CLI_APT_SOURCES_DIR}" "${CLI_APT_PREFS_DIR}" "${DPKG_STATE}"

    local src="${TEST_TMP}/pkg/jetbrains-toolbox-9.9"
    mkdir -p "${src}/bin" "${TEST_TMP}/pm/Postman/app"
    printf '#!/bin/sh\necho toolbox\n' > "${src}/bin/jetbrains-toolbox"; chmod +x "${src}/bin/jetbrains-toolbox"
    printf '[Desktop Entry]\nExec=jetbrains-toolbox\n' > "${src}/bin/jetbrains-toolbox.desktop"
    tar -czf "${TEST_TMP}/toolbox.tar.gz" -C "${TEST_TMP}/pkg" jetbrains-toolbox-9.9
    printf '#!/bin/sh\necho postman\n' > "${TEST_TMP}/pm/Postman/Postman"; chmod +x "${TEST_TMP}/pm/Postman/Postman"
    tar -czf "${TEST_TMP}/postman.tgz" -C "${TEST_TMP}/pm" Postman
    echo '{"TBA":[{"downloads":{"linux":{"link":"https://dl.example/toolbox.tar.gz","checksumLink":"https://dl.example/toolbox.sha256"},"linuxARM64":{"link":"https://dl.example/toolbox.tar.gz","checksumLink":"https://dl.example/toolbox.sha256"}}}]}' > "${TEST_TMP}/feed.json"
    printf '%s  toolbox.tar.gz\n' "$(sha256_of "${TEST_TMP}/toolbox.tar.gz")" > "${TEST_TMP}/toolbox.sha256"

    # Pin the manifest rows to the content the stubbed curl serves: the .debs, the tarballs, the vendor installer scripts
    # (zed's and herdr's) and zed's bundle.
    printf 'echo zed\n' > "${TEST_TMP}/zed-install.sh"
    printf 'echo herdr\n' > "${TEST_TMP}/herdr-install.sh"
    printf 'ZEDBUNDLE\n' > "${TEST_TMP}/zed-bundle"
    local arch_pins='(sha256-(amd64|arm64)=)[0-9a-f]{64}'
    sed -E \
        -e "/^(gitkraken|docker-desktop)\\|/ s/${arch_pins}/\\1${deb_sha}/g" \
        -e "/^jetbrains-toolbox\\|/ s/${arch_pins}/\\1$(sha256_of "${TEST_TMP}/toolbox.tar.gz")/g" \
        -e "/^postman\\|/ s/${arch_pins}/\\1$(sha256_of "${TEST_TMP}/postman.tgz")/g" \
        -e "/^zed\\|/ s/${arch_pins}/\\1$(sha256_of "${TEST_TMP}/zed-bundle")/g" \
        -e "/^zed\\|/ s/;sha256=[0-9a-f]{64}/;sha256=$(sha256_of "${TEST_TMP}/zed-install.sh")/" \
        -e "/^herdr-app\\|/ s/;sha256=[0-9a-f]{64}/;sha256=$(sha256_of "${TEST_TMP}/herdr-install.sh")/" \
        "${INSTALL_DIR}/debian.gui.manifest" > "${manifests}/debian.gui.manifest"

    stub dpkg '
case "$1" in
    --print-architecture) echo "${DEB_ARCH:-amd64}" ;;
    -s) [[ -e "$DPKG_STATE/$2" ]] || exit 1
        printf "Package: %s\nStatus: install ok installed\nVersion: %s\n" "$2" "$(<"$DPKG_STATE/$2")" ;;
    *) exit 1 ;;
esac'
    stub dpkg-query 'pkg="${@: -1}"; [[ -e "$DPKG_STATE/$pkg" ]] || exit 1; printf "%s" "$(<"$DPKG_STATE/$pkg")"'
    stub sudo '
echo "frontend=${DEBIAN_FRONTEND:-unset} $*" >> "$TEST_TMP/sudo-log"
case "$1" in
    tee) cat > "${@: -1}" ;;
    install) if [[ "$2" == -m && "$4" == -d ]]; then mkdir -p "$5"; else cp "$4" "$5"; fi ;;
    rm) shift; /bin/rm "$@" ;;
    gpasswd) [[ -n "${FAIL_GPASSWD:-}" ]] && exit 3 ;;
    apt-get)
        case "$2" in
            install)
                shift 2; upgrade=0
                for a in "$@"; do
                    case "$a" in
                        --only-upgrade) upgrade=1 ;;
                        -*) ;;
                        *)  pkg="$a"
                            if [[ "$pkg" == *.deb ]]; then pkg="$(basename "$pkg" .deb)"; pkg="${pkg%-amd64}"; pkg="${pkg%-arm64}"; pkg="${pkg%_current_amd64}"; pkg="${pkg%_current_arm64}"; fi
                            [[ "$pkg" == "${FAIL_PKG:-}" ]] && exit 100
                            if [[ "$upgrade" -eq 1 ]]; then [[ -e "$DPKG_STATE/$pkg" ]] && echo 2.0 > "$DPKG_STATE/$pkg"
                            else echo 1.0 > "$DPKG_STATE/$pkg"; fi ;;
                    esac
                done ;;
            remove)
                shift 2
                for a in "$@"; do
                    case "$a" in
                        -*) ;;
                        *)  [[ "$a" == "${FAIL_REMOVE:-}" ]] && exit 100; /bin/rm -f "$DPKG_STATE/$a" ;;
                    esac
                done ;;
        esac ;;
esac
exit 0'
    stub apt-cache '[[ "$*" == *ghostty* && -e "$TEST_TMP/no-ghostty" ]] && { echo "  Candidate: (none)"; exit 0; }; echo "  Candidate: 1.0"'
    stub systemctl 'exit 0'
    stub gpg 'if [[ "$*" == *--dearmor* ]]; then cat; else printf "pub:-:2048:1:AAAA:1::::-:::scSC::::::23::0:\nfpr:::::::::%s:\n" "$(<"${@: -1}")"; fi'
    stub curl '
out=""; url=""
while [[ $# -gt 0 ]]; do
    case "$1" in -o) out="$2"; shift ;; https://*) url="$1" ;; esac
    shift
done
[[ -n "${FAIL_URL:-}" && "$url" == *"$FAIL_URL"* ]] && exit 22
key() { if [[ "${BAD_KEY:-}" == "$1" ]]; then echo DEADBEEF; else echo "$2"; fi; }
case "$url" in
    *1password.asc)         key 1password 3FEF9748469ADBE15DA7CA80AC2D62742012EA22 > "$out" ;;
    *helium-linux*)         key helium BE677C1989D35EAB2C5F26C9351601AD01D6378E > "$out" ;;
    *claude-desktop/key.asc) key claude 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE > "$out" ;;
    *ngrok.asc)             key ngrok F0271FCF712CF2E39901F1A30E61D3BBAAEE37FE > "$out" ;;
    *microsoft.asc)         key vscode BC528686B50D79E339D3721CEB3E94ADBE1229CF > "$out" ;;
    *repo-signing-key.gpg)  key mozilla 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 > "$out" ;;
    *gitkraken-amd64.deb)   echo DEB > "$out" ;;
    *linux_signing_key.pub) key google-chrome EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 > "$out" ;;
    *download.docker.com/linux/*/gpg) key docker 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 > "$out" ;;
    *docker-desktop-*.deb)  if [[ -n "${BAD_DEB:-}" ]]; then echo OTHER > "$out"; else echo DEB > "$out"; fi ;;
    *zed-linux-*.tar.gz)    cp "$TEST_TMP/zed-bundle" "$out" ;;
    *herdr.dev/app/install.sh) cp "$TEST_TMP/herdr-install.sh" "$out" ;;
    *releases*)             cat "$TEST_TMP/feed.json" ;;
    *jetbrains-toolbox-*.tar.gz) cp "$TEST_TMP/toolbox.tar.gz" "$out" ;;
    *toolbox.tar.gz)        cp "$TEST_TMP/toolbox.tar.gz" "$out" ;;
    *toolbox.sha256)        cp "$TEST_TMP/toolbox.sha256" "$out" ;;
    *dl.pstmn.io*)          cp "$TEST_TMP/postman.tgz" "$out" ;;
    *zed.dev/install.sh)    cp "$TEST_TMP/zed-install.sh" "$out" ;;
    *) exit 22 ;;
esac'
    # zed.dev's installer: unpack to ~/.local, link ~/.local/bin/zed, drop the menu entry.
    stub sh 'if grep -q herdr "$1" 2>/dev/null; then
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/herdr-app" "$HOME/.local/share/applications" "$HOME/.local/share/icons/hicolor/scalable/apps"
    printf "#!/bin/sh\necho herdr-app 0.1\n" > "$HOME/.local/bin/herdr-app"; chmod +x "$HOME/.local/bin/herdr-app"
    : > "$HOME/.local/share/applications/herdr-app.desktop"; : > "$HOME/.local/share/icons/hicolor/scalable/apps/herdr-app.svg"; exit 0
fi
mkdir -p "$HOME/.local/zed.app/bin" "$HOME/.local/bin" "$HOME/.local/share/applications"
printf "#!/bin/sh\necho zed 0.1\n" > "$HOME/.local/zed.app/bin/zed"; chmod +x "$HOME/.local/zed.app/bin/zed"
ln -sf ../zed.app/bin/zed "$HOME/.local/bin/zed"; : > "$HOME/.local/share/applications/dev.zed.Zed.desktop"; exit 0'
}

# sudo_calls — the commands handed to sudo, without the frontend marker.
sudo_calls() { sed 's/^frontend=[a-z]* //' "${TEST_TMP}/sudo-log" 2>/dev/null || true; }

# installed_names — the app names of the "NAME  Installed[  VERSION]" rows in OUT, in order.
installed_names() { printf '%s\n' "${OUT}" | sed -n 's/^[^a-z0-9]*\([a-z0-9-]*\) \{2,\}Installed\( .*\)\{0,1\}$/\1/p'; }

t_debian_list_prints_the_twenty_apps_in_run_order() {
    as_debian
    run gui --list
    assert_status 0
    assert_eq "${DEBIAN_ORDER}" "${OUT}"
    assert_eq "$(debian_apps | LC_ALL=C sort)" "$(printf '%s\n' "${OUT}" | LC_ALL=C sort)" "every manifest row is listed"
    [[ "$(printf '%s\n' "${OUT}" | wc -l | tr -d ' ')" -eq 18 ]] || fail "expected 18 apps"
}

t_debian_install_installs_every_app_through_its_channel_in_order() {
    debian_fixture
    run gui --install
    assert_status 0
    assert_out_has "GUI apps installation complete."
    assert_eq "${DEBIAN_INSTALLED}" "$(installed_names)" "install order"
    assert_out_cols atom-material-icons-rider "Rider is not installed - install it from JetBrains Toolbox, then run --install again"
    assert_out_cols atom-material-icons-webstorm "WebStorm is not installed - install it from JetBrains Toolbox, then run --install again"
    assert_out_lacks "Failed"
    # apt rows: packages, repos with their pinned keys, Firefox's pin
    local p
    for p in 1password docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-desktop firefox helium-bin code gitkraken ghostty flameshot google-chrome-stable solaar claude-desktop; do
        [[ -e "${DPKG_STATE}/${p}" ]] || fail "package not installed: ${p}"
    done
    for p in 1password.sources claude-desktop.list docker.sources google-chrome.sources helium.list mozilla.list vscode.list; do assert_exists "${CLI_APT_SOURCES_DIR}/${p}"; done
    assert_exists "${CLI_APT_KEYRINGS_DIR}/docker.asc"
    sudo_calls | grep -qx 'usermod -aG docker tester' || fail "the user was not added to the docker group: $(sudo_calls)"
    assert_eq "--user enable docker-desktop" "$(calls systemctl)"
    assert_file_is "${CLI_APT_PREFS_DIR}/mozilla-firefox" $'Package: firefox*\nPin: origin packages.mozilla.org\nPin-Priority: 1000'
    # tarballs and the zed.dev installer
    assert_symlink "${HOME}/.local/bin/jetbrains-toolbox" "${HOME}/Applications/jetbrains-toolbox/bin/jetbrains-toolbox"
    assert_symlink "${HOME}/.local/bin/postman" "${HOME}/Applications/Postman/Postman"
    assert_exists "${HOME}/.local/share/applications/postman.desktop"
    assert_exists "${HOME}/.local/zed.app/bin/zed"
    # one header per channel, in run order
    [[ "$(printf '%s\n' "${OUT}" | grep -o 'Channel: [a-z-]*' | tr '\n' ' ')" == "Channel: apt Channel: app-tarball Channel: jetbrains-plugin Channel: vendor-script " ]] \
        || fail "channel headers: $(printf '%s\n' "${OUT}" | grep -o 'Channel: [a-z-]*' | tr '\n' ' ')"
    # no apt call may prompt
    ! grep -v '^frontend=noninteractive ' "${TEST_TMP}/sudo-log" | grep -q . || fail "an apt step ran without DEBIAN_FRONTEND=noninteractive: $(<"${TEST_TMP}/sudo-log")"
    # prerequisites first, in one call
    assert_eq "apt-get install -y ca-certificates curl gnupg" "$(sudo_calls | grep -m1 'ca-certificates')"
}

t_debian_install_is_idempotent_and_reports_what_is_already_there() {
    debian_fixture
    run gui --install
    assert_status 0
    : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-curl"; : > "${TEST_TMP}/calls-sh"
    run gui --install
    assert_status 0
    assert_out_cols 1password "Already installed" "1.0"
    assert_out_cols jetbrains-toolbox "Already installed" "installed (${HOME}/Applications/jetbrains-toolbox)"
    assert_out_row zed "Already installed"
    assert_eq "" "$(installed_names)" "nothing is installed twice"
    assert_eq "" "$(sudo_calls)" "no sudo call when everything is installed"
    assert_not_called curl
    assert_not_called sh
}

t_debian_a_failing_app_never_stops_the_others_and_is_listed_with_exit_1() {
    debian_fixture
    export FAIL_PKG=helium-bin FAIL_URL=gitkraken
    unset CLI_ASSUME_YES      # the vendor scripts (herdr-app, zed) refuse to run without a terminal to confirm them
    run gui --install
    assert_status 1
    assert_out_row gitkraken "Failed to install - continuing..."
    assert_out_row helium-browser "Failed to install - continuing..."
    assert_out_row herdr-app "Failed to install - continuing..."
    assert_out_row herdr-app "Refusing to run the installer without a terminal"
    assert_out_row zed "Failed to install - continuing..."
    assert_out_row zed "Refusing to run the installer without a terminal"
    assert_out_has "finished with failures: gitkraken helium-browser herdr-app zed"
    assert_out_lacks "installation complete."
    assert_eq $'1password\nclaude\ndocker-desktop\ndocker-engine\nfirefox\nflameshot\nghostty\ngoogle-chrome\nsolaar\nvisual-studio-code\njetbrains-toolbox\npostman' "$(installed_names)"
    assert_missing "${HOME}/.local/zed.app"
}

t_debian_a_vendor_key_with_another_fingerprint_fails_that_app_closed_and_nothing_is_written_for_it() {
    debian_fixture
    export BAD_KEY=vscode
    run gui --install
    assert_status 1
    assert_out_has "GPG key fingerprint mismatch"
    assert_out_has "finished with failures: visual-studio-code"
    assert_missing "${CLI_APT_SOURCES_DIR}/vscode.list"
    assert_missing "${CLI_APT_KEYRINGS_DIR}/microsoft-archive-keyring.gpg"
    [[ ! -e "${DPKG_STATE}/code" ]] || fail "the package was installed after a key mismatch"
    assert_exists "${CLI_APT_SOURCES_DIR}/helium.list"
    assert_exists "${DPKG_STATE}/helium-bin"
}

t_debian_ghostty_without_an_apt_candidate_is_skipped_not_failed_and_not_reported_installed() {
    debian_fixture
    : > "${TEST_TMP}/no-ghostty"
    run gui --install --only ghostty --only helium-browser
    assert_status 0
    assert_out_row ghostty "Not available from this system's apt archive - skipping"
    assert_out_no_row ghostty Installed
    assert_out_lacks "Failed"
    assert_out_row helium-browser Installed
    [[ ! -e "${DPKG_STATE}/ghostty" ]] || fail "ghostty must not be installed"
}

t_debian_firefox_replaces_ubuntus_snap_stub_with_downgrades_allowed() {
    debian_fixture
    echo "1:1.0snap1" > "${DPKG_STATE}/firefox"
    run gui --install --only firefox
    assert_status 0
    assert_out_row firefox Installed
    sudo_calls | grep -qx 'apt-get install -y --allow-downgrades firefox' || fail "no downgrade-allowed install: $(sudo_calls)"
    run gui --install --only firefox
    assert_out_cols firefox "Already installed" "1.0"
}

t_debian_only_limits_the_run_to_the_named_apps_in_run_order() {
    debian_fixture
    run gui --install --only zed --only helium-browser
    assert_status 0
    assert_eq $'helium-browser\nzed' "$(installed_names)"
    assert_missing "${HOME}/Applications"
    run gui --install --only not-an-app
    assert_status 1
    assert_out_has "Unknown name"
}

t_debian_upgrade_refreshes_the_index_once_and_upgrades_only_what_is_installed() {
    debian_fixture
    run gui --install --only 1password --only gitkraken --only postman --only zed --only jetbrains-toolbox
    assert_status 0
    : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-curl"; : > "${TEST_TMP}/calls-sh"
    run gui --upgrade
    assert_status 0
    assert_out_cols 1password "1.0 -> 2.0"
    assert_out_cols gitkraken "1.0 (latest, checksum verified)"   # the .deb is downloaded again; the stub keeps its version
    assert_out_cols jetbrains-toolbox "installed (latest)"
    assert_out_cols postman "installed (latest)"
    assert_out_lacks "${HOME}/Applications/Postman"
    assert_out_row helium-browser "Not installed - skipping"
    assert_out_row visual-studio-code "Not installed - skipping"
    assert_out_has "GUI apps upgrade complete."
    assert_eq 1 "$(sudo_calls | grep -c '^apt-get update$')" "one index refresh per run"
    sudo_calls | grep -qx 'apt-get install -y -qq --only-upgrade 1password' || fail "no in-place upgrade: $(sudo_calls)"
    [[ "$(sudo_calls | grep -c -- '--only-upgrade')" -eq 1 ]] || fail "only installed apt packages may be upgraded: $(sudo_calls)"
    [[ "$(calls curl)" == *gitkraken-amd64.deb* && "$(calls curl)" == *zed.dev/install.sh* && "$(calls curl)" == *zed-linux-* ]] \
        || fail "downloaded apps were not fetched again: $(calls curl)"
    # a tarball row is pinned to a release: nothing newer is looked up or downloaded while it is already that release
    [[ "$(calls curl)" != *dl.pstmn.io* && "$(calls curl)" != *jetbrains-toolbox-* ]] || fail "a pinned tarball was fetched again: $(calls curl)"
    assert_eq 1 "$(calls sh | wc -l | tr -d ' ')" "zed.dev's installer runs again"
}

t_debian_upgrade_of_zed_without_a_terminal_or_assume_yes_fails_closed_and_lists_it() {
    debian_fixture
    run gui --install --only zed
    assert_status 0
    unset CLI_ASSUME_YES
    : > "${TEST_TMP}/calls-sh"
    run gui --upgrade --only zed
    assert_status 1
    assert_out_row zed "Refusing to run the installer without a terminal"
    assert_out_row zed "Failed to upgrade - continuing..."
    assert_not_called sh
}

t_debian_uninstall_removes_packages_repos_and_home_installs_then_autoremoves_last() {
    debian_fixture
    run gui --install
    assert_status 0
    mkdir -p "${HOME}/.local/share/JetBrains" "${HOME}/.config/zed"
    touch "${HOME}/.local/share/JetBrains/ide-data" "${HOME}/.config/zed/settings.json"
    : > "${TEST_TMP}/sudo-log"
    run gui --uninstall
    assert_status 0
    assert_out_has "GUI apps removal complete."
    assert_out_row jetbrains-toolbox Removed
    assert_out_row postman Removed
    assert_out_row zed Removed
    local p
    for p in 1password docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-desktop firefox flameshot ghostty gitkraken google-chrome-stable helium-bin solaar code claude-desktop; do
        [[ ! -e "${DPKG_STATE}/${p}" ]] || fail "package not removed: ${p}"
    done
    assert_eq "" "$(find "${CLI_APT_SOURCES_DIR}" "${CLI_APT_KEYRINGS_DIR}" "${CLI_APT_PREFS_DIR}" -type f)" "repo, key and pin files removed"
    assert_missing "${HOME}/Applications/jetbrains-toolbox"
    assert_missing "${HOME}/Applications/Postman"
    assert_missing "${HOME}/.local/bin/zed"
    assert_missing "${HOME}/.local/zed.app"
    assert_missing "${HOME}/.local/share/applications/dev.zed.Zed.desktop"
    assert_exists "${HOME}/.local/share/JetBrains/ide-data"
    assert_exists "${HOME}/.config/zed/settings.json"
    [[ "$(sudo_calls | grep -c 'purge')" -eq 0 ]] || fail "never purge"
    assert_eq "apt-get autoremove -y" "$(sudo_calls | tail -1)" "autoremove runs once, last"
    assert_eq 1 "$(sudo_calls | grep -c 'autoremove')"
    sudo_calls | grep -q '^apt-get update$' || fail "the index must be refreshed after the repo definitions went away"
}

t_debian_uninstall_keeps_going_after_a_failed_removal_still_autoremoves_and_exits_1() {
    debian_fixture
    run gui --install --only helium-browser --only 1password --only zed
    export FAIL_REMOVE=helium-bin
    : > "${TEST_TMP}/sudo-log"
    run gui --uninstall
    assert_status 1
    assert_out_row helium-browser "Failed to remove - continuing..."
    assert_out_has "finished with failures: helium-browser"
    assert_out_row 1password Removed
    assert_out_row zed Removed
    assert_out_lacks "removal complete."
    assert_missing "${CLI_APT_SOURCES_DIR}/helium.list"   # the repo files go either way
    [[ "$(sudo_calls | tail -1)" == "apt-get autoremove -y" ]] || fail "autoremove must still run: $(sudo_calls)"
}

t_debian_uninstall_never_reports_a_zed_from_elsewhere_as_removed() {
    debian_fixture
    stub zed 'exit 0'                      # on PATH (say, from Nix), not from zed.dev's installer
    run gui --uninstall --only zed
    assert_status 0
    assert_out_row zed "Not installed (its installer left nothing to remove)"
    assert_out_no_row zed Removed
}

t_debian_dry_run_reports_everything_and_changes_nothing() {
    debian_fixture
    local mode before p
    for mode in install upgrade uninstall; do
        if [[ "${mode}" != install ]]; then
            # something to upgrade/remove: every app present
            echo 1.0 > "${DPKG_STATE}/1password"; echo 1.0 > "${DPKG_STATE}/firefox"; echo 1.0 > "${DPKG_STATE}/ghostty"
            echo 1.0 > "${DPKG_STATE}/gitkraken"; echo 1.0 > "${DPKG_STATE}/helium-bin"
            echo 1.0 > "${DPKG_STATE}/code"
            for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-desktop; do echo 1.0 > "${DPKG_STATE}/${p}"; done
            mkdir -p "${HOME}/Applications/jetbrains-toolbox/bin" "${HOME}/Applications/Postman" "${HOME}/.local/bin"
            printf '#!/bin/sh\n' > "${HOME}/Applications/jetbrains-toolbox/bin/jetbrains-toolbox"; chmod +x "${HOME}/Applications/jetbrains-toolbox/bin/jetbrains-toolbox"
            printf '#!/bin/sh\n' > "${HOME}/Applications/Postman/Postman"; chmod +x "${HOME}/Applications/Postman/Postman"
            printf '#!/bin/sh\n' > "${HOME}/.local/bin/zed"; chmod +x "${HOME}/.local/bin/zed"
            mkdir -p "${HOME}/.local/zed.app"
        fi
        : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-curl"; : > "${TEST_TMP}/calls-gpg"; : > "${TEST_TMP}/calls-sh"
        before="$(find "${HOME}" "${TEST_TMP}/etc" "${TEST_TMP}/usr" "${DPKG_STATE}" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
        run gui "--${mode}" --dry-run
        assert_status 0
        assert_out_has "Dry run: nothing was changed."
        assert_out_has "Channel: apt"
        assert_out_has "Channel: vendor-script"
        assert_eq "" "$(sudo_calls)" "${mode}: sudo must not run"
        assert_not_called curl
        assert_not_called gpg
        assert_not_called sh
        assert_not_called systemctl
        assert_eq "${before}" "$(find "${HOME}" "${TEST_TMP}/etc" "${TEST_TMP}/usr" "${DPKG_STATE}" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')" "${mode}: files changed"
    done
    run gui --uninstall --dry-run
    assert_out_has "Would run: sudo apt-get remove -y helium-bin"
    assert_out_has "Would run: sudo apt-get remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
    assert_out_has "Would run: sudo apt-get remove -y docker-desktop"
    assert_out_has "Would run: sudo gpasswd -d tester docker"
    assert_out_has "Would run: systemctl --user disable docker-desktop"
    assert_out_has "Keeping the Docker apt source: docker-ce is still installed."
    assert_out_has "Would run: sudo apt-get autoremove -y"
    assert_out_has "Would run: rm -rf ${HOME}/.local/zed.app"
    run gui --upgrade --dry-run
    assert_out_has "Would run: sudo apt-get install -y -qq --only-upgrade helium-bin"
    assert_out_has "Would run: sudo apt-get install -y -qq --only-upgrade docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
    assert_out_has "Would run: curl --proto =https --proto-redir =https --tlsv1.2 -fsSL -o <deb> https://desktop.docker.com/linux/main/amd64/"
    assert_out_has "/docker-desktop-amd64.deb"
}

t_debian_install_dry_run_from_scratch_lists_every_app_as_would_install() {
    debian_fixture
    run gui --install --dry-run
    assert_status 0
    assert_out_has "Would run: sudo apt-get install -y helium-bin"
    assert_out_has "Would run: sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
    assert_out_has "Would run: sudo usermod -aG docker tester"
    assert_out_has "Would add the Docker apt source"
    assert_out_has "Would run: systemctl --user enable docker-desktop"
    assert_out_has "Would run: sudo apt-get install -y --allow-downgrades firefox"
    assert_out_has "Would run: sudo apt-get install -y <deb>"
    assert_out_has "Would add the Helium apt source"
    assert_out_has "Would run: sh <temp file>"
    assert_out_has "Would run: curl --proto =https"
    assert_eq "" "$(sudo_calls)"
    assert_missing "${HOME}/Applications"
    assert_missing "${CLI_APT_SOURCES_DIR}/helium.list"
}

t_debian_refresh_keys_rewrites_the_repos_of_installed_apps_after_verifying_each_key() {
    debian_fixture
    run gui --install --only helium-browser --only visual-studio-code --only zed
    assert_status 0
    echo "stale line" > "${CLI_APT_SOURCES_DIR}/helium.list"
    run gui --install --only helium-browser --only visual-studio-code --only zed
    assert_file_is "${CLI_APT_SOURCES_DIR}/helium.list" "stale line"      # not asked: left alone
    : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-sh"
    run gui --install --refresh-keys --only helium-browser --only visual-studio-code --only zed
    assert_status 0
    assert_file_is "${CLI_APT_SOURCES_DIR}/helium.list" "deb [arch=amd64,arm64 signed-by=${CLI_APT_KEYRINGS_DIR}/helium.gpg] https://pkg.helium.computer/deb stable main"
    assert_out_row helium-browser "Already installed"
    assert_eq 2 "$(sudo_calls | grep -c '^apt-get update$')" "the index is refreshed once per rewritten repo"
    assert_not_called sh
    # a key that no longer matches its pin fails closed and keeps the old definition
    echo "stale line" > "${CLI_APT_SOURCES_DIR}/helium.list"
    export BAD_KEY=helium
    run gui --install --refresh-keys --only helium-browser --only visual-studio-code
    assert_status 1
    assert_out_has "GPG key fingerprint mismatch"
    assert_out_row helium-browser "Failed to refresh the apt key - continuing..."
    assert_out_has "finished with failures: helium-browser"
    assert_file_is "${CLI_APT_SOURCES_DIR}/helium.list" "stale line"
}

t_debian_refresh_keys_is_only_valid_with_install() {
    as_debian
    stub sudo 'exit 0'
    local mode
    for mode in --upgrade --uninstall --list --check; do
        run gui "${mode}" --refresh-keys
        assert_status 1
        assert_out_has "Usage: "
    done
    run gui --refresh-keys
    assert_status 1
    assert_not_called sudo
}

t_debian_a_missing_sudo_is_reported_clearly_before_any_work() {
    as_debian
    local bare="${TEST_TMP}/bare"; mkdir -p "${bare}"
    local t; for t in bash env dirname sed cat grep tr awk sort mktemp rm; do ln -s "$(command -v "${t}")" "${bare}/${t}"; done
    ln -s "${STUB_DIR}/uname" "${bare}/uname"
    run env PATH="${bare}" "${bare}/bash" "${RUN_CLI}" --gui --install
    assert_status 1
    assert_out_has "sudo is required"
    run env PATH="${bare}" "${bare}/bash" "${RUN_CLI}" --gui --install --dry-run
    assert_out_lacks "sudo is required"
}

t_debian_arm64_gets_the_arm_builds_and_gitkraken_is_refused() {
    debian_fixture
    export DEB_ARCH=arm64
    run gui --install --only gitkraken --only 1password --only postman --only jetbrains-toolbox
    assert_status 1
    assert_out_row gitkraken "Only installed here for amd64 (this machine: arm64)"
    assert_out_has "finished with failures: gitkraken"
    assert_file_is "${CLI_APT_SOURCES_DIR}/1password.sources" "$(printf 'Types: deb\nURIs: https://downloads.1password.com/linux/debian/arm64\nSuites: stable\nComponents: main\nArchitectures: arm64\nSigned-By: %s' "${CLI_APT_KEYRINGS_DIR}/1password-archive-keyring.gpg")"
    [[ "$(calls curl)" == *"https://dl.pstmn.io/download/version/"*"/linux_arm64"* ]] || fail "wrong Postman build: $(calls curl)"
    assert_exists "${HOME}/Applications/jetbrains-toolbox/bin/jetbrains-toolbox"
}

# docker-engine and docker-desktop: Docker's apt repo is shared, the .deb is Docker Desktop's own download.
DOCKER_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88

# step_of PATTERN — the number of the first sudo call matching the (grep -E) pattern; fails when none does.
step_of() {
    local n
    n="$(sudo_calls | grep -nE -- "$1" | cut -d: -f1 | sed -n 1p)"
    [[ -n "${n}" ]] || fail "no sudo call matching $1: $(sudo_calls)"
    printf '%s\n' "${n}"
}

t_debian_docker_engine_installs_from_dockers_repo_in_order_adds_the_group_and_uninstall_reverses_it() {
    debian_fixture
    run gui --install --only docker-engine
    assert_status 0
    assert_out_row docker-engine Installed
    assert_out_has "requires logout/login"
    local p
    for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; do
        [[ -e "${DPKG_STATE}/${p}" ]] || fail "package not installed: ${p}"
    done
    [[ ! -e "${DPKG_STATE}/docker-desktop" ]] || fail "Docker Desktop is a separate row"
    assert_file_is "${CLI_APT_KEYRINGS_DIR}/docker.asc" "${DOCKER_FPR}"
    assert_file_is "${CLI_APT_SOURCES_DIR}/docker.sources" "Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: noble
Components: stable
Architectures: amd64
Signed-By: ${CLI_APT_KEYRINGS_DIR}/docker.asc"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://download.docker.com/linux/ubuntu/gpg"* ]] || fail "key fetch: $(calls curl)"
    ! sudo_calls | grep -q '^curl' || fail "curl must never run as root"
    local update install group
    update="$(step_of '^apt-get update$')"
    install="$(step_of '^apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin$')"
    group="$(step_of '^usermod -aG docker tester$')"
    (( update < install && install < group )) || fail "wrong order: $(sudo_calls)"
    assert_eq "" "$(sudo_calls | grep -v '^apt-get\|^install\|^tee\|^usermod')" "no other privileged step"

    : > "${TEST_TMP}/sudo-log"
    run gui --install --only docker-engine
    assert_out_cols docker-engine "Already installed" "1.0"
    assert_eq "" "$(sudo_calls)"

    run gui --uninstall --only docker-engine
    assert_status 0
    assert_out_row docker-engine Removed
    assert_eq $'apt-get remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin\ngpasswd -d tester docker\nrm -f '"${CLI_APT_SOURCES_DIR}/docker.sources ${CLI_APT_KEYRINGS_DIR}/docker.asc"$'\napt-get update\napt-get autoremove -y' "$(sudo_calls)"
    assert_eq "" "$(find "${CLI_APT_SOURCES_DIR}" "${CLI_APT_KEYRINGS_DIR}" -type f)" "repo and key removed"
    for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; do
        [[ ! -e "${DPKG_STATE}/${p}" ]] || fail "package not removed: ${p}"
    done
    [[ "$(sudo_calls | grep -c 'purge')" -eq 0 ]] || fail "never purge"
}

t_debian_docker_on_plain_debian_uses_the_debian_repo() {
    debian_fixture
    printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "${CLI_OS_RELEASE}"
    run gui --install --only docker-engine
    assert_status 0
    [[ "$(calls curl)" == *"https://download.docker.com/linux/debian/gpg"* ]] || fail "wrong key url: $(calls curl)"
    grep -qx 'URIs: https://download.docker.com/linux/debian' "${CLI_APT_SOURCES_DIR}/docker.sources" || fail "wrong repo"
    grep -qx 'Suites: bookworm' "${CLI_APT_SOURCES_DIR}/docker.sources" || fail "wrong suite"
}

t_debian_docker_desktop_installs_the_deb_after_the_repo_enables_its_user_unit_and_uninstall_reverses_it() {
    debian_fixture
    run gui --install --only docker-desktop
    assert_status 0
    assert_out_row docker-desktop Installed
    assert_out_lacks "unverified"
    [[ -e "${DPKG_STATE}/docker-desktop" ]] || fail "docker-desktop not installed"
    [[ ! -e "${DPKG_STATE}/docker-ce" ]] || fail "the engine is a separate row"
    assert_exists "${CLI_APT_SOURCES_DIR}/docker.sources"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://desktop.docker.com/linux/main/amd64/"*"/docker-desktop-amd64.deb"* ]] \
        || fail "wrong download: $(calls curl)"
    local update install
    update="$(step_of '^apt-get update$')"
    install="$(step_of '^apt-get install -y .*/docker-desktop-amd64\.deb$')"
    (( update < install )) || fail "the repo index must be refreshed before the .deb is installed: $(sudo_calls)"
    assert_eq "--user enable docker-desktop" "$(calls systemctl)"

    : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-systemctl"
    run gui --uninstall --only docker-desktop
    assert_status 0
    assert_out_row docker-desktop Removed
    assert_eq $'apt-get remove -y docker-desktop\nrm -f '"${CLI_APT_SOURCES_DIR}/docker.sources ${CLI_APT_KEYRINGS_DIR}/docker.asc"$'\napt-get update\napt-get autoremove -y' "$(sudo_calls)"
    assert_eq "--user disable docker-desktop" "$(calls systemctl)"
    assert_eq "" "$(find "${CLI_APT_SOURCES_DIR}" "${CLI_APT_KEYRINGS_DIR}" -type f)" "repo and key removed"
}

t_debian_docker_desktop_deb_is_always_checked_against_the_pinned_checksum() {
    debian_fixture
    run gui --install --only docker-desktop
    assert_status 0
    assert_out_has "(checksum verified)"
    assert_out_lacks "Checksum verified"
    assert_out_lacks "unverified"
    run gui --upgrade --only docker-desktop
    assert_status 0
    assert_out_has "(latest, checksum verified)"
    assert_out_lacks "Checksum verified"
    rm -f "${DPKG_STATE}/docker-desktop"
    : > "${TEST_TMP}/sudo-log"; : > "${TEST_TMP}/calls-systemctl"
    # a different build under the pinned url is refused even where CLI_ASSUME_YES=1: there is no override
    BAD_DEB=1 CLI_ASSUME_YES=1 run gui --install --only docker-desktop
    assert_status 1
    assert_out_row docker-desktop "Checksum mismatch"
    assert_out_row docker-desktop "Failed to install - continuing..."
    ! sudo_calls | grep -q '\.deb' || fail "a .deb with a wrong checksum reached apt: $(sudo_calls)"
    [[ ! -e "${DPKG_STATE}/docker-desktop" ]] || fail "installed despite the mismatch"
    assert_not_called systemctl
}

t_debian_docker_desktop_on_arm64_downloads_the_arm64_deb() {
    debian_fixture
    export DEB_ARCH=arm64
    run gui --install --only docker-desktop
    assert_status 0
    [[ "$(calls curl)" == *"https://desktop.docker.com/linux/main/arm64/"*"/docker-desktop-arm64.deb"* ]] || fail "wrong download: $(calls curl)"
    sudo_calls | grep -qE '^apt-get install -y .*/docker-desktop-arm64\.deb$' || fail "wrong file installed: $(sudo_calls)"
    grep -qx 'Architectures: arm64' "${CLI_APT_SOURCES_DIR}/docker.sources" || fail "wrong architecture in the source"
}

t_debian_docker_engine_and_desktop_are_independent_rows_that_share_one_apt_source() {
    debian_fixture
    run gui --install --only docker-engine --only docker-desktop
    assert_status 0
    assert_eq $'docker-desktop\ndocker-engine' "$(installed_names)"
    : > "${TEST_TMP}/sudo-log"
    run gui --uninstall --only docker-desktop
    assert_status 0
    assert_out_has "Keeping the Docker apt source: docker-ce is still installed."
    assert_exists "${CLI_APT_SOURCES_DIR}/docker.sources"
    assert_exists "${CLI_APT_KEYRINGS_DIR}/docker.asc"
    [[ -e "${DPKG_STATE}/docker-ce" && ! -e "${DPKG_STATE}/docker-desktop" ]] || fail "only the Desktop row may go"
    run gui --uninstall --only docker-engine
    assert_status 0
    assert_eq "" "$(find "${CLI_APT_SOURCES_DIR}" "${CLI_APT_KEYRINGS_DIR}" -type f)" "the last row removes the source and key"
    # both in one run: the source goes with the second row, once
    run gui --install --only docker-engine --only docker-desktop
    : > "${TEST_TMP}/sudo-log"
    run gui --uninstall --only docker-engine --only docker-desktop
    assert_status 0
    assert_eq "" "$(find "${CLI_APT_SOURCES_DIR}" "${CLI_APT_KEYRINGS_DIR}" -type f)" "source and key removed"
    assert_eq 1 "$(sudo_calls | grep -c '^rm -f')" "the apt source is removed once"
}

t_debian_docker_key_with_another_fingerprint_fails_both_rows_closed_and_writes_nothing() {
    debian_fixture
    export BAD_KEY=docker
    run gui --install --only docker-engine --only docker-desktop
    assert_status 1
    assert_out_has "GPG key fingerprint mismatch"
    assert_out_has "finished with failures: docker-desktop docker-engine"
    assert_missing "${CLI_APT_SOURCES_DIR}/docker.sources"
    assert_missing "${CLI_APT_KEYRINGS_DIR}/docker.asc"
    [[ ! -e "${DPKG_STATE}/docker-ce" && ! -e "${DPKG_STATE}/docker-desktop" ]] || fail "a package was installed after the key mismatch"
    ! sudo_calls | grep -qE 'usermod|docker|\.deb' || fail "no Docker step may run after a key mismatch: $(sudo_calls)"
    assert_not_called systemctl
}

t_debian_docker_uninstall_survives_a_user_that_is_not_in_the_docker_group() {
    debian_fixture
    run gui --install --only docker-engine
    assert_status 0
    export FAIL_GPASSWD=1
    run gui --uninstall --only docker-engine
    assert_status 0
    assert_out_row docker-engine Removed
}

# -------------------------------------------------------------- static

t_every_pinned_gpg_fingerprint_is_a_full_40_hex_digit_value() {
    local bad="" fpr n=0
    while IFS= read -r fpr; do
        n=$((n + 1))
        [[ "${fpr}" =~ ^[0-9A-F]{40}$ ]] || bad+=" ${fpr}"
    done < <(grep -oE '[0-9A-F]{16,}' "${INSTALL_DIR}/channels/_apt-repos.sh")
    assert_eq "" "${bad}" "short or malformed pins"
    [[ "${n}" -ge 7 ]] || fail "expected the pinned repo keys (Google, 1Password, Helium, Mozilla, ngrok, VS Code, Docker), found ${n}"
}

t_the_debian_gui_manifest_rows_use_the_names_of_the_macos_one_except_the_two_docker_rows_and_solaar_and_only_known_channels() {
    local name
    while IFS= read -r name; do
        case "${name}" in docker-engine|flameshot|solaar) continue ;; esac
        mac_apps | grep -qx "${name}" || fail "${name} is not a macos.gui.manifest row"
    done < <(debian_apps)
    # Debian has two Docker rows where macOS has the one cask (Docker Desktop, which bundles its own engine)
    casks | grep -qx docker-desktop || fail "docker-desktop is not a macos.gui.manifest row"
    debian_apps | grep -qx docker-engine || fail "docker-engine is not a debian.gui.manifest row"
    debian_apps | grep -qx docker-desktop || fail "docker-desktop is not a debian.gui.manifest row"
    assert_eq 18 "$(debian_apps | wc -l | tr -d ' ')" "apps"
}

run_tests "$@"
