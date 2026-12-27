#!/usr/bin/env bash
# Tests for bin/functions.sh, the library every other script sources.
# Run: bash tests/test-functions.sh [name-substring...]
# OS is set here for require_os, which reads it from the environment of the call.
# shellcheck disable=SC2034
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"

# run_tty TEXT CMD... — run CMD on a pseudo-terminal (confirm declines without one); TEXT is typed
# once the [y/N] prompt appears.
run_tty() {
    need_cmd python3
    local text="$1"
    shift
    cat >"${TEST_TMP}/ptyrun.py" <<'PY'
import os, pty, sys
text, argv = sys.argv[1], sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
out, sent = b"", False
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    out += data
    if not sent and b"[y/N]" in out:
        os.write(fd, text.encode())
        sent = True
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(out)
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
PY
    # shellcheck disable=SC2034  # read by assert_out_has
    OUT="$(python3 "${TEST_TMP}/ptyrun.py" "${text}" "$@" 2>&1 | tr -d '\r' | strip_ansi; exit "${PIPESTATUS[0]}")"
    # shellcheck disable=SC2034  # read by assert_status
    STATUS=$?
}

match()   { [[ "$2" =~ $1 ]]; }
accepts() { match "$1" "$2" || fail "regex should accept [$2]"; }
rejects() { ! match "$1" "$2" || fail "regex should reject [$2]"; }

# ---------------------------------------------------------------- logging

t_log_message_prints_text_verbatim() {
    run log_message 'a\nb 100% -n \033[31m' "${RED}" "${ICON_ERROR}"
    assert_eq "${ICON_ERROR} "'a\nb 100% -n \033[31m' "${OUT}"
    run log_message 'plain'
    assert_eq 'plain' "${OUT}"
}

t_status_helpers_prefix_their_icon() {
    run success "done"; assert_eq "${ICON_SUCCESS} done" "${OUT}"
    run warning "hmm";  assert_eq "${ICON_WARN} hmm" "${OUT}"
    run error "bad";    assert_eq "${ICON_ERROR} bad" "${OUT}"
    run info "fyi";     assert_eq "${ICON_INFO} fyi" "${OUT}"
    run tick "ok";      assert_eq "${ICON_TICK} ok" "${OUT}"
}

t_error_abort_exits_1_after_printing() {
    run error_abort "it broke"
    assert_status 1
    assert_eq "${ICON_ERROR} it broke" "${OUT}"
}

t_validate_input_passes_matching_value() {
    run validate_input "thing" "abc" '^[a-z]+$'
    assert_status 0
    assert_eq "" "${OUT}"
}

t_validate_input_aborts_and_quotes_the_value() {
    run validate_input "Pi address" "-oProxyCommand=x y" "${REGEX_HOST}"
    assert_status 1
    assert_out_has "Invalid Pi address: -oProxyCommand=x\\ y"

    # Control characters must never reach the terminal raw. (The message's own RED
    # colour is an ESC byte, so look for what the *value* could inject: CR, and an
    # ESC right after the "Invalid thing: " label.)
    local raw
    raw="$(validate_input "thing" $'a\rb' '^a$' 2>&1)"
    [[ "${raw}" != *$'\r'* ]] || fail "raw CR leaked into output"
    raw="$(validate_input "thing" $'\e[31mb' '^a$' 2>&1)"
    [[ "${raw}" != *"thing: "$'\e'* ]] || fail "raw ESC from the value leaked into output"
}

# ---------------------------------------------------------------- layout

t_header_message_rules_match_text_width() {
    run header_message "Hello"
    assert_eq $'-----\nHello\n-----' "${OUT}"
    run header_message "Hello" "x"
    assert_eq $'-------\nx Hello\n-------' "${OUT}"
}

t_info_table_pads_labels_and_rules_match_widest_row() {
    run info_table "Host" "pi" "OS version" "Debian 12"
    local row1="  Host       : pi" row2="  OS version : Debian 12" rule
    rule="$(printf '%*s' "${#row2}" '' | tr ' ' '-')"
    assert_eq "${rule}"$'\n'"${row1}"$'\n'"${row2}"$'\n'"${rule}" "${OUT}"
}

t_usage_header_wraps_command_in_blank_lines() {
    run usage_header "tool [-x]"
    assert_eq $'\nUsage: tool [-x]' "${OUT}"
}

# ---------------------------------------------------------------- confirm

# CONFIRM — a fresh shell that sources functions.sh and asks once, so a test controls its stdin.
CONFIRM=(bash -c 'source "$1"; confirm "Go?"' _ "${BIN_DIR}/functions.sh")

t_confirm_accepts_y_and_yes_in_any_case() {
    local answer
    for answer in y Y yes YES Yes; do
        run_tty "${answer}"$'\n' "${CONFIRM[@]}"
        assert_status 0
    done
}

t_confirm_declines_n_empty_and_eof() {
    run_tty $'n\n' "${CONFIRM[@]}"; assert_status 1
    run_tty $'\n' "${CONFIRM[@]}"; assert_status 1
    run "${CONFIRM[@]}";            assert_status 1   # EOF: unattended runs fail closed
}

t_confirm_declines_a_piped_yes_when_stdin_is_not_a_terminal() {
    run_stdin 'y\n' "${CONFIRM[@]}"
    assert_status 1
    assert_out_lacks "Please answer"
    run_stdin 'yes\nyes\n' "${CONFIRM[@]}"
    assert_status 1
}

t_confirm_reprompts_on_garbage() {
    run_tty $'maybe\ny\n' "${CONFIRM[@]}"
    assert_status 0
    assert_out_has "Please answer with Y or N"
}

# ---------------------------------------------------------------- regexes

t_regex_host_accepts_addresses_and_hostnames() {
    local v
    for v in 192.168"".1.10 pi.local pi-hole my-host 10.0"".0.1 ::1 fe80::1 2001:db8::1 a; do
        accepts "${REGEX_HOST}" "${v}"
    done
}

t_regex_host_rejects_option_lookalikes_and_shell_metacharacters() {
    local v
    for v in "" -oProxyCommand=x +x "a b" "a;b" 'a$(x)' "a'b" .leading trailing. -h "a/b" $'a\nb'; do
        rejects "${REGEX_HOST}" "${v}"
    done
}

t_regex_domain() {
    local v
    for v in example.com a-b.example.org _dmarc.example.com localhost; do accepts "${REGEX_DOMAIN}" "${v}"; done
    for v in "" -x ".a" "a." "a b" "a/b" "a;b" "a:b"; do rejects "${REGEX_DOMAIN}" "${v}"; done
}

t_regex_user() {
    local v
    for v in pi _svc user-name User_1 a; do accepts "${REGEX_USER}" "${v}"; done
    for v in "" -x 1abc "a b" "a;b" "a.b" 'a$b'; do rejects "${REGEX_USER}" "${v}"; done
}

t_regex_ipv4_octet_bounds_and_leading_zeros() {
    local v
    for v in 0.0.0.0 255.255.255.255 10.0"".0.1 192.168"".1.254 1.2.3.4; do accepts "${REGEX_IPV4}" "${v}"; done
    for v in 256.1.1.1 1.1.1.256 01.1.1.1 1.1.1 1.1.1.1.1 1.1.1. .1.1.1 a.b.c.d "1.1.1.1 " -1.1.1.1; do
        rejects "${REGEX_IPV4}" "${v}"
    done
}

t_regex_ipv6_full_and_compressed_forms() {
    local v
    for v in :: ::1 2001:db8::1 fe80::1 1:2:3:4:5:6:7:8 1::8 1:2:3:4:5:6:7:: ::2:3:4:5:6:7:8 2001:db8:0:0:1::1; do
        accepts "${REGEX_IPV6}" "${v}"
    done
    for v in 1:2:3:4:5:6:7:8:9 1::2::3 ::: 12345::1 g::1 fe80::1%eth0 ::ffff:1.2.3.4 1:2:3 "" ":1:2:3:4:5:6:7" "1:2:3:4:5:6:7:8:"; do
        rejects "${REGEX_IPV6}" "${v}"
    done
}

# ---------------------------------------------------------------- platform

t_detect_os_maps_kernel_name() {
    stub uname 'echo Darwin'
    run detect_os
    assert_status 0
    assert_eq macos "${OUT}"
}

t_detect_os_rejects_unknown_kernels() {
    stub uname 'echo FreeBSD'
    run detect_os
    assert_status 1
    assert_out_has "Unsupported OS: FreeBSD"
}

t_require_os_returns_when_os_matches() {
    OS=macos
    run require_os macos "hint"
    assert_status 0
    assert_eq "" "${OUT}"
    run require_os MacOS "hint"      # name is case-insensitive
    assert_status 0
}

t_require_os_exits_0_with_a_warning_on_mismatch() {
    OS=macos
    run bash -c 'source "$1"; OS=macos; require_os debian "use the other script"; echo REACHED' pi-thing.sh "${BIN_DIR}/functions.sh"
    assert_status 0
    assert_out_has "pi-thing.sh is Debian-only — use the other script"
    assert_out_lacks REACHED
}

t_require_os_rejects_unknown_os_names() {
    OS=macos
    run require_os windows "hint"
    assert_status 1
    assert_out_has "expected macos or debian"
}

t_key_pin_matches_requires_exactly_the_pinned_primary_keys() {
    stub gpg 'cat "${TEST_TMP}/gpg.out"'
    cat > "${TEST_TMP}/gpg.out" <<'EOF'
pub:-:255:22:AAAA:1700000000:::-:::scESC::::::23::0:
fpr:::::::::PRIMARY1111:
sub:-:255:18:BBBB:1700000000::::::e::::::23:
fpr:::::::::SUBKEY2222:
EOF
    key_pin_matches /dev/null PRIMARY1111 || fail "exact primary pin should match"
    ! key_pin_matches /dev/null SUBKEY2222 || fail "a subkey fingerprint must not satisfy the pin"
    ! key_pin_matches /dev/null PRIMARY1111 OTHER3333 || fail "a pin missing from the file must not match"
    ! key_pin_matches /dev/null WRONG0000 || fail "a different pin must not match"
}

t_key_pin_matches_rejects_an_extra_key_riding_along() {
    stub gpg 'cat "${TEST_TMP}/gpg.out"'
    cat > "${TEST_TMP}/gpg.out" <<'EOF'
pub:-:255:22:AAAA:1700000000:::-:::scESC::::::23::0:
fpr:::::::::PRIMARY1111:
pub:-:255:22:CCCC:1700000000:::-:::scESC::::::23::0:
fpr:::::::::EXTRAKEY4444:
EOF
    ! key_pin_matches /dev/null PRIMARY1111 || fail "a file holding an unpinned extra key must not match"
    key_pin_matches /dev/null PRIMARY1111 EXTRAKEY4444 || fail "both pinned keys should match"
}

t_key_pin_matches_rejects_empty_gpg_output() {
    stub gpg 'exit 0'
    ! key_pin_matches /dev/null PRIMARY1111 || fail "no keys found must not match"
}

# ---------------------------------------------------------------- files

t_backup_path_moves_file_and_prints_new_name() {
    stub date 'echo 20260102030405'
    echo data > "${TEST_TMP}/f"
    run backup_path "${TEST_TMP}/f"
    assert_status 0
    assert_eq "${TEST_TMP}/f.bak.20260102030405" "${OUT}"
    assert_missing "${TEST_TMP}/f"
    assert_file_is "${TEST_TMP}/f.bak.20260102030405" data
}

t_backup_path_numbers_repeats_within_one_second() {
    stub date 'echo 20260102030405'
    local first second third
    echo one > "${TEST_TMP}/f"; first="$(backup_path "${TEST_TMP}/f")"
    echo two > "${TEST_TMP}/f"; second="$(backup_path "${TEST_TMP}/f")"
    echo three > "${TEST_TMP}/f"; third="$(backup_path "${TEST_TMP}/f")"
    assert_eq "${TEST_TMP}/f.bak.20260102030405" "${first}"
    assert_eq "${TEST_TMP}/f.bak.20260102030405.2" "${second}"
    assert_eq "${TEST_TMP}/f.bak.20260102030405.3" "${third}"
    assert_file_is "${first}" one
    assert_file_is "${second}" two
    assert_file_is "${third}" three
}

t_backup_path_copy_keeps_the_original() {
    echo data > "${TEST_TMP}/f"
    local backup
    backup="$(backup_path "${TEST_TMP}/f" copy)"
    assert_file_is "${TEST_TMP}/f" data
    assert_file_is "${backup}" data
}

t_backup_path_moves_a_symlink_without_following_it() {
    echo target > "${TEST_TMP}/real"
    ln -s real "${TEST_TMP}/link"
    local backup
    backup="$(backup_path "${TEST_TMP}/link")"
    assert_missing "${TEST_TMP}/link"
    assert_symlink "${backup}" real
    assert_file_is "${TEST_TMP}/real" target
}

t_backup_path_handles_a_name_starting_with_a_dash() {
    stub date 'echo 20260102030405'
    cd "${TEST_TMP}" || exit 1
    echo data > ./-n
    run backup_path -n
    assert_status 0
    assert_eq "-n.bak.20260102030405" "${OUT}"
    assert_missing "${TEST_TMP}/-n"
    assert_file_is "${TEST_TMP}/-n.bak.20260102030405" data
    echo more > ./-n
    run backup_path -n copy
    assert_status 0
    assert_file_is "${TEST_TMP}/-n" more
    assert_file_is "${TEST_TMP}/${OUT}" more
}

t_backup_path_never_writes_into_a_directory_that_appears_at_the_destination() {
    stub date 'echo 20260102030405'
    echo data > "${TEST_TMP}/f"
    # a mv that loses the race: the first target name is a directory by the time the move runs
    stub mv 'for last; do :; done; [ -e "$0.once" ] || { : > "$0.once"; mkdir -p "$last"; exit 0; }; exec /bin/mv "$@"'
    run backup_path "${TEST_TMP}/f"
    assert_status 0
    assert_eq "${TEST_TMP}/f.bak.20260102030405.2" "${OUT}"
    assert_file_is "${TEST_TMP}/f.bak.20260102030405.2" data
    [[ -d "${TEST_TMP}/f.bak.20260102030405" && -z "$(ls -A "${TEST_TMP}/f.bak.20260102030405")" ]] || fail "the colliding directory must stay empty"
}

t_backup_path_fails_when_the_move_fails() {
    stub date 'echo 20260102030405'
    echo data > "${TEST_TMP}/f"
    run backup_path "${TEST_TMP}/missing"
    assert_status 1
    assert_exists "${TEST_TMP}/f"
}

# ---------------------------------------------------------------- Pi-hole helpers

t_source_trusted_config_warns_and_continues_when_missing() {
    run source_trusted_config "${HOME}/nope"
    assert_status 0
    assert_out_has "Config not found, skipping: ~/nope"
}

t_source_trusted_config_loads_an_owned_private_file() {
    echo 'CFG_VALUE=from-config' > "${TEST_TMP}/cfg"
    chmod 600 "${TEST_TMP}/cfg"
    source_trusted_config "${TEST_TMP}/cfg"
    assert_eq from-config "${CFG_VALUE}"
}

t_source_trusted_config_refuses_group_or_world_writable_files() {
    echo 'CFG_VALUE=evil' > "${TEST_TMP}/cfg"
    chmod 660 "${TEST_TMP}/cfg"
    run source_trusted_config "${TEST_TMP}/cfg"
    assert_status 1
    assert_out_has "Refusing to source"
    chmod 606 "${TEST_TMP}/cfg"
    run source_trusted_config "${TEST_TMP}/cfg"
    assert_status 1
}

t_source_trusted_config_checks_the_target_of_a_symlink() {
    echo 'CFG_VALUE=evil' > "${TEST_TMP}/real"
    chmod 666 "${TEST_TMP}/real"
    ln -s real "${TEST_TMP}/cfg"
    run source_trusted_config "${TEST_TMP}/cfg"
    assert_status 1
}

t_source_trusted_config_lets_exported_pi_vars_win_over_the_file() {
    printf 'PI_CHECK_DOMAINS=from-config\nPI_IPS=1.1.1.1\n' > "${TEST_TMP}/cfg"
    chmod 600 "${TEST_TMP}/cfg"
    export PI_CHECK_DOMAINS=from-env
    source_trusted_config "${TEST_TMP}/cfg"
    assert_eq from-env "${PI_CHECK_DOMAINS}" "exported variable"
    assert_eq 1.1.1.1 "${PI_IPS}" "variable not set in the environment"
}

t_pi_info_honours_the_timeout() {
    stub ssh 'cat >/dev/null'
    run pi_info 10.0"".0.2 10
    assert_eq "-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10 10.0"".0.2 bash -s" "$(calls ssh)"
}

t_pi_info_reads_two_and_three_part_versions_and_not_the_latest_ones() {
    stub ssh 'bash -s'
    stub sudo 'printf "Core version is v6.6 (Latest: v6.7)\nWeb version is v6.6.1 (Latest: v6.6.1)\nFTL version is v6.9.2 (Latest: v6.10)\n"'
    run pi_info 10.0"".0.2
    assert_status 0
    assert_out_has "Core v6.6  FTL v6.9.2"
}

t_pi_info_strips_control_characters_from_the_reply() {
    stub ssh 'cat >/dev/null; printf "Pi \033[31mModel\nDebian 12\nCore v5.0  FTL v6.0\n"'
    run pi_info 10.0"".0.2
    assert_status 0
    assert_eq $'Pi [31mModel\nDebian 12\nCore v5.0  FTL v6.0' "${OUT}"
    assert_eq "-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 10.0"".0.2 bash -s" "$(calls ssh)"
}

run_tests "$@"
