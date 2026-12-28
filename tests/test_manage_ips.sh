#!/usr/bin/env bash
# Offline tests for manage_ips.sh. Network, ipset, iptables and ufw are mocked.
set -euo pipefail

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$REPO_DIR/manage_ips.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

MOCK_BIN="$WORK/bin"
FIXTURES="$WORK/fixtures"
STATE="$WORK/state"
IPTABLES_DIR="$WORK/iptables"
CALL_LOG="$WORK/calls.log"
mkdir -p "$MOCK_BIN" "$FIXTURES/ipset"

cat > "$FIXTURES/index.html" <<'EOF'
<a href="CN.cidr">CN</a>
<a href="CN.ipv6">CN</a>
<a href="SK.cidr">SK</a>
<a href="SK.ipv6">SK</a>
<a href="US.cidr">US</a>
<a href="XX.cidr">XX</a>
<a href="QQ.cidr">QQ</a>
<a href="RR.cidr">RR</a>
<a href="HH.cidr">HH</a>
EOF

cat > "$FIXTURES/ipset/CN" <<'EOF'
create CN hash:net family inet hashsize 1024 maxelem 10
add CN 1.2.0.0/16
add CN 5.6.0.0/16
EOF

cat > "$FIXTURES/ipset/SK" <<'EOF'
create SK hash:net family inet hashsize 8192 maxelem 131070
add SK 10.0.0.0/8
EOF

cat > "$FIXTURES/ipset/US" <<'EOF'
create US hash:net family inet hashsize 8192 maxelem 10
add US 192.0.2.0/24
EOF

cat > "$FIXTURES/ipset/XX" <<'EOF'
add XX 192.0.2.0/24
EOF

cat > "$FIXTURES/ipset/QQ" <<'EOF'
create QQ hash:net family inet hashsize 1024 maxelem 999999999
add QQ 192.0.2.0/24
EOF

cat > "$FIXTURES/ipset/RR" <<'EOF'
create RR hash:net family inet hashsize 1024 maxelem 10
add RR not-a-cidr
EOF

cat > "$FIXTURES/ipset/HH" <<'EOF'
create HH hash:net family inet hashsize 999999 maxelem 10
add HH 192.0.2.0/24
EOF

cat > "$MOCK_BIN/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
url=""
out=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
case "$url" in
    https://www.iwik.org/ipcountry/) cp "$MOCK_FIXTURES/index.html" "$out" ;;
    https://www.iwik.org/ipcountry/ipset/*)
        code=${url##*/}
        [ -f "$MOCK_FIXTURES/ipset/$code" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
        cp "$MOCK_FIXTURES/ipset/$code" "$out"
        ;;
    *) echo "unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF

cat > "$MOCK_BIN/ipset" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "ipset $*" >> "$MOCK_LOG"
sets="$MOCK_STATE/ipsets"
mkdir -p "$sets"
case "${1:-}" in
    list)
        if [ -f "$sets/$3" ]; then
            echo "$3"
        else
            echo "ipset: The set with the given name does not exist" >&2
            exit 1
        fi
        ;;
    destroy)
        rm -f "$sets/$2"
        ;;
    restore)
        set_name=""
        while read -r cmd name rest; do
            case "$cmd" in
                create)
                    set_name="$name"
                    printf 'create %s %s\n' "$name" "$rest" > "$sets/$name"
                    ;;
                add)
                    [ -n "$set_name" ] || exit 1
                    printf 'add %s %s\n' "$name" "$rest" >> "$sets/$name"
                    ;;
                *) echo "unexpected restore line: $cmd $name $rest" >&2; exit 1 ;;
            esac
        done
        ;;
    swap)
        mv "$sets/$2" "$sets/.swap"
        mv "$sets/$3" "$sets/$2"
        mv "$sets/.swap" "$sets/$3"
        sed -i "s/^\(create\|add\) $2 /\1 $3 /" "$sets/$3"
        sed -i "s/^\(create\|add\) $3 /\1 $2 /" "$sets/$2"
        ;;
    rename)
        mv "$sets/$2" "$sets/$3"
        sed -i "s/^\(create\|add\) $2 /\1 $3 /" "$sets/$3"
        ;;
    save)
        for file in "$sets"/*; do
            [ -f "$file" ] && cat "$file"
        done
        ;;
esac
EOF

cat > "$MOCK_BIN/iptables" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "iptables $*" >> "$MOCK_LOG"
rules="$MOCK_STATE/iptables.rules"
touch "$rules"
op="$1"
shift
case "$op" in
    -C) grep -qxF -- "$*" "$rules" ;;
    -A) printf '%s\n' "$*" >> "$rules" ;;
    -D)
        grep -qxF -- "$*" "$rules" || exit 1
        awk -v rule="$*" 'BEGIN { done = 0 } { if (!done && $0 == rule) { done = 1; next } print }' "$rules" > "$rules.tmp"
        mv "$rules.tmp" "$rules"
        ;;
    *) echo "unexpected iptables option: $op" >&2; exit 1 ;;
esac
EOF

cat > "$MOCK_BIN/iptables-save" <<'EOF'
#!/usr/bin/env bash
cat "$MOCK_STATE/iptables.rules"
EOF

cat > "$MOCK_BIN/ufw" <<'EOF'
#!/usr/bin/env bash
echo "ufw $*" >> "$MOCK_LOG"
case "${1:-}" in
    status) echo "Status: ${MOCK_UFW_STATUS:-active}" ;;
    enable | disable) ;;
    *) exit 1 ;;
esac
EOF

chmod +x "$MOCK_BIN"/*

fail() {
    echo "FAIL: $*" >&2
    printf '%s\n' "${OUT:-}" >&2
    exit 1
}

assert_eq() {
    local actual="$1" expected="$2" message="$3"
    [ "$actual" = "$expected" ] || fail "$message (expected '$expected', got '$actual')"
}

assert_contains() {
    grep -qF -- "$2" "$1" || fail "expected '$2' in $1"
}

assert_output_contains() {
    grep -qF -- "$1" <<< "$OUT" || fail "expected '$1' in output"
}

reset_state() {
    rm -rf "$STATE" "$IPTABLES_DIR"
    mkdir -p "$STATE"
    : > "$CALL_LOG"
}

run_script() {
    local input="$1"
    set +e
    OUT=$(printf '%s\n' "$input" | env \
        PATH="$MOCK_BIN:$PATH" \
        IPTABLES_DIR="$IPTABLES_DIR" \
        MOCK_STATE="$STATE" \
        MOCK_FIXTURES="$FIXTURES" \
        MOCK_LOG="$CALL_LOG" \
        MOCK_UFW_STATUS="${MOCK_UFW_STATUS:-active}" \
        bash "$SCRIPT" 2>&1)
    STATUS=$?
    set -e
}

rule_count() {
    local needle="$1"
    if [ -f "$STATE/iptables.rules" ]; then
        grep -cF -- "$needle" "$STATE/iptables.rules" || true
    else
        echo 0
    fi
}

echo "test: block creates an ipset, one DROP rule and saves state"
reset_state
run_script $'cn\n1'
assert_eq "$STATUS" "0" "block should succeed"
assert_contains "$STATE/ipsets/iwik-CN" "create iwik-CN hash:net family inet hashsize 1024 maxelem 1026"
assert_contains "$STATE/ipsets/iwik-CN" "add iwik-CN 1.2.0.0/16"
assert_contains "$STATE/ipsets/iwik-CN" "add iwik-CN 5.6.0.0/16"
[ ! -e "$STATE/ipsets/iwik-CN-new" ] || fail "temporary set should be removed"
assert_eq "$(rule_count DROP)" "1" "one DROP rule"
assert_contains "$STATE/iptables.rules" "INPUT -m set --match-set iwik-CN src -j DROP"
assert_eq "$(cat "$IPTABLES_DIR/rules.v4")" "$(cat "$STATE/iptables.rules")" "rules.v4 matches"
assert_contains "$IPTABLES_DIR/ipsets" "create iwik-CN "
assert_contains "$CALL_LOG" "ipset rename iwik-CN-new iwik-CN"

echo "test: blocking the same country again updates the set and keeps one rule"
run_script $'CN\n1'
assert_eq "$STATUS" "0" "second block should succeed"
assert_eq "$(rule_count DROP)" "1" "still one DROP rule"
assert_contains "$CALL_LOG" "ipset swap iwik-CN-new iwik-CN"
assert_contains "$CALL_LOG" "ipset destroy iwik-CN-new"
assert_contains "$STATE/ipsets/iwik-CN" "add iwik-CN 1.2.0.0/16"
[ ! -e "$STATE/ipsets/iwik-CN-new" ] || fail "temporary set should be removed after swap"

echo "test: accept replaces the DROP rule for the set"
run_script $'CN\n2'
assert_eq "$STATUS" "0" "accept should succeed"
assert_eq "$(rule_count DROP)" "0" "DROP rule is removed"
assert_eq "$(rule_count ACCEPT)" "1" "one ACCEPT rule"
assert_contains "$STATE/iptables.rules" "INPUT -m set --match-set iwik-CN src -j ACCEPT"
assert_contains "$CALL_LOG" "iptables -D INPUT -m set --match-set iwik-CN src -j DROP"

echo "test: multiple countries, lowercase and spaces are accepted"
reset_state
run_script $'sk, cn\n1'
assert_eq "$STATUS" "0" "multiple countries should succeed"
assert_contains "$STATE/ipsets/iwik-SK" "create iwik-SK hash:net family inet hashsize 8192 maxelem 131070"
assert_contains "$STATE/ipsets/iwik-CN" "add iwik-CN 5.6.0.0/16"
assert_contains "$STATE/iptables.rules" "INPUT -m set --match-set iwik-SK src -j DROP"
assert_contains "$STATE/iptables.rules" "INPUT -m set --match-set iwik-CN src -j DROP"
assert_eq "$(wc -l < "$STATE/iptables.rules" | tr -d ' ')" "2" "one rule per country"
assert_output_contains "Available countries to manage"

echo "test: maxelem grows past the server header when a list is larger"
reset_state
run_script $'US\n1'
assert_eq "$STATUS" "0" "US should succeed"
assert_contains "$STATE/ipsets/iwik-US" "create iwik-US hash:net family inet hashsize 8192 maxelem 1025"

echo "test: invalid country codes are rejected before any change"
reset_state
run_script $'ZZ\n1'
[ "$STATUS" -ne 0 ] || fail "invalid country should fail"
assert_output_contains "Invalid country code: ZZ"
[ ! -e "$STATE/iptables.rules" ] || fail "no rules should be added"
assert_eq "$(grep -c '^ipset restore' "$CALL_LOG" || true)" "0" "no restore for invalid country"
[ ! -d "$IPTABLES_DIR" ] || fail "nothing should be saved"

echo "test: malformed ipset data is rejected without touching existing rules"
reset_state
run_script $'XX\n1'
[ "$STATUS" -ne 0 ] || fail "malformed list should fail"
assert_output_contains "Unexpected ipset list format for XX"
[ ! -e "$STATE/ipsets/iwik-XX" ] || fail "no set should be created"
[ ! -e "$STATE/iptables.rules" ] || fail "no rules should be added"

echo "test: excessive maxelem in the server header is capped"
reset_state
run_script $'QQ\n1'
assert_eq "$STATUS" "0" "QQ should succeed"
assert_contains "$STATE/ipsets/iwik-QQ" "create iwik-QQ hash:net family inet hashsize 1024 maxelem 1048577"

echo "test: invalid CIDR data is rejected without creating a set"
reset_state
run_script $'RR\n1'
[ "$STATUS" -ne 0 ] || fail "invalid CIDR should fail"
assert_output_contains "Invalid CIDR in RR ipset"
[ ! -e "$STATE/ipsets/iwik-RR" ] || fail "no set should be created"
[ ! -e "$STATE/iptables.rules" ] || fail "no rules should be added"

echo "test: excessive hashsize is rejected without creating a set"
reset_state
run_script $'HH\n1'
[ "$STATUS" -ne 0 ] || fail "excessive hashsize should fail"
assert_output_contains "Invalid or excessive hashsize in HH ipset header"
[ ! -e "$STATE/ipsets/iwik-HH" ] || fail "no set should be created"
[ ! -e "$STATE/iptables.rules" ] || fail "no rules should be added"

echo "test: empty country input fails"
reset_state
run_script $' , \n1'
[ "$STATUS" -ne 0 ] || fail "empty input should fail"
assert_output_contains "No country code entered"

echo "test: toggle action uses ufw once even for several countries"
reset_state
run_script $'CN,SK\n3'
assert_eq "$STATUS" "0" "toggle should succeed"
assert_output_contains "Turning off the firewall"
assert_eq "$(grep -c '^ufw disable$' "$CALL_LOG")" "1" "ufw disable called once"
assert_eq "$(grep -c '^ufw enable$' "$CALL_LOG" || true)" "0" "ufw enable not called"
assert_eq "$(grep -c '^iptables ' "$CALL_LOG" || true)" "0" "toggle does not touch iptables"

reset_state
MOCK_UFW_STATUS=inactive run_script $'CN\n3'
assert_eq "$STATUS" "0" "toggle from inactive should succeed"
assert_output_contains "Turning on the firewall"
assert_eq "$(grep -c '^ufw enable$' "$CALL_LOG")" "1" "ufw enable called once"

echo "test: unknown action fails"
reset_state
run_script $'CN\n9'
[ "$STATUS" -ne 0 ] || fail "unknown action should fail"
assert_output_contains "Invalid choice!"

echo "all tests passed"
