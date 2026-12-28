#!/bin/bash
set -euo pipefail

BASE_URL="https://www.iwik.org/ipcountry"
IPTABLES_DIR="${IPTABLES_DIR:-/etc/iptables}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# Function to fetch the list of countries and their codes
fetch_countries() {
    echo "Fetching country codes from iwik.org..."
    curl -fsS "$BASE_URL/" -o "$TMP_DIR/index.html"
    grep -oE 'href="[A-Z]{2}\.cidr"' "$TMP_DIR/index.html" \
        | cut -d'"' -f2 | cut -d. -f1 | sort -u > "$TMP_DIR/countries.txt"
}

# Load a downloaded iwik.org ipset file into a temporary set with our own name.
load_set() {
    local country="$1" file="$2" tmp_set="$3"
    local count header hashsize file_maxelem maxelem

    if ! grep -qE "^create ${country} hash:net family inet( |$)" "$file" \
        || ! grep -q "^add ${country} " "$file"; then
        echo "Unexpected ipset list format for $country." >&2
        return 1
    fi

    count=$(grep -c "^add ${country} " "$file")
    header=$(head -n 1 "$file")
    hashsize=$(sed -nE 's/.*hashsize ([0-9]+).*/\1/p' <<< "$header")
    file_maxelem=$(sed -nE 's/.*maxelem ([0-9]+).*/\1/p' <<< "$header")
    hashsize=${hashsize:-1024}
    maxelem=$((count + 1024))
    if [[ "$file_maxelem" =~ ^[0-9]+$ ]] && ((file_maxelem > maxelem)); then
        maxelem=$file_maxelem
    fi

    ipset destroy "$tmp_set" 2>/dev/null || true
    {
        echo "create $tmp_set hash:net family inet hashsize $hashsize maxelem $maxelem"
        sed -nE "s/^add ${country} /add ${tmp_set} /p" "$file"
    } | ipset restore
}

# Replace a country's set atomically and make sure it has exactly one rule.
manage_country() {
    local country="$1" action="$2" file="$TMP_DIR/$1.ipset"
    local set_name="iwik-${country}" tmp_set="iwik-${country}-new"
    local target other count

    if [ "$action" = "block" ]; then
        target=DROP
        other=ACCEPT
    else
        target=ACCEPT
        other=DROP
    fi

    echo "Downloading ipset list for $country..."
    curl -fsS "$BASE_URL/ipset/$country" -o "$file"
    count=$(grep -c "^add ${country} " "$file" 2>/dev/null || true)
    load_set "$country" "$file" "$tmp_set"

    if ipset list -n "$set_name" >/dev/null 2>&1; then
        ipset swap "$tmp_set" "$set_name"
        ipset destroy "$tmp_set"
    else
        ipset rename "$tmp_set" "$set_name"
    fi

    while iptables -C INPUT -m set --match-set "$set_name" src -j "$other" 2>/dev/null; do
        iptables -D INPUT -m set --match-set "$set_name" src -j "$other"
    done
    iptables -C INPUT -m set --match-set "$set_name" src -j "$target" 2>/dev/null \
        || iptables -A INPUT -m set --match-set "$set_name" src -j "$target"

    echo "$target rule ready for $country ($count networks)."
}

persist_rules() {
    mkdir -p "$IPTABLES_DIR"
    iptables-save > "$IPTABLES_DIR/rules.v4"
    ipset save > "$IPTABLES_DIR/ipsets"
}

# Fetch the list of countries
fetch_countries

# Show available countries
echo "Available countries to manage (enter their 2-letter code):"
cat "$TMP_DIR/countries.txt"

# Read user input for action
read -rp "Enter the 2-letter codes of the countries you want to manage (comma-separated, e.g., IS,CN): " input
mapfile -t selected_countries < <(tr ',' '\n' <<< "$input" | tr -d ' \t\r' | tr '[:lower:]' '[:upper:]' | sed '/^$/d' | sort -u)

if [ "${#selected_countries[@]}" -eq 0 ]; then
    echo "No country code entered." >&2
    exit 1
fi

# Read user action
echo "Choose an action:"
echo "1) Block IPs"
echo "2) Accept IPs"
echo "3) Toggle firewall (ON/OFF)"
read -rp "Enter your choice (1/2/3): " action_choice

case "$action_choice" in
    1 | 2)
        valid_country_selected=0
        for country in "${selected_countries[@]}"; do
            if [[ ! "$country" =~ ^[A-Z]{2}$ ]] || ! grep -qxF "$country" "$TMP_DIR/countries.txt"; then
                echo "Invalid country code: $country"
                continue
            fi
            valid_country_selected=1
            if [ "$action_choice" = "1" ]; then
                manage_country "$country" "block"
            else
                manage_country "$country" "accept"
            fi
        done
        if [ "$valid_country_selected" = "0" ]; then
            echo "No valid country code entered." >&2
            exit 1
        fi
        echo "Saving firewall rules and IP sets..."
        persist_rules
        ;;
    3)
        current_status=$(ufw status | awk '/^Status:/ {print $2}')
        if [ "$current_status" = "active" ]; then
            echo "Turning off the firewall..."
            ufw disable
        else
            echo "Turning on the firewall..."
            ufw enable
        fi
        ;;
    *)
        echo "Invalid choice!" >&2
        exit 1
        ;;
esac

echo "Operation complete."
