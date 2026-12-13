#!/usr/bin/env python3
"""Companion iOS 本地回环安全反代（适配 SakuraFrp / HTTPS 外部隧道 + 陪伴地图联动）。

参考 astrbot_plugin_pc_companion/pc_plugin/pc_gateway_proxy.py 与
astrbot_plugin_map_companion/bridges/gateway_mount.py 的安全不变量设计：

1. 只绑定回环 127.0.0.1:<port>（默认 16322），由本机 frpc HTTPS 隧道暴露到公网；
   满足 Apple App Store ATS 要求（公网全程 HTTPS，iOS 端不放开 NSAllowsArbitraryLoads）。
2. 自动把 /map 与 /map/*（HTTP / Range-206 / SSE / WebSocket）挂载到本机
   astrbot_plugin_map_companion（默认 127.0.0.1:18768），服务端回环注入
   X-Map-Companion-Token，地图令牌永不出机、永不暴露在 URL 或公网。
3. 其余路径反代至 astrbot_plugin_private_companion 移动端网关（默认 127.0.0.1:6322），
   透传 HTTP / Range-206 / WebSocket，并把 /room/create 与 /game/room/create 返回的
   内网房间 URL 自动改写为当前公网 HTTPS Origin（保证远程手机可连通话/一起看/一起工作/棋盘）。
4. 可选 --enable-gate-code 开启与「我来帮你实现AGI」一致的短时效访问口令 /p/<code>
   （TTL 到期自动失效，换取 HttpOnly/Secure 会话 Cookie，不限预览点击次数）。

用法示例（仅本地回环，供 frp 指向 127.0.0.1:16322）：
  python3 Scripts/companion-frp-proxy.py \
    --listen-port 16322 \
    --gateway-port 6322 \
    --map-port 18768 \
    --public-base-url https://companion.example.com
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import hmac
import json
import os
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import parse_qsl, unquote, urlencode, urlsplit, urlunsplit

BIND_HOST = "127.0.0.1"
MAX_HEADER_BYTES = 64 * 1024
PIPE_CHUNK = 64 * 1024
CONNECT_TIMEOUT = 10.0

MAP_TOKEN_DEFAULT_PATH = Path.home() / ".astrbot/data/plugin_data/astrbot_plugin_map_companion/.standalone_auth_token"
MAP_COOKIE_NAME = "mc_map_sid"
GATE_COOKIE_NAME = "companion_frp_gate"

FORBIDDEN_PATH_TOKENS = ("..", "%2e", "%2f", "\\", "%5c", "%00", "//")
HOP_BY_HOP = {
    b"connection",
    b"keep-alive",
    b"proxy-authenticate",
    b"proxy-authorization",
    b"proxy-connection",
    b"te",
    b"trailer",
    b"transfer-encoding",
    b"upgrade",
}

REWRITE_ROOM_PATHS = frozenset({
    "/room/create",
    "/game/room/create",
    "/game/room/rematch",
})

# 单隧道复用（DSH + 陪伴主网关 + 陪伴地图）时的严格 Companion 路径前缀/精确路径
COMPANION_EXACT_PATHS = frozenset({
    "/health",
    "/pair",
    "/status",
    "/extensions",
    "/snapshot",
    "/persona",
    "/avatar",
    "/location",
    "/moment",
    "/telemetry",
})
COMPANION_PREFIXES = (
    "/map",
    "/room/",
    "/game/",
    "/join/",
    "/media/",
    "/native/",
    "/native-assets/",
    "/api/room/",
    "/api/native/",
    "/api/novels/",
    "/location/",
    "/device/",
    "/session/",
    "/auth/",
    "/travel/",
    "/companion/",
    "/health/",
    "/events/",
    "/ext/",
    "/screen/",
)


def log(msg: str) -> None:
    print(f"[companion-frp-proxy] {msg}", file=sys.stderr, flush=True)


def sanitize_path_safe(target: str) -> bool:
    raw_path = urlsplit(target).path
    low = raw_path.lower()
    if any(tok in low for tok in FORBIDDEN_PATH_TOKENS):
        return False
    decoded = unquote(raw_path).lower()
    if any(tok in decoded for tok in ("..", "\\", "\x00", "//")):
        return False
    return raw_path.startswith("/")


def read_map_standalone_token(path: Path) -> str:
    try:
        token = path.read_text(encoding="utf-8").strip()
        if token and "\r" not in token and "\n" not in token:
            return token
    except OSError:
        pass
    return ""


def parse_cookies(headers: list[tuple[bytes, bytes]]) -> dict[str, str]:
    cookies: dict[str, str] = {}
    for name, value in headers:
        if name.lower() == b"cookie":
            for part in value.decode("latin-1", "replace").split(";"):
                if "=" in part:
                    k, v = part.split("=", 1)
                    cookies[k.strip()] = v.strip()
    return cookies


def header_value(headers: list[tuple[bytes, bytes]], key: bytes) -> str:
    want = key.lower()
    for name, value in headers:
        if name.lower() == want:
            return value.decode("latin-1", "replace").strip()
    return ""


def parse_http_head(raw: bytes) -> tuple[bytes, bytes, bytes, list[tuple[bytes, bytes]]]:
    lines = raw[:-4].split(b"\r\n")
    if not lines:
        raise ValueError("empty request head")
    parts = lines[0].split(b" ", 2)
    if len(parts) != 3 or not parts[2].startswith(b"HTTP/1."):
        raise ValueError("invalid request line")
    headers: list[tuple[bytes, bytes]] = []
    for line in lines[1:]:
        if not line:
            continue
        name, sep, value = line.partition(b":")
        if not sep:
            raise ValueError("invalid header")
        headers.append((name.strip(), value.strip()))
    return parts[0], parts[1], parts[2], headers


def parse_response_head(raw: bytes) -> tuple[int, bytes, list[tuple[bytes, bytes]]]:
    lines = raw[:-4].split(b"\r\n")
    parts = lines[0].split(b" ", 2)
    status = int(parts[1])
    reason = parts[2] if len(parts) > 2 else b""
    headers: list[tuple[bytes, bytes]] = []
    for line in lines[1:]:
        if not line:
            continue
        name, sep, value = line.partition(b":")
        if sep:
            headers.append((name.strip(), value.strip()))
    return status, reason, headers


async def read_head(reader: asyncio.StreamReader) -> bytes:
    buf = bytearray()
    while b"\r\n\r\n" not in buf:
        chunk = await reader.read(4096)
        if not chunk:
            break
        buf.extend(chunk)
        if len(buf) > MAX_HEADER_BYTES:
            raise ValueError("header too large")
    idx = buf.find(b"\r\n\r\n")
    if idx < 0:
        raise ValueError("incomplete head")
    return bytes(buf[: idx + 4]), bytes(buf[idx + 4 :])  # type: ignore[return-value]


def rewrite_room_urls_in_json(body: bytes, public_origin: str) -> bytes:
    if not public_origin:
        return body
    try:
        payload = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return body
    if not isinstance(payload, dict):
        return body

    pub = urlsplit(public_origin)
    if pub.scheme not in ("http", "https") or not pub.netloc:
        return body

    changed = False

    def rewrite_url_value(val: object) -> object:
        nonlocal changed
        if not isinstance(val, str):
            return val
        s = val.strip()
        if not (s.startswith("http://") or s.startswith("https://") or s.startswith("ws://") or s.startswith("wss://")):
            return val
        u = urlsplit(s)
        scheme = pub.scheme
        if u.scheme in ("ws", "wss"):
            scheme = "wss" if pub.scheme == "https" else "ws"
        rewritten = urlunsplit((scheme, pub.netloc, u.path, u.query, u.fragment))
        if rewritten != val:
            changed = True
        return rewritten

    def walk(node: object) -> None:
        if isinstance(node, dict):
            for k in list(node.keys()):
                if k in ("url", "room_url", "ws_url", "join_url", "native_url", "map_url"):
                    node[k] = rewrite_url_value(node[k])
                else:
                    walk(node[k])
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(payload)
    if not changed:
        return body
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


class CompanionFrpProxy:
    def __init__(
        self,
        *,
        listen_port: int,
        gateway_port: int,
        map_port: int,
        dsh_proxy_port: int,
        public_base_url: str,
        map_token_file: Path,
        gate_code: str | None,
        gate_ttl: int,
    ) -> None:
        self.listen_port = listen_port
        self.gateway_port = gateway_port
        self.map_port = map_port
        self.dsh_proxy_port = dsh_proxy_port
        self.public_base_url = public_base_url.rstrip("/")
        self.map_token_file = map_token_file
        self.hmac_secret = secrets.token_bytes(32)
        self.gate_code = gate_code
        self.gate_expires_at = (time.time() + gate_ttl) if gate_code else 0.0

    def _should_route_to_dsh(self, target: str, headers: list[tuple[bytes, bytes]]) -> bool:
        """单隧道复用模式：识别应交给 pc_companion（DSH 手机入口）的流量。"""
        if self.dsh_proxy_port <= 0:
            return False
        parsed = urlsplit(target)
        path = parsed.path
        if path.startswith("/p/"):
            return True
        if path == "/map" or path.startswith("/map/"):
            return False
        if path in COMPANION_EXACT_PATHS or any(path.startswith(p) for p in COMPANION_PREFIXES):
            return False
        if path == "/ws":
            qs = dict(parse_qsl(parsed.query, keep_blank_values=True))
            if qs.get("ticket") or qs.get("resume") or header_value(headers, b"x-together-native-client"):
                return False
            return True
        if header_value(headers, b"x-companion-mobile-token") or header_value(headers, b"x-together-native-client"):
            return False
        if header_value(headers, b"authorization").lower().startswith("bearer "):
            return False
        referer = header_value(headers, b"referer")
        if referer:
            ref_path = urlsplit(referer).path
            if any(ref_path.startswith(p) for p in ("/join/", "/room/", "/native/", "/map")):
                return False
        cookies = parse_cookies(headers)
        if "dsh_phone" in cookies:
            return True
        # 未带任何 Companion 特征的根页/静态资源默认交给 DSH，确保浏览器打开 /p/<code> 后无缝加载
        return True

    def _sign_cookie(self, kind: str, expires_at: int) -> str:
        msg = f"{kind}.{expires_at}".encode("ascii")
        sig = hmac.new(self.hmac_secret, msg, hashlib.sha256).hexdigest()[:32]
        return f"{expires_at}.{sig}"

    def _verify_cookie(self, kind: str, raw: str) -> bool:
        if "." not in raw:
            return False
        exp_s, sig = raw.split(".", 1)
        try:
            exp = int(exp_s)
        except ValueError:
            return False
        if time.time() > exp:
            return False
        expected = self._sign_cookie(kind, exp).split(".", 1)[1]
        return hmac.compare_digest(sig, expected)

    def _effective_public_origin(self, headers: list[tuple[bytes, bytes]]) -> str:
        if self.public_base_url:
            return self.public_base_url
        host = header_value(headers, b"x-forwarded-host") or header_value(headers, b"host")
        if not host:
            return ""
        proto = (header_value(headers, b"x-forwarded-proto") or "https").lower()
        if proto not in ("http", "https"):
            proto = "https"
        return f"{proto}://{host}"

    async def _send_simple(
        self,
        writer: asyncio.StreamWriter,
        status: int,
        reason: str,
        body: str,
        *,
        content_type: str = "text/plain; charset=utf-8",
        extra_headers: list[tuple[str, str]] | None = None,
    ) -> None:
        data = body.encode("utf-8")
        lines = [
            f"HTTP/1.1 {status} {reason}",
            f"Content-Type: {content_type}",
            f"Content-Length: {len(data)}",
            "Connection: close",
            "X-Content-Type-Options: nosniff",
        ]
        for k, v in (extra_headers or []):
            lines.append(f"{k}: {v}")
        head = ("\r\n".join(lines) + "\r\n\r\n").encode("latin-1")
        writer.write(head + data)
        await writer.drain()

    async def handle_client(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            raw_head, leftover = await asyncio.wait_for(read_head(reader), timeout=15.0)
            method, target_bytes, version, headers = parse_http_head(raw_head)
            target = target_bytes.decode("latin-1", "replace")
            if not sanitize_path_safe(target):
                await self._send_simple(writer, 400, "Bad Request", "非法请求路径")
                return

            parsed = urlsplit(target)
            path = parsed.path

            # 短时效口令换 Cookie（参考 pc_gateway_proxy.py /p/<code>）
            if self.gate_code and path.startswith("/p/"):
                supplied = path[3:].strip("/")
                if time.time() > self.gate_expires_at or not hmac.compare_digest(supplied, self.gate_code):
                    await self._send_simple(writer, 403, "Forbidden", "链接已失效，请在电脑上重新生成")
                    return
                exp = int(self.gate_expires_at)
                val = self._sign_cookie("gate", exp)
                cookie = f"{GATE_COOKIE_NAME}={val}; Path=/; HttpOnly; Secure; SameSite=Lax"
                await self._send_simple(
                    writer,
                    302,
                    "Found",
                    "",
                    extra_headers=[("Set-Cookie", cookie), ("Location", "/health")],
                )
                return

            # 若启用了公网口令门禁，非 Bearer API 请求需携带有效 gate cookie
            if self.gate_code:
                cookies = parse_cookies(headers)
                has_bearer = bool(header_value(headers, b"authorization"))
                has_gate = self._verify_cookie("gate", cookies.get(GATE_COOKIE_NAME, ""))
                if not has_bearer and not has_gate and path not in ("/health",):
                    await self._send_simple(writer, 403, "Forbidden", "请先通过电脑端生成的临时链接或 App 令牌访问")
                    return

            # 路由分流：单隧道复用 DSH -> /map/*（仅当显式启用独立 map_port 时转发，map_port=0 时直通 7.5.10+ 主网关原生 /map）-> Companion 主网关
            if self._should_route_to_dsh(target, headers):
                await self._proxy_dsh(method, target, version, headers, reader, leftover, writer)
            elif self.map_port > 0 and (path == "/map" or path.startswith("/map/")):
                await self._proxy_map(method, target, version, headers, reader, leftover, writer)
            else:
                await self._proxy_gateway(method, target, version, headers, reader, leftover, writer)
        except Exception as exc:
            log(f"client error: {exc}")
            try:
                await self._send_simple(writer, 502, "Bad Gateway", "本机服务暂时不可用")
            except Exception:
                pass
        finally:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass

    async def _proxy_map(
        self,
        method: bytes,
        target: str,
        version: bytes,
        headers: list[tuple[bytes, bytes]],
        client_reader: asyncio.StreamReader,
        leftover: bytes,
        client_writer: asyncio.StreamWriter,
    ) -> None:
        parsed = urlsplit(target)
        sub_path = parsed.path[4:] or "/"
        if not sub_path.startswith("/"):
            sub_path = "/" + sub_path
        # 移除 URL 中的移动端 ?token= 参数（不泄漏给上游，也签发 scoped mc_map_sid Cookie）
        query_pairs = parse_qsl(parsed.query, keep_blank_values=True)
        has_token_query = any(k == "token" and v.strip() for k, v in query_pairs)
        clean_query = urlencode([(k, v) for k, v in query_pairs if k != "token"])
        upstream_target = sub_path + (f"?{clean_query}" if clean_query else "")

        cookies = parse_cookies(headers)
        has_valid_cookie = self._verify_cookie("map", cookies.get(MAP_COOKIE_NAME, ""))
        supplied_token = ""
        auth_hdr = header_value(headers, b"authorization")
        if auth_hdr.lower().startswith("bearer "):
            supplied_token = auth_hdr[7:].strip()
        if not supplied_token:
            supplied_token = header_value(headers, b"x-companion-mobile-token")
        if not supplied_token and has_token_query:
            supplied_token = next((v.strip() for k, v in query_pairs if k == "token" and v.strip()), "")

        has_auth = has_valid_cookie
        if not has_auth and supplied_token:
            has_auth = await self._verify_mobile_token_against_gateway(supplied_token)

        if not has_auth and sub_path != "/health":
            await self._send_simple(client_writer, 401, "Unauthorized", "未授权的地图访问")
            return

        mint_map_cookie: str | None = None
        if has_auth and not has_valid_cookie:
            exp = int(time.time() + 24 * 3600)
            val = self._sign_cookie("map", exp)
            secure = "; Secure" if self._effective_public_origin(headers).startswith("https://") else ""
            mint_map_cookie = f"{MAP_COOKIE_NAME}={val}; Path=/map; HttpOnly; SameSite=Lax{secure}"

        map_token = read_map_standalone_token(self.map_token_file)
        filtered: list[tuple[bytes, bytes]] = []
        for k, v in headers:
            kl = k.lower()
            if kl in (b"authorization", b"cookie", b"x-companion-mobile-token", b"x-map-companion-token", b"host"):
                continue
            filtered.append((k, v))
        filtered.append((b"Host", f"127.0.0.1:{self.map_port}".encode("ascii")))
        if map_token:
            filtered.append((b"X-Map-Companion-Token", map_token.encode("latin-1")))

        await self._forward(
            upstream_port=self.map_port,
            method=method,
            upstream_target=upstream_target,
            version=version,
            headers=filtered,
            client_reader=client_reader,
            leftover=leftover,
            client_writer=client_writer,
            extra_response_cookies=[mint_map_cookie] if mint_map_cookie else [],
            strip_upstream_set_cookie=True,
            rewrite_origin="",
        )

    async def _verify_mobile_token_against_gateway(self, token: str) -> bool:
        """向本机主网关 /status 校验移动端会话令牌，防止伪造任意 token 访问 /map。"""
        if not token or "\r" in token or "\n" in token:
            return False
        try:
            r, w = await asyncio.wait_for(asyncio.open_connection(BIND_HOST, self.gateway_port), timeout=3.0)
            try:
                req = (
                    f"GET /status HTTP/1.1\r\n"
                    f"Host: 127.0.0.1:{self.gateway_port}\r\n"
                    f"Authorization: Bearer {token}\r\n"
                    f"Connection: close\r\n\r\n"
                ).encode("latin-1")
                w.write(req)
                await w.drain()
                head, _ = await asyncio.wait_for(read_head(r), timeout=5.0)
                status, _, _ = parse_response_head(head)
                return status == 200
            finally:
                w.close()
                await w.wait_closed()
        except Exception:
            return False

    async def _proxy_dsh(
        self,
        method: bytes,
        target: str,
        version: bytes,
        headers: list[tuple[bytes, bytes]],
        client_reader: asyncio.StreamReader,
        leftover: bytes,
        client_writer: asyncio.StreamWriter,
    ) -> None:
        filtered: list[tuple[bytes, bytes]] = []
        for k, v in headers:
            if k.lower() == b"host":
                continue
            filtered.append((k, v))
        filtered.append((b"Host", f"127.0.0.1:{self.dsh_proxy_port}".encode("ascii")))
        await self._forward(
            upstream_port=self.dsh_proxy_port,
            method=method,
            upstream_target=target,
            version=version,
            headers=filtered,
            client_reader=client_reader,
            leftover=leftover,
            client_writer=client_writer,
            extra_response_cookies=[],
            rewrite_origin="",
        )

    async def _proxy_gateway(
        self,
        method: bytes,
        target: str,
        version: bytes,
        headers: list[tuple[bytes, bytes]],
        client_reader: asyncio.StreamReader,
        leftover: bytes,
        client_writer: asyncio.StreamWriter,
    ) -> None:
        parsed = urlsplit(target)
        filtered: list[tuple[bytes, bytes]] = []
        for k, v in headers:
            if k.lower() == b"host":
                continue
            filtered.append((k, v))
        filtered.append((b"Host", f"127.0.0.1:{self.gateway_port}".encode("ascii")))

        rewrite_origin = self._effective_public_origin(headers) if parsed.path in REWRITE_ROOM_PATHS else ""
        await self._forward(
            upstream_port=self.gateway_port,
            method=method,
            upstream_target=target,
            version=version,
            headers=filtered,
            client_reader=client_reader,
            leftover=leftover,
            client_writer=client_writer,
            extra_response_cookies=[],
            rewrite_origin=rewrite_origin,
        )

    async def _forward(
        self,
        *,
        upstream_port: int,
        method: bytes,
        upstream_target: str,
        version: bytes,
        headers: list[tuple[bytes, bytes]],
        client_reader: asyncio.StreamReader,
        leftover: bytes,
        client_writer: asyncio.StreamWriter,
        extra_response_cookies: list[str],
        strip_upstream_set_cookie: bool = False,
        rewrite_origin: str,
    ) -> None:
        up_reader, up_writer = await asyncio.wait_for(
            asyncio.open_connection(BIND_HOST, upstream_port),
            timeout=CONNECT_TIMEOUT,
        )
        try:
            is_upgrade = header_value(headers, b"upgrade").lower() == "websocket"
            req_lines = [f"{method.decode('latin-1')} {upstream_target} {version.decode('latin-1')}".encode("latin-1")]
            for k, v in headers:
                if not is_upgrade and k.lower() in (b"connection", b"keep-alive", b"proxy-connection"):
                    continue
                req_lines.append(k + b": " + v)
            if not is_upgrade:
                req_lines.append(b"Connection: close")
            up_writer.write(b"\r\n".join(req_lines) + b"\r\n\r\n")
            if leftover:
                up_writer.write(leftover)
            await up_writer.drain()

            if is_upgrade:
                await asyncio.gather(
                    self._pipe(client_reader, up_writer),
                    self._pipe(up_reader, client_writer),
                    return_exceptions=True,
                )
                return

            # 转发剩余请求体（如有 Content-Length）
            cl_str = header_value(headers, b"content-length")
            if cl_str.isdigit():
                remaining = max(0, int(cl_str) - len(leftover))
                while remaining > 0:
                    chunk = await client_reader.read(min(PIPE_CHUNK, remaining))
                    if not chunk:
                        break
                    up_writer.write(chunk)
                    remaining -= len(chunk)
                await up_writer.drain()

            resp_head_raw, resp_leftover = await asyncio.wait_for(read_head(up_reader), timeout=95.0)
            status, reason, resp_headers = parse_response_head(resp_head_raw)

            if rewrite_origin and status == 200:
                body_chunks = [resp_leftover]
                while True:
                    chunk = await up_reader.read(PIPE_CHUNK)
                    if not chunk:
                        break
                    body_chunks.append(chunk)
                full_body = rewrite_room_urls_in_json(b"".join(body_chunks), rewrite_origin)
                out_lines = [f"HTTP/1.1 {status} {reason.decode('latin-1', 'replace')}".encode("latin-1")]
                for k, v in resp_headers:
                    if k.lower() in (b"content-length", b"transfer-encoding", b"connection"):
                        continue
                    out_lines.append(k + b": " + v)
                out_lines.append(f"Content-Length: {len(full_body)}".encode("ascii"))
                out_lines.append(b"Connection: close")
                client_writer.write(b"\r\n".join(out_lines) + b"\r\n\r\n" + full_body)
                await client_writer.drain()
                return

            out_lines = [f"HTTP/1.1 {status} {reason.decode('latin-1', 'replace')}".encode("latin-1")]
            for k, v in resp_headers:
                if k.lower() in (b"connection", b"keep-alive"):
                    continue
                if strip_upstream_set_cookie and k.lower() == b"set-cookie":
                    continue
                out_lines.append(k + b": " + v)
            for cookie in extra_response_cookies:
                out_lines.append(b"Set-Cookie: " + cookie.encode("latin-1"))
            out_lines.append(b"Connection: close")
            client_writer.write(b"\r\n".join(out_lines) + b"\r\n\r\n")
            if resp_leftover:
                client_writer.write(resp_leftover)
            await client_writer.drain()
            await self._pipe(up_reader, client_writer)
        finally:
            try:
                up_writer.close()
                await up_writer.wait_closed()
            except Exception:
                pass

    @staticmethod
    async def _pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            while True:
                data = await reader.read(PIPE_CHUNK)
                if not data:
                    break
                writer.write(data)
                await writer.drain()
        except (ConnectionError, asyncio.CancelledError):
            pass


def detect_lan_ip() -> str:
    """读取本机默认路由出口局域网 IP（不发送任何网络包）。"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("192.0.2.1", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    finally:
        sock.close()
    return ""


def build_setup_link(*, lan_url: str, remote_url: str, pair_code: str) -> str:
    params: list[tuple[str, str]] = []
    if lan_url:
        params.append(("lan", lan_url))
    if remote_url:
        params.append(("remote", remote_url))
    if pair_code:
        params.append(("pair_code", pair_code))
    if not params:
        return ""
    return "companion://setup?" + urlencode(params)


async def run_server(args: argparse.Namespace) -> None:
    gate_code = secrets.token_hex(16) if args.enable_gate_code else None
    bind_host = "0.0.0.0" if args.bind_lan else BIND_HOST
    proxy = CompanionFrpProxy(
        listen_port=args.listen_port,
        gateway_port=args.gateway_port,
        map_port=args.map_port,
        dsh_proxy_port=args.dsh_proxy_port,
        public_base_url=args.public_base_url or "",
        map_token_file=Path(args.map_token_file).expanduser(),
        gate_code=gate_code,
        gate_ttl=args.gate_ttl,
    )
    tls_ctx: ssl.SSLContext | None = None
    if args.tls_cert and args.tls_key:
        tls_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        tls_ctx.load_cert_chain(str(Path(args.tls_cert).expanduser()), str(Path(args.tls_key).expanduser()))

    loop = asyncio.get_running_loop()
    stop_event = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop_event.set)

    server = await asyncio.start_server(
        proxy.handle_client,
        bind_host,
        args.listen_port,
        ssl=tls_ctx,
        reuse_address=True,
    )
    lan_ip = detect_lan_ip()
    lan_url = f"http://{lan_ip}:{args.listen_port}" if (lan_ip and args.bind_lan) else (f"http://{lan_ip}:{args.gateway_port}" if lan_ip else "")
    setup_link = build_setup_link(
        lan_url=lan_url,
        remote_url=proxy.public_base_url,
        pair_code=(args.pair_code or "").strip(),
    )
    ready_payload = {
        "ready": True,
        "bind": f"{bind_host}:{args.listen_port}",
        "tls_enabled": tls_ctx is not None,
        "gateway_upstream": f"{BIND_HOST}:{args.gateway_port}",
        "map_upstream": f"{BIND_HOST}:{args.map_port}",
        "dsh_upstream": f"{BIND_HOST}:{args.dsh_proxy_port}" if args.dsh_proxy_port > 0 else "",
        "public_base_url": proxy.public_base_url,
        "lan_url": lan_url,
        "setup_link": setup_link,
    }
    if gate_code:
        ready_payload["gate_path"] = f"/p/{gate_code}"
        ready_payload["gate_expires_at"] = int(proxy.gate_expires_at)
    print(json.dumps(ready_payload, ensure_ascii=False), flush=True)
    log(f"listening on {bind_host}:{args.listen_port} (tls={tls_ctx is not None}) -> gateway:{args.gateway_port}, map:{args.map_port}")
    if setup_link:
        log(f"iOS 一键配置链接（扫码或复制到 App 配对页）: {setup_link}")
        if args.print_qr and shutil.which("qrencode"):
            try:
                qr = subprocess.run(["qrencode", "-t", "ANSIUTF8", setup_link], capture_output=True, text=True, check=False)
                if qr.stdout:
                    print(qr.stdout, file=sys.stderr, flush=True)
            except OSError:
                pass

    async with server:
        await stop_event.wait()


def main() -> int:
    parser = argparse.ArgumentParser(description="Companion iOS 本地回环安全反代（frp + 陪伴地图联动）")
    parser.add_argument("--listen-port", type=int, default=16322, help="本机回环监听端口（给 frpc 指向）")
    parser.add_argument("--gateway-port", type=int, default=6322, help="private_companion 移动端网关端口")
    parser.add_argument("--map-port", type=int, default=18768, help="astrbot_plugin_map_companion 端口")
    parser.add_argument("--dsh-proxy-port", type=int, default=0, help="可选：单隧道复用时 pc_companion 的 DSH 口令代理端口（如 18780）")
    parser.add_argument("--public-base-url", default="", help="frp 公网 HTTPS 基址（如 https://companion.example.com）")
    parser.add_argument("--map-token-file", default=str(MAP_TOKEN_DEFAULT_PATH), help="陪伴地图 .standalone_auth_token 路径")
    parser.add_argument("--bind-lan", action="store_true", help="同时允许同局域网直连本统一反代（让局域网也能自动挂载 /map）")
    parser.add_argument("--pair-code", default="", help="可选：填入主配对码，自动拼入 companion://setup 链接（不写日志到远端）")
    parser.add_argument("--print-qr", action="store_true", help="若系统安装了 qrencode，在 stderr 打印终端配对二维码")
    parser.add_argument("--enable-gate-code", action="store_true", help="启用短时效 /p/<code> 访问口令")
    parser.add_argument("--gate-ttl", type=int, default=1800, help="访问口令有效期秒数（默认 1800）")
    parser.add_argument("--tls-cert", default="", help="可选：启用同端口 HTTP+HTTPS 双模自动识别的服务器证书 PEM 路径")
    parser.add_argument("--tls-key", default="", help="可选：与 --tls-cert 配对的服务器私钥 PEM 路径")
    args = parser.parse_args()
    asyncio.run(run_server(args))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
