# 12 月 23 日 · 为什么宿主机的 80 不通，容器里的 80 却能访问？

2026 年 12 月 23 日 · 第七阶段收尾与第八阶段第 1～4 课 · 安全组、端口映射、网桥与 Docker DNS

**今天最有用的排查方法**　先说清楚「我在哪儿执行命令，访问的是谁的哪个端口」。同一条 `curl` 放在宿主机和容器里执行，出发点就变了。

| 当天做的对照 | 实测结果 | 复习入口 |
| --- | --- | --- |
| 安全组收紧 SSH 来源后，在 ECS 查监听 | 仍然能看到 22，公网复测待补 | [1. 监听与公网访问](#ssh) |
| UFW 没启用，查看转发规则 | `FORWARD` 默认丢弃，Docker 的放行规则已有命中 | [2. 读懂计数](#filter) |
| 在宿主机上请求三个地址 | 宿主机 8088 和容器 80 通，宿主机 80 不通 | [3. 三次 curl](#three-curls) |
| 查 Nginx 容器 IP、网桥和路由 | 宿主机通过 `server-net` 对应的网桥直达容器 | [4. 网络与路由](#route) |
| 让 `erge-test` 加入 `server-net` | 加入前直连失败，加入后 IP 和容器名都能访问 | [5. 容器互通](#connect) |
| 解释相同的 `127.0.0.11` 为什么不冲突 | 已理解回环地址和网络命名空间，独立 DNS 查询待复查 | [6. Docker DNS](#dns) |
| 查四个 veth 接口和三个容器的关系 | `erge-test` 同时接入两个网桥，两个网络各占一行 | [7. 网桥与 veth](#veth) · [8. 两个查询脚本](#netmap) |

> **复习环境**　Ubuntu ECS 的 Bash，镜像 `nginx:stable-alpine`。Docker 内网地址来自当天实验，重建容器后先重新查。云主机地址和资源标识已省略。接着上次学，直接看[下次从这里开始](#next)。

<a name="ssh"></a>

## 1. 安全组已经限制了 22，为什么 sshd 还在监听？

**接着昨天的问题**　平时通过 Workbench 私网连接 ECS，希望保留这条管理通道，同时收紧公网 SSH。昨天从 Windows 最后一次测公网 22 还能连，今天先看规则有没有变化。

**当天执行 · ECS**

```bash
echo "$SSH_CONNECTION"
sudo ss -lntup
docker ps --format "table {{.Names}}\t{{.Ports}}"
sudo ufw status verbose
```

**当天看到的情况**

- `SSH_CONNECTION` 依次给出客户端 IP、客户端临时端口、服务端 IP、服务端端口。当前来源落在 Workbench 私网网段 `100.104.0.0/16`，连接到 ECS 私网地址的 22。
- `ss` 仍显示 SSH 在 IPv4 和 IPv6 上监听 22，`docker-proxy` 监听 8088。宿主机没有看到 80 监听。
- 贴出的入方向列表剩四条。TCP 22 的允许来源已改为上述网段，网页仍允许公网 IPv4 访问 8088，另有 RDP 和 ICMP-IPv4。未看到本机监听 3389，清理前要先确认共享该安全组的其他实例是否需要它。
- `ufw status verbose` 返回 `Status: inactive`。

**答**　`ss` 记录本机哪些程序在等连接。安全组在流量到达 ECS 时检查来源和端口。调整允许来源后，`sshd` 仍然需要监听 22，才能接收允许的连接。即便 TCP 能连通，登录还要通过 SSH 身份认证。

**待验证 · 保留旧窗口再开新连接**　用 Workbench 选择私网 SSH，新开会话。若面板有「自动授权安全组规则」，这次核验时取消勾选，避免测试过程改动规则。检查新窗口的 `SSH_CONNECTION`。再从自己的 Windows 电脑执行下面的命令。

```powershell
$server = Read-Host '输入自己的 ECS 公网 IPv4'
Test-NetConnection -ComputerName $server -Port 22 -InformationLevel Quiet
Test-NetConnection -ComputerName $server -Port 8088 -InformationLevel Quiet
```

预期分别为 `False`、`True`。今天没有收到改后公网复测和新会话验证结果。单次 IPv4 测试只说明这个来源当时能否连接，IPv6 另查。需要回退时参照[昨天的 SSH 验收步骤](2026-12-22-ECS安全组与SSH访问控制.md#ssh-check)。

<a name="filter"></a>

## 2. UFW 没启用，为什么 iptables 里有一堆 DOCKER 规则？

**当天执行 · ECS**

```bash
sudo iptables -L -n -v
```

**答**　UFW 是管理防火墙规则的工具。Docker 为网桥通信、端口发布和隔离也会配置规则，Linux 内核通过 Netfilter 处理流量。这台机器的 UFW 显示未启用，仍然可以看到 Docker 配置的规则。

这条命令默认查看 IPv4 的 `filter` 表。先只分清三条链。

| 链 | 问自己一句 | 当天的例子 |
| --- | --- | --- |
| `INPUT` | 目的地是宿主机自己吗？ | 访问宿主机的 SSH |
| `OUTPUT` | 是宿主机上的进程发起的吗？ | 在 ECS 终端执行 `curl` |
| `FORWARD` | 要由宿主机转交给其他地址吗？ | 外部请求经目标地址转换后转给桥接容器 |

**追问 · 默认策略写着 `DROP`，为什么网页还能访问？**

默认策略在内置链走到底仍没有最终处理结果时生效。当天的 `FORWARD` 先跳进空的 `DOCKER-USER`，返回后继续进入 `DOCKER-FORWARD`。两处各有 10,245 个包，不能加成 20,490 个。

| 这次快照中匹配的放行规则 | 包数 |
| --- | ---: |
| `DOCKER-CT` 中已建立或相关连接的规则 | 4,809 |
| `DOCKER` 中发往 `172.18.0.2:80` 的 TCP 规则 | 1,434 |
| `DOCKER-FORWARD` 中来自 Nginx 所在网桥的放行规则 | 4,002 |
| **合计** | **10,245** |

三个放行计数之和与进入转发链的包数一致，默认 `DROP` 计数为 0。这是数据包数，不能换算成网页访问次数。

**追问 · Compose 写的是 `8088:80`，为什么过滤规则里只看到 80？**

典型的外部 IPv4 请求进入 Docker 网桥时，DNAT 先把目的地址和端口改成容器的 `172.18.0.2:80`。转发过滤规则看到的是转换后的目标。要找原来的 8088，可以另看 `nat` 表。

```bash
# 补查用，当天没留这两条命令的输出
iptables --version
sudo iptables -t nat -L DOCKER -n -v
```

如果版本显示 `(nf_tables)`，表示当前 `iptables` 命令使用 nft 兼容后端。仅凭前面的链名无法确认后端。当天决定先跳过更细的规则，换成下面三个可直接观察的请求。

<a name="three-curls"></a>

## 3. 宿主机的 80 不通，为什么容器的 80 可以通？

**当天的发布关系**

```text
erge-compose-test   80/tcp
erge-test           80/tcp
nginx               0.0.0.0:8088->80/tcp, [::]:8088->80/tcp
```

前两行只有容器声明的端口。最后一行的箭头说明 Docker 把宿主机 8088 映射到了 `nginx` 的 80。

**当天实验 · 三次请求都从 ECS 宿主机发出**　先查 IP。复习时若查到的地址有变化，把第二条 `curl` 里的地址换成当前值。

```bash
docker inspect -f '{{range .NetworkSettings.Networks}}{{println .IPAddress}}{{end}}' nginx

curl -I --max-time 5 http://127.0.0.1:8088/
curl -I --max-time 5 http://172.18.0.2:80/
curl -I --max-time 5 http://127.0.0.1:80/
```

**我的反馈（按原意整理）**　宿主机的 8088 能访问，容器自己的 IP 加 80 也能访问。第三个请求访问宿主机的 80，失败了。

| 请求目标 | 实测 | 原因 |
| --- | --- | --- |
| `127.0.0.1:8088` | 通 | 使用宿主机发布的端口 |
| `172.18.0.2:80` | 通 | 宿主机有一条到容器网络的直连路由 |
| `127.0.0.1:80` | 失败 | 访问的是宿主机自己的 80，当时这里没有服务监听 |

**答**　端口号要和目标地址一起读。`8088:80` 只发布了宿主机的 8088，不会顺带占用宿主机的 80。这三次请求也没有从公网进入，所以不能代替第 1 节的 Windows 测试。

<a name="route"></a>

## 4. 一台 ECS 为什么有这么多 IP？访问容器时到底走哪张网卡？

**当天执行 · ECS**

```bash
docker network ls
docker ps --format "table {{.Names}}\t{{.Networks}}"
ip -br -4 addr
docker network inspect server-net
ip route get 172.18.0.2
```

**答**　IP 地址配在网络接口上。一台主机可以有多个接口，一个接口也能有多个地址。`lo` 是回环接口，`eth0` 接入阿里云私网，另外三行是 Docker 的网桥。把 `docker network ls` 里的网络 ID 和 `ip` 输出的 `br-` 后缀对照，就能认出两个自定义网桥。

**当天实测 · 加入第二个网络之前**　表里的地址在宿主机一侧，网桥标识省略了后半段。

| Docker 网络 | 宿主机接口 | 网桥地址 | 当时接入的容器 |
| --- | --- | --- | --- |
| `bridge` | `docker0` | `172.17.0.1/16` | `erge-test` |
| `server-net` | `br-4316…` | `172.18.0.1/16` | `nginx` |
| `compose-test_default` | `br-f17f…` | `172.20.0.1/16` | `erge-compose-test` |

`docker network ls` 还有 `host` 和 `none`。这两种模式都不另外创建网桥。Nginx 实际接入的是 `server-net`，所以排查时要查实际网络名，不能只按项目目录猜。

**追问 · 谁给容器分配 IP？为什么跳过了 172.19？**

`docker network inspect server-net` 显示驱动为 `bridge`，默认 IPAM 管理 `172.18.0.0/16`，网关为 `172.18.0.1`，容器 `nginx` 为 `172.18.0.2/16`。可以把网桥理解成软件交换机，地址分配由 IPAM 管理。Docker 自动选网段时会尽量避开宿主机在用的地址范围。当天 `eth0` 的网段与 `172.19.0.0/16` 重叠，这可以解释为什么出现了 `172.20`，但凭一次快照无法确定创建时的选择过程。

**路由查询结果节选**

```text
172.18.0.2 dev br-4316… src 172.18.0.1 uid 0
```

`dev` 是选中的出口，`src` 是内核为本次访问选择的源地址。宿主机已经通过网桥接入这个子网，所以能从 `172.18.0.1` 直接访问 `172.18.0.2`。`ip route get` 只查询路由，真正验证 HTTP 响应的是上节的 `curl`。

<a name="connect"></a>

## 5. 同一台服务器上的两个容器，为什么刚开始访问不通？

**实验思路**　保持目标 `172.18.0.2:80` 不变，把发起请求的位置从宿主机换到 `erge-test`。随后只改变一个条件，让 `erge-test` 也加入 `server-net`。

```mermaid
flowchart TD
    A["erge-test"] --- B["默认 bridge"]
    A -->|"实验中新增连接"| C["server-net"]
    C --- D["nginx 172.18.0.2"]
    E["erge-compose-test"] --- F["compose-test_default"]
```

**当天操作记录**　`docker exec` 后面跟的是发起请求的容器。`connect` 会改变网络成员关系，重做前先看 `docker ps`。如果 `erge-test` 已经连着 `server-net`，可直接复测第 3 步。要从头对照，使用下面的临时容器。

```bash
# 1. 只有默认 bridge 时，直接访问另一个网络中的容器
docker exec erge-test curl -I -m 5 http://172.18.0.2:80

# 2. 保留原来的 bridge，给运行中的测试容器再接入 server-net
docker network connect server-net erge-test
docker ps --format "table {{.Names}}\t{{.Networks}}"
docker exec erge-test ip addr

# 3. 先用原来的 IP，再改用容器名
docker exec erge-test curl -I -m 5 http://172.18.0.2:80
docker exec erge-test curl -I -m 5 http://nginx:80
```

**我的反馈**　「实验执行清单执行结果与你预测一样，继续下一个章节的学习」

| 从 `erge-test` 发起 | 当天结果 | 说明 |
| --- | --- | --- |
| 加入前，用容器 IP 访问 | 失败 | 两个容器分属不同网桥，默认隔离直接访问 |
| 加入后，用同一 IP 访问 | 成功 | 运行中的容器可以同时加入多个网络 |
| 加入后，用 `nginx:80` 访问 | 成功 | 自定义网络还提供名称解析 |

**答**　同在一台 ECS 上，只说明两个容器共享宿主机。两个容器接到同一个自定义网桥后，可以通过容器端口直接通信。这里一直用 80，宿主机发布的 8088 没参与这条路径。跨网桥直连容器 IP 失败，也不能推断访问宿主机发布的端口一定会失败。

**恢复原状**　当天后续查询时 `erge-test` 仍在两个网络中。先检查网络列表。只有确认该连接专为实验添加，且不再使用时，才执行下面这条命令。如果还要用 `erge-test` 做第 6 节的 DNS 对照，等做完再断开。

```bash
docker network disconnect server-net erge-test
```

<details>
<summary>隔一段时间想重做对照，又不想改变已有容器的网络，展开这里</summary>

复现用独立临时容器。前提是 `nginx` 正在运行、只接入 `server-net`，且本地已有当天的镜像。逐条执行，先核对查到的目标 IP，若结果为空或临时容器没创建成功，停下来检查环境。第一个请求可能超时，再看接入后的结果。

```bash
target_ip=$(docker inspect -f '{{(index .NetworkSettings.Networks "server-net").IPAddress}}' nginx)
printf 'nginx 当前地址 %s\n' "$target_ip"

lab_id=$(docker run -d --rm --pull=never --network bridge \
  --entrypoint sleep nginx:stable-alpine 600)
docker exec "$lab_id" curl -I -m 5 "http://$target_ip:80/"
docker network connect server-net "$lab_id"
docker exec "$lab_id" curl -I -m 5 "http://$target_ip:80/"
docker exec "$lab_id" curl -I -m 5 http://nginx:80/
docker stop "$lab_id"
```

`--rm` 会在临时容器退出时移除它。这里没有发布新端口。若遇到 `curl` 找不到的错误，先检查镜像内的工具，不能据此判断网络不通。

</details>

<a name="dns"></a>

## 6. 为什么容器里可以有相同的 127.0.0.11？

**我当时的理解（按原意整理）**　每个容器有自己的一套网络配置，`127.0.0.11` 在各自容器内部使用，所以不会冲突。

**补上一个前提**　这个理解适用于今天使用独立网络命名空间的桥接容器。加入同一个网桥后，两个容器可以互通，各自的回环接口、路由表和端口空间仍然独立。`127.0.0.0/8` 是回环地址范围，访问 `127.0.0.11` 时，查询在发起方自己的网络命名空间内交给 Docker 的 DNS 入口，这个查询的目的地址只在本地回环接口上使用。Host 模式共享宿主机网络命名空间，不能套用这个前提。

**追问 · 没买过 nginx 这个域名，为什么它也能访问？**

可以把自定义网络的 DNS 想成内部通讯录。`erge-test` 查询 `nginx`，Docker 根据双方共享的网络回答地址，随后 `curl` 直接连接目标容器的 80。只有默认 `bridge` 时，通常没有这套按容器名自动发现的能力。

**同样在 `erge-test` 中，下面三个地址分别找谁？**

| 地址 | 在本次实验中的含义 |
| --- | --- |
| `127.0.0.1:80` | `erge-test` 自己的 80。它也跑 Nginx，看到网页不一定找对了目标 |
| `127.0.0.11:53` | 接入自定义网络后，Docker 提供的 DNS 查询入口 |
| `nginx:80` | 先解析名字，再连接 `server-net` 上名为 `nginx` 的容器 |

**补充复查 · 尚未记录单独查询的输出**　当天已确认按名字能访问。下面进一步把「查询名字」和「建立连接」分开看。先确认 `erge-test` 仍接入 `server-net`。

```bash
docker ps --format "table {{.Names}}\t{{.Networks}}"
docker exec erge-test cat /etc/resolv.conf
docker exec erge-test nslookup -type=A nginx 127.0.0.11
docker exec erge-test curl --noproxy '*' -vI -m 5 http://nginx:80/
docker exec erge-compose-test cat /etc/resolv.conf
docker exec erge-compose-test nslookup -type=A nginx
```

**怎么读结果**　先找 `nameserver`，再核对查询返回的地址与 `curl` 实际连接的 IP。`erge-compose-test` 留在自己的网络里，即便也使用 `127.0.0.11`，默认也查不到 `server-net` 里这个容器的内部记录。若镜像缺少 `nslookup`，可先看 `curl -vI` 的解析与连接信息。

**用在 .NET 项目里**　假设 WebAPI 与 Compose 服务 `mysql` 同网，MySQL 监听 3306，连接配置可以用 `Server=mysql;Port=3306;`。容器重建后 IP 可能变，服务名可以保持稳定。已有连接断开时，应用仍需处理重连。

<a name="veth"></a>

## 7. 三个容器为什么能看到四个 veth？

**我的问题**　「这些应该都是宿主服务器这里的一头是吧，这里不包含容器里面的那一头吧？」

**答**　对。在宿主机上执行 `ip addr`，能看到宿主机网络命名空间里的四个 veth 端点。对端分别放在容器的网络命名空间里。`erge-test` 多加入了一个网络，就多出一对接口。

**当天复查**　前面实验里的 `172.18.0.3` 现在有了实际依据。`docker inspect` 显示 `erge-test` 同时接入 `bridge` 和 `server-net`。下表把容器地址与宿主机的 `master` 记录对照起来。

| 容器 | 网络 | 容器 IPv4 | 该网络的网关 | 宿主机网桥 |
| --- | --- | --- | --- | --- |
| `erge-compose-test` | `compose-test_default` | `172.20.0.2` | `172.20.0.1` | `br-f17f…` |
| `erge-test` | `bridge` | `172.17.0.2` | `172.17.0.1` | `docker0` |
| `erge-test` | `server-net` | `172.18.0.3` | `172.18.0.1` | `br-4316…` |
| `nginx` | `server-net` | `172.18.0.2` | `172.18.0.1` | `br-4316…` |

### 7.1 `scope global` 能说明这个接口和 `docker0` 平级吗？

`docker0` 和两个 `br-…` 都是宿主机上的网桥。确认设备类型看第一条命令，第二条看地址，第三条看各端口接入了哪个网桥。

```bash
ip -br link show type bridge
ip -br -4 addr
ip -o link show type veth
```

`inet 172.18.0.1/16 … scope global br-4316…` 中的 `scope` 描述这个 IP 地址的作用域，末尾是地址标签，这里与网桥接口同名。`global` 表示作用域没有限制在本机或本链路上，私网地址也能显示为 `global`。`scope host` 仅限本机，`scope link` 仅限本链路。

### 7.2 veth 没有 IPv4，就和其他容器共用 master 的 IP 吗？

**我问**　「那就是说，master 这个就是一个网关而已？」

**答**　这里的 `master br-4316…` 表示这个 veth 是该网桥的一个端口。网桥按 MAC 地址转发以太网帧，端口可以不配 IPv4。当天的 `vethe02780e` 有 `inet6 fe80::… scope link`，没有 `inet` 行，所以它还有 IPv6 链路本地地址。

`172.18.0.1` 配在宿主机的网桥上，Docker 把它列为该网络的网关。`nginx` 用 `.2`，`erge-test` 在这个网络里用 `.3`。两者共享网桥，各有自己的地址。容器连着两个网络时，查目标路由才能知道流量实际走哪张网卡。

```bash
pid=$(docker inspect -f '{{.State.Pid}}' erge-test)
sudo nsenter -t "$pid" -n ip route
sudo nsenter -t "$pid" -n ip route get 172.18.0.2
```

### 7.3 为什么有三个 `@if2`？怎么找到另一头？

**读一行就够了**　宿主机上的 `37: vethe02780e@if4` 表示本端编号为 37，对端在它自己的网络命名空间里编号为 4。`link-netnsid 1` 是宿主机给对端网络命名空间的本地编号。不同命名空间都可以有编号 2 的接口。

| 宿主机端 | `master` | `link-netnsid` | 对端接口编号 |
| --- | --- | ---: | ---: |
| `9: veth54bcebc@if2` | `br-4316…` | 0 | 2 |
| `14: veth8e0f102@if2` | `docker0` | 1 | 2 |
| `26: vetha834ffd@if2` | `br-f17f…` | 2 | 2 |
| `37: vethe02780e@if4` | `br-4316…` | 1 | 4 |

14 和 37 的对端都在同一个命名空间里，宿主机侧却接到了不同网桥。这与 `erge-test` 同时加入两个网络吻合。核对时，在目标容器的网络命名空间里看接口编号是否反过来。

```bash
pid=$(docker inspect -f '{{.State.Pid}}' erge-test)
sudo nsenter -t "$pid" -n ip -o link show
```

当天的配对示例是 `37: vethe02780e@if4` 对应 `4: eth1@if37`。接口名、编号和容器 IP 都可能在重建后改变。

<a name="netmap"></a>

## 8. 能不能输入一行 veth 就查到容器，或者一次列出全部？

两个查询脚本都在仓库的 [scripts 目录](../../scripts)。在本机 Docker 所在的 Linux 宿主机上，从仓库根目录运行。已经是 root 时可省略 `sudo`。脚本只读网络状态，使用宿主机的 `ip`、`nsenter` 和 Docker CLI，容器里无需安装工具。

**查一条 · [vethwho.sh](../../scripts/vethwho.sh)**　先拿到当前接口行。下面的 37 是当天的例子，重做时替换为实际编号和名字。不带参数时可以交互粘贴。

```bash
ip -o link show type veth
sudo bash scripts/vethwho.sh '37: vethe02780e@if4'
```

```text
容器 erge-test  |  宿主机 37: vethe02780e@if4  |  容器内 4: eth1@if37
```

**查全部 · [docker-netmap.sh](../../scripts/docker-netmap.sh)**　再用到 Python 3 标准库和 `column`。一行对应一个容器的一个网络连接，`erge-test` 会占两行。

```bash
sudo bash scripts/docker-netmap.sh
```

输出九列，依次是容器名称、网络名称、网络 ID、Driver、网桥接口、容器 IP、网关 IP、宿主机接口、容器内接口。先用每个网络端点的 MAC 地址找到容器网卡，再核对两端的接口编号，最后从宿主机接口的 `master` 读取网桥名。遇到 `-` 时先看网络模式和权限。Host、None 模式通常没有这组网桥端口，`nsenter` 失败也会缺少配对信息。

**为什么之前的输出里出现了 `172.17.0.1server-net`？**　原来的模板把同一个容器的多个网络连续打印在一行。把换行放进 `range` 里面，每遍历完一个网络就换行，后面的 `column` 才能按行对齐。

<details>
<summary>展开查看早先的七列查询命令（不进入容器网络命名空间）</summary>

这一版用 Docker 的网桥配置或常规命名规则推算接口名。要核对实际接入的网桥和两端接口，使用上面的九列脚本。

```bash
{
  docker network ls -q | xargs -r docker network inspect -f \
    'NET|{{.Name}}|{{.Driver}}|{{with .Options}}{{with index . "com.docker.network.bridge.name"}}{{.}}{{end}}{{end}}'

  docker ps -q | xargs -r docker inspect --type container -f \
    '{{range $n, $v := .NetworkSettings.Networks}}{{printf "%s|%s|%.12s|%s|%s\n" $.Name $n $v.NetworkID $v.IPAddress $v.Gateway}}{{end}}'
} | awk -F'|' '
BEGIN {
    OFS="|"
    print "容器名称","网络名称","网络ID","Driver","网桥接口","容器IP","网关IP"
}
$1=="NET" {driver[$2]=$3; bridge[$2]=$4; next}
NF==5 {
    sub(/^\//, "", $1)
    br=bridge[$2]
    if (driver[$2]=="bridge" && br=="")
        br=($2=="bridge" ? "docker0" : "br-" $3)
    print $1,$2,$3,driver[$2],(br ? br : "-"),($4 ? $4 : "-"),($5 ? $5 : "-")
}' | column -t -s '|'
```

</details>

**资料**　[Linux veth 配对](https://man7.org/linux/man-pages/man4/veth.4.html) · [地址作用域](https://man7.org/linux/man-pages/man8/ip-address.8.html) · [nsenter](https://man7.org/linux/man-pages/man1/nsenter.1.html)

<a name="next"></a>

## 9. 课程还有多少？下次从哪里继续？

> **后续实测**　[24 日完成了三种网络模式的对照](2026-12-24-Docker网络模式、DNAT与TCP抓包.md#modes)，并[抓到了 8088 转到容器 80 的数据包](2026-12-24-Docker网络模式、DNAT与TCP抓包.md#capture)。[SSH 复测结果](2026-12-24-Docker网络模式、DNAT与TCP抓包.md#ssh)单独记录。下方保留 23 日的计划。

**我问**　「咱们的学习课程还有多少，我看下，我把握下时间」

**当天估算**　计划共 14 个阶段。第八阶段已讲到第 4 课，后面还有域名与 HTTPS、.NET 部署、数据库与备份、CI/CD、可观测性、故障排查六个阶段。按每次 45～60 分钟，当时估算含收尾约 14～20 次，每周 5 次约 3～4 周，按实操进度调整。

- [x] 复现宿主机访问 8088、直连容器 80、访问宿主机 80 的差异。
- [x] 验证 `erge-test` 加入 `server-net` 前后的变化，以及按容器名访问。
- [ ] 补查 [SSH 新会话和 Windows 公网连通性](#ssh)，不要用旧会话替代。
- [ ] 对照[两个容器的 DNS 查询](#dns)，确认临时网络连接是否还需要保留。
- [ ] **第八阶段第 5 课**　实测 Bridge、Host、None 三种模式，再做第 6 课网络总结。

> **下次开场**　继续手搓服务，从第八阶段第五课开始。拿同一个 Nginx 镜像做对照，看看三种网络模式下 `127.0.0.1` 分别指向谁，先预测再实测。

**查阅**　[Workbench 私网连接](https://help.aliyun.com/zh/ecs/user-guide/workbench-overview/) · [Docker 与 iptables](https://docs.docker.com/engine/network/firewall-iptables/) · [网桥与网络隔离](https://docs.docker.com/engine/network/drivers/bridge/) · [Docker DNS](https://docs.docker.com/engine/network/#dns-services) · [Compose 服务名与重连](https://docs.docker.com/compose/how-tos/networking/) · [Linux 网络命名空间](https://man7.org/linux/man-pages/man7/network_namespaces.7.html)

---

[← 12 月 22 日](2026-12-22-ECS安全组与SSH访问控制.md) · [笔记目录](../../README.md) · [12 月 24 日 →](2026-12-24-Docker网络模式、DNAT与TCP抓包.md)
