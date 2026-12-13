#!/bin/sh
# 佛山大学校园网自动登录（Linux / macOS / WSL）

BASE_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CONFIG="$BASE_DIR/config.ini"
LOG_DIR="$BASE_DIR/logs"
LOG_FILE="$LOG_DIR/login.log"
TASK_TAG="fosu-net-login"
PORTAL_HOST="10.10.9.4"
PROBE_URL="http://www.msftconnecttest.com/redirect"

log() {
    _line="$(date '+%Y-%m-%d %H:%M:%S') [${2:-INFO}] $1"
    mkdir -p "$LOG_DIR"
    if [ -f "$LOG_FILE" ] && [ "$(wc -c < "$LOG_FILE")" -gt 1048576 ]; then
        mv -f "$LOG_FILE" "$LOG_DIR/login.log.1"
    fi
    printf '%s\n' "$_line" >> "$LOG_FILE"
    printf '%s\n' "$_line"
}

get_cfg() {
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\(.*\)$/\1/p" "$CONFIG" 2>/dev/null | head -n 1 | tr -d '\r'
}

require_config() {
    if [ ! -f "$CONFIG" ]; then
        log "未找到配置文件：$CONFIG（请复制 config.example.ini 为 config.ini 并填写账号密码）" ERROR
        exit 1
    fi
}

get_interval() {
    _interval=$(get_cfg INTERVAL)
    case "$_interval" in
        ''|*[!0-9]*) _interval=5 ;;
    esac
    if [ "$_interval" -lt 1 ] || [ "$_interval" -gt 1440 ]; then
        log "config.ini 中的 INTERVAL 必须是 1-1440 之间的整数（单位：分钟）" ERROR
        exit 1
    fi
    printf '%s' "$_interval"
}

do_login() {
    require_config
    command -v python3 >/dev/null 2>&1 || { log "需要 python3 才能加密密码" ERROR; exit 1; }

    FOSU_USERID="$(get_cfg USERID)" \
    FOSU_PASSWORD="$(get_cfg PASSWORD)" \
    FOSU_SERVICE="$(get_cfg SERVICE)" \
    FOSU_PORTAL_HOST="$PORTAL_HOST" \
    FOSU_PROBE_URL="$PROBE_URL" \
    FOSU_LOG_FILE="$LOG_FILE" \
    python3 - <<'PYEOF'
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime

HOST = os.environ['FOSU_PORTAL_HOST']
PROBE = os.environ['FOSU_PROBE_URL']
USERID = os.environ['FOSU_USERID']
PASSWORD = os.environ['FOSU_PASSWORD']
SERVICE = os.environ.get('FOSU_SERVICE', '')
LOG_FILE = os.environ['FOSU_LOG_FILE']
UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'
SAFE = "!~*'()"


def log(message, level='INFO'):
    line = '%s [%s] %s' % (datetime.now().strftime('%Y-%m-%d %H:%M:%S'), level, message)
    try:
        os.makedirs(os.path.dirname(LOG_FILE), exist_ok=True)
        if os.path.exists(LOG_FILE) and os.path.getsize(LOG_FILE) > 1048576:
            os.replace(LOG_FILE, LOG_FILE + '.1')
        with open(LOG_FILE, 'a', encoding='utf-8') as handle:
            handle.write(line + '\n')
    except OSError:
        pass
    print(line)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def probe():
    request = urllib.request.Request(PROBE, headers={'User-Agent': UA})
    try:
        with OPENER.open(request, timeout=10) as response:
            return response.status, None
    except urllib.error.HTTPError as error:
        return error.code, error.headers.get('Location')
    except Exception:
        return None, None


def post(method, body):
    url = 'http://%s/eportal/InterFace.do?method=%s' % (HOST, method)
    request = urllib.request.Request(url, data=body.encode('utf-8'), method='POST', headers={
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'Referer': 'http://%s/eportal/index.jsp' % HOST,
        'User-Agent': UA,
    })
    with OPENER.open(request, timeout=10) as response:
        return response.read().decode('utf-8')


def query_value(query_string, name):
    for pair in query_string.split('&'):
        parts = pair.split('=', 1)
        if parts[0] == name:
            return parts[1] if len(parts) > 1 else ''
    return None


def encode_twice(value):
    return urllib.parse.quote(urllib.parse.quote(value, safe=SAFE), safe=SAFE)


# eportal 的前端 JS 用的是无填充裸 RSA 分块加密，不是标准 RSA padding，
# 这里按 security.js 的 RSAUtils.encryptedString 逐位复刻。
def encrypt(plain, modulus_hex, exponent_hex):
    m = int(modulus_hex, 16)
    e = int(exponent_hex, 16)
    high = (len(modulus_hex) + 3) // 4 - 1
    while high > 0:
        end = len(modulus_hex) - high * 4
        start = max(end - 4, 0)
        if int(modulus_hex[start:start + min(end, 4)], 16) != 0:
            break
        high -= 1
    chunk_size = 2 * high
    codes = [ord(ch) for ch in plain]
    while len(codes) % chunk_size != 0:
        codes.append(0)
    blocks = []
    for i in range(0, len(codes), chunk_size):
        block = 0
        for j in range(chunk_size // 2):
            digit = codes[i + 2 * j] + (codes[i + 2 * j + 1] << 8)
            if digit:
                block += digit << (16 * j)
        text = format(pow(block, e, m), 'x')
        blocks.append(text.rjust(((len(text) + 3) // 4) * 4, '0'))
    return ' '.join(blocks)


def main():
    _, location = probe()
    if not (location and HOST in location):
        log('网络正常，无需登录')
        return 0

    if '?' not in location:
        log('重定向地址缺少 queryString：%s' % location, 'ERROR')
        return 1
    query_string = location.split('?', 1)[1]
    log('检测到未登录，开始认证')

    info = json.loads(post('pageInfo', 'queryString=' + urllib.parse.quote(query_string, safe=SAFE)))
    modulus = info.get('publicKeyModulus')
    exponent = info.get('publicKeyExponent')
    if not modulus or not exponent:
        log('pageInfo 未返回 RSA 公钥', 'ERROR')
        return 1

    mac = query_value(query_string, 'mac') or '111111111'
    cipher = encrypt((PASSWORD + '>' + mac)[::-1], modulus, exponent)

    body = ('userId=%s&password=%s&service=%s&queryString=%s'
            '&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=true') % (
        encode_twice(USERID), encode_twice(cipher), encode_twice(SERVICE), encode_twice(query_string))

    result = json.loads(post('login', body))
    if result.get('result') == 'success':
        log('登录成功：%s' % USERID)
        return 0
    log('登录失败：%s' % result.get('message'), 'ERROR')
    return 1


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as error:
        log(str(error), 'ERROR')
        sys.exit(1)
PYEOF
}

install_task() {
    require_config
    if [ "$(get_cfg AUTO_LOGIN)" != "1" ]; then
        log "config.ini 中 AUTO_LOGIN 不为 1，已拒绝安装后台任务" ERROR
        exit 1
    fi
    _interval=$(get_interval)
    _entry="*/$_interval * * * * cd '$BASE_DIR' && ./login.sh $TASK_TAG"
    ( crontab -l 2>/dev/null | grep -vF "$TASK_TAG"; printf '%s\n' "$_entry" ) | crontab -
    log "已安装定时任务，每 $_interval 分钟检测一次（crontab）"
}

uninstall_task() {
    ( crontab -l 2>/dev/null | grep -vF "$TASK_TAG" ) | crontab - 2>/dev/null
    log "已删除定时任务"
}

status_task() {
    if crontab -l 2>/dev/null | grep -qF "$TASK_TAG"; then
        echo "定时任务已安装："
        crontab -l 2>/dev/null | grep -F "$TASK_TAG"
    else
        echo "定时任务未安装"
    fi
}

case "${1:-}" in
    install)   install_task ;;
    uninstall) uninstall_task ;;
    status)    status_task ;;
    '')        do_login ;;
    *)         echo "用法：$0 [install|uninstall|status]"; exit 1 ;;
esac
