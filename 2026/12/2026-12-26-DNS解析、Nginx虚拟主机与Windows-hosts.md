# 12 月 26 日 · 同一个 IP、同一个端口，怎么打开三个网站？

2026 年 12 月 26 日 · 第九阶段第 1～3 课 · DNS、HTTP Host 与 Nginx 虚拟主机

**今天做到哪了**　一个 Nginx 容器继续使用原来的 `8088:80`。在 ECS 上只改 HTTP 的 `Host`，五次请求分别拿到了三个站点和两次默认首页。在 Windows 写入本机 hosts 后，浏览器也能分别打开三个站点。还没有配置公共 DNS 或 HTTPS。

[三次 curl](#curl) · [Clash 和 DNS](#dns) · [容器路径与主配置](#config) · [复现三个站点](#sites) · [五次实测](#verify) · [Windows 浏览器](#windows) · [下次接着做](#next)

<a name="curl"></a>

## 1. 先分清域名、IP 和端口

**当天执行 · ECS**　此时还只有原来的首页。

```bash
curl -v --noproxy '*' http://127.0.0.1:8088/
curl -v --noproxy '*' --resolve www.erge.test:8088:127.0.0.1 http://www.erge.test:8088/
curl -v --noproxy '*' --resolve www.erge.test:80:127.0.0.1 http://www.erge.test/
```

| 请求 | 实际连接 | 当天结果 |
| --- | --- | --- |
| 直接用 IP | `127.0.0.1:8088` | 200，标题「二哥的服务器」，993 字节 |
| 用域名并写 8088 | `127.0.0.1:8088` | 200，同一个页面，Host 变成 `www.erge.test:8088` |
| 用域名省略端口 | `127.0.0.1:80` | `Connection refused`，没有收到 HTTP 响应 |

**为什么域名已经解析成功，还是连不上？**　`--resolve` 给这次 curl 指定「主机名和端口对应哪个 IP」。HTTP URL 省略端口时默认连接 80。宿主机发布的是 8088，容器内部才监听 80。第三次失败发生在 TCP 建连阶段，Nginx 还没有机会判断 Host。

重做时第二条会打开「二哥的个人主页」。这正好能看出增加虚拟主机前后的区别。

<a name="dns"></a>

## 2. Windows 为什么查到了 198.18 开头的地址？

**当天执行 · Windows PowerShell 5.1**　分别在 Clash 开启和关闭后查看解析结果。

```powershell
nslookup www.baidu.com
nslookup www.aliyun.com
Resolve-DnsName www.baidu.com -Type A
Get-DnsClientServerAddress |
    Where-Object { $_.ServerAddresses.Count -gt 0 } |
    Format-Table InterfaceAlias, InterfaceIndex, ServerAddresses -AutoSize
netsh interface ipv4 show dnsservers name="WLAN"
```

| 观察项 | 开启 Clash | 关闭 Clash 后 |
| --- | --- | --- |
| nslookup 显示的 DNS | UnKnown，IPv6 地址 | dns.google，8.8.8.8 |
| 百度 | `198.18.1.85`，TTL 1 秒 | CNAME 别名链，最终得到两个 IPv4 地址 |
| 阿里云 | `198.18.1.11`，TTL 1 秒 | 别名指向 `www.aliyun.com.a2.initaq.com`，返回多个地址 |

前一组结果符合 Clash 的 Fake-IP 特征。关闭后，WLAN 静态配置显示 `8.8.8.8` 和 `114.114.114.114`。当天百度的 A 查询经过 `www.a.shifen.com`、`www.wshifen.com`，两条 CNAME 的剩余 TTL 都是 9 秒，最终 A 记录剩余 193 秒。不同记录可以各自缓存，重新查询时地址和 TTL 都可能变化。

**每次访问网页都要跑到大洋彼岸吗？**　浏览器可能复用已有连接或缓存。需要查询时，递归解析器也可能已经缓存了答案。Google 公共 DNS 使用 Anycast，同一地址可以由不同地点提供服务。网页内容随后通过与网站的连接传输。能查询 Google 公共 DNS，不能据此判断 Google 搜索等其他服务的可达性。

```powershell
nslookup -debug -type=TXT test.dns.google.com. 8.8.8.8
ping 8.8.8.8
ping 114.114.114.114
ping 223.5.5.5
```

TXT 返回 `Thanks for using Google Public DNS.`。三组 ping 分别为平均 49 ms、两次超时后手动停止、平均 12 ms。ping 反映 ICMP 往返情况，无法据此定位机房、测出 DNS 查询耗时或断定 DNS 服务故障。

### 根、顶级域和权威服务器

```powershell
Resolve-DnsName -Name "." -Type NS
# 本机上面一条报 ERROR_INVALID_DATA，改用下一条成功
nslookup -type=NS . 8.8.8.8
Resolve-DnsName -Name "com." -Type NS
Resolve-DnsName -Name "baidu.com" -Type NS
Resolve-DnsName -Name "aliyun.com" -Type NS
```

当天分别查到 13 个根服务器名称、13 个 .com NS 名称、5 个百度 NS 和 3 个阿里云 NS。13 个根名称可以对应分布在多地的众多实例。NS 表示谁负责该区域，CNAME 表示别名，A 和 AAAA 分别给出 IPv4 和 IPv6 地址。这里查的是各级 NS 记录，没有抓取递归解析器的实际查询过程。

<a name="config"></a>

## 3. 同一个 Nginx，为什么一会儿在 /etc，一会儿在 /usr/share？

**当天查看 · ECS**

```bash
cd /opt/docker/nginx
cat compose.yaml
cat conf.d/*.conf
ls -la html/
docker exec nginx cat /etc/nginx/nginx.conf
docker exec nginx ls -la /etc/nginx/
```

先看 Compose 的 `volumes`。冒号左边是宿主机路径，右边是容器路径，`ro` 限制容器对挂载内容的写入。三个站点共用名为 `nginx` 的容器，接入已有的 `server-net`。

| 宿主机，相对 /opt/docker/nginx | nginx 容器内 | 用途 |
| --- | --- | --- |
| `./conf.d` | `/etc/nginx/conf.d` | 站点配置 |
| `./html` | `/usr/share/nginx/html` | 首页和三个子目录 |
| `./certs` | `/etc/nginx/certs` | 预留证书目录 |

**路径记不住怎么办？**　先看挂载，再看 Nginx 的 `include` 和 `root`。`/etc` 常放配置，`/usr/share` 常放与 CPU 架构无关的资源。镜像带有主配置 `/etc/nginx/nginx.conf`，本次只挂载了其中引用的子目录。网站根目录可以自行指定，只要容器里的 Worker 能读到它。

### 主配置速查

| 当天看到的指令 | 它决定什么 |
| --- | --- |
| `user nginx` | Worker 以哪个用户运行。排查 403 时要看文件读取权限和上级目录的进入权限 |
| `worker_processes auto` | 尝试按可用 CPU 数量设置 Worker。实际数量看进程列表 |
| `events { worker_connections 1024; }` | 每个 Worker 的连接上限，包含后端连接，也受文件描述符限制。不能直接换算成用户数或 QPS |
| `error_log /var/log/nginx/error.log notice` | 记录 notice 及更严重的运行事件 |
| `pid /run/nginx.pid` | 记录 Master 的进程号，发送重载信号时会用到 |
| `include /etc/nginx/mime.types` | 按文件扩展名选择 Content-Type，例如 HTML 对应 text/html |
| `default_type application/octet-stream` | 未匹配媒体类型时的默认值 |
| `log_format main` 和 `access_log /var/log/nginx/access.log main` | 前者定义模板，后者指定写到哪里、用哪个模板 |
| `sendfile on` | 允许内核在适用时直接传输文件数据，减少经用户空间复制 |
| `#tcp_nopush on` 和 `#gzip on` | 两行都被注释，分别涉及 TCP 发送优化和响应压缩 |
| `keepalive_timeout 65` | HTTP 请求结束后，服务端等待连接复用的空闲时间约 65 秒。客户端也能提前关闭。这条指令不限制 API 执行时长 |
| `include /etc/nginx/conf.d/*.conf` | 在 http 内引入匹配文件，子文件直接写 server 块 |

**访问日志怎么看？**　`$remote_addr` 是 Nginx 识别的对端地址，`$remote_user` 是认证用户名，`$time_local` 是本地时间，`$request` 包含方法、目标和协议，`$status` 是响应码，`$body_bytes_sent` 不包含响应头。后面还记录 Referer、User-Agent 和 X-Forwarded-For。转发头可能由客户端填写，判断来源需要可信代理配置。当前模板没有单列 `$host`，三个站点都请求 `/` 时，仅凭请求行很难分辨站点。

**能叫 aaa.conf 吗？**　可以。只要匹配 `*.conf` 就会被引入。未指定默认站点时，同一监听地址和端口下最先加载的 server 会兜底。显式设置 `default_server` 就不必依赖文件顺序。`server_name _` 中的下划线没有通配含义。

**复习时按需检查**

```bash
docker exec nginx which nginx
docker exec nginx nginx -V 2>&1 | tr ' ' '\n' | grep path
docker exec nginx ps -ef
docker exec nginx id nginx
docker exec nginx cat /run/nginx.pid
docker exec nginx ls -l /var/log/nginx/
docker exec nginx head -n 25 /etc/nginx/mime.types
docker exec nginx nginx -T
```

`-T` 检查并输出当前磁盘配置。修改后是否已被运行中的进程采用，还要结合重载和实际请求判断。

<a name="sites"></a>

## 4. 在原有站点旁增加三个虚拟主机

**复现 · ECS**　以下按课堂配置整理。已有站点直接跳到[验证](#verify)。HTML 是方便重做的最小示例，保留了实测标题。原来的 `html/index.html` 保持不变。

```bash
cd /opt/docker/nginx
mkdir -p html/erge html/ersao html/blog
test -e html/erge/index.html || printf '%s\n' '<!doctype html><meta charset="utf-8"><title>二哥的个人主页</title><h1>www.erge.test</h1>' > html/erge/index.html
test -e html/ersao/index.html || printf '%s\n' '<!doctype html><meta charset="utf-8"><title>二嫂的个人主页</title><h1>www.ersao.test</h1>' > html/ersao/index.html
test -e html/blog/index.html || printf '%s\n' '<!doctype html><meta charset="utf-8"><title>二哥的技术博客</title><h1>blog.erge.test</h1>' > html/blog/index.html
```

先备份原配置。下面的替换适用于原来只有一行 `listen 80;` 的 default.conf。已有其他默认站点时先核对，避免重复声明。

```bash
mkdir -p backups
cp -p conf.d/default.conf "backups/default.conf.$(date +%Y%m%d-%H%M%S)" &&
sed -i 's/listen 80;/listen 80 default_server;/' conf.d/default.conf
cat conf.d/default.conf
```

新建 `conf.d/vhosts.conf`。已有同名文件时先比较内容，重定向会覆盖它。`'EOF'` 保证 Shell 原样写入 `$uri`。

```bash
cat > conf.d/vhosts.conf << 'EOF'
server {
    listen 80;
    server_name www.erge.test;

    root /usr/share/nginx/html/erge;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}

server {
    listen 80;
    server_name www.ersao.test;

    root /usr/share/nginx/html/ersao;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}

server {
    listen 80;
    server_name blog.erge.test;

    root /usr/share/nginx/html/blog;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}
EOF
```

以 `http://www.erge.test:8088/images/logo.png?id=123` 为例，Docker 把连接转给容器的 80 端口。Nginx 在对应的监听地址和端口下根据 Host 选中 `www.erge.test`。`location /` 匹配路径，`$uri` 是 `/images/logo.png`，查询参数不参与文件名拼接。`root` 加上路径得到 `/usr/share/nginx/html/erge/images/logo.png`。

`try_files` 依次检查文件和目录，均不存在就返回 404。请求目录时，`index index.html` 指定首页文件。以后部署 Vue History 路由时再考虑用 `/index.html` 兜底。

**目录边界**　默认站点根目录仍是三个目录的父目录。通过默认站点访问 `/erge/` 等路径也可能读到相同文件。分域名展示不能代替访问控制，这里只放公开练习页面。

<a name="verify"></a>

## 5. 只改 Host，验证五次请求

**当天执行 · ECS**

```bash
docker exec nginx nginx -t &&
docker exec nginx nginx -s reload
```

配置检查输出 `syntax is ok` 和 `test is successful`。随后出现 `signal process started`，表示发出了重载信号。下面的页面标题证明新规则确实生效。

```bash
for domain in www.erge.test www.ersao.test blog.erge.test unknown.erge.test 127.0.0.1
do
    echo "========== $domain =========="
    curl --noproxy '*' -sS -H "Host: $domain:8088" http://127.0.0.1:8088/ |
        grep '<title>'
done
```

| Host 中的主机名 | 当天返回的 title | 判断 |
| --- | --- | --- |
| `www.erge.test` | 二哥的个人主页 | 命中 `erge/index.html` |
| `www.ersao.test` | 二嫂的个人主页 | 命中 `ersao/index.html` |
| `blog.erge.test` | 二哥的技术博客 | 命中 `blog/index.html` |
| `unknown.erge.test` | 二哥的服务器 | 未匹配，默认站点接收 |
| `127.0.0.1` | 二哥的服务器 | IP 访问仍显示原首页 |

五次连接的地址都是 `127.0.0.1:8088`，请求行都是 `GET / HTTP/1.1`。`unknown.erge.test` 只出现在请求头里，因此无须能解析这个名字。这里验证的是站点选择，没有测试公共 DNS。

<a name="windows"></a>

## 6. 在 Windows 浏览器里直接输入域名

**复现 · Windows PowerShell**　当天关闭 Clash 后继续实验。这里的 `127.0.0.1` 指 Windows 自己，hosts 要写 ECS 公网 IPv4。先查看原文件，再以管理员权限打开。

```powershell
Get-Content "$env:SystemRoot\System32\drivers\etc\hosts"
Start-Process notepad.exe -ArgumentList "$env:SystemRoot\System32\drivers\etc\hosts" -Verb RunAs
```

保留原有内容，检查有没有同名旧记录。把示例地址 `192.0.2.10` 换成真实公网 IPv4。hosts 只写地址和名称，端口留在浏览器 URL 中。

```text
# ECS 学习环境
192.0.2.10    www.erge.test
192.0.2.10    www.ersao.test
192.0.2.10    blog.erge.test
```

保存后在管理员 PowerShell 中验证。

```powershell
ipconfig /flushdns
foreach ($name in 'www.erge.test','www.ersao.test','blog.erge.test') {
    Write-Output $name
    [System.Net.Dns]::GetHostAddresses($name)
}
Test-NetConnection www.erge.test -Port 8088
```

**为什么不用 nslookup 验证 hosts？**　它直接问 DNS 服务器。验证这台电脑的本地映射，用系统解析接口和浏览器更合适。端口连通只能说明 TCP 能建立连接，最后还要看页面内容。

**当天确认**　Windows 本地验证结果符合预期，浏览器分别打开了下面三个页面。

| 浏览器地址 | 看到的站点 |
| --- | --- |
| `http://www.erge.test:8088/` | 二哥的个人主页 |
| `http://www.ersao.test:8088/` | 二嫂的个人主页 |
| `http://blog.erge.test:8088/` | 二哥的技术博客 |

这些映射只配置在本机。换一台设备不会自动生效。撤销时删除本次添加的三行，再刷新本地解析缓存即可。

<a name="next"></a>

## 下次从这里继续

**已完成**　ECS 的五次 Host 验证和 Windows 三站点访问均成功。保留目前的页面、端口和 hosts 映射。

**待做**　DNS 与 HTTP Host 的对比实验。下次先预测「连接到哪台机器」和「显示哪个站点」，再用实际请求核对。今天停在这里，无需重建容器。之后进入正向代理与反向代理。

[上一节 · 12 月 24 日](2026-12-24-Docker网络模式、DNAT与TCP抓包.md) · [笔记目录](../../README.md)
