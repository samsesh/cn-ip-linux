# Manage IPs Script

This script blocks or accepts the IP ranges of countries with one ipset set per
country and a single iptables rule per set, instead of adding thousands of
iptables rules. It can also toggle the UFW firewall on and off.

## Features

- Fetches the list of country codes from [iwik.org](https://www.iwik.org/ipcountry/)
- Uses the ipset lists published at `https://www.iwik.org/ipcountry/ipset/<CODE>`
- Updates each country's set atomically, so the old addresses stay active until the new list is loaded
- Blocks or accepts the set with one iptables rule, for example `INPUT -m set --match-set iwik-CN src -j DROP`
- Keeps one rule per country when you run the action again or switch between block and accept
- Saves the iptables rules and IP sets for persistence after a reboot

## Requirements

- Bash
- `curl`
- `ipset`
- `iptables` (with the `set` match)
- `ufw` (for the firewall toggle)

## Usage

1. **Clone the repository:**

   ```bash
   git clone https://github.com/samsesh/cn-ip-linux
   cd cn-ip-linux
   chmod +x manage_ips.sh
   ```

2. **Run the script with root privileges:**

   ```bash
   sudo ./manage_ips.sh
   ```

3. **Follow the prompts:**
   - Enter one or more two-letter country codes (for example `IS,CN`).
   - Choose `1` to block their addresses with `DROP`, `2` to accept them with `ACCEPT`, or `3` to toggle UFW.

## How It Works

For each selected country, the script downloads the ipset list and loads it into
a temporary set with our own name, then swaps it in as `iwik-<CODE>` (for
example `iwik-CN`). It then adds one rule to the `INPUT` chain for that set, or
replaces an existing `DROP`/`ACCEPT` rule for the same set if you changed the
action.

Inspect a set and the rules with:

```bash
sudo ipset list iwik-CN
sudo iptables -L INPUT -nv
```

## Saving Rules

After a block or accept action, the script writes the iptables rules to
`/etc/iptables/rules.v4` and the sets to `/etc/iptables/ipsets` (the directory
can be changed with the `IPTABLES_DIR` environment variable). At boot, restore the
sets before the rules. How to do that depends on your distribution's netfilter
persistence setup.

Rules created by older versions of this script (individual `-s <CIDR>` rules)
are not removed automatically.

## Tests

The test suite mocks `curl`, `ipset`, `iptables` and `ufw`, so it does not need
root or network access:

```bash
bash tests/test_manage_ips.sh
```

## License

This project is licensed under the MIT License.
