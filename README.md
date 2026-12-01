# ssh-command-gate

**Give an automation an SSH key without giving it a shell.**

Monitoring, backups and orchestration tools need to run commands on other machines, so they
get an SSH key, and an SSH key is usually a whole shell. `ssh-command-gate` sits in
`authorized_keys` as that key's forced command and runs only the commands on an allow-list.
Everything else is refused and logged.

- one POSIX `sh` script, no dependencies: runs with OpenSSH and with dropbear + busybox
  (OpenWrt)
- **learn → review → enforce**: record what the automation really sends, turn it into an
  allow-list, check it, then switch on
- `gate-allow`, a small Python tool (standard library only) to build and check allow-lists

It has guarded one orchestrator's key on OpenWrt routers, a switch, Debian/Proxmox hosts and
Home Assistant's SSH add-on since October 2026.

## How it works

sshd runs the gate instead of what the client asked for, and hands the request over in
`$SSH_ORIGINAL_COMMAND`. The gate runs it only if **the whole command** matches one line of
the allow-list.

"The whole command" matters. A command can contain newlines (a multi-line script), and a
check that looks at one line at a time lets `an allowed line⏎anything at all` through. So the
gate first **encodes** the command to a single line: every backslash doubled, every line
(the last one too) followed by the two characters `\n`. Each line of the allow-list is an
extended regex that must match that entire encoding (`grep -x`).

## Install

```bash
install -m 755 ssh-command-gate /usr/local/sbin/ssh-command-gate
echo learn > /etc/ssh-command-gate.mode
```

In `authorized_keys` (OpenSSH: `~/.ssh/authorized_keys`; dropbear on OpenWrt:
`/etc/dropbear/authorized_keys`), on the automation's key only:

```
command="/usr/local/sbin/ssh-command-gate",from="10.0.0.5",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 AAAA... automation
```

`from=` ties the key to the one host that should use it. Keep your own admin key separate
and unrestricted.

Files, in the config directory (default `/etc`; pass another as the gate's first argument):

| File | |
|---|---|
| `ssh-command-gate.mode` | `learn` = record and run · `enforce` = allow-list only · **missing or anything else = enforce** |
| `ssh-command-gate.allow` | one ERE per line, matched against the encoded command |
| learn records | `<dir>/ssh-command-gate.learn` for a custom dir; for `/etc`, `/tmp/…` on OpenWrt (RAM, spares the flash) and `/var/log/…` elsewhere |

Refusals go to syslog as `ssh-command-gate: DENIED: <command>`.

## Learn → review → enforce

```bash
# 1. let the automation run its normal cycle in learn mode (a day, a week: catch the weekly jobs too)

# 2. a first allow-list of exact commands
./gate-allow learned /var/log/ssh-command-gate.learn > ssh-command-gate.allow
#    READ it. Delete what should not be there. Generalise only what must vary, with a tight class.

# 3. replay everything it recorded: 0 misses before you switch
./gate-allow check ssh-command-gate.allow /var/log/ssh-command-gate.learn

# 4. switch on
install -m 644 ssh-command-gate.allow /etc/ && echo enforce > /etc/ssh-command-gate.mode
```

One command at a time:

```bash
./gate-allow literal 'systemctl is-active nginx'        # → systemctl is-active nginx\\n
./gate-allow test /etc/ssh-command-gate.allow 'id'      # → NOMATCH, exit 1
```

### Writing patterns

Start from literals (`gate-allow literal`) and widen only what really varies, with the
narrowest class that fits. Every line ends in `\\n`: the encoded line end (a backslash and an
`n`), with the backslash escaped for the regex.

```
systemctl is-active [A-Za-z0-9@_.-]+\\n
pct exec [0-9]{3} -- uptime\\n
```

Allowed commands run through `/bin/sh -c`, so **a pattern is the only thing between the key
and a shell**. Never allow `.*`, and never let a parameter class admit `; | & $ \` ( )` or a
newline.

## Traps we hit (so you don't)

- **Matching line by line is a bypass.** The first version grepped each line of the command
  on its own; a second line smuggled after an allowed first line would have run. The
  whole-command encoding exists because of that, and the tests prove it (remove the `-x` and
  watch them fail).
- **Changing the client's command text gets it refused.** The allow-list matches the exact
  text, so editing a script the automation sends (`tail -n 3` → `tail -n 60`) breaks it the
  moment the new version runs. Deploy an allow-list holding BOTH versions first, switch the
  client, then remove the old line, and check that the old command is now refused.
- **A refused command looks like a broken monitor** on the client side ("no reading"). Watch
  `DENIED` in syslog when you change anything on either end.
- **Learn mode writes on every login.** On flash storage keep the file in RAM (the default on
  OpenWrt); recording stops at 20 MB while the command still runs.
- **It is a filter, not a sandbox.** An allowed command runs with the key user's full rights.
  Prefer a non-root user where the commands allow it.

## Tests

```bash
tests/test.sh            # with sh
tests/test.sh bash       # or any other shell
```

They check that `gate-allow` encodes exactly like the gate, that allowed commands run, and
that these are refused: a variant of an allowed command, a smuggled second line, one allowed
line on its own, `; …` and `&& …` appended, a literal `\n` posing as a newline, an
interactive shell, and anything at all when the mode file is missing or unknown.

## License

[MIT](LICENSE)
