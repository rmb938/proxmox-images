# ubuntu-noble-lts-amd64-openbao

OpenBao (raft, `static` seal) for `openbao-{1,2,3}.us-homelab1.hl.rmb938.me`. The VMs are
created by the desktop-applied `sensitive/` root in `tf_proxmox` (pool `sensitive`, data disk
for `/opt/openbao/data`).

## Static seal key

One 32-byte key, shared by all nodes, unseals OpenBao. It is the real backup: recovery
shares can't decrypt storage. It lives in 1Password and on each node only as a
`systemd-creds` credential encrypted with the node's host key
(`/var/lib/systemd/credential.secret`, on the root disk). systemd decrypts it into
`/run/credentials/openbao.service/` (RAM) when `openbao.service` starts.

**1Password:** one item per key, titled `OpenBao seal key <id>`, tag `openbao-seal-key`,
fields `password` (the key, base64) and `key id`, in vault `Private` (override with
`OPENBAO_SEAL_KEY_VAULT`). Ids are `YYYYMMDD[-N]` of the day the key was made; an id is stored
next to every value its key wraps, so it is never reused. The newest id is the current key;
while two items exist (a rotation), the older one is the previous key.

**Node files** (none come from the image, CI or Terraform):

| File | What |
|---|---|
| `/etc/credstore.encrypted/openbao-seal-key` | current key, credential name `seal-key` |
| `/etc/openbao/seal-key-id` | current key id |
| `/etc/credstore.encrypted/openbao-seal-key-previous` | previous key, credential name `openbao-seal-key-previous` (rotation only) |
| `/etc/openbao/seal-key-previous-id` | previous key id (rotation only) |

`openbao.service` renders `/etc/openbao/openbao.hcl` on every start
(`/usr/local/sbin/openbao-render-config`), so a restart picks up changes to these files.
Until the key is pushed, the service keeps restarting (243/CREDENTIALS).

### seal-key.sh

Run on the desktop, signed in to the `op` CLI. It reaches the nodes as `ubuntu@<node>.us-homelab1.hl.rmb938.me`
over the LAN and uses `sudo -n`. A key only passes through pipes (`op read -n` →
ssh → `systemd-creds encrypt` on the node), never argv, a file or shell history.

```sh
./seal-key.sh list                        # key ids, oldest first
./seal-key.sh new                         # create the next key (refuses if two exist)
./seal-key.sh push [--restart] [NODE...]  # make nodes match 1Password (default: all three)
```

`push` writes the current key (and the previous one while two exist; otherwise it removes the
previous-key files). Without `--restart` the running OpenBao is untouched.

After a node rebuild its host key changes: `ssh-keygen -R <node>.us-homelab1.hl.rmb938.me`
first (the script's first ssh per node asks to accept the new host key).

### First key / rebuilt node

```sh
./seal-key.sh new                          # first time only
./seal-key.sh push --restart               # or: push --restart openbao-2 for one rebuilt node
```

Check: `systemctl is-active openbao`, `/etc/openbao/openbao.hcl` has the id and (outside a
rotation) no `previous_key`; once the cluster is initialized,
`sudo BAO_ADDR=unix:///run/openbao/openbao.sock bao status` shows `Sealed false`.

### Rotate the key (n-1)

How it works (OpenBao 2.7.4 source): every wrapped value stores the id of the key that
wrapped it, and the seal decrypts with whichever of `current_key_id` / `previous_key_id`
matches. When a node becomes **active**, it re-wraps the stored root key and recovery key
with the current key if their id differs (log lines `upgrading stored keys` /
`upgrading recovery key`). Nothing else is seal-wrapped. Standbys unseal from the same
replicated values, so **every node must have both keys before a node with the new key
becomes active.**

1. `./seal-key.sh new`, then `./seal-key.sh push` (no restart): every node now has the new
   key as current and the old one as previous, the running config unchanged.
2. Restart the standbys one at a time (`bao status` shows `HA Mode standby`):
   `./seal-key.sh push --restart openbao-N`, or `sudo systemctl restart openbao` on the node;
   wait for `Sealed false` before the next one. A standby also tries the re-wrap
   (read-enabled standby) and logs `post-unseal upgrade seal keys failed`, because only the
   leader can write; that's expected.
3. Restart the active node. A standby takes over and re-wraps: on the **new active** node,
   `journalctl -u openbao` shows `upgrading stored keys` and `upgrading recovery key`, with no
   `post-unseal upgrade seal keys failed` after them. If it failed, stop here: the previous
   key is still needed.
4. Archive the old key's item: `op item delete --archive "OpenBao seal key <old id>" --vault Private`.
5. `./seal-key.sh push --restart <standby>` one node at a time, active last, waiting for
   `Sealed false` each time: removes the previous key, so every node must come back unsealed
   with only the new key. If one doesn't, restore the archived item and push again.

A node rebuilt in the middle of a rotation: `./seal-key.sh push --restart <node>` gives it
both keys.

## Lost root token

There is no standing root token. When one is needed (no other login can do the job), generate
one from the recovery shares (1Password item `OpenBao recovery shares`, 3 of 5) on any unsealed
node, preferably a standby:

```sh
ssh -t ubuntu@openbao-N.us-homelab1.hl.rmb938.me
sudo -i
openbao-root-shell
```

`/usr/local/sbin/openbao-root-shell` takes no arguments. It:

1. checks `sys/generate-root/attempt` on the unix socket; if an attempt is already running
   (its OTP is lost), offers to cancel it;
2. starts an attempt and asks for the shares at a hidden prompt (`read -rs`), one at a time;
   a wrong share can be retried, an empty line cancels the attempt;
3. decodes the generated root token, creates an **orphan root token with a 1-hour TTL and
   max TTL** from it, and revokes the generated (non-expiring) one at once. SIGHUP, SIGINT
   and SIGTERM are ignored from the first share until this swap is done, so an SSH drop or
   Ctrl-C can't leave the non-expiring token behind;
4. lists any **leftover root tokens** (root policy, no expiry: from a VM or script crash
   during the swap, or a manual `generate-root`) by accessor and offers to revoke each;
5. opens a root `bash` with `BAO_ADDR` (unix socket) and `BAO_TOKEN` set and no shell history;
   the CIS `TMOUT` still applies.

Exiting the shell revokes the token. If the session dies first (SSH drop, VM crash), the token
expires within the hour by itself. No share or token is ever on a command line, in a file or
printed.

It uses the legacy unauthenticated `sys/generate-root/*` endpoints, because `bao operator
generate-root` (OpenBao ≥ 2.6) calls the authenticated `sys/generate-root-token`, which needs
a token. They are on only on the unix listener (`disable_unauthed_generate_root_endpoints =
false`, 0600 socket); the tcp listener keeps the default (off). Check, on the node (the FQDN
is `127.0.1.1` in `/etc/hosts`, but the tcp listener is on eth0 only, hence `--resolve`; a
`000` means curl got no HTTP answer at all):

```sh
curl -s -o /dev/null -w '%{http_code}\n' --unix-socket /run/openbao/openbao.sock \
  http://localhost/v1/sys/generate-root/attempt                       # 200
ip=$(ip -4 -br addr show eth0 | awk '{print $3}' | cut -d/ -f1)
curl -s -o /dev/null -w '%{http_code}\n' --resolve "$(hostname -f):8200:${ip}" \
  "https://$(hostname -f):8200/v1/sys/generate-root/attempt"          # 405
```
