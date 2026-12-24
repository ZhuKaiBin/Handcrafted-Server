# 12 月 18 日 · 从登录 ECS 到跑通第一个容器

2026 年 12 月 18 日 · 环境准备

**今天做了什么**　验机、规划目录、理清 Docker 和 containerd 的关系，设置日志滚动，排查第一次拉取镜像超时。最后准备好 Nginx 镜像和项目目录。

**当时的结果**　99 元一年的学习机跑的是 Ubuntu 24.04.5 LTS。`hello-world` 第一次拉取超时，换用镜像源后问题解决。网页能否从公网访问，留到 [19 日](2026-12-19-Compose部署Nginx与公网访问.md) 验证。

> **从这里开始**　以下在 ECS 的 Bash 终端执行，当天使用 root。普通用户可先用 `sudo -i` 进入有权限的终端。已部署的机器可直接看[镜像排障](#pull)，无需重装。第一次练习时，先读第 4 步的分支条件再动配置。

## 1. 先看这台机器有什么

**我问**　买了台 ECS 自己学习，Ubuntu 选哪个版本？这么小的机器可以装些什么？

**当时的回答**　选 Ubuntu 24.04 LTS，先把 Docker 和 Nginx 这一条链路跑通。安装数据库和缓存之前，先量一下实际剩余内存。

**当天执行 · ECS**

```bash
cat /etc/os-release
uname -m
lscpu
free -h
df -h
```

| 命令 | 看哪个字段 | 当时的结果 |
| --- | --- | --- |
| `cat /etc/os-release` | `PRETTY_NAME` | Ubuntu 24.04.5 LTS |
| `uname -m`、`lscpu` | 架构、逻辑 CPU 数 | x86_64，2 个逻辑 CPU |
| `free -h` | `total`、`available`、`Swap` | 内存约 1.7 GiB，可用约 1.3 GiB，Swap 为 0 |
| `df -h` | 挂载点为 `/` 的一行 | 约 40 G，可用约 35 G |

**怎么看**　Linux 会把暂时空闲的内存用于缓存，其中一部分可以回收。判断还能否加一个服务，先看 `available`。以后拿这个数字和 `docker stats` 对照。

## 2. 规划目录，确认 Docker 是否已经安装

**复现 · ECS**　`mkdir -p` 会补齐缺少的父目录，已有目录会保留。

```bash
mkdir -p /opt/apps /opt/docker /data/backups /data/logs
ls -ld /opt/apps /opt/docker /data/backups /data/logs
command -v docker
docker --version
docker compose version
```

`/opt/apps` 留给应用，`/opt/docker` 按服务存放 Compose 项目，`/data/backups` 和 `/data/logs` 分别预留给备份和日志。创建目录后，服务还需要配置才能往里面写。

**仅新机安装**　当时给出的是 Ubuntu 软件源方案。若前面两条版本命令都有结果，跳过本段。已有 Docker CE 的机器不要混装 Ubuntu 的 `docker.io`。

```bash
apt update
apt install -y docker.io docker-compose-v2
systemctl enable --now containerd
systemctl enable --now docker
```

**我问**　`systemctl enable --now docker` 和 `systemctl enable --now containerd`，这俩有什么区别？

**当时的回答**　动作相同，启动的服务不同。`enable` 设置开机启动，`--now` 让它现在也启动。敲 `docker run` 时，Docker 客户端把请求发给 `dockerd`，后者借助 `containerd` 管理容器的运行。两个服务的依赖关系可以让 systemd 自己列出来。

```bash
systemctl is-active docker containerd
systemctl is-enabled docker containerd
systemctl show docker -p Wants -p Requires -p After
docker version
docker compose version
```

**通过标准**　两个服务都处于 `active`，`docker version` 能看到 Client 和 Server，Compose 也能打印版本。如果只有 Client，先看 `systemctl status docker --no-pager`，再查 `journalctl -u docker -n 50 --no-pager`。

<a name="heredoc"></a>

## 3. 先用一个不会改配置的例子弄懂 EOF

**我问**　我知道这是往 JSON 里写东西，但为什么有的写 `'EOF'`，有的写 `EOF`？`<<` 和 `>>` 是不是看箭头方向就行？

**当时的回答**　可以把 `cat` 想成复印机。`<<` 指定接下来送进去的多行原稿，单独一行的 `EOF` 告诉它读到这里为止。`>` 和 `>>` 决定输出放到哪里。输入和输出可以出现在同一条命令中。

**复现 · ECS**　逐段执行，对比两次打印的内容。

```bash
cat <<'EOF'
$HOME
EOF

cat <<EOF
$HOME
EOF
```

**EOF 这个名字有特殊作用吗？** 它是 End Of File 的缩写。这里 Shell 只认约定好的结束行。

第一次原样打印 `$HOME`，第二次通常是 `/root` 或自己的主目录。结束行仍写 `EOF`，前后别加空格。标记也可以换成 `JSON`，开头和结尾一致即可。

| 写法 | 作用 |
| --- | --- |
| `cat > a.txt <<'EOF'` | 读取多行原文，覆盖写入 a.txt |
| `cat >> a.txt <<'EOF'` | 读取多行原文，追加到 a.txt |
| `cat <<EOF` | 读取多行，允许 Shell 展开变量等内容 |

第二天写 Nginx 的 `try_files $uri` 时就用到了带引号的写法。否则 Bash 可能先把 `$uri` 展开为空，Nginx 读到的规则就变了。

## 4. 给日志设上限，保留现有镜像源

**当天讨论的配置**　Docker 的 `local` 日志驱动，单文件 10 MB 左右，每个容器最多 3 个文件，轮转后压缩。

**复现 · 仅新机或确实要调整日志时**　先判断有没有旧文件。

```bash
mkdir -p /etc/docker
ls -l /etc/docker/daemon.json
```

若明确提示文件不存在，下面这段才用于初始化。用子 Shell 开启防覆盖，已有同名文件时会拒绝写入。

```bash
(
  set -C
  cat > /etc/docker/daemon.json <<'JSON'
{
  "log-driver": "local",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3",
    "compress": "true"
  }
}
JSON
)
```

已有文件时先备份，再用编辑器合并同名配置项。保留已有的 `registry-mirrors` 等其他字段。下面的命令仅用于**已有文件**的分支。

```bash
backup=$(mktemp /etc/docker/daemon.json.bak.XXXXXX)
cp -p /etc/docker/daemon.json "$backup" && printf '备份位置 %s\n' "$backup"
nano /etc/docker/daemon.json
```

**验证与生效**　先检查格式。校验不通过时停在这里，按错误提示修正。

```bash
dockerd --validate --config-file=/etc/docker/daemon.json
docker ps
```

确认校验通过、允许打断现有容器后才重启 Docker。默认日志配置会用于新建容器，已有容器不会自动换驱动。

```bash
systemctl restart docker
systemctl is-active docker
docker info --format '{{.LoggingDriver}}'
```

预期分别看到 `active` 和 `local`。若 Docker 启动失败，先查日志。若刚才已成功备份旧文件，可在同一终端执行下面的回退。新装且无备份时先检查新文件中的 JSON 和日志，别引用不存在的备份。

```bash
# 只在改动后启动失败且有备份时使用
test -s "${backup:-}" &&
  dockerd --validate --config-file="$backup" &&
  cp -p -- "$backup" /etc/docker/daemon.json &&
  systemctl restart docker
```

<a name="pull"></a>

## 5. 第一次运行 hello-world，超时发生在哪一步？

**当天执行 · ECS**

```bash
docker run --rm hello-world
```

当时的关键报错节选如下，地址已省略。

```text
dial tcp …:443: i/o timeout
```

**当时的判断**　本地缺少镜像时，Docker 先访问镜像仓库，再创建并运行容器。报错发生在连接仓库阶段，此时还没轮到容器里的程序运行。

**复现排查 · 按顺序看结果**

```bash
docker image ls hello-world
getent hosts registry-1.docker.io
curl -sS -I --connect-timeout 8 https://registry-1.docker.io/v2/
docker info --format '{{json .RegistryConfig.Mirrors}}'
docker pull hello-world
```

- 域名查不到地址，先处理 DNS。若 `curl` 收到 `401 Unauthorized`，说明这个终端已收到仓库的 HTTP 响应，匿名访问需要认证。
- 若终端能连而 `pull` 超时，再看 Docker 服务的代理、镜像源和日志。Shell 与守护进程的网络配置可能不同。
- 当天我反馈「镜像超时的问题已经解决了，配置一个镜像源搞定了」。没有保留实际地址。复现时可在服务商控制台取得自己可用的可信 HTTPS 镜像地址，将 `"registry-mirrors": ["https://mirror.example.com"]` 作为顶层字段合入 JSON。示例域名必须替换，按第 4 步校验、生效，再重试拉取。

**验证**　再次执行 `docker run --rm hello-world`。运行成功时通常能看到 `Hello from Docker!`。`--rm` 会在容器退出后清理它，镜像仍留在本机。

## 6. 给明天的 Nginx 准备镜像和网络

**复现 · ECS**　当天已确认拉取 Nginx 镜像。下面把准备步骤合在一起，方便从新机接着做。

```bash
docker pull nginx:stable-alpine
docker network inspect server-net >/dev/null 2>&1 || docker network create server-net
docker network inspect server-net --format '{{.Name}} {{.Driver}}'
mkdir -p /opt/docker/nginx/{conf.d,html,certs}
ls /opt/docker/nginx
```

看到网络和三个子目录后，下一篇开始处理 `compose.yaml`。如果目录里已经有配置，保留现有文件，直接走核对路径。

**查阅**　[Docker 本地日志驱动](https://docs.docker.com/engine/logging/drivers/local/) · [镜像源配置](https://docs.docker.com/docker-hub/image-library/mirror/) · [Bash 重定向](https://www.gnu.org/software/bash/manual/html_node/Redirections.html)

---

[笔记目录](../../README.md) · [12 月 19 日 →](2026-12-19-Compose部署Nginx与公网访问.md)
