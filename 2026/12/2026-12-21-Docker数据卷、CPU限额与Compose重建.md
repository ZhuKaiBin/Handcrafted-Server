# 12 月 21 日 · 文件还在，容器 ID 却变了

2026 年 12 月 21 日 · Docker 存储、资源限制和 Compose 生命周期

**今天做了什么**　追到 Nginx 文件的真实位置，做了三次对照实验，最后弄清楚了 `up`、`run`、`restart` 和 `-d` 的分工。

| 我怎么试的 | 当天看到什么 | 复习时看哪里 |
| --- | --- | --- |
| 删除并重建测试容器 | 三个文件里只剩 `/data/b.txt` | [第 2 节，卷与可写层](#volume-lab) |
| 给测试容器设置 0.5 个 CPU 后压测 | `docker stats` 约 49%～50% | [第 3 节，资源配额](#cpu-lab) |
| 改环境变量后先 `restart`，再 `up -d` | 第一次版本和 ID 都没变，第二次都变了 | [第 4 节，Compose 的重建条件](#compose-lab) |

> **复现环境**　ECS 的 Bash，已安装 Docker、Compose V2，已拉取 `nginx:stable-alpine`。第 2、3 节在同一终端连续做，第 4 节可以独立做。历史名称只用来对照，复现实验用新的容器、卷和项目名，不动之前的 `erge-test`、`erge-data` 和公网 Nginx。

## 1. 12:52 · Docker 到底把文件放在哪里？

**当天查过的内容 · ECS**　下面按排查顺序整理。需要正在运行的 `nginx`，读取 `/proc` 时使用有权限的宿主机终端。

```bash
docker info | grep -E 'Storage Driver|Docker Root Dir|driver-type'
docker inspect -f '{{json .GraphDriver}}' nginx
docker inspect -f '{{range .Mounts}}{{println .Type .Source "->" .Destination "RW=" .RW}}{{end}}' nginx
```

**当天实测**　存储驱动是 `overlayfs`，使用 containerd snapshotter，Docker 根目录是 `/var/lib/docker`。`.GraphDriver` 返回 `null`。三个 Bind Mount 的宿主机源目录都在 `/opt/docker/nginx` 下，分别为 `conf.d`、`html`、`certs`，均为只读。

**我问**　这些知识都是现在应该掌握的吗？感觉挖得有点深，看到快照目录有些迷糊了。

**当时的回答**　日常先掌握三件事。找 Nginx 首页就看 `.Mounts`，找命名卷就看 `docker volume inspect`，判断能否删除容器就看数据写在哪一层。下面的快照编号只在排查底层存储时用得到，复习可以直接跳到第 2 节。

<details>
<summary>选读 · GraphDriver 是 null，当时怎么继续查的？</summary>

先动态取得当前 PID。那天的 PID 是 27047，容器重启后可能改变。

```bash
pid=$(docker inspect -f '{{.State.Pid}}' nginx)
printf '宿主机上的容器主进程 PID = %s\n' "$pid"
ls -ld "/proc/$pid/root/"
awk '$5 == "/" && / - overlay / {print}' "/proc/$pid/mountinfo"
```

当天看到 `lowerdir` 指向 14、11、10、9、8、7、6、5、4 号快照，`upperdir` 指向 `/var/lib/containerd/io.containerd.snapshotter.v1.overlayfs/snapshots/15/fs`，`workdir` 指向 `snapshots/15/work`。这些编号仅用于描述当时的运行现场。

镜像下层可共享。修改来自下层的普通文件时，OverlayFS 通常先将其复制到可写上层再写入，这就是写时复制。已经单独挂载的首页走 Bind Mount，查它不需要进入快照目录。不要直接修改运行时管理的文件。

</details>

<a name="volume-lab"></a>

## 2. 14:12–15:02 · 三个文件，删除容器后还剩几个？

**当天执行过的卷命令**　当时先用 `docker volume ls` 查看，再用 `docker volume create erge-data` 创建卷，最后执行 `docker volume inspect erge-data`。卷列表里还有 `zkbTestData`。新卷的 Mountpoint 为 `/var/lib/docker/volumes/erge-data/_data`，初看为空。

**当时给出的实验设计**　把 `erge-data` 挂到 `/data`，再挂一个 16 MiB 的 tmpfs 到 `/memory`。分别写入 `/a.txt`、`/data/b.txt`、`/memory/c.txt`。当天我反馈，删除并重建容器后只剩 `/data/b.txt`。

### 2.1 新建隔离的测试对象

**复现 · ECS**　整段在同一个 Bash 窗口里执行。下文的函数只在当前窗口有效。网络端口无需发布。

```bash
tag="study21-$(date +%s)-$$"
box="$tag-box"
vol="$tag-data"
image=nginx:stable-alpine
printf '容器=%s  卷=%s\n' "$box" "$vol"
docker volume create "$vol"
docker volume inspect -f '{{.Mountpoint}}' "$vol"

start_study_box() {
  docker run -d --name "$box" \
    --mount "type=volume,src=$vol,dst=/data" \
    --tmpfs /memory:size=16m "$image"
}

show_study_files() {
  docker exec "$box" sh -c '
    for f in /a.txt /data/b.txt /memory/c.txt; do
      if test -f "$f"; then echo "有 $f"; else echo "无 $f"; fi
    done'
}

start_study_box
docker inspect -f '{{.Id}}' "$box"
```

先确认最后一行能输出容器 ID。如果创建失败，停下来查错误，避免继续执行后续删除命令。

### 2.2 只改变一个条件，先重启再重建

```bash
docker exec "$box" sh -c '
  echo layer > /a.txt
  echo volume > /data/b.txt
  echo tmpfs > /memory/c.txt'
show_study_files
```

应当三个文件都存在。先做一次重启，作为补充对照。

```bash
docker restart "$box"
docker inspect -f '{{.Id}}' "$box"
show_study_files
```

此时 ID 应保持不变。接下来仅移除本次创建的临时容器，保留卷，再挂回同一个卷。下面的 `&&` 让前一步失败时停止后面的动作。

```bash
docker stop "$box" && docker rm "$box" && start_study_box
docker inspect -f '{{.Id}}' "$box"
show_study_files
docker exec "$box" cat /data/b.txt
```

| 文件 | 写入后 | 仅重启的预期 | 删除重建后的当天实测 |
| --- | --- | --- | --- |
| `/a.txt`，可写层 | 有 | 有 | 无 |
| `/data/b.txt`，命名卷 | 有 | 有 | 有 |
| `/memory/c.txt`，tmpfs | 有 | 无 | 无 |

**为什么会这样？**　容器名字能重复使用，ID 标识具体的容器。重启保留可写层，停止会让 tmpfs 中的数据消失。重建时可写层换了，挂回的卷仍是同一个，所以能再次读到 `volume`。

如果 `b.txt` 也没有了，先执行 `docker inspect -f '{{json .Mounts}}' "$box"`，核对卷名和目标路径，别急着新建第二个卷。

<a name="cpu-lab"></a>

## 3. 15:34–15:48 · 0.5 个 CPU，到底是整机的百分之几？

**当天测了什么**　`nproc` 为 2，`free -h` 显示总内存约 1.7 GiB、可用约 1.2 GiB、Swap 约 2 GiB。初次验机时 Swap 为 0，这是不同时间的读数。Docker 使用 Cgroups v2 和 systemd。

当时执行的是 `docker update --cpus="0.5" --memory="128m" --memory-swap="128m" erge-test`。下面会把容器名换成这次临时创建的 `"$box"`。

**仅复习本节时**　从[第 2.1 步](#volume-lab)建好本次测试容器即可，跳过写三个文件的部分。不要把 `$box` 换成线上容器。

### 3.1 先测空闲，再制造短时负载

```bash
nproc
free -h
docker info | grep -E 'Cgroup Driver|Cgroup Version'
docker update --cpus="0.5" --memory="128m" --memory-swap="128m" "$box"
docker stats --no-stream "$box"
```

**当天空闲读数**　CPU 为 0.00%，内存为 `3.301MiB / 128MiB`，占比约 2.58%。128 MiB 是上限。`--memory-swap` 表示内存和交换空间的总额度，两项都为 128 MiB 时，在支持限制的系统上容器没有额外的 Swap 额度。

**补充复现**　下面只让测试容器中的一个进程忙约 15 秒。先确认容器有 `timeout`。若上面的配额设置失败或提示不支持 CPU 配额，跳过负载步骤。

```bash
docker exec "$box" sh -c 'command -v timeout' &&
  docker exec -d "$box" timeout -s KILL 15 sh -c 'while :; do :; done'
docker stats "$box"
```

看几次刷新，按 Ctrl+C 退出观察。负载有自己的 15 秒时限，退出 `stats` 只会停止显示。稍后可用 `docker stats --no-stream "$box"` 检查 CPU 是否回落。

**我反馈**　CPU 一直在 49%～50% 左右。

**当时的回答**　Docker 在 Linux 上按逻辑 CPU 累计用量，一个逻辑 CPU 持续满载约为 100%。0.5 个 CPU 的时间配额对应约 50%，折算到这台双核机器约占总容量的 25%。这项限制没有把程序固定在某一个核心。当天没有做出内存耗尽的实测结论。

### 3.2 清理本次临时资源

确认前面打印出的容器名和卷名都以本次 `study21-` 开头。最后一行会删除本次练习卷中的 `b.txt`，想留作后续观察可以跳过最后一行。

```bash
printf '只清理 %s 和 %s\n' "$box" "$vol"
docker stop "$box" && docker rm "$box"
docker volume rm "$vol"
```

<a name="compose-lab"></a>

## 4. 16:45 · 改了 APP_VERSION，为什么 restart 后没生效？

**我问**　重启之后版本号和容器 ID 没变，执行 `docker compose up -d` 后两者都变了。这个 `up` 背后到底做了什么？

**当时的回答**　这里的 `up` 可以理解成“让这一组服务运行起来”。把 `compose.yaml` 看成你想要的配置，把当前容器看成已经创建好的实例。`restart` 停止再启动这个实例，创建时写入的环境变量还在。`up` 会比较配置与已有实例，需要时重建，没有相关变化时通常复用。

### 4.1 建一个独立项目

当时示例使用 `/opt/docker/compose-test` 和 `erge-compose-test`。下面改用新目录和独立项目名，避免误操作现有 Nginx。请在同一 Bash 窗口执行完第 4 节。

```bash
work=$(mktemp -d /tmp/compose21.XXXXXXXX)
project="studycompose-$(date +%s)-$$"
printf '项目=%s  目录=%s\n' "$project" "$work"
```

确认打印了新的临时目录，再写测试配置。函数显式指定项目与文件，当前目录不影响它选中哪个项目。

```bash
cat > "${work:?请先创建独立测试目录}/compose.yaml" <<'YAML'
services:
  app:
    image: nginx:stable-alpine
    environment:
      APP_VERSION: "1.0.0"
YAML

study_compose() {
  docker compose -p "$project" -f "$work/compose.yaml" "$@"
}

show_study_version() {
  study_compose exec -T app printenv APP_VERSION
  study_compose ps -q app
}

study_compose config
study_compose up -d
study_compose ps
show_study_version
```

记下 `1.0.0` 和第一次容器 ID。这里的 `APP_VERSION` 是练习用的环境变量，Nginx 镜像本身没有升级。

### 4.2 分别执行 restart 和 up

```bash
sed -i 's/APP_VERSION: "1\.0\.0"/APP_VERSION: "2.0.0"/' "${work:?请先创建独立测试目录}/compose.yaml"
study_compose config | grep APP_VERSION
study_compose restart app
show_study_version
```

此时展开的配置里已经是 `2.0.0`，运行中的容器仍是 `1.0.0`。接着再比较两次 `up`。

```bash
study_compose up -d
show_study_version
study_compose up -d
show_study_version
```

| 对照 | 容器内版本 | 容器 ID |
| --- | --- | --- |
| 首次启动 | 1.0.0 | A |
| 改文件后 restart | 1.0.0 | A |
| 改文件后首次 up -d | 2.0.0 | B |
| 不再修改，再执行 up -d | 2.0.0 | 通常仍为 B |

A、B 是便于对照的代号。当时反馈的是重启后两项都没变，应用配置后两项都变了。最后一行是新增的复习对照。若结果不同，先核对 `study_compose config`、项目名和观察的容器。

<a name="detach"></a>

## 5. 16:59–17:52 · 从一条 up 命令追问到前后台

**我问**　不用 Compose 的时候，是不是就没有 `docker up` 这种写法？

**答**　单容器通常用 `docker run` 从镜像创建并启动，用 `docker start` 启动已有的停止容器。Compose 里的 `up` 面向项目，负责创建或协调服务。`docker compose run --rm nginx nginx -t` 则是借服务配置临时跑一次检查。

**我问**　`-d` 到底让谁进入后台？是不是主要看这个终端还能不能继续敲命令？

**答**　这是最直观的区别。`docker compose up` 默认让客户端附着在终端显示服务日志，Ctrl+C 通常会停止服务。`up -d` 在启动后让客户端返回，容器继续由 Docker 管理。可以用下面的练习分清“结束看日志”和“停止服务”。

```bash
study_compose logs -f app
```

按 Ctrl+C 后再执行下一段。第一条应仍能看到运行中的服务。

```bash
study_compose ps
study_compose stop
study_compose ps -a
study_compose start
show_study_version
```

**我问**　Compose 明明是一条指令，怎么又叫客户端？`curl` 也是吗？

**答**　命令行是操作方式，客户端是它在通信中扮演的角色。`docker compose` 向 Docker 守护进程发请求，`curl` 可以向 HTTP 服务发请求。`cd` 是 Shell 内建命令，自己就能完成工作。

**我还问**　常见哪些命令也能区分前后台？

**答**　像 `dotnet App.dll`、`python3 app.py`、`node app.js`，直接启动通常会在前台运行。要练习 Shell 的后台作业，用 `sleep` 最方便。

**补充练习**　前台程序通常占用当前终端。`&` 由 Shell 处理，`-d` 的具体含义由程序定义，两者不能随意互换。

```bash
sleep 2
sleep 10 &
jobs
wait "$!"
```

第一条要等两秒。第二条会立即交还提示符，`jobs` 可以看到后台作业，最后一条等待刚才的作业结束。

### 清理独立 Compose 项目

```bash
study_compose down &&
  rm -- "${work:?请检查实验目录}/compose.yaml" &&
  rmdir -- "$work"
unset -f study_compose show_study_version
```

这里用 `down` 移除临时项目容器和项目网络。`stop` 会保留容器。日常项目中的外部网络和默认情况下的命名卷会保留。不要给其他项目随手加上 `-v`。

**下一次**　用 `ss`、`docker ps` 和安全组三份证据，判断三个容器都写着 80 时，浏览器究竟该连哪个端口。

**查阅**　[Docker 卷](https://docs.docker.com/engine/storage/volumes/) · [资源配额](https://docs.docker.com/engine/containers/resource_constraints/) · [Compose restart](https://docs.docker.com/reference/cli/docker/compose/restart/) · [Compose up](https://docs.docker.com/reference/cli/docker/compose/up/)

---

[← 12 月 20 日](2026-12-20-Nginx只读挂载与文件持久化实验.md) · [笔记目录](../../README.md) · [12 月 22 日 →](2026-12-22-ECS安全组与SSH访问控制.md)
