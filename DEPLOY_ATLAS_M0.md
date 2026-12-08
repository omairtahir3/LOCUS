# Deploying the Event Database to MongoDB Atlas (M0)

Core FE-9 asks for the event record to reach the cloud. The record was always
complete; only its destination was local. This runbook moves that destination to
a hosted MongoDB Atlas cluster without disturbing the local setup, and says how
to get back.

**Nothing in this branch changes application code.** The URI already lives in
one place per service — `ai_backend/db_config.py` for the Python pipeline,
`process.env.MONGO_URI` read by `web_app/backend/config/db.js` for the Node API
— so the deployment is two environment values and a data copy.

---

## Tier: M0, and what that costs in claims

The whole database is **12.12 MB of data across 17 collections** (largest:
`notifications` at 6,803 documents). M0 gives 512 MB free, which is forty times
what this system holds.

The submitted Chapter 4 §4.6 states an M10 cluster with AES-256 encryption at
rest and an IP access list restricted to the application host. The deployed
cluster is M0, so two of those three claims need qualifying if the deployment is
discussed:

| Claim as submitted | True on M0 |
|---|---|
| M10 dedicated cluster | Shared M0. No dedicated CPU/RAM, no automated backups |
| AES-256 encryption at rest | Atlas encrypts storage volumes on every tier, but **customer-managed encryption keys are M10+**. The data is encrypted at rest; the key is Atlas's, not ours |
| IP access list restricted to the application host | True if the list holds this machine's address. See the note under step 4 — a home IP is dynamic, and widening the list to `0.0.0.0/0` makes this claim false |

The honest answer to a question about it: the architecture is tier-independent
because every endpoint is read from the environment, M10 is what a deployment
serving real households would use, and M0 is what a 12 MB single-wearer project
needs. Moving between them is a change of connection string, not of code.

---

## Steps

### 1. Create the cluster

1. cloud.mongodb.com → sign up → new project, named LOCUS.
2. Build a cluster → **M0 Free** → AWS, region `us-east-1`.

### 2. Create a database user

Atlas → **Database Access** → Add New Database User. Role: `readWrite` on
`locusDB`, or "Read and write to any database". Copy the generated password
immediately; Atlas does not show it again.

### 3. Allow this machine in

Atlas → **Network Access** → Add IP Address → your current address.

A home IP is usually dynamic, so this entry breaks whenever the ISP reassigns
it, and the failure looks like a connection timeout rather than a refusal. The
tempting fix is `0.0.0.0/0`, which allows connections from anywhere and leaves
the database user's password as the only barrier. Prefer re-adding the real
address.

### 4. Get the connection string — and do not use the `+srv` form on this machine

Atlas → Connect → Drivers → Node.js gives the modern form:

```
mongodb+srv://<user>:<password>@cluster0.173yvyx.mongodb.net/
```

**It does not work on this machine, and the reason is worth recording.** A
`mongodb+srv://` URI makes the driver perform a DNS SRV lookup to discover the
cluster's hosts. Node's driver uses `dns.resolveSrv`, which queries the
configured DNS servers directly rather than going through the Windows resolver,
and this machine has two active interfaces with different DNS servers —
`192.168.15.1` on Ethernet and `192.168.1.1` on Wi-Fi. Windows picks the one
that is actually routable; the driver's resolver does not, and the connection
fails before authentication is ever attempted:

```
querySrv ECONNREFUSED _mongodb._tcp.cluster0.173yvyx.mongodb.net
```

The record itself is fine — `Resolve-DnsName -Type SRV` returns all three shard
hosts. Only the driver's path to DNS is broken, and it would break `server.js`
exactly as it breaks the migration script.

The fix is the standard (pre-SRV) connection string, which names the hosts
directly and needs no SRV record. Host lookups go through `dns.lookup`, which
uses the OS resolver and works. This also removes a dependency on SRV queries
being permitted by whatever network the system is presented on:

```
mongodb://<user>:<password>@ac-k76rn0j-shard-00-00.173yvyx.mongodb.net:27017,ac-k76rn0j-shard-00-01.173yvyx.mongodb.net:27017,ac-k76rn0j-shard-00-02.173yvyx.mongodb.net:27017/...?ssl=true&authSource=admin
```

`authSource=admin` is required: Atlas keeps database users in `admin`, and
without it authentication is attempted against `locusDB` and fails. Atlas will
also hand you this form directly — in the Connect dialog, set the driver version
to "Node.js 2.2.12 or later".

Percent-encode the password if it contains any of `@ : / ? # [ ] %`. An
unencoded `@` splits the URI and the resulting error does not say so.

### 5. Point the two services at it

Both files are gitignored. Neither belongs in version control.

Write `<hosts>` below as the comma-separated host list from step 4.

`web_app/backend/.env` — replace the `MONGO_URI` line:

```
MONGO_URI=mongodb://<user>:<password>@<hosts>/locusDB?ssl=true&authSource=admin&retryWrites=true&w=majority
```

`ai_backend/detection_pipeline/.env`:

```
MONGODB_URI=mongodb://<user>:<password>@<hosts>/?ssl=true&authSource=admin&retryWrites=true&w=majority
MONGODB_DB=locusDB
```

The Node string carries `/locusDB` in the path because mongoose takes the
database name from there. The Python side takes it from `MONGODB_DB` instead, so
its URI needs no path. PyMongo resolves SRV through dnspython, which reads the
same two-interface DNS configuration, so the standard form matters on the Python
side for the same reason it does on the Node side. Use the same cluster in both: a split where events reach
Atlas and notifications stay local is the one failure mode this arrangement is
designed to prevent.

### 6. Copy the data

```bash
cd web_app/backend
TARGET_URI="mongodb+srv://<user>:<password>@<cluster>.mongodb.net" node migrate_to_atlas.js --dry-run
TARGET_URI="mongodb+srv://<user>:<password>@<cluster>.mongodb.net" node migrate_to_atlas.js
```

The script reads only from the source and never drops anything on it. It refuses
any target collection that already holds documents unless given `--force`,
copies hand-created indexes rather than assuming mongoose will rebuild them, and
verifies each collection's document count after writing.

### 7. Verify

Start the Node backend. `config/db.js` prints the host it connected to:

```
MongoDB connected: <cluster>-shard-00-00.<hash>.mongodb.net
```

If that still says `localhost`, the `.env` was not reloaded. On the Python side,
`db_config.is_remote()` returns `True` once `MONGODB_URI` is set, which also
raises the server-selection timeout from 2 s to 10 s — a local socket's 2 s is
not enough for a TLS handshake across the internet, and a timeout there drops an
event record silently.

---

## Going back to local

The local `mongod` and its data are never touched by any step above, so
reverting is only a matter of the two env files:

```bash
cp web_app/backend/.env.local web_app/backend/.env
cp ai_backend/detection_pipeline/.env.local ai_backend/detection_pipeline/.env
```

Those `.env.local` backups were taken before the first Atlas edit and are
gitignored. **A git branch does not isolate them** — `.env` is untracked, so it
is shared across every branch, and editing it on this branch changes it on
`feature-branch-omair` too. The backup copy is the rollback, not the branch.

One divergence to keep in mind: anything written while the system runs against
Atlas exists only in Atlas. Reverting to local returns to the data as it stood
at the migration, not to a merged state.

---

## What stays local, deliberately

- **Evidence frames.** All five stores under `ai_backend/keyframe_backend/`
  remain on the machine beside the camera, on the 36-hour TTL. Only derived
  event records reach Atlas. This is the privacy position stated in §4.6, not an
  unfinished migration.
- **The AI backend itself.** It consumes an RTSP stream and runs six models per
  retained frame, so it sits on the camera's network.
- **The regression suite.** Nine Python suites and the tools under
  `ai_backend/tools/` hardcode `mongodb://127.0.0.1:27017`. Keep the local
  `mongod` running or they fail to connect. After migration they exercise the
  local copy while the application runs on Atlas, which is Chapter 6's
  limitation 7: a green suite is not evidence that the cloud path works.
- **`update_event.js`.** Its hardcoded localhost is worth keeping. The script
  performs an unconditional `updateOne` against a fixed `_id`, and a scratch
  mutation script that cannot reach the hosted database is safer than one that
  can.
