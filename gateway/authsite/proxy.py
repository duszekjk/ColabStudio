"""Fail-closed HTTP + WebSocket proxy with Django session authorization.

Only authenticated active staff users are authorized. The Jupyter token never
appears in downstream response headers or browser-visible URLs.
"""
import asyncio
import os
from urllib.parse import quote

import httpx
from asgiref.sync import sync_to_async
from django.contrib.auth import get_user
from django.contrib.sessions.backends.db import SessionStore
from django.conf import settings
from starlette.requests import Request
from starlette.responses import RedirectResponse, PlainTextResponse, StreamingResponse
from starlette.websockets import WebSocket, WebSocketDisconnect
from websockets.asyncio.client import connect

HOP_HEADERS = {b'connection', b'keep-alive', b'proxy-authenticate', b'proxy-authorization', b'te', b'trailer', b'transfer-encoding', b'upgrade'}
BLOCKED_REQUEST = HOP_HEADERS | {b'authorization', b'cookie', b'host', b'x-forwarded-for', b'x-forwarded-host', b'x-forwarded-proto', b'x-real-ip'}
BLOCKED_RESPONSE = HOP_HEADERS | {b'set-cookie', b'www-authenticate'}


def allowed_identity(user):
    return bool(user and user.is_authenticated and user.is_active and user.is_staff)


@sync_to_async

def _get_user_for_session(session_key):
    if not session_key:
        return None
    session = SessionStore(session_key=session_key)
    if not session.exists():
        return None
    class RequestStub:
        pass
    req = RequestStub()
    req.session = session
    return get_user(req)


def _cookie(headers):
    from http.cookies import SimpleCookie
    cookie = SimpleCookie()
    for key, value in headers:
        if key.lower() == b'cookie':
            try:
                cookie.load(value.decode('latin-1'))
            except Exception:
                return ''
    item = cookie.get(settings.SESSION_COOKIE_NAME)
    return item.value if item else ''


def _uri(path, query=b''):
    # Starlette ASGI path is already decoded; quote it exactly once.
    raw = quote(path, safe='/@:+,~!$&\'()*;=-._')
    return raw + (('?' + query.decode('ascii')) if query else '')


class JupyterGateway:
    def __init__(self, django):
        self.django = django

    async def __call__(self, scope, receive, send):
        if scope['type'] == 'lifespan':
            return await self.django(scope, receive, send)
        if scope['type'] not in ('http', 'websocket'):
            return
        path = scope.get('path', '/')
        if path.startswith('/auth/') and scope['type'] == 'http':
            return await self.django(scope, receive, send)
        if path.startswith('/auth/'):
            return await self._deny(scope, receive, send)
        if not allowed_identity(await _get_user_for_session(_cookie(scope.get('headers', [])))):
            return await self._deny(scope, receive, send)
        # Browser WebSocket connections are credentialed. Reject cross-origin
        # handshakes even if cookies are present (e.g. same-site subdomains).
        if scope['type'] == 'websocket':
            origins = [v.decode('latin-1') for k, v in scope.get('headers', []) if k.lower() == b'origin']
            expected = 'https://' + os.environ['COLAB_DOMAIN']
            if origins != [expected]:
                return await self._deny(scope, receive, send)
        if scope['type'] == 'http':
            return await self._http(scope, receive, send)
        return await self._ws(scope, receive, send)

    async def _deny(self, scope, receive, send):
        if scope['type'] == 'http':
            response = RedirectResponse('/auth/login/', status_code=303) if scope.get('method') == 'GET' and not scope.get('path', '').startswith('/api/') else PlainTextResponse('Forbidden', status_code=403)
            return await response(scope, receive, send)
        ws = WebSocket(scope, receive=receive, send=send)
        await ws.close(code=1008)

    @staticmethod
    def _upstream():
        host = os.environ['STUDIO_LAN_IP']
        if not host or any(c not in '0123456789abcdefABCDEF.:' for c in host):
            raise RuntimeError('Invalid STUDIO_LAN_IP')
        return f'http://{host}:8888'

    @staticmethod
    def _token():
        with open(os.environ['JUPYTER_TOKEN_FILE'], encoding='utf-8') as f:
            token = f.read().strip()
        if not token:
            raise RuntimeError('Missing Jupyter token')
        return token

    async def _http(self, scope, receive, send):
        # Stream upload and download without buffering the entire notebook.
        req = Request(scope, receive=receive)
        hdrs = [(k.decode('latin-1'), v.decode('latin-1')) for k, v in scope['headers'] if k.lower() not in BLOCKED_REQUEST]
        hdrs += [('Authorization', 'token ' + self._token()), ('Host', os.environ['STUDIO_LAN_IP'] + ':8888')]
        async def upload():
            async for chunk in req.stream():
                yield chunk
        client = httpx.AsyncClient(timeout=httpx.Timeout(3600.0, connect=10.0), follow_redirects=False)
        try:
            upstream = client.build_request(scope['method'], self._upstream() + _uri(scope['path'], scope.get('query_string', b'')), headers=hdrs, content=upload())
            reply = await client.send(upstream, stream=True)
        except Exception:
            await client.aclose()
            return await PlainTextResponse('Notebook backend unavailable', status_code=502)(scope, receive, send)
        async def chunks():
            try:
                async for part in reply.aiter_raw():
                    yield part
            finally:
                await reply.aclose()
                await client.aclose()
        clean = [(k.decode('latin-1'), v.decode('latin-1')) for k, v in reply.headers.raw if k.lower() not in BLOCKED_RESPONSE]
        # Never pass an upstream absolute Location or bearer token to a browser.
        for k, v in clean:
            if k.lower() == 'location' and (not v.startswith('/') or v.startswith('//') or 'token=' in v.lower()):
                await reply.aclose()
                await client.aclose()
                return await PlainTextResponse('Unsafe upstream redirect', status_code=502)(scope, receive, send)

        # Jupyter redirects such as /lab and /tree remain within the public domain.
        response = StreamingResponse(chunks(), status_code=reply.status_code, headers=dict(clean))
        await response(scope, receive, send)

    async def _ws(self, scope, receive, send):
        ws = WebSocket(scope, receive=receive, send=send)
        await ws.accept()
        protocol_header = dict(scope.get('headers', [])).get(b'sec-websocket-protocol', b'').decode('latin-1')
        protocols = [x.strip() for x in protocol_header.split(',') if x.strip()]
        uri = self._upstream().replace('http:', 'ws:', 1) + _uri(scope['path'], scope.get('query_string', b''))
        headers = [('Authorization', 'token ' + self._token())]
        try:
            async with connect(uri, additional_headers=headers, subprotocols=protocols or None, max_size=None, open_timeout=10) as upstream:
                async def to_upstream():
                    while True:
                        message = await ws.receive()
                        if message['type'] == 'websocket.disconnect':
                            break
                        if 'bytes' in message and message['bytes'] is not None:
                            await upstream.send(message['bytes'])
                        elif 'text' in message and message['text'] is not None:
                            await upstream.send(message['text'])
                async def to_client():
                    async for message in upstream:
                        if isinstance(message, bytes):
                            await ws.send_bytes(message)
                        else:
                            await ws.send_text(message)
                tasks = [asyncio.create_task(to_upstream()), asyncio.create_task(to_client())]
                done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                for task in pending:
                    task.cancel()
                await asyncio.gather(*pending, return_exceptions=True)
        except (WebSocketDisconnect, Exception):
            pass
        try:
            await ws.close()
        except Exception:
            pass
