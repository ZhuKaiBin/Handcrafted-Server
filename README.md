# Handcrafted-Server

手搓服务 · 从零开始的服务器学习与实践记录

一台阿里云 ECS，从第一次拉取镜像到独立检查公网入口。每篇把当时遇到的问题、操作、回答和结果放在一起，方便隔一段时间再自己做一遍。

**学到哪了**　[12 月 26 日 · 一个 Nginx 容器托管三个网站](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#verify) · 第九阶段，Windows 浏览器已验证三个站点。[下次继续 DNS 与 HTTP Host 对比实验](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#next)。

**SSH 复测**　从当前 Windows 网络访问 ECS 公网 IPv4，22 不通，8088 可达。[Workbench 免密新会话的私网路径仍待确认](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#ssh)。

## 按日期复习

[按文件名浏览 2026 年 12 月的笔记](2026/12/) · 每篇采用 `YYYY-MM-DD-学习主题.md`，日期便于排序，主题便于搜索。

| 日期 | 今天要解决的问题 | 做完之后，拿什么判断 |
| --- | --- | --- |
| [12 月 18 日 · Ubuntu 与 Docker](2026/12/2026-12-18-Ubuntu安装Docker与镜像拉取排错.md) | `hello-world` 超时，卡在拉镜像还是启动容器？ | 能分辨客户端、守护进程和镜像仓库，核对镜像与网络 |
| [12 月 19 日 · Compose 与 Nginx](2026/12/2026-12-19-Compose部署Nginx与公网访问.md) | 明明有配置，为什么报找不到文件？只读提示会影响启动吗？ | 从配置校验、宿主机响应到浏览器逐步验证 |
| [12 月 20 日 · 挂载复习实验](2026/12/2026-12-20-Nginx只读挂载与文件持久化实验.md) | 容器只有读权限，宿主机还可以改首页吗？ | 对比默认页、挂载页和容器自己写的文件 |
| [12 月 21 日 · 存储、配额与 Compose](2026/12/2026-12-21-Docker数据卷、CPU限额与Compose重建.md) | 哪个文件留下了？为什么 `restart` 后版本没变？ | 记录三个文件、CPU 占用、环境变量与容器 ID |
| [12 月 22 日 · ECS 安全组](2026/12/2026-12-22-ECS安全组与SSH访问控制.md) | 哪些端口从自己的 Windows 电脑真能连上？ | 对照 Linux 监听、Docker 发布、云端规则和外部测试 |
| [12 月 23 日 · Docker 网络与 DNS](2026/12/2026-12-23-Docker网桥、veth与容器DNS.md) | 宿主机 80 不通，为什么容器 80 能通？接入同一个网桥后能用名字访问吗？ | 对比三次 curl、容器加入网络前后的结果和 DNS 解析 |
| [12 月 24 日 · Docker 网络模式与 TCP 抓包](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md) | 为什么只有 Host 能通过回环访问 8088？谁先发 FIN？ | 对照命名空间编号，沿同一个 SYN 验证 DNAT，按连接读懂握手与 HTTP 304 |
| [12 月 26 日 · DNS 与 Nginx 虚拟主机](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md) | 同一个 IP、同一个端口，为什么能看到三个网站？ | 只改 Host 得到五组结果，再用 Windows hosts 验证三个域名 |

## 按问题直接找命令

- [Clash 与 DNS 查询](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#dns) · [Nginx 主配置速查](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#config) · [配置三个虚拟主机](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#sites) · [Windows hosts 验证](2026/12/2026-12-26-DNS解析、Nginx虚拟主机与Windows-hosts.md#windows)
- [弄懂 EOF、引号和重定向](2026/12/2026-12-18-Ubuntu安装Docker与镜像拉取排错.md#heredoc) · [排查镜像拉取超时](2026/12/2026-12-18-Ubuntu安装Docker与镜像拉取排错.md#pull)
- [从零写出 Nginx 的三个文件](2026/12/2026-12-19-Compose部署Nginx与公网访问.md#nginx-files) · [只检查已部署的 Nginx](2026/12/2026-12-19-Compose部署Nginx与公网访问.md#nginx-check)
- [不改正在使用的首页，试一次只读挂载](2026/12/2026-12-20-Nginx只读挂载与文件持久化实验.md#bind-lab)
- [重启与重建的文件对照](2026/12/2026-12-21-Docker数据卷、CPU限额与Compose重建.md#volume-lab) · [CPU 配额实验](2026/12/2026-12-21-Docker数据卷、CPU限额与Compose重建.md#cpu-lab) · [restart 与 up 的版本实验](2026/12/2026-12-21-Docker数据卷、CPU限额与Compose重建.md#compose-lab) · [前台、后台与客户端](2026/12/2026-12-21-Docker数据卷、CPU限额与Compose重建.md#detach)
- [从 Windows 检查 TCP 连通性](2026/12/2026-12-22-ECS安全组与SSH访问控制.md#windows-test) · [SSH 加固与回退步骤](2026/12/2026-12-22-ECS安全组与SSH访问控制.md#ssh-check)
- [宿主机与容器的三次 curl](2026/12/2026-12-23-Docker网桥、veth与容器DNS.md#three-curls) · [容器加入网络前后的对照](2026/12/2026-12-23-Docker网桥、veth与容器DNS.md#connect) · [为什么 127.0.0.11 不冲突](2026/12/2026-12-23-Docker网桥、veth与容器DNS.md#dns)
- [比较 Bridge、Host、None](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#modes) · [区分命名空间、网络和网卡](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#interfaces) · [根据目标 IP 找网桥](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#dnat)
- [从 31 条抓包记录还原两条连接](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#capture) · [核对 seq、ack 和 304](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#tcp) · [HTTP 请求结束后，谁先发 FIN](2026/12/2026-12-24-Docker网络模式、DNAT与TCP抓包.md#fin)

## Docker 网络查询脚本

在使用本机 Docker 的 Linux 宿主机上，从仓库根目录运行。[12 月 23 日的配对示例](2026/12/2026-12-23-Docker网桥、veth与容器DNS.md#netmap)说明了每一列的含义。

| 想查什么 | 脚本 | 命令 |
| --- | --- | --- |
| 全部运行中容器的网络、网关、网桥和两端接口 | [docker-netmap.sh](scripts/docker-netmap.sh) | `sudo bash scripts/docker-netmap.sh` |
| 一条宿主机 veth 对应哪个容器 | [vethwho.sh](scripts/vethwho.sh) | `sudo bash scripts/vethwho.sh`，按提示粘贴接口行 |

## 怎么使用这些笔记

1. **先分清终端。** `bash` 在 Ubuntu ECS 上执行，`powershell` 在自己的 Windows 电脑上执行。沿用变量和函数的步骤放在同一终端完成。当天使用有 Docker 管理权限的终端。
2. **先看记录，再做复现。** “当天执行”和“当天实测”来自当时贴出的命令、输出或明确反馈。问答按原意整理。只贴过终端输出的地方会说明当时的现象。12 月 20 日是衔接前后两课的复习页。
3. **按自己的环境选分支。** “复现”和“预期”用于重新操作。已部署的机器跳过安装、写配置和重启步骤。遇到与预期不符的结果先停在当前步骤，不要整篇复制运行。
