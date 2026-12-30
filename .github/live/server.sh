#!/usr/bin/env bash
# server.sh start|stop stalwart|cyrus : a fresh disposable server on
# http://127.0.0.1:8080 of this runner.
set -euo pipefail
cd "$(dirname "$0")"
D=/tmp/live-servers; mkdir -p "$D"
port() { for _ in $(seq 1 150); do (exec 3<>/dev/tcp/127.0.0.1/$1) 2>/dev/null && return 0; sleep 0.2; done; echo "port $1 never opened"; return 1; }
get() { curl -sSfL --retry 3 "$1" -o "$2"; echo "$3  $2" | sha256sum -c -; }
case "$1 $2" in
"start stalwart")
  if [ ! -x "$D/stalwart" ]; then
    R=https://github.com/stalwartlabs
    get $R/stalwart/releases/download/v1.3.2/stalwart-x86_64-unknown-linux-gnu.tar.gz $D/s.tgz 93f67daa04f446db3ed077549e116f0aa8cd25e23fc8d26616fcfcdc5c56aa45
    get $R/cli/releases/download/v2.0.2/stalwart-cli-x86_64-unknown-linux-gnu.tar.xz $D/c.txz ec7ccb20e18d3ab734bcb385b5bb42e844da86910e2ed89b1f95ca7c08181f6f
    tar -xzf $D/s.tgz -C $D; tar -xJf $D/c.txz -C $D
    find $D -type f -name stalwart-cli -exec cp {} $D/cli ';'; chmod +x $D/stalwart $D/cli
  fi
  rm -rf "$D/run"; mkdir "$D/run"
  printf '{"@type":"RocksDb","path":"%s/run/data"}' "$D" > "$D/run/config.json"
  export STALWART_HOSTNAME=localhost STALWART_PUBLIC_URL=http://127.0.0.1:8080 STALWART_RECOVERY_ADMIN=admin:admin-test-secret STALWART_RECOVERY_MODE_BIND=127.0.0.1 STALWART_RECOVERY_MODE_PORT=8081
  STALWART_RECOVERY_MODE=1 "$D/stalwart" --config "$D/run/config.json" > "$D/run/first.log" 2>&1 &
  first=$!
  port 8081
  STALWART_URL=http://127.0.0.1:8081 STALWART_USER=admin STALWART_PASSWORD=admin-test-secret "$D/cli" apply --file plan.ndjson --no-color
  kill $first; wait $first || true
  nohup "$D/stalwart" --config "$D/run/config.json" > "$D/run/server.log" 2>&1 &
  echo $! > "$D/pid"
  port 8080 ;;
"stop stalwart")
  pid=$(cat "$D/pid"); kill "$pid" || true
  while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done ;;
"start cyrus")
  docker run -d --name cyrus -p 127.0.0.1:8080:8080 -e JMAPBASEURL=http://127.0.0.1:8080 ghcr.io/cyrusimap/cyrus-docker-test-server@sha256:94f21f838afa283a50f7e5bde660a8217a6f2bee9aa69dc0c11f08a275660b62 > /dev/null
  for _ in $(seq 1 90); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' -u user2:password http://127.0.0.1:8080/jmap)" = 200 ] && exit 0
    sleep 1
  done
  docker logs cyrus | tail -40; exit 1 ;;
"stop cyrus") docker rm -f cyrus > /dev/null ;;
esac
