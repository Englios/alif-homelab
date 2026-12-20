#!/bin/bash
# Give cluster DNS a fixed upstream list, so CoreDNS survives a reboot of debian.
# Run on the control-plane node (debian). Safe to re-run, e.g. after a k3s upgrade.
# Why and how to undo: docs/howto/k3s-fixed-dns.md

set -euo pipefail

K3S_ETC="${K3S_ETC:-/etc/rancher/k3s}"
MANIFESTS="${MANIFESTS:-/var/lib/rancher/k3s/server/manifests}"
CONFIG="$K3S_ETC/config.yaml"
RESOLV="$K3S_ETC/resolv.conf"
BACKUP="$CONFIG.bak-dns"

write_files() {
    if grep -qE '^resolv-conf:' "$CONFIG" && ! grep -qF "resolv-conf: \"$RESOLV\"" "$CONFIG"; then
        echo "error: $CONFIG already sets a different resolv-conf; not changing it" >&2
        return 1
    fi

    cat > "$RESOLV" <<'CONF'
# Used by k3s for pods. Fixed on purpose: Tailscale rewrites /etc/resolv.conf.
nameserver 1.1.1.1
nameserver 8.8.8.8
search munchkin-komodo.ts.net
CONF
    chmod 644 "$RESOLV"

    if ! grep -qE '^resolv-conf:' "$CONFIG"; then
        cp -p "$CONFIG" "$BACKUP"
        # Guard against a config file without a trailing newline.
        [ -z "$(tail -c1 "$CONFIG")" ] || echo >> "$CONFIG"
        echo "resolv-conf: \"$RESOLV\"" >> "$CONFIG"
    fi

    # k3s applies this by itself. It keeps Tailscale names working inside pods.
    cat > "$MANIFESTS/coredns-tailscale.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  tailscale.server: |
    ts.net:53 {
        errors
        cache 30
        forward . 100.100.100.100
    }
YAML
}

if [ "${1:-}" = "--files-only" ]; then
    write_files
    exit 0
fi

if [ "$EUID" -ne 0 ]; then
    echo "This script needs to run with sudo: sudo $0" >&2
    exit 1
fi
if [ "$(hostname)" != "debian" ]; then
    echo "error: run this on debian, not $(hostname)" >&2
    exit 1
fi

kc() { k3s kubectl "$@"; }

echo "=== Step 1: Write the DNS settings ==="
write_files

echo "=== Step 2: Restart k3s (running containers keep running) ==="
if ! systemctl restart k3s; then
    echo "error: k3s did not restart. Undo with:" >&2
    echo "  sudo cp -p $BACKUP $CONFIG && sudo systemctl restart k3s" >&2
    exit 1
fi
timeout 180 bash -c 'until k3s kubectl -n kube-system get configmap coredns-custom >/dev/null 2>&1; do sleep 2; done'

echo "=== Step 3: Pin CoreDNS to debian and recreate it (DNS drops for up to a minute) ==="
kc -n kube-system patch deployment coredns --type=strategic \
    -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/hostname":"debian"}}}}}'
kc -n kube-system rollout restart deployment/coredns
kc -n kube-system rollout status deployment/coredns --timeout=180s

echo "=== Step 4: Check lookups from inside the cluster ==="
for name in aitrade-postgres.aitrade-prod.svc.cluster.local api.telegram.org debian.munchkin-komodo.ts.net; do
    ok=""
    for _ in 1 2 3 4 5 6; do
        if kc -n aitrade-prod exec aitrade-postgres-0 -- getent hosts "$name" >/dev/null 2>&1; then
            ok=1
            break
        fi
        sleep 5
    done
    if [ -z "$ok" ]; then
        echo "error: $name does not resolve inside the cluster" >&2
        exit 1
    fi
    echo "$name ok"
done
echo "Done. Now check that the aitrade supervisor is ready."
