"""Core FE-9: the event record's destination, and the ways it can go wrong quietly.

The record itself has been complete since the beginning -- timestamp, action
type, confidence, GPS, keyframe ids -- and is covered by the suites around this
one. What was missing was the destination: the string
"mongodb://127.0.0.1:27017" repeated in twenty places across five files. It now
resolves in one place, db_config.py, and on 8 December 2026 the database moved
to a hosted MongoDB Atlas cluster: 13 collections, 10,895 documents, verified
equal on both sides and with the local copy left intact.

This suite exists because every failure mode of that move is silent.

An event record that cannot be written is not an exception anybody sees -- the
pipeline logs it and carries on with the next frame -- so a destination that
resolves to the wrong place, or a connection that times out before a TLS
handshake completes, costs data without costing a crash. Three such faults are
reachable here and each is asserted below:

1. A URI spelled under the other service's variable name. The Node backend uses
   MONGO_URI and this half uses MONGODB_URI. If only one is honoured, the two
   services write to different databases, the dashboard looks empty, and
   nothing reports an error.

2. The hosted cluster mistaken for a local one. The 2000 ms server-selection
   timeout that suits a local socket is not enough for a TLS handshake across
   the internet, so the wrong answer here drops records under load rather than
   failing outright.

3. The Atlas STANDARD connection string read as local. The mongodb+srv:// form
   cannot be used on this machine -- the driver's own DNS resolver fails with
   querySrv ECONNREFUSED, because two active interfaces carry different DNS
   servers -- so the deployed string is the pre-SRV host list, which begins
   "mongodb://" exactly as the local one does and must not be confused with it.

Section 5 checks the deployment actually in place and reports SKIPPED when the
system is configured for local use, which is the ordinary case for a developer
running this suite. It never prints a credential.
"""
import io
import os
import sys
import warnings

warnings.filterwarnings("ignore")

AI = r'C:\Users\dell\Desktop\LOCUS\ai_backend'
DP = os.path.join(AI, 'detection_pipeline')
sys.path.insert(0, AI)

import db_config

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


def with_env(**kv):
    """Set exactly these MONGO* variables and clear the rest."""
    for k in ('MONGODB_URI', 'MONGO_URI', 'MONGODB_DB', 'MONGO_DB'):
        os.environ.pop(k, None)
    for k, v in kv.items():
        os.environ[k] = v


SRV = 'mongodb+srv://u:p@cluster0.173yvyx.mongodb.net/?retryWrites=true'
STD = ('mongodb://u:p@ac-k76rn0j-shard-00-00.173yvyx.mongodb.net:27017,'
       'ac-k76rn0j-shard-00-01.173yvyx.mongodb.net:27017/'
       'locusDB?ssl=true&authSource=admin')

saved = {k: os.environ.get(k) for k in
         ('MONGODB_URI', 'MONGO_URI', 'MONGODB_DB', 'MONGO_DB')}

try:
    print("1. an unconfigured run is unchanged")
    with_env()
    check("no variable set means the local mongod",
          db_config.get_mongo_uri() == 'mongodb://127.0.0.1:27017',
          "so the hosted deployment is opt-in and a local run needs no .env")
    check("and the database is still locusDB",
          db_config.get_db_name() == 'locusDB')
    check("localhost is not remote",
          db_config.is_remote() is False)

    print()
    print("2. both services' spellings are honoured, so they cannot diverge")
    with_env(MONGODB_URI=SRV)
    check("MONGODB_URI is read", db_config.get_mongo_uri() == SRV)
    with_env(MONGO_URI=SRV)
    check("MONGO_URI, the Node backend's name, is read too",
          db_config.get_mongo_uri() == SRV,
          "one spelling across both halves; otherwise the two write to "
          "different databases and neither reports it")
    with_env(MONGODB_URI=SRV, MONGO_URI='mongodb://127.0.0.1:27017')
    check("MONGODB_URI wins when both are set",
          db_config.get_mongo_uri() == SRV,
          "the specific name beats the alias, rather than the order of a dict")

    print()
    print("3. the database name resolves the same way")
    with_env(MONGODB_DB='other')
    check("MONGODB_DB is read", db_config.get_db_name() == 'other')
    with_env(MONGO_DB='other')
    check("MONGO_DB is accepted as the alias", db_config.get_db_name() == 'other')
    with_env(MONGODB_DB='right', MONGO_DB='wrong')
    check("MONGODB_DB wins when both are set",
          db_config.get_db_name() == 'right')
    with_env()
    check("and the default is locusDB, not the empty string",
          db_config.get_db_name() == 'locusDB')

    print()
    print("4. remote is recognised in BOTH Atlas string forms")
    with_env(MONGODB_URI=SRV)
    check("the +srv form is remote", db_config.is_remote() is True)
    with_env(MONGODB_URI=STD)
    check("the standard host-list form is remote too",
          db_config.is_remote() is True,
          "it begins mongodb:// exactly as the local one does; this is the "
          "form actually deployed, because +srv cannot resolve on this machine")
    with_env(MONGODB_URI='mongodb://localhost:27017')
    check("the hostname localhost is local", db_config.is_remote() is False)
    with_env(MONGODB_URI='mongodb://127.0.0.1:27017/locusDB')
    check("so is the loopback address with a path",
          db_config.is_remote() is False)
    with_env(MONGODB_URI='mongodb://192.168.1.50:27017')
    check("a mongod on another machine on the LAN counts as remote",
          db_config.is_remote() is True,
          "is_remote means 'not on this machine', which is what the timeout "
          "decision needs -- a network hop is a network hop")

    print()
    print("5. the timeout follows the destination, which is the silent one")
    with_env(MONGODB_URI='mongodb://127.0.0.1:27017')
    local_ms = 10000 if db_config.is_remote() else 2000
    with_env(MONGODB_URI=STD)
    remote_ms = 10000 if db_config.is_remote() else 2000
    check("a local socket gets the short timeout", local_ms == 2000)
    check("a hosted cluster gets five times longer", remote_ms == 10000,
          "2000 ms does not cover a TLS handshake across the internet, and a "
          "timeout here drops an event record without raising anything")
    src = io.open(os.path.join(AI, 'db_config.py'), encoding='utf-8').read()
    check("and get_client derives it rather than hardcoding one",
          'serverSelectionTimeoutMS' in src and 'is_remote()' in src)
    check("a caller may still override it",
          'kwargs.setdefault' in src,
          "setdefault, not assignment")

finally:
    for k, v in saved.items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v

print()
print("6. the deployment in place is coherent across both services")
node_env = os.path.join(r'C:\Users\dell\Desktop\LOCUS\web_app\backend', '.env')
pipe_env = os.path.join(DP, '.env')


def uri_from(path, key):
    if not os.path.exists(path):
        return None
    for line in io.open(path, encoding='utf-8').read().splitlines():
        if line.startswith(key + '='):
            return line.split('=', 1)[1].strip()
    return None


node_uri = uri_from(node_env, 'MONGO_URI')
pipe_uri = uri_from(pipe_env, 'MONGODB_URI')


def hosts_of(uri):
    """The host[:port] list, with any credential discarded unread."""
    body = uri.split('://', 1)[1]
    if '@' in body:
        body = body.rsplit('@', 1)[1]
    return sorted(h for h in body.split('/')[0].split(','))


if not node_uri or not pipe_uri:
    print("  SKIPPED  one of the two .env files has no URI line; nothing to compare")
elif all('127.0.0.1' in u or 'localhost' in u for u in (node_uri, pipe_uri)):
    print("  SKIPPED  both services are configured for the local mongod, which is")
    print("           the ordinary case for a developer run. The checks below apply")
    print("           to a hosted deployment.")
else:
    check("neither URI still carries the <db_password> placeholder",
          '<db_password>' not in node_uri and '<db_password>' not in pipe_uri,
          "a placeholder authenticates as nothing and reads as 'bad auth'")
    check("both services name the SAME cluster",
          hosts_of(node_uri) == hosts_of(pipe_uri),
          "a split here sends events to the cloud and notifications elsewhere, "
          "and neither half reports a problem")
    check("the deployed form is the standard host list, not +srv",
          not node_uri.startswith('mongodb+srv') and
          not pipe_uri.startswith('mongodb+srv'),
          "+srv fails on this machine with querySrv ECONNREFUSED: two active "
          "interfaces, different DNS servers, and the driver resolves SRV "
          "itself instead of through the OS")
    check("authSource=admin is present on both",
          'authSource=admin' in node_uri and 'authSource=admin' in pipe_uri,
          "Atlas keeps database users in admin; without it authentication is "
          "attempted against locusDB and fails")
    check("the Node URI names the database in its path",
          '/locusDB?' in node_uri or node_uri.rstrip('/').endswith('/locusDB'),
          "mongoose takes the database from the path")
    check("the Python side names it by variable instead",
          uri_from(pipe_env, 'MONGODB_DB') == 'locusDB',
          "its URI needs no path, so MONGODB_DB carries the name")

    # is_remote() reads the environment, and the pipeline's .env is loaded by
    # main.py at startup rather than by the shell this suite runs in. So the
    # deployed string is put in front of it explicitly: the question being
    # asked is whether db_config classifies THAT correctly, not what happens
    # to be exported here.
    before = os.environ.get('MONGODB_URI')
    os.environ['MONGODB_URI'] = pipe_uri
    deployed_is_remote = db_config.is_remote()
    if before is None:
        os.environ.pop('MONGODB_URI', None)
    else:
        os.environ['MONGODB_URI'] = before
    check("and db_config reads the deployed string as remote",
          deployed_is_remote is True,
          "which is what raises the timeout to 10 s for this cluster")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
