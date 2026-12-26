# 12 月 24 日 · 从宿主机的 8088 到 Nginx 的 80，数据包走了哪条路？

2026 年 12 月 24 日 · 第八阶段第 5～6 课 · Docker 网络模式、端口映射与 TCP 连接

**今天想弄明白的事**　我能用公网 IP 加 8088 打开首页，可 Nginx 监听的是 80。怎么证明访问的就是这个容器？把抓包里同一条连接的第一个 SYN 找出来，在宿主机 `eth0` 上看见目标端口 8088，到了网桥上就变成了 `172.18.0.2:80`。两处的客户端端口和 TCP 序列号都对得上。

| 回头想查什么 | 直接看哪里 |
| --- | --- |
| 为什么同一条 `curl` 只有 Host 能连上？ | [三种模式的实测](#modes) · [编号重复的复验](#namespaces) |
| `server-net`、`docker0` 和 `veth` 到底是什么？ | [把网络、网桥和接口分开](#interfaces) |
| 一台机器上有三个网桥，为什么走这个？ | [DNAT 规则与路由表](#dnat) |
| 抓了 31 条，客户端究竟发了几次请求？ | [多接口抓包](#capture) · [三次握手与 HTTP 304](#tcp) |
| 客户端收完响应，还想再发请求怎么办？ | [谁先发 FIN](#fin) |
| 公网端口复测通过了吗？免密登录能说明什么？ | [SSH 验收记录](#ssh) · [下一课](#next) |

> **复习时先看结论**　命令留着排查问题时查。以下 `bash` 在 Ubuntu ECS 宿主机执行，当天使用 root。`powershell` 在自己的 Windows 电脑执行。容器地址和接口名来自当天快照，重建后要重新查。公网地址、ECS 私网地址、实例 ID 和登录信息已省略。

<a name="modes"></a>

## 1. 在三个容器里访问同一个 127.0.0.1，分别找谁？

**实验条件**　原有的 `nginx` 容器继续提供首页，端口发布为 `8088:80`。用本地的 `nginx:stable-alpine` 镜像临时启动三个客户端，只切换网络模式。用 `--entrypoint` 指定要执行的程序，临时容器里没有另起 Nginx，也没有发布新端口。

**当天执行 · 先看宿主机和容器各自的网络**

```bash
readlink /proc/self/ns/net
ls /sys/class/net

for mode in bridge host none
do
    echo "===== $mode ====="
    docker run --rm --pull=never --network "$mode" \
        --entrypoint sh nginx:stable-alpine -c '
            readlink /proc/self/ns/net
            ls /sys/class/net
            ip route
        '
done
```

**再从三个位置请求同一个地址**

```bash
for mode in bridge host none
do
    echo "===== $mode ====="
    docker run --rm --pull=never --network "$mode" \
        --entrypoint curl nginx:stable-alpine \
        --noproxy '*' -I -m 5 http://127.0.0.1:8088/
done
```

| 临时容器的模式 | 看到的接口和路由 | 访问 `127.0.0.1:8088` 的实测结果 |
| --- | --- | --- |
| `bridge` | `lo`、`eth0`，地址 `172.17.0.3`，默认网关 `172.17.0.1` | `curl: (7)`，自己的 8088 没有服务 |
| `host` | 和宿主机一样的 9 个接口，能看到三个网桥及对应路由 | `HTTP/1.1 200 OK`，响应头中 `Content-Length: 993` |
| `none` | 只有 `lo`，`ip route` 没有显示主路由表条目 | `curl: (7)`，自己的 8088 没有服务 |

**我学到的判断方法**　写 `127.0.0.1` 时先问一句，发请求的进程在哪个网络命名空间里？Host 和宿主机共用回环接口与端口空间，所以能访问宿主机发布的 8088。Bridge 和 None 都有自己的回环接口。即使 None 没有外部网卡，同一空间里的进程依然能通过回环通信。

**如何判断有没有找对服务**　Bridge 这次连不上自己的 8088，不能据此推断它访问不了别的地址。昨天的 `erge-test` 自己就运行着 Nginx，访问它的 `127.0.0.1:80` 甚至可能拿到网页，目标却和 `nginx:80` 不同。见[昨天的三次 curl](2026-12-23-Docker网桥、veth与容器DNS.md#three-curls)。

<a name="namespaces"></a>

## 2. Bridge 和 None 的编号怎么会一样？Host 还算容器吗？

**第一次看到的现象**　宿主机与 Host 都是 `net:[4026531840]`，Bridge 与 None 居然也都显示 `net:[4026532434]`。后两者一个有 eth0，一个只有 lo。

**重新检查实验设计**　上一组命令在前台逐个运行。上一个容器已退出，`--rm` 会清理它，之后才启动下一个。命名空间在引用释放后可以被回收，inode 编号也可以复用。跨时刻读到同一个数字，无法证明两个进程共享网络。

**复验 · 让三个容器同时存活**　用 `-d` 让终端可以继续启动下一个容器，`sleep 120` 让每个容器保留两分钟。脚本只读进程对应的命名空间，临时容器到时退出并自动清理。

```bash
(
    set -e
    printf "%-12s %-22s %-22s %-22s\n" MODE NETWORK MOUNT PID
    printf "%-12s %-22s %-22s %-22s\n" ECS \
        "$(readlink /proc/self/ns/net)" \
        "$(readlink /proc/self/ns/mnt)" \
        "$(readlink /proc/self/ns/pid)"

    for mode in bridge host none
    do
        cid=$(docker run -d --rm --pull=never --network "$mode" \
            --entrypoint sleep nginx:stable-alpine 120)
        pid=$(docker inspect -f '{{.State.Pid}}' "$cid")
        printf "%-12s %-22s %-22s %-22s\n" "$mode" \
            "$(readlink /proc/$pid/ns/net)" \
            "$(readlink /proc/$pid/ns/mnt)" \
            "$(readlink /proc/$pid/ns/pid)"
    done
)
```

**当天实测**　下表只保留方括号内的编号。最后一列是 PID 命名空间编号，脚本中的 `$pid` 才是宿主机看到的容器主进程号。

| 观察对象 | Network | Mount | PID |
| --- | ---: | ---: | ---: |
| ECS | **4026531840** | 4026531841 | 4026531836 |
| Bridge | 4026532434 | 4026532429 | 4026532432 |
| Host | **4026531840** | 4026532492 | 4026532495 |
| None | 4026532502 | 4026532497 | 4026532500 |

这次 Bridge 和 None 的网络编号不同，符合第一次编号被复用的解释。Host 仍然是容器。在本次比较的三列中，只有 Network 和 ECS 相同，挂载视图和进程编号空间各自独立。换句话说，能访问宿主机的回环端口，并不意味着能从容器里看到宿主机的所有文件和进程。

<a name="interfaces"></a>

## 3. 我创建的 server-net 是什么？ip addr 列出来的又是什么？

**我问**　「网络命名空间说的是 Docker 中的 network，还是 `ip addr` 中列出来的网卡？」

**答**　网络命名空间决定进程能看到哪些网络接口、路由表和端口。`ip addr` 列出当前网络命名空间里的网络接口及其地址。Docker Network 定义容器接入的网络。两个容器接入同一个 `server-net`，依然各有自己的 `127.0.0.1`。

| 当时看到的名字 | 专业名称 | 在这台 ECS 上的作用 |
| --- | --- | --- |
| `server-net` | 用户自定义桥接网络 | Docker 管理的网络，驱动为 `bridge`，子网是 `172.18.0.0/16` |
| `br-431621dd99f5` | Linux 网桥 | 宿主机上对应 `server-net` 的软件交换机，配有网关地址 `172.18.0.1` |
| `docker0` | Linux 网桥 | 默认 `bridge` 网络使用的网桥，地址为 `172.17.0.1` |
| `br-f17f3373247f` | Linux 网桥 | 对应 `compose-test_default`，地址为 `172.20.0.1` |
| `lo` | 回环接口 | 当前网络命名空间内的本地通信 |
| `eth0` | 以太网接口名 | 宿主机上接入云私网，桥接容器里通常是 veth 对端。名字相同也可以是不同接口 |
| `veth54bcebc@if2` | 虚拟以太网对的一端 | 宿主机这一端接在 `server-net` 的网桥上，另一端位于 `nginx` 内 |

**怎么查另一头**　昨天的 `erge-test` 加入了两个网络。宿主机 `14: veth8e0f102` 接 `docker0`，`37: vethe02780e@if4` 接自定义网桥，对应容器里的 `4: eth1@if37`。查今天的实际配对，可以在仓库根目录运行 [docker-netmap.sh](../../scripts/docker-netmap.sh)，也可以用 [vethwho.sh](../../scripts/vethwho.sh) 反查一条 veth。详见[昨天的配对方法](2026-12-23-Docker网桥、veth与容器DNS.md#netmap)。

<a name="dnat"></a>

## 4. 公网请求进来后，Linux 怎么知道该走哪个网桥？

**我原来的理解**　「先看有没有创建自定义 network，没有就走 docker0，有就走自定义网桥，再找到虚拟网卡的另一头。」

**修正后**　三个网桥可以同时存在。对这条公网 IPv4 连接，先看发布规则把目的地址改成了什么，再用这个地址查路由。路由决定出口，网桥根据目标 MAC 地址转发，veth 把帧送到对端。进入容器时目标已经是 `172.18.0.2:80`，无需再做一次端口映射。

**当天执行 · 先确认容器、网络和规则**

```bash
docker ps --format "table {{.Names}}\t{{.Networks}}\t{{.Ports}}"
docker inspect -f '{{range $n,$v := .NetworkSettings.Networks}}{{println $n $v.IPAddress $v.Gateway}}{{end}}' nginx
ip -o link show type veth
iptables --version
iptables -t nat -L DOCKER -n -v --line-numbers
iptables -t nat -S DOCKER
```

**当天实测**　`erge-compose-test` 接 `compose-test_default`，`erge-test` 接 `bridge` 和 `server-net`。两者都只显示 `80/tcp`。只有 `nginx` 出现 `0.0.0.0:8088->80/tcp` 和 `[::]:8088->80/tcp`。以下分析和抓包限定为 IPv4。

```text
server-net 172.18.0.2 172.18.0.1
iptables v1.8.10 (nf_tables)
-A DOCKER ! -i br-431621dd99f5 -p tcp -m tcp --dport 8088 -j DNAT --to-destination 172.18.0.2:80
```

| 读规则时先看这里 | 对这次访问的意义 |
| --- | --- |
| `(nf_tables)` | 当前 `iptables` 命令通过 nf_tables 内核接口工作 |
| `! -i br-431621dd99f5` | 排除从这座网桥进入的包。公网请求从宿主机 `eth0` 进入，符合该入口条件 |
| `-p tcp -m tcp --dport 8088` | 对已进入这条链的包检查 TCP 目标端口，列表里的协议号 `6` 就是 TCP |
| `-j DNAT --to-destination 172.18.0.2:80` | 把目的 IP 和端口改为 Nginx 的容器地址和监听端口 |
| `1898 pkts / 102K bytes` | 查询当时的规则计数。NAT 表主要在建立新连接时匹配，不能拿它统计首页浏览量 |

**路由表给出的答案**　Host 模式下看见 `172.17.0.0/16` 走 `docker0`，`172.18.0.0/16` 走 `br-431621dd99f5`，`172.20.0.0/16` 走 `br-f17f3373247f`。转换后的 `172.18.0.2` 匹配第二条。复习时可用昨天的 `ip route get 172.18.0.2` 核对出口，地址变化时改用当前值。

```mermaid
flowchart TD
    A["客户端请求公网 IPv4 的 8088 端口"] --> B["阿里云公网映射与安全组检查"]
    B --> C["宿主机 eth0 收到目标端口 8088 的包"]
    C --> D["DNAT 改为 172.18.0.2:80"]
    D --> E{"查路由并检查转发规则"}
    E -->|"本次命中 172.18.0.0/16 并获放行"| F["网桥 br-431621dd99f5"]
    E -.->|"其他目标网段"| G["其他出口，如 docker0"]
    F --> H["宿主机 veth54bcebc"]
    H --> I["容器 eth0 与 Nginx 的 80 端口"]
```

**回程也能核对**　容器回包的源是 `172.18.0.2:80`。宿主机按连接跟踪记录反向转换，在 `eth0` 上看到的源已经恢复为 ECS 私网地址和 8088。阿里云侧再处理公网映射。下面的宿主机抓包直接覆盖的是 `eth0` 到 veth 这一段，云平台内部的处理无法从这里逐跳看到。

<a name="capture"></a>

## 5. 抓到 31 条记录，实际有几条连接？

**当天执行 · ECS**　已安装 `tcpdump 4.99.4`、`libpcap 1.10.4`。下面是当时用的过滤条件，仅在自己的实验机上复现。先确认容器 IP 仍然一致，再从外部访问一次首页。看到响应后可以按 `Ctrl+C` 停止。

```bash
command -v tcpdump
tcpdump --version
timeout 60 tcpdump -i any -nn -l -S \
    'ip and tcp and (port 8088 or (host 172.18.0.2 and port 80))'
```

`-i any` 同时看宿主机各接口，`-nn` 保留数字地址和端口，`-l` 逐行输出，`-S` 显示绝对序列号。看抓包时，先按客户端端口拆开连接，再对照时间、方向、标志位和序列号。直接数行容易多算。

**先找转换前后的一对记录**　为了方便对照，用 `client` 和 `ecs` 分别替代外部地址和 ECS 的私网地址。tcpdump 里 IP 后面最后一个点隔开的是端口。

```text
10:18:42.084149 eth0            In  IP client.2242 > ecs.8088:      Flags [S], seq 3712790598
10:18:42.084194 br-431621dd99f5 Out IP client.2242 > 172.18.0.2.80: Flags [S], seq 3712790598
```

**第一条 SYN 的四处记录**　以下按当天输出压缩整理，时间为 `10:18:42` 之后的小数秒。四行的客户端端口都是 `2242`，标志都是 `[S]`，`seq` 都是 `3712790598`。

| 时间 | 宿主机观察点 | 目标 | 看到了什么 |
| --- | --- | --- | --- |
| `.084149` | `eth0 In` | ECS 私网 IP 的 8088 | 转换前 |
| `.084194` | `br-431621dd99f5 Out` | `172.18.0.2:80` | 进入网桥时已完成转换 |
| `.084200` | `vethe02780e Out` | `172.18.0.2:80` | 同一网桥上，通往 `erge-test` 的端口也出现一份 |
| `.084203` | `veth54bcebc Out` | `172.18.0.2:80` | 通往 `nginx` 的端口 |

**为什么 `erge-test` 那一端也出现了 SYN？**　网桥有一张 MAC 地址转发表（FDB）。当目标 MAC 没有对应表项时，网桥可能向多个允许转发的端口复制单播帧，叫未知单播泛洪。只有首个 SYN 多出一份，后续发往 Nginx 的包都沿 `veth54bcebc` 转发，符合这种现象。当时没保存 FDB 快照，具体原因仍是推测。看到帧也不能说明 `erge-test` 的应用处理了请求。

**一个容易看混的字母**　`veth54bcebc P IP ...` 里的 `P` 属于 Linux 抓包接口的包类型，表示目的地为其他主机。`Flags [P.]` 里的 `P` 才是 TCP 的 PSH，点号代表 ACK。

| 按客户端源端口区分 | 实际观察到的 TCP 事件 | 在不同接口留下的记录 |
| --- | --- | ---: |
| `2242` | 3 个握手报文，GET、服务端 ACK、304 响应、客户端 ACK，共 7 个 | 首个 SYN 4 条，其余各 3 条，共 22 条 |
| `2243` | 3 个握手报文，观察期间没有看到 HTTP 请求 | 每个报文 3 条，共 9 条 |
| 合计 | 2 条 TCP 连接，10 个报文事件，1 次可见的 HTTP 请求 | **31 条** |

`tcpdump` 停止时显示 `31 packets captured`、`32 packets received by filter`、`0 packets dropped by kernel`。前两项的统计时点和口径可能不同，不能用相差的 1 推断网络丢了一个包。第二条连接可能是客户端预连接，仅凭这段输出无法确认发起程序。

<a name="tcp"></a>

## 6. 把 2242 这条连接按时间排一遍

**只读宿主机 eth0 的记录**　这样每个事件只看一次。时间同样取自 `10:18:42` 这一秒。HTTP 请求行和状态码由同一报文在网桥上的解码补齐。

| 时间 | 方向 | 标志 | 看什么 |
| --- | --- | --- | --- |
| `.084149` | 客户端 → 服务端 | `[S]` | 第一次握手，客户端 `seq 3712790598` |
| `.084247` | 服务端 → 客户端 | `[S.]` | 第二次握手，服务端 `seq 3338640675`，确认 `ack 3712790599` |
| `.094853` | 客户端 → 服务端 | `[.]` | 第三次握手，确认 `ack 3338640676` |
| `.095604` | 客户端 → 服务端 | `[P.]` | `GET / HTTP/1.1`，共 556 字节 |
| `.095642` | 服务端 → 客户端 | `[.]` | `ack 3712791155`，已连续收到请求数据 |
| `.095829` | 服务端 → 客户端 | `[P.]` | `HTTP/1.1 304 Not Modified`，共 180 字节 |
| `.153531` | 客户端 → 服务端 | `[.]` | `ack 3338640856`，确认响应数据 |

**我怎么验算 seq 和 ack？**　TCP 给两个方向的字节流分别编号。`seq` 表示这一段从哪里开始，`ack` 表示下一步希望对方从哪里继续。SYN 自己占一个序列号，所以握手时双方的确认号都比对方的初始序列号大 1。单纯的 ACK 不占序列号。

- 抓包中 `3712790599:3712791155` 表示左闭右开的区间。`3712791155 − 3712790599 = 556`，恰好是请求长度，服务端随后确认 `3712791155`。
- 响应同理，`3338640856 − 3338640676 = 180`，客户端随后确认 `3338640856`。
- 从这台 ECS 看见 SYN 到看见第三次握手的 ACK，间隔 `94.853 − 84.149 = 10.704 毫秒`。这段时间只覆盖握手，不能代表页面加载时间。

**为什么是 304？**　它表示条件请求的缓存校验结果允许继续使用已有副本。304 没有响应正文，这里的 180 字节包含状态行和响应头。前面 `curl -I` 看见的 `Content-Length: 993` 描述了当时资源的长度。两处测量对象不同。这里没有保存请求头，无法确定用的是 ETag 还是修改时间。

**为什么查不到日志标记？**　当天执行的筛选命令如下。

```bash
docker logs --since 2m nginx 2>&1 | grep -F 'trace=erge8088'
```

没有匹配行。抓到的请求行是 `GET / HTTP/1.1`，原计划用于定位的请求行却是 `GET /?trace=erge8088 HTTP/1.1`。这次可见的 GET 没有那个参数，仅凭筛选结果为空，无法判断 Nginx 的日志是否异常。

<a name="fin"></a>

## 7. 客户端收到了响应，下次还要请求，谁先挂电话？

**我问**　「建立连接是客户端主动握手，那分手的时候谁先发起？如果我刚收到服务端的信息，还有下一次请求呢？」

**用打电话来想**　我打给客服问订单数量，客服说有 100 单。两秒后我又想问金额。电话还通着，就接着问。假如我知道今天的事都办完了，我可以先挂。假如我一直没再开口，客服等到约定的空闲时间，也可以先挂。挂完想起还有事，重新拨一次就行。

在 HTTP/1.1 里，一条 TCP 连接默认可以承载多次请求和响应。客户端读完一次完整响应后，可用的连接可以留在连接池里。下次请求到来时，有合适的空闲连接就能复用，找不到时再按需建立连接。

| 哪一方在做决定 | 何时可能主动关闭 | 以后看配置时查什么 |
| --- | --- | --- |
| .NET 客户端 | 连接空闲太久、达到连接寿命并完成在途请求，或底层连接池被释放 | `SocketsHttpHandler.PooledConnectionIdleTimeout`、`PooledConnectionLifetime` |
| Nginx 服务端 | 等待下一次请求超时、同一连接已处理足够多的请求，或达到寿命后处理完后续请求 | `keepalive_timeout`、`keepalive_requests`、`keepalive_time` |

**空闲时间和总寿命有什么区别？**　假设服务端空闲超时 75 秒，客户端愿意等得更久。上一次请求在第 0 秒完成，第 20 秒和第 50 秒又各完成一次。此后一直没人说话，服务端大约到第 125 秒才因空闲超时关闭。复用会重新计算空闲时间，连接的出生时间不会跟着变。这里用的是示例值，当天没有查这台机器的实际超时配置。

**回到 FIN**　正常关闭时，哪一端先发 FIN，哪一端就主动关闭了自己的发送方向。对方可以先 ACK，等自己剩下的数据发完再发 FIN。最后另一端确认。双方也可能同时发起关闭，ACK 和 FIN 还可能合并在一个报文里。HTTP 请求头里的 `Connection: close` 表达本次交换后不再复用，判断首个 FIN 来自哪边仍要看报文。

**当天学到这里就停了**　抓包里最后一行是客户端对 304 的 ACK。可见记录中没有 FIN 或 RST，不能判断这次谁先关闭，也没验证实际保持了多久。

<details>
<summary>可选复现 · 需要看关闭过程时，只抓容器的 eth0</summary>

这是当时提出的补充实验，未执行。先确认 `nginx` 正在运行、目标接口仍叫 `eth0`。下列命令在宿主机有相应权限的终端运行。`nsenter -n` 只切换网络命名空间，仍能使用宿主机安装的 `tcpdump`。此处不再同时观察宿主机的多个接口。

```bash
pid=$(docker inspect -f '{{.State.Pid}}' nginx) &&
    [ "$pid" -gt 0 ] &&
    timeout 60 nsenter -t "$pid" -n tcpdump -p -i eth0 -nn -l -S 'ip and tcp and port 80'
```

看到 `listening on eth0` 后，在 Windows PowerShell 发出带标记的一次请求。只输入自己的 ECS 公网 IPv4，不带端口。下面把响应正文丢弃，保留响应头。

```powershell
$server = Read-Host '输入自己的 ECS 公网 IPv4'
curl.exe -q -4 --noproxy "*" --http1.1 -sS -D - -o NUL -H "Connection: close" --max-time 10 "http://${server}:8088/?trace=erge8088"
```

等几秒或直到看见关闭报文，再停止抓包。查找第一个带 `F` 的报文并看源端口，容器 80 发出表示服务端先发，外部客户端端口发出表示客户端先发。再运行[上一节的日志筛选](#tcp)。如果仍然无结果，检查日志时间范围、访问日志格式和输出位置。

</details>

<a name="ssh"></a>

## 8. 公网 22 连不上了，Workbench 免密连接算验收通过吗？

**当天反馈**　收紧安全组后，Windows 公网端口复测结果与预期一致。平时从阿里云 Workbench 选择「免密连接」。这两件事分别回答了外部能否连通，以及登录时如何认证。

| 验收项 | 12 月 24 日记录 | 能确认到哪一步 |
| --- | --- | --- |
| 当前 Windows 网络 → ECS 公网 IPv4 的 TCP 22 | `False` | 这个来源当时未能建立 TCP 连接 |
| 同一来源 → TCP 8088 | `True` | 这个来源能建立 TCP 连接，前面还抓到了外部 HTTP 请求和响应 |
| 收紧规则后新建的 Workbench 会话 | 已确认使用免密方式，尚未收到本次新会话的 `SSH_CONNECTION` 输出 | 私网 SSH 路径待核对，不能沿用昨天的输出代替 |

**公网复查 · Windows PowerShell**

```powershell
$server = Read-Host '输入自己的 ECS 公网 IPv4'
Test-NetConnection -ComputerName $server -Port 22 -InformationLevel Quiet
Test-NetConnection -ComputerName $server -Port 8088 -InformationLevel Quiet
```

**还差的一步 · 新开的 Workbench 终端**　保留旧会话，用原来的免密方式新建连接。若界面提供「自动授权安全组规则」，本次复查时不要让它改规则。无需为这次验证放开公网 22。

```bash
echo "$SSH_CONNECTION"
```

免密连接可以使用临时 SSH 密钥，也可能经会话管理链路连接。四个字段依次为客户端地址、客户端端口、服务端地址、服务端端口。新会话若显示来源属于 Workbench 私网段 `100.104.0.0/16`，目标是本机私网 IP 的 22，就与保留的私网 SSH 路径相符。如果为空或不符，先核对实际连接方式和安全组变更记录，保留原有管理入口。参见[22 日的验收和回退步骤](2026-12-22-ECS安全组与SSH访问控制.md#ssh-check)。

<a name="next"></a>

## 9. 下次从哪里继续？

**第八阶段到这里收尾。**　以后碰到「容器里能访问，外面却打不开」，我先弄清请求从哪个网络命名空间发出，目标 IP 和端口在哪里改变，改完后的路由走哪张网卡。需要证据时再回来查命令。

- [x] 实测 Bridge、Host、None，确认 Host 共享网络，挂载和 PID 仍独立。
- [x] 对照 Docker 发布规则和真实抓包，读懂 TCP 握手、HTTP 304 与连接复用。
- [x] 完成当前 Windows 网络到公网 IPv4 的 22、8088 复测。
- [ ] 待核对 Workbench 新会话的私网路径。独立 DNS 对照、FDB 快照和 FIN 抓包按需回查。当时 `erge-test` 仍接入两个网络，未执行断开操作。

> **下次开场**　继续手搓服务，第九阶段从域名和 DNS 开始。我已经能用公网 IP 加 8088 访问首页，换成域名之后，浏览器怎么找到同一台 ECS？为什么只添加一条 A 记录，地址栏里的 8088 还在？接下来再学 HTTPS 和 Nginx 反向代理。

### 查阅资料

- **Docker 与 Linux**　[Bridge](https://docs.docker.com/engine/network/drivers/bridge/) · [Host](https://docs.docker.com/engine/network/drivers/host/) · [None](https://docs.docker.com/engine/network/drivers/none/) · [命名空间编号](https://man7.org/linux/man-pages/man7/namespaces.7.html) · [网桥学习与泛洪](https://docs.kernel.org/networking/bridge.html)
- **路由与抓包**　[Docker 和 iptables](https://docs.docker.com/engine/network/firewall-iptables/) · [iptables 手册](https://man7.org/linux/man-pages/man8/iptables.8.html) · [tcpdump 手册](https://man7.org/linux/man-pages/man8/tcpdump.8.html)
- **连接与缓存**　[TCP 序列号](https://www.rfc-editor.org/rfc/rfc9293.html#section-3.4) · [HTTP 304](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4.5) · [HTTP/1.1 连接复用](https://www.rfc-editor.org/rfc/rfc9112.html#section-9.3) · [Nginx 超时](https://nginx.org/en/docs/http/ngx_http_core_module.html#keepalive_timeout) · [.NET HttpClient 连接池](https://learn.microsoft.com/en-us/dotnet/fundamentals/networking/http/httpclient-guidelines)
- **ECS 登录**　[公网与私网地址](https://help.aliyun.com/zh/ecs/ip-address-management-faqs) · [Workbench 免密连接](https://help.aliyun.com/zh/ecs/user-guide/connect-to-a-linux-instance-by-using-a-password-or-key) · [Workbench 安全组来源](https://help.aliyun.com/zh/ecs/user-guide/workbench-overview/)

---

[← 12 月 23 日](2026-12-23-Docker网桥、veth与容器DNS.md) · [笔记目录](../../README.md) · [12 月 26 日 →](2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md)
