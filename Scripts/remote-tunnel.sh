#!/usr/bin/env bash
# Companion iOS 远程安全接入统一辅助脚本（方案 A: Cloudflare Tunnel / 方案 B: Tailscale / 方案 C: frp 反代与自测证书导出）
#
# 安全边界：
# - 方案 A / B 均使用权威 CA 签发的正式 HTTPS 证书，100% 满足 Apple ATS 规范，开箱即用；
# - 方案 C 的 export-cert 仅用于开发者个人测试机在系统层面手动信任自签证书，iOS App 本身不含任何绕过证书校验的代码；
# - 本脚本不硬编码任何私有隧道域名、端口或令牌。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CMD="${1:-help}"
shift || true

usage() {
  cat <<EOF
用法:
  sh Scripts/remote-tunnel.sh cloudflare [--port 6322]
      方案 A：启动 Cloudflare Tunnel（免费零域名，自带受信任 CA 证书 HTTPS）。

  sh Scripts/remote-tunnel.sh tailscale [--port 6322] [--check]
      方案 B：启用 Tailscale Serve HTTPS（点对点加密 + Let's Encrypt 正式证书）。

  sh Scripts/remote-tunnel.sh frp-proxy [--listen-port 18779] [--gateway-port 6322] [--map-port 0] [--dsh-proxy-port 0] [--public-base-url https://...]
      方案 C：启动本地回环反代（供 SakuraFrp / 自建 frp / Caddy / Nginx 回源）。
      注：陪伴插件 v7.5.10+ 已内置 /map 代理，默认 --map-port 0 直通 6322；旧版 7.5.9 可传 --map-port 18768。

  sh Scripts/remote-tunnel.sh gen-test-ca <hostname> [output_dir]
      方案 C 自测辅助（推荐）：生成完全符合 Apple iOS 13+ 规范（HT210176）的自测根证书 + 服务器证书链。
      配合关闭 SakuraFrp「自动 HTTPS」+ 反代 --tls-cert/--tls-key 实现 iOS 原生完全信任。

  sh Scripts/remote-tunnel.sh export-cert <host:port> [output_dir]
      方案 C 自测辅助：导出远端证书并校验 SAN 域名与扩展字段。
      仅限个人设备自测，iOS App 本身不包含任何证书绕过逻辑。
EOF
}

cmd_cloudflare() {
  local port=6322
  while [ $# -gt 0 ]; do
    case "$1" in
      --port) port="${2:?}"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
  done
  if ! command -v cloudflared >/dev/null 2>&1; then
    echo "未找到 cloudflared，请先执行: brew install cloudflared" >&2
    exit 1
  fi
  echo "[方案 A · Cloudflare Tunnel] 正在将 http://127.0.0.1:${port} 映射为受信任 HTTPS 隧道..."
  echo "启动后请把终端输出的 https://*.trycloudflare.com 填入陪伴小屋「固定外部地址」，手机端扫一次码即可自动双线切换。"
  exec cloudflared tunnel --url "http://127.0.0.1:${port}" --no-autoupdate
}

cmd_tailscale() {
  local port=6322
  local check_only=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --port) port="${2:?}"; shift 2 ;;
      --check) check_only=1; shift ;;
      *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
  done
  if ! command -v tailscale >/dev/null 2>&1; then
    echo "[方案 B · Tailscale] 当前未安装 tailscale CLI。"
    echo "安装步骤:"
    echo "  1) Mac: brew install --cask tailscale（或在 App Store 安装 Tailscale 并登录）"
    echo "  2) iPhone: App Store 安装 Tailscale 并登录同一账号"
    echo "  3) 在 Tailscale 控制台开启 MagicDNS + HTTPS Certificates"
    echo "  4) 重新执行: sh Scripts/remote-tunnel.sh tailscale --port ${port}"
    exit 0
  fi
  if ! tailscale status >/dev/null 2>&1; then
    echo "[方案 B · Tailscale] Tailscale 已安装但未登录/未连接，请先打开 Tailscale 并登录。" >&2
    exit 1
  fi
  local dns_name
  dns_name="$(tailscale status --json | python3 -c "import json,sys; d=json.load(sys.stdin); print((d.get('Self',{}).get('DNSName') or '').rstrip('.'))")"
  local ts_ip
  ts_ip="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
  echo "[方案 B · Tailscale] 检测到节点: ${dns_name:-未启用MagicDNS} | IP: ${ts_ip:-未知}"
  if [ "$check_only" -eq 1 ]; then
    exit 0
  fi
  tailscale serve --bg "http://127.0.0.1:${port}"
  if [ -n "$dns_name" ]; then
    echo "已启用 Tailscale HTTPS: https://${dns_name}"
    echo "请将 https://${dns_name} 填入陪伴小屋「固定外部地址」，手机端扫一次码即可在家走局域网、出门走 Tailscale HTTPS。"
  elif [ -n "$ts_ip" ]; then
    echo "已就绪 Tailscale 私网直连: http://${ts_ip}:${port}（在陪伴小屋扫码卡片直接点选 Tailscale 建议地址即可）"
  fi
}

cmd_frp_proxy() {
  local listen_port=18779
  local gateway_port=6322
  local map_port=0
  local dsh_proxy_port=0
  local public_base_url=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --listen-port) listen_port="${2:?}"; shift 2 ;;
      --gateway-port) gateway_port="${2:?}"; shift 2 ;;
      --map-port) map_port="${2:?}"; shift 2 ;;
      --dsh-proxy-port) dsh_proxy_port="${2:?}"; shift 2 ;;
      --public-base-url) public_base_url="${2:?}"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
  done
  local args=(python3 "${SCRIPT_DIR}/companion-frp-proxy.py" --listen-port "$listen_port" --gateway-port "$gateway_port" --map-port "$map_port" --dsh-proxy-port "$dsh_proxy_port")
  if [ -n "$public_base_url" ]; then
    args+=(--public-base-url "$public_base_url")
  fi
  echo "[方案 C · frp 本地回环反代] 监听 127.0.0.1:${listen_port} -> gateway:${gateway_port} (map_port=${map_port}, dsh=${dsh_proxy_port})"
  exec "${args[@]}"
}

cmd_export_cert() {
  local host_port="${1:?请提供 <host:port>}"
  local out_dir="${2:-$HOME/Desktop}"
  local host="${host_port%:*}"
  local port="${host_port##*:}"
  mkdir -p "$out_dir"
  local pem_file="${out_dir}/remote-self-test.pem"
  local cer_file="${out_dir}/remote-self-test.cer"
  openssl s_client -servername "$host" -connect "${host}:${port}" </dev/null 2>/dev/null | openssl x509 -outform PEM > "$pem_file"
  if [ ! -s "$pem_file" ]; then
    echo "未能从目标地址提取 TLS 证书，请确认隧道在线且已开启 HTTPS。" >&2
    exit 1
  fi
  openssl x509 -in "$pem_file" -outform DER -out "$cer_file"
  local san_dns
  san_dns="$(openssl x509 -in "$pem_file" -noout -text | grep -oE "DNS:[^, ]+" | head -n 1 | sed "s/^DNS://")"
  echo "已导出测试证书:"
  echo "  iOS 安装文件 (.cer): ${cer_file}"
  echo "  校验文件 (.pem):     ${pem_file}"
  openssl x509 -in "$pem_file" -noout -subject -dates
  if [ -n "$san_dns" ]; then
    echo "  证书 SAN 匹配域名:   ${san_dns}"
    echo "  ★ 重要：iOS 信任证书后，远程地址请填写 https://${san_dns}:${port}（必须与 SAN 域名一致，否则仍会触发域名不匹配错误）"
  fi
  echo ""
  echo "iPhone 自测安装步骤（系统级信任，App 本身不含任何证书绕过）："
  echo "  1) 通过隔空投送（AirDrop）把 ${cer_file} 发到 iPhone，同意下载描述文件；"
  echo "  2) 打开 iPhone「设置 › 通用 › VPN 与设备管理」安装该描述文件；"
  echo "  3) 打开「设置 › 通用 › 关于本机 › 证书信任设置」，开启该证书的完全信任开关。"
}

cmd_gen_test_ca() {
  local host="${1:?请提供域名（例如 frp.example.test）}"
  local out_dir="${2:-$HOME/Desktop/companion-test-ca}"
  mkdir -p "$out_dir"
  local ca_key="${out_dir}/companion-test-ca.key"
  local ca_pem="${out_dir}/companion-test-ca.pem"
  local ca_cer="${out_dir}/companion-test-ca.cer"
  local srv_key="${out_dir}/companion-test-server.key"
  local srv_csr="${out_dir}/companion-test-server.csr"
  local srv_pem="${out_dir}/companion-test-server.pem"
  local ext_ca="${out_dir}/.ca.ext"
  local ext_srv="${out_dir}/.srv.ext"

  cat > "$ext_ca" <<EXT
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no
[dn]
CN = Companion Self-Test Root CA
O = Companion Local Test
[v3_ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
EXT

  cat > "$ext_srv" <<EXT
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
subjectAltName = DNS:${host}, DNS:lt.${host}, DNS:localhost, IP:127.0.0.1
EXT

  openssl genrsa -out "$ca_key" 2048 2>/dev/null
  openssl req -x509 -new -nodes -key "$ca_key" -sha256 -days 825 \
    -config "$ext_ca" -extensions v3_ca -out "$ca_pem"
  openssl x509 -in "$ca_pem" -outform DER -out "$ca_cer"

  openssl genrsa -out "$srv_key" 2048 2>/dev/null
  openssl req -new -key "$srv_key" -subj "/CN=${host}" -out "$srv_csr"
  openssl x509 -req -in "$srv_csr" -CA "$ca_pem" -CAkey "$ca_key" -CAcreateserial \
    -out "$srv_pem" -days 365 -sha256 -extfile "$ext_srv" 2>/dev/null
  chmod 600 "$ca_key" "$srv_key"
  rm -f "$srv_csr" "$ext_ca" "$ext_srv"

  echo "已生成符合 Apple iOS 13+ (HT210176) 规范的自测证书链:"
  echo "  iPhone 安装根证书 (.cer): ${ca_cer}"
  echo "  服务器证书 (--tls-cert):  ${srv_pem}"
  echo "  服务器私钥 (--tls-key):   ${srv_key}"
  openssl verify -CAfile "$ca_pem" "$srv_pem"
}

case "$CMD" in
  cloudflare)  cmd_cloudflare "$@" ;;
  tailscale)   cmd_tailscale "$@" ;;
  frp-proxy)   cmd_frp_proxy "$@" ;;
  gen-test-ca) cmd_gen_test_ca "$@" ;;
  export-cert) cmd_export_cert "$@" ;;
  *) usage ;;
esac