#!/bin/bash
# emit 集成测试：起一个临时 socket server，喂 hook JSON，验证信封字段与 exit code。
set -e
cd "$(dirname "$0")/.."
swift build > /dev/null

# 隔离的临时 socket，绝不碰生产路径（否则会顶掉运行中 HUD 的监听）
SOCK="$(mktemp -d)/hud-test.sock"
export CC_HUD_SOCK="$SOCK"
OUT=$(mktemp)

python3 - "$SOCK" "$OUT" << 'EOF' &
import socket, sys, os
path, out = sys.argv[1], sys.argv[2]
try: os.unlink(path)
except FileNotFoundError: pass
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path); s.listen(1); s.settimeout(5)
conn, _ = s.accept()
data = b""
while True:
    chunk = conn.recv(65536)
    if not chunk: break
    data += chunk
open(out, "wb").write(data)
EOF
SERVER_PID=$!
sleep 0.3

echo '{"hook_event_name":"Stop","session_id":"itest","cwd":"/tmp/x"}' | .build/debug/cc-hud-emit hook
RC=$?
wait $SERVER_PID

echo "--- emit exit code: $RC"
[ "$RC" = "0" ] || { echo "FAIL: exit code"; exit 1; }
python3 - "$OUT" << 'EOF'
import json, sys
env = json.load(open(sys.argv[1]))
assert env["kind"] == "hook", env
assert env["payload"]["session_id"] == "itest", env
print("envelope OK:", {k: env[k] for k in env if k != "payload"})
EOF

# 无 server 时必须 100ms 级快速退出且 exit 0
rm -f "$SOCK"
START=$(python3 -c 'import time; print(time.time())')
echo '{"hook_event_name":"Stop","session_id":"x"}' | .build/debug/cc-hud-emit hook
RC=$?
END=$(python3 -c 'import time; print(time.time())')
ELAPSED=$(python3 -c "print($END - $START)")
echo "--- no-server: rc=$RC elapsed=${ELAPSED}s"
[ "$RC" = "0" ] || { echo "FAIL: no-server exit code"; exit 1; }
python3 -c "exit(0 if $ELAPSED < 0.5 else 1)" || { echo "FAIL: too slow without server"; exit 1; }

# notice 模式：标准输入是一个 JSON 对象，原样放进信封的 notice 字段。
# 永远 exit 0、不往标准输出写任何东西；标准输入不是 JSON 对象时什么都不发。
NOTICE_SOCK="$(mktemp -d)/hud-test-notice.sock"
export CC_HUD_SOCK="$NOTICE_SOCK"
NOTICE_OUT=$(mktemp)
NOTICE_STDOUT=$(mktemp)

python3 - "$NOTICE_SOCK" "$NOTICE_OUT" << 'EOF' &
import socket, sys, os
path, out = sys.argv[1], sys.argv[2]
try: os.unlink(path)
except FileNotFoundError: pass
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path); s.listen(1); s.settimeout(5)
conn, _ = s.accept()
data = b""
while True:
    chunk = conn.recv(65536)
    if not chunk: break
    data += chunk
open(out, "wb").write(data)
EOF
SERVER_PID=$!
sleep 0.3

# 先喂三种不合法的输入：只要有一次连上 server 发了东西，server 收到的第一条就不是下面的 n1，断言会失败
for BAD in 'not json' '[1,2]' ''; do
    RC=0
    printf '%s' "$BAD" | .build/debug/cc-hud-emit notice > "$NOTICE_STDOUT" || RC=$?
    echo "--- notice bad input '$BAD': rc=$RC"
    [ "$RC" = "0" ] || { echo "FAIL: notice bad-input exit code"; exit 1; }
    [ ! -s "$NOTICE_STDOUT" ] || { echo "FAIL: notice bad-input wrote to stdout"; exit 1; }
done

RC=0
echo '{"id":"n1","title":"T","from":"F"}' | .build/debug/cc-hud-emit notice > "$NOTICE_STDOUT" || RC=$?
wait $SERVER_PID
echo "--- notice exit code: $RC"
[ "$RC" = "0" ] || { echo "FAIL: notice exit code"; exit 1; }
[ ! -s "$NOTICE_STDOUT" ] || { echo "FAIL: notice wrote to stdout"; exit 1; }
python3 - "$NOTICE_OUT" << 'EOF' || { echo "FAIL: notice envelope"; exit 1; }
import json, sys
env = json.load(open(sys.argv[1]))
assert set(env) == {"kind", "payload", "notice"}, env
assert env["kind"] == "notice", env
assert env["payload"] == {}, env
assert env["notice"]["id"] == "n1", env
assert env["notice"] == {"id": "n1", "title": "T", "from": "F"}, env
print("notice envelope OK:", env)
EOF

# notice 模式同样：HUD 没开时快速退出、exit 0、无输出
rm -f "$NOTICE_SOCK"
START=$(python3 -c 'import time; print(time.time())')
RC=0
echo '{"id":"n1","title":"T"}' | .build/debug/cc-hud-emit notice > "$NOTICE_STDOUT" || RC=$?
END=$(python3 -c 'import time; print(time.time())')
ELAPSED=$(python3 -c "print($END - $START)")
echo "--- notice no-server: rc=$RC elapsed=${ELAPSED}s"
[ "$RC" = "0" ] || { echo "FAIL: notice no-server exit code"; exit 1; }
[ ! -s "$NOTICE_STDOUT" ] || { echo "FAIL: notice no-server wrote to stdout"; exit 1; }
python3 -c "exit(0 if $ELAPSED < 0.5 else 1)" || { echo "FAIL: notice too slow without server"; exit 1; }
echo "ALL PASS"
