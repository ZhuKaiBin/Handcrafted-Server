#!/usr/bin/env bash
# Docker 容器网络与 veth 对照表。使用本机 Docker 和宿主机的 ip、nsenter。
# 在 Ubuntu 宿主机执行 sudo bash docker-netmap.sh，无需在容器内安装命令。
set -o pipefail
docker_netmap() {
  python3 - <<'PY' | column -t -s '|'
import json, subprocess as sp

def run(*args):
    return sp.check_output(args, text=True)

def label(dev):
    return f"{dev['ifindex']}: {dev['ifname']}@if{dev['link_index']}"

print("容器名称|网络名称|网络ID|Driver|网桥接口|容器IP|网关IP|宿主机接口|容器内接口")
ids = run("docker", "ps", "-q").split()
if not ids:
    raise SystemExit
drivers = dict(row.split() for row in run(
    "docker", "network", "ls", "--no-trunc", "--format", "{{.ID}} {{.Driver}}"
).splitlines())
host = {d["ifindex"]: d for d in json.loads(run("ip", "-j", "link", "show", "type", "veth"))}

for c in json.loads(run("docker", "inspect", "--type", "container", *ids)):
    name, pid = c["Name"].lstrip("/"), c["State"]["Pid"]
    if pid <= 0:
        continue
    try:
        links = json.loads(run("nsenter", "-t", str(pid), "-n", "ip", "-j", "link", "show"))
    except sp.CalledProcessError:
        links = []
    for net, ep in c["NetworkSettings"]["Networks"].items():
        nid = ep.get("NetworkID") or ""
        driver = drivers.get(nid, "-")
        bridge = outside = inside = "-"
        mac = (ep.get("MacAddress") or "").lower()
        for dev in links:
            if not mac or dev.get("address", "").lower() != mac:
                continue
            peer = host.get(dev.get("link_index"))
            if peer and peer.get("link_index") == dev["ifindex"]:
                bridge = peer.get("master", "-")
                outside, inside = label(peer), label(dev)
                break
        print(name, net, nid[:12] or "-", driver, bridge, ep.get("IPAddress") or "-",
              ep.get("Gateway") or "-", outside, inside, sep="|")
PY
}
docker_netmap
