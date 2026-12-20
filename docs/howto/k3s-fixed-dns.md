# Fixed DNS servers for k3s

## Why

CoreDNS copies the node's `/etc/resolv.conf` when its pod is created. On debian, Tailscale
rewrites that file. On 2026-12-18 debian rebooted and CoreDNS was created 46 seconds before
the file had any DNS servers in it. CoreDNS then failed with `no nameservers found` until
2026-12-20, because restarting a container does not refresh the copy. Cluster DNS was down,
so the aitrade supervisor was down too.

## What the script changes

`scripts/setup-k3s-dns.sh`, run on debian:

| Change | Purpose |
|---|---|
| `/etc/rancher/k3s/resolv.conf` with 1.1.1.1 and 8.8.8.8 | A list that nothing rewrites |
| `resolv-conf` in `/etc/rancher/k3s/config.yaml` | Makes k3s use that list for pods |
| `coredns-custom` ConfigMap, as a k3s manifest | Sends `ts.net` names to Tailscale DNS |
| `nodeSelector` on the CoreDNS Deployment | Keeps DNS on debian, since pop-os is not always on |

Debian's own DNS is not changed. Public lookups from pods go straight to Cloudflare and Google
instead of through Tailscale.

## Run it

Run it while the US market is closed. DNS drops for up to a minute.

```bash
scp scripts/setup-k3s-dns.sh homelab-debian-remote:
ssh -t homelab-debian-remote 'sudo ./setup-k3s-dns.sh'
```

Re-run it after a k3s upgrade, which may reset the `nodeSelector`.

## Undo

```bash
sudo cp -p /etc/rancher/k3s/config.yaml.bak-dns /etc/rancher/k3s/config.yaml
sudo rm /var/lib/rancher/k3s/server/manifests/coredns-tailscale.yaml
sudo systemctl restart k3s
sudo k3s kubectl -n kube-system delete configmap coredns-custom
sudo k3s kubectl -n kube-system rollout restart deployment/coredns
```
