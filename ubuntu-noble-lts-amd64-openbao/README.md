# ubuntu-noble-lts-amd64-openbao

OpenBao (raft, `static` seal) for `openbao-{1,2,3}.us-homelab1.hl.rmb938.me`. The VMs are
created by the desktop-applied `sensitive/` root in `tf_proxmox` (pool `sensitive`, data disk
for `/opt/openbao/data`).

## Static seal key

One 32-byte key, shared by all nodes, unseals OpenBao. It is the real backup: recovery
shares can't decrypt storage. It lives in 1Password (item "OpenBao static seal key", fields
`key` and `key id`) and on each node only as a `systemd-creds` credential encrypted with the
node's host key (`/var/lib/systemd/credential.secret`, on the root disk). systemd decrypts it
into `/run/credentials/openbao.service/` (RAM) when `openbao.service` starts.

Node files (none come from the image, CI or Terraform):

| File | What |
|---|---|
| `/etc/credstore.encrypted/openbao-seal-key` | current key, credential name `seal-key` |
| `/etc/openbao/seal-key-id` | current key id |
| `/etc/credstore.encrypted/openbao-seal-key-previous` | previous key, credential name `openbao-seal-key-previous` (rotation only) |
| `/etc/openbao/seal-key-previous-id` | previous key id (rotation only) |

`openbao.service` renders `/etc/openbao/openbao.hcl` on every start
(`/usr/local/sbin/openbao-render-config`), so `systemctl restart openbao` picks up changes to
these files. Until the key is pushed, the service keeps restarting (243/CREDENTIALS).

### Create the key (once)

On the desktop:

```sh
openssl rand 32 | base64 -w0; echo
```

Store the 44-character output as `key` and an id as `key id` in 1Password. Ids are
`YYYYMMDD` of the day the key was made (letters, digits, `.`, `_` and `-` only). The id is
stored next to every value the key wraps; it must never be reused for another key.

### Push the key to a node

At launch, and again after every rebuild of a node (a new root disk has a new host key).
On the node, as root (`ssh root@openbao-N.us-homelab1.hl.rmb938.me`):

```sh
read -rs KEY    # paste `key` from 1Password; not echoed, not in shell history
printf '%s' "$KEY" | systemd-creds encrypt --with-key=host --name=seal-key - /etc/credstore.encrypted/openbao-seal-key
unset KEY
echo 'KEY_ID' > /etc/openbao/seal-key-id    # `key id` from 1Password
systemctl restart openbao
```

`printf '%s'` matters: the key is read as-is, and a trailing newline makes it 45 characters,
which OpenBao rejects. No plaintext key file is written.

Check: `systemctl status openbao` is running, and once the cluster is initialized,
`BAO_ADDR=unix:///run/openbao/openbao.sock bao status` shows `Sealed false`.

### Rotate the key (n-1)

How it works (OpenBao 2.7.4 source): every wrapped value stores the id of the key that
wrapped it, and the seal decrypts with whichever of `current_key_id` / `previous_key_id`
matches. When a node becomes **active**, it re-wraps the stored root key and recovery key
with the current key if their id differs (log lines `upgrading stored keys` /
`upgrading recovery key`). Nothing else is seal-wrapped. Standbys unseal from the same
replicated values, so **every node must have both keys before a node with the new key
becomes active.**

1. Create a new key and id as above. Keep the old ones in 1Password until step 5.
2. On **every** node, push both keys **without restarting** (the running config stays as it
   is until the next start):

   ```sh
   read -rs OLD   # old `key`
   printf '%s' "$OLD" | systemd-creds encrypt --with-key=host --name=openbao-seal-key-previous - /etc/credstore.encrypted/openbao-seal-key-previous
   unset OLD
   echo 'OLD_KEY_ID' > /etc/openbao/seal-key-previous-id
   read -rs KEY   # new `key`
   printf '%s' "$KEY" | systemd-creds encrypt --with-key=host --name=seal-key - /etc/credstore.encrypted/openbao-seal-key
   unset KEY
   echo 'NEW_KEY_ID' > /etc/openbao/seal-key-id
   ```

3. Restart the standbys one at a time (`bao status` shows `HA Mode standby`):
   `systemctl restart openbao`, then wait for `Sealed false` before the next node.
   A standby also tries the re-wrap (read-enabled standby) and logs
   `post-unseal upgrade seal keys failed`, because only the leader can write; that's expected.
4. Restart the active node. A standby takes over and re-wraps: on the **new active** node,
   `journalctl -u openbao` shows `upgrading stored keys` and `upgrading recovery key`, with no
   `post-unseal upgrade seal keys failed` after them. If it failed, stop here: the previous
   key is still needed.
5. On every node, remove the previous key and restart one node at a time (standbys first):

   ```sh
   rm /etc/credstore.encrypted/openbao-seal-key-previous /etc/openbao/seal-key-previous-id
   systemctl restart openbao
   ```

   Every node must come back `Sealed false` with only the new key. Then delete the old key
   from 1Password.

A node rebuilt in the middle of a rotation gets both keys (step 2) instead of the plain push.
