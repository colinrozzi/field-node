# tests/lib.sh — what the tests share: a scratch theater-repl daemon with test TLS certificates,
# free ports, field-node.wasm built from this checkout, and entry actors spawned from manifests that
# bin/field-node-manifest writes. Sourced by tests/test-*; never touches the daemon on :7777.
#   THEATER_REPL   the theater-repl to run (default: on PATH; CI pins the release in WISP)
#   FIELD_NODE     a field-node.wasm built elsewhere, instead of building this checkout
H=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); TR=${THEATER_REPL:-theater-repl}
command -v openssl >/dev/null || { echo "$(basename "$0"): needs openssl"; exit 2; }
command -v python3 >/dev/null || { echo "$(basename "$0"): needs python3"; exit 2; }
free() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
T=$(mktemp -d); P=$(free)
cleanup() { "$TR" -p "$P" down >/dev/null 2>&1; [ -n "${KEEP:-}" ] && echo "kept $T" || rm -rf "${T:?}"; }
trap cleanup EXIT
fails=0
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
check() { local what=$1; shift; if "$@"; then ok "$what"; else fail "$what"; fi; }
finish() { [ "$fails" = 0 ] && echo "$(basename "$0"): ok" || { echo "$(basename "$0"): FAILED ($fails)"; exit 1; }; }

# a CA, and a server certificate for localhost signed by it
mkdir -p "$T/tls"
( cd "$T/tls" && {
  openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 2 -subj "/CN=field-node test CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign"
  openssl req -newkey rsa:2048 -nodes -keyout key.pem -out srv.csr -subj "/CN=localhost"
  printf 'subjectAltName=DNS:localhost\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' > ext
  openssl x509 -req -in srv.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out cert.pem -days 2 -extfile ext
} >/dev/null 2>&1 ) || { echo "$(basename "$0"): openssl couldn't make the test certificates"; exit 2; }
CERT=$T/tls/cert.pem; TLSKEY=$T/tls/key.pem

# the daemon: its filesystem root, its key directory, and TLS both ways (the CA trusted)
mkdir -p "$T/root" "$T/keys"
printf '[filesystem]\nroot = "%s"\n[keys]\ndir = "%s"\n[tcp.server_tls]\ncert = "%s"\nkey = "%s"\n[tcp.client_tls]\nca_cert = "%s"\n' \
  "$T/root" "$T/keys" "$CERT" "$TLSKEY" "$T/tls/ca.pem" > "$T/config.toml"
"$TR" -p "$P" --config "$T/config.toml" serve > "$T/daemon.log" 2>&1 &
for i in $(seq 1 40); do "$TR" -p "$P" list >/dev/null 2>&1 && break; sleep 0.25; done
BOOT=$("$TR" -p "$P" new boot)
ev() { "$TR" -p "$P" eval "$BOOT" "$1" 2>&1; }
# a key's public half, made if missing (the boot session holds every key in the daemon's dir)
pub() { ev "(match (key-public \"$1\") ((ok p) p) ((err e) (match (key-new \"$1\") ((ok p) p) ((err x) \"\"))))" | tr -d '"'; }
listening() { ss -ltn | grep -q ":$1 "; }
waitport() { for i in $(seq 1 ${2:-40}); do listening "$1" && return 0; sleep 0.25; done; return 1; }
both() { waitport "$1" && waitport "$2"; }
waitfree() { for i in $(seq 1 ${2:-40}); do listening "$1" || return 0; sleep 0.25; done; return 1; }

PKG=${FIELD_NODE:-}
if [ -z "$PKG" ]; then PKG=$("$H/bin/build" "$T/pkg") || { echo "$(basename "$0"): FAILED (build)"; exit 1; }; fi

# spawn NAME ARGS...: an entry actor from bin/field-node-manifest ARGS (root, package given), under
# the boot session; prints its actor id
spawn() {
  local n=$1; shift
  "$H/bin/field-node-manifest" --package "$PKG" --root "$T/root" "$@" > "$T/$n.toml" || return 1
  ev "(spawn-actor \"$T/$n.toml\")" | grep -o '"[0-9a-f-]\{36\}"' | tr -d '"'
}
# the field's client side (python): sign by key name through the boot session, then admit / get /
# pull / head on a node's door, and the gate handshake
cat > "$T/client.py" <<'PY'
import hashlib, os, socket, subprocess, sys, time
TR, PORT, BOOT = sys.argv[1:4]
def ev(f):
    return subprocess.run([TR, "-p", PORT, "eval", BOOT, f], capture_output=True, text=True).stdout.strip().strip('"')
def pub(k): return ev(f'(match (key-public "{k}") ((ok p) p) ((err e) (match (key-new "{k}") ((ok p) p) ((err x) ""))))')
def sign(k, data): return ev(f'(match (sign "{k}" "{data}") ((ok v) v) ((err e) e))')
def event(key, scope, body, kind="x.note", parents=(), links=()):
    ps = "".join(f"parent {p}\n" for p in sorted(set(parents)))
    ls = "".join(f"link {l}\n" for l in sorted(set(links)))
    text = f"field 1\nauthor {pub(key)}\nscope {scope}\nkind {kind}\ntime {int(time.time()*1000)}\n{ps}{ls}body {len(body.encode())}\n{body}"
    eid = hashlib.sha256(text.encode()).hexdigest()
    return eid, sign(key, eid), text
def recv_reply(s):
    buf = b""
    while b"\n" not in buf:
        d = s.recv(65536)
        if not d: return buf
        buf += d
    line, rest = buf.split(b"\n", 1)
    n = int(line.split()[1])
    while len(rest) < n:
        d = s.recv(65536)
        if not d: break
        rest += d
    return line + b"\n" + rest[:n]
def req(port, data, timeout=10):
    s = socket.create_connection(("127.0.0.1", int(port)), timeout=timeout)
    s.sendall(data); r = recv_reply(s); s.close(); return r
def blob(port, data, typ="text/plain"):
    h = hashlib.sha256(data).hexdigest()
    r = req(port, f"put-blob {h} {len(data)}\n".encode() + data)
    return h, f"blob {h} {len(data)} {typ}", r
def has_blob(port, h): return req(port, f"has-blob {h}\n".encode()) == b"ok 1\n1"
def stored(store, eid): return os.path.exists(f"{store}/events/{eid[:2]}/{eid[2:]}")
def admit(port, ev3):
    eid, sig, text = ev3
    return req(port, f"admit {sig} {len(text.encode())}\n".encode() + text.encode())
PY
