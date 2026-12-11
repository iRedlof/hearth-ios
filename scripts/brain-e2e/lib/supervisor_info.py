"""Print the sandbox add-on's Supervisor info: {slug, version, state, build, repository, image}.

Usage: printf '%s' "$HA_TOKEN" | python3 -I supervisor_info.py <HA base URL>

Home Assistant's REST proxy does not expose `/addons/<slug>/info`, so this asks over the
websocket (`supervisor/api`, GET). The endpoint is a constant: the sandbox add-on, read only.
The token comes on stdin, never argv. Exit 0 with one JSON line, or 1 with nothing on stdout.

aiohttp's ws_connect follows redirects. So before the token is sent, the connection must have
come straight from the base URL: no redirect at all, and the same host and port. Otherwise it is
abandoned with the token unsent.
"""

from __future__ import annotations

import asyncio
import json
import re
import sys

import aiohttp
from yarl import URL

ENDPOINT = "/addons/local_hearth_brain_sandbox/info"
BASE_SHAPE = re.compile(r"^(https://[A-Za-z0-9.-]+|http://(127\.0\.0\.1|localhost))(:[0-9]{1,5})?$")
TIMEOUT_SECONDS = 30
# The real Supervisor sends no `image` (recorded 2026-12-11); it is kept only if one ever comes.
KEPT = ("slug", "version", "state", "build", "repository", "image")


def came_straight_from(ws: aiohttp.ClientWebSocketResponse, expected: URL) -> bool:
    """True only when the handshake was answered by `expected`'s host and port, with no redirect."""
    response = getattr(ws, "_response", None)  # aiohttp keeps the handshake reply here
    if not isinstance(response, aiohttp.ClientResponse) or response.history:
        return False
    final = response.url
    return (final.host, final.port) == (expected.host, expected.port)


async def info(base: str, token: str) -> dict[str, object]:
    url = base.replace("https://", "wss://", 1).replace("http://", "ws://", 1) + "/api/websocket"
    timeout = aiohttp.ClientTimeout(total=TIMEOUT_SECONDS)
    # trust_env=False: no proxy from the environment ever sees the token.
    async with aiohttp.ClientSession(timeout=timeout, trust_env=False) as session:
        async with session.ws_connect(url, max_msg_size=2**22, autoclose=True) as ws:
            if not came_straight_from(ws, URL(url)):
                raise RuntimeError("the websocket was redirected; the token is not sent")
            first = await ws.receive_json()
            if first.get("type") != "auth_required":
                raise RuntimeError("no auth_required")
            await ws.send_json({"type": "auth", "access_token": token})
            if (await ws.receive_json()).get("type") != "auth_ok":
                raise RuntimeError("auth refused")
            await ws.send_json({"id": 1, "type": "supervisor/api", "endpoint": ENDPOINT, "method": "get"})
            while True:
                reply = await ws.receive_json()
                if reply.get("id") == 1:
                    break
            if not reply.get("success") or not isinstance(reply.get("result"), dict):
                raise RuntimeError("supervisor/api failed")
            result = reply["result"]
            return {key: result.get(key) for key in KEPT}


def main() -> int:
    if len(sys.argv) != 2 or not BASE_SHAPE.match(sys.argv[1]):
        return 1
    token = sys.stdin.read().strip()
    if not token:
        return 1
    try:
        result = asyncio.run(info(sys.argv[1], token))
    except Exception:  # noqa: BLE001 - any failure is "no info"; the caller fails the check
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
