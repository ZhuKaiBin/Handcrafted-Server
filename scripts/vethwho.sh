#!/usr/bin/env bash
# 按宿主机的 veth 行查询运行中的 Docker 容器。
# 直接执行时接受参数或交互输入。在 Bash 中 source 仅加载函数。
vethwho() {
    local input="$*" host link rest peer name pid nic found=0
    [[ -n $input ]] || read -rp '粘贴 veth 信息：' input
    read -r host link rest <<< "$input"
    host=${host%:}
    link=${link%:}
    peer=${link##*@if}

    if [[ ! $host =~ ^[0-9]+$ || ! $link =~ ^veth[[:alnum:]_.-]+@if[0-9]+$ ||
          $(ip -o link show dev "${link%@*}" 2>/dev/null) != "$host: $link:"* ]]; then
        echo '格式有误或接口已变化，请用 ip -o link 重新查看。'
        return 1
    fi

    while read -r name pid; do
        (( pid > 0 )) || continue
        nic=$(nsenter -t "$pid" -n ip -o link show |
            awk -v p="$peer:" -v h="@if$host:$" '$1==p && $2~h {print $2}')
        [[ -n $nic ]] || continue
        echo "容器 ${name#/}  |  宿主机 $host: $link  |  容器内 $peer: ${nic%:}"
        found=1
    done < <(docker ps -q | xargs -r docker inspect -f '{{.Name}} {{.State.Pid}}')

    (( found )) || { echo '未找到匹配的运行中容器，请检查权限和容器状态。'; return 1; }
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    vethwho "$@"
fi
