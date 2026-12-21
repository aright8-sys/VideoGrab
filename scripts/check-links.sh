#!/bin/bash
# 端到端链接巡检脚本：逐条解析 URL 并拉取默认清晰度前 64KB（不落盘），抓「能解析但下不了」的改版故障。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
LINKS_FILE="${1:-${ROOT_DIR}/samples/links.txt}"

if [ ! -f "${LINKS_FILE}" ]; then
    echo "找不到链接清单：${LINKS_FILE}"
    echo "请先创建 ${ROOT_DIR}/samples/links.txt（每行一个 URL，支持 # 注释），或传入文件路径："
    echo "  ./scripts/check-links.sh path/to/links.txt"
    exit 1
fi

find_ytdlp() {
    local candidates=(
        "${ROOT_DIR}/Resources/bin/yt-dlp"
        "${HOME}/Library/Application Support/VideoGrab/bin/yt-dlp"
    )
    for c in "${candidates[@]}"; do
        if [ -x "${c}" ]; then
            echo "${c}"
            return 0
        fi
    done
    if command -v yt-dlp >/dev/null 2>&1; then
        command -v yt-dlp
        return 0
    fi
    return 1
}

YTDLP="$(find_ytdlp || true)"
if [ -z "${YTDLP}" ]; then
    echo "错误：找不到 yt-dlp。请先执行 ./build-app.sh 或安装 yt-dlp。"
    exit 1
fi

detect_proxy() {
    if [ "${VG_PROXY+x}" = "x" ]; then
        echo "${VG_PROXY}"
        return 0
    fi
    for port in 7897 7890 7891 1087; do
        if curl -fsS --max-time 3 -x "http://127.0.0.1:${port}" "https://www.gstatic.com/generate_204" >/dev/null 2>&1; then
            echo "http://127.0.0.1:${port}"
            return 0
        fi
    done
    echo ""
}

PROXY="$(detect_proxy)"

extract_host() {
    printf '%s' "$1" | sed -E 's#^[a-zA-Z]+://([^/:?#]+).*#\1#' | tr '[:upper:]' '[:lower:]'
}

is_local_host() {
    case "$1" in
        127.0.0.1|localhost|::1) return 0 ;;
        *) return 1 ;;
    esac
}

is_cn_host() {
    case "$1" in
        bilibili.com|*.bilibili.com|b23.tv|*.b23.tv|\
        xinpianchang.com|*.xinpianchang.com|\
        xiaohongshu.com|*.xiaohongshu.com|xhslink.com|*.xhslink.com|xhs.cn|*.xhs.cn|\
        weixin.qq.com|*.weixin.qq.com|channels.weixin.qq.com|*.channels.weixin.qq.com)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

total=0
passed=0
failed=0

while IFS= read -r raw_line || [ -n "${raw_line}" ]; do
    url="$(printf '%s' "${raw_line}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -z "${url}" ] && continue
    case "${url}" in
        \#*) continue ;;
    esac

    total=$((total + 1))
    host="$(extract_host "${url}")"

    yt_proxy_args=()
    if is_local_host "${host}" || is_cn_host "${host}"; then
        yt_proxy_args=(--proxy "")
    elif [ -n "${PROXY}" ]; then
        yt_proxy_args=(--proxy "${PROXY}")
    fi

    # 让解析器保留实际请求头和临时会话。读够 64 KiB 后关闭管道，忽略预期的 broken pipe。
    bytes="$(
        { "$YTDLP" --ignore-config --no-playlist --no-warnings --quiet --no-progress \
            --socket-timeout 15 --retries 1 --fragment-retries 1 --extractor-retries 1 \
            --downloader native -f "b/bv*/ba" -o - "${yt_proxy_args[@]}" -- "$url" 2>/dev/null || true; } \
            | head -c 65536 | wc -c | tr -d '[:space:]'
    )"
    if [ "${bytes:-0}" -eq 65536 ]; then
        echo "[PASS] $host ($bytes bytes)"
        passed=$((passed + 1))
    else
        echo "[FAIL] $host -> 解析或媒体读取不足 64 KB (${bytes:-0} bytes)"
        failed=$((failed + 1))
    fi
done < "${LINKS_FILE}"

echo "汇总：通过 ${passed} / 总计 ${total}（失败 ${failed}）"
if [ "${total}" -gt 0 ] && [ "${failed}" -eq 0 ]; then
    exit 0
fi
exit 1
