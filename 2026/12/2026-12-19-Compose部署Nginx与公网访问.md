# 12 月 19 日 · 明明有 compose.yaml，为什么找不到？

2026 年 12 月 19 日 · Nginx 部署、配置排障和容器隔离

**今天做了什么**　上午让 Nginx 在公网显示自己的网页，下午从进程、网络和挂载三个角度看容器。最有用的排障线索是报错前的一条 `cd /`。

**怎么复习**　已部署的 ECS 做第 1 步，再跳到[第 3 步检查配置](#nginx-check)。新机先完成 [18 日的镜像和网络准备](2026-12-18-Ubuntu安装Docker与镜像拉取排错.md)。下文使用 ECS 的 Bash，需有 Docker 和项目目录的操作权限，Windows 测试单独标明。

## 1. 09:04 · 看懂当时的终端

**我当时发了什么**　我只说了「你看」，然后贴出下面这段操作。为方便复习，把问题归纳为“在项目目录看得到文件，到底是哪条命令改变了查找位置？”下面是历史记录，复查时不用重新编辑。

```bash
cd /opt/docker/nginx
ls
vim compose.yaml
less compose.yaml
ls
cd /
docker compose config
```

第一次 `ls` 看到了 `certs  compose.yaml  conf.d  html`，最后一条却返回了以下错误。

```text
no configuration file provided: not found
```

**当时的解答**　`ls` 证明文件在项目目录，`cd /` 又把当前目录换成了根目录。没用 `-f` 指定文件、也没设置 `COMPOSE_FILE` 时，Compose 通常从当前目录向父目录查找。它不会从根目录往下搜遍 `/opt`。

**复现 · 二选一**

```bash
# 在项目目录里查
cd /opt/docker/nginx
pwd
ls -l compose.yaml
docker compose config
```

```bash
# 从任意目录查
docker compose -f /opt/docker/nginx/compose.yaml config
```

**怎么看**　成功时会展开实际使用的 Compose 配置。重点看服务名、镜像、端口、挂载源路径和网络。若只想检查能否解析，使用 `docker compose config -q`，避免把展开后的敏感环境变量贴出来。

**顺手记一个细节**　那天 `less` 后面的 `Stopped` 来自 Ctrl+Z。它把查看器暂停了。用 `jobs` 看作业号，`fg` 恢复最近暂停的作业，按 `q` 退出 `less`。

<a name="nginx-files"></a>

## 2. 仅新机 · 把网页、Nginx 规则与 Compose 文件放到一起

**补充复现**　原项目的目录和只读挂载有记录，以下是按同一结构整理的最小示例。19 日旧笔记写过 `80:80`，同日安全组里已有 8088 规则。直到 22 日的 `docker ps` 才能确认当时运行的是 `8088:80`。这里统一按后者复现，不推断是哪天改的。

先确认已有网络和端口占用情况。若已有正式文件、已有名为 `nginx` 的容器，或 8088 已被使用，跳过新建步骤，用第 3、4 步检查现有项目。

```bash
cd /opt/docker/nginx
pwd
ls -la conf.d html certs
docker network inspect server-net --format '{{.Name}}'
docker ps -a --format 'table {{.Names}}\t{{.Ports}}'
ss -lnt 'sport = :8088'
```

只在新项目目录写入以下三个文件。`set -C` 在子 Shell 中防止覆盖已有文件，遇到错误会中止这段写入。

```bash
(
  set -eC
  cd /opt/docker/nginx
  mkdir -p conf.d html certs

  cat > html/index.html <<'HTML'
<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8">
<title>手搓服务</title>
<h1>手搓服务 · Nginx 已启动</h1>
</html>
HTML

  cat > conf.d/default.conf <<'NGINX'
server {
    listen 80;
    server_name _;
    root /usr/share/nginx/html;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}
NGINX

  cat > compose.yaml <<'YAML'
services:
  nginx:
    image: nginx:stable-alpine
    container_name: nginx
    restart: unless-stopped
    ports:
      - "8088:80"
    volumes:
      - ./conf.d:/etc/nginx/conf.d:ro
      - ./html:/usr/share/nginx/html:ro
      - ./certs:/etc/nginx/certs:ro
    networks:
      - server-net

networks:
  server-net:
    external: true
YAML
)
```

| 文件 | 它决定什么 | 最容易看错的地方 |
| --- | --- | --- |
| `html/index.html` | 浏览器要显示的内容 | 从宿主机编辑，容器里只读 |
| `conf.d/default.conf` | Nginx 在容器里监听 80，从哪里读网页 | `$uri` 由 Nginx 解释，要保留到运行时 |
| `compose.yaml` | 谁把请求送给容器，目录如何映射 | `8088:80` 左边是宿主机，右边是容器 |

`external: true` 表示让 Compose 使用已有的 `server-net`。如果提示外部网络不存在，先用 `docker network ls` 检查名称，再按 18 日第 6 步创建。

<a name="nginx-check"></a>

## 3. 09:09 · 配置只读，为什么测试还能通过？

**当天执行 · ECS**　先回到目录，分两次检查。

```bash
cd /opt/docker/nginx
docker compose config
docker compose run --rm nginx nginx -t
```

**当天输出节选**

```text
can not modify /etc/nginx/conf.d/default.conf (read-only file system?)
nginx: the configuration file /etc/nginx/nginx.conf syntax is ok
nginx: configuration file /etc/nginx/nginx.conf test is successful
```

**当时的解答**　启动脚本尝试改写 `default.conf`，碰到了只读挂载。接下来 `nginx -t` 仍能读取并检查配置。最后两行确认这次检查成功，可以保留 `:ro`。如果出现 `[emerg]` 或 `test failed`，按报错文件和行号修好再测。

**这条命令里怎么有两个 nginx？**

- `docker compose run --rm` 创建一次性容器，命令结束后清理。默认不发布该服务配置的端口，可以在常驻服务运行时做检查。
- 第一个 `nginx` 选中 Compose 服务，第二个 `nginx -t` 是在里面执行的程序和参数。
- `docker compose config` 检查 Compose 配置。容器里的 `nginx -t` 才能检查 Nginx 配置。两者都通过，也还需要实际请求网页。

## 4. 09:24 · 把“能访问”验证到浏览器

**新机启动 · 复现**　只有想让项目配置生效时才执行 `up -d`，配置发生改变时它可能重建已有容器。

```bash
cd /opt/docker/nginx
docker compose up -d
```

**已部署与新机都可检查 · ECS**

```bash
cd /opt/docker/nginx
docker compose ps
docker port nginx 80/tcp
curl -i --max-time 5 http://127.0.0.1:8088/
docker compose logs --tail=20 nginx
```

先读 `docker port` 的实际输出。若当前宿主端口不同，同步修改测试地址。期待看到 HTTP 200 和自己的页面文字，这样能区分自定义首页和镜像默认页。

**Windows PowerShell**　用自己的 ECS 公网 IPv4 测试。只为自己测试时，安全组可仅放行自己的可信公网出口到 TCP 8088。

```powershell
$server = Read-Host '请输入 ECS 公网 IPv4'
Test-NetConnection -ComputerName $server -Port 8088
curl.exe -i --max-time 8 "http://$($server):8088/"
```

**当天反馈**　「现在都正常 ok 了，我的公网 IP，也都可以看到网页了。」这确认了当时的公网访问结果。上面两段 `curl` 是为了以后复查方便而补的。

| 现象 | 先查哪里 |
| --- | --- |
| 容器反复退出 | `docker compose logs --tail=50 nginx`，再跑配置测试 |
| ECS 本地能看到网页，Windows 连不上 | 核对公网地址、宿主机发布端口、安全组和主机防火墙 |
| TCP 能连，网页却是默认页或 404 | 检查 `root`、`index` 和 `html` 的实际挂载 |

## 5. 下午 · 同一个 Nginx，换个视角看

**我提出的下一步**　「开始研究 Mount Namespace 和 Docker 文件系统。」

**当时的回答**　先分开看进程编号、网络和目录。容器可以使用 Alpine 的工具和库，进程仍共享宿主机 Linux 内核。下面是当时讲解和补充的只读检查，未留存当天各项编号。

```bash
docker top nginx
docker exec nginx ps
docker exec nginx cat /etc/os-release
uname -r
docker exec nginx uname -r
```

`docker top` 从宿主机侧列出容器进程，`docker exec nginx ps` 在容器内部观察。两边可见的进程号可能不同。Nginx 主进程和工作进程也各有自己的 PID。

```bash
nginx_pid=$(docker inspect -f '{{.State.Pid}}' nginx)
printf '容器主进程在宿主机上的 PID = %s\n' "$nginx_pid"
grep -E '^(Name|Pid|NSpid|NStgid):' "/proc/$nginx_pid/status"
for kind in pid net mnt; do
  printf '%s\n' "$kind"
  readlink "/proc/1/ns/$kind" "/proc/$nginx_pid/ns/$kind"
done
docker network inspect server-net --format '{{range .Containers}}{{println .Name}}{{end}}'
docker inspect -f '{{range .Mounts}}{{println .Source "->" .Destination "RW=" .RW}}{{end}}' nginx
```

如果 PID 为 0，先回到第 4 步确认容器在运行。`/proc` 权限不足时用有权限的宿主机终端查看。

| 对照项 | 怎么读结果 |
| --- | --- |
| `pid` | 同一组的两个编号不同，说明宿主机 PID 1 与容器主进程处在不同的 PID 命名空间 |
| `net` | 各自有自己的网络视角。容器里的 `127.0.0.1` 指向容器自身，同一自定义网络中的其他服务可用服务名访问 |
| `mnt` | 各自有自己的挂载视图。容器能在 `/usr/share/nginx/html` 读到宿主机挂进去的首页 |

**我最后问**　先把今天的进度存下来，下次怎么继续？

**当时约定的接续点**　从 Nginx 的真实存储位置继续。先看 `docker info`、`docker inspect` 与进程挂载，再用独立容器做数据保留实验。可以先做 [20 日复习实验](2026-12-20-Nginx只读挂载与文件持久化实验.md)，也可以直接看 [21 日实测](2026-12-21-Docker数据卷、CPU限额与Compose重建.md)。

**查阅**　[Compose 配置解析](https://docs.docker.com/reference/cli/docker/compose/config/) · [一次性运行服务](https://docs.docker.com/reference/cli/docker/compose/run/) · [绑定挂载](https://docs.docker.com/engine/storage/bind-mounts/)

---

[← 12 月 18 日](2026-12-18-Ubuntu安装Docker与镜像拉取排错.md) · [笔记目录](../../README.md) · [12 月 20 日 →](2026-12-20-Nginx只读挂载与文件持久化实验.md)
