#!/usr/bin/env bats
# Temporary diagnostics for the macOS gh-test cell; never merged

d() { echo "# DIAG $*" >&3; }

@test "diag: tools" {
  d "python3=$(command -v python3) $(python3 --version 2>&1)"
  d "openssl=$(command -v openssl) $(openssl version 2>&1)"
  d "realpath python3=$(python3 -c 'import sys; print(sys.executable)')"
  d "hosts: $(grep -v '^#' /etc/hosts | tr '\n' '|')"
  d "hostname=$(hostname)"
}

@test "diag: getfqdn timing" {
  local i
  for i in 1 2 3 4 5; do
    d "getfqdn $i: $(python3 -c 'import socket,time
t=time.time(); n=socket.getfqdn("127.0.0.1")
print("%.2fs %s" % (time.time()-t, n))' 2>&1)"
  done
}

@test "diag: python import timing" {
  local i
  for i in 1 2 3; do
    d "import $i: $(python3 -c 'import time; t=time.time(); import http.server
print("%.2fs" % (time.time()-t))' 2>&1)"
  done
}

@test "diag: mock start timing, 8 sequential starts" {
  local i n pid t0 t1 dir
  for n in 1 2 3 4 5 6 7 8; do
    dir=$BATS_TEST_TMPDIR/m$n
    mkdir -p "$dir"
    t0=$(python3 -c 'import time; print(time.time())')
    python3 "$BATS_TEST_DIRNAME/mock-github-api.py" 0 "$dir/log" \
      "$dir/port" 3>&- 2>"$dir/err" &
    pid=$!
    for i in $(seq 300); do
      [ -s "$dir/port" ] && break
      sleep 0.1
    done
    t1=$(python3 -c 'import time; print(time.time())')
    d "start $n: port=$(cat "$dir/port" 2>/dev/null || echo none)" \
      "secs=$(python3 -c "print('%.2f' % ($t1-$t0))")" \
      "alive=$(kill -0 "$pid" 2>/dev/null && echo yes || echo no)" \
      "err=$(tr '\n' '|' <"$dir/err" | cut -c1-300)"
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
}
