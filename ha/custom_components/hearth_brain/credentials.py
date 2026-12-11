"""The ChargePoint credentials save and forget, on every route that has them (M2).

The legacy (`/api/hearth_brain[/{instance}]/credentials`), phone (`…/phone/credentials`) and
account (`…/admin/accounts/{id}/credentials`) views all come here, so the cross-instance check
cannot be skipped through any of them:

1. the body is read (at most 4 KB) and parsed for its email only; a body without one is 400 and
   is not forwarded;
2. an email the other instance holds (or is saving right now) is 409
   `account-in-other-instance`, with no call to any brain; otherwise the save reserves it for
   its own instance until it is done;
3. the account the save acts on is resolved, each route its own way: the path's id, the
   install's link (`GET /v1/phone/link`), or the brain's first-bound account (`legacy`
   on production's 0.2.x brain). A lookup the brain refused is relayed by the view's rules
   (a 503 `brain starting` passes through); no account at all is the integration's own 409
   `not-bound`. Either way the save is not forwarded;
4. the body is forwarded byte for byte; a 2xx records the fingerprint against
   `(instance, account)`.

A forget drops the account's fingerprint after the brain's 2xx, and only the very record it saw
before its call (a save that landed meanwhile, even of the same email, keeps its own). The
registry's lock is held for those checks and writes only, never across a brain call. The
password passes through in the forwarded body: the integration never stores or logs it.
"""

from __future__ import annotations

from collections.abc import Mapping
from http import HTTPStatus
from typing import Final

from aiohttp import web

from .accounts import first_bound, is_account_id, parse_accounts
from .api import BrainBadReply, BrainClient
from .const import ACCOUNTS_PATH, LEGACY_ACCOUNT, LOGGER, PHONE_PATH
from .fingerprints import InvalidCredentialsBody, async_get_registry, email_from_body
from .proxy import AccountResolver, BrainView, Target, Upstream, json_response, require_ok

ACCOUNT_IN_OTHER_INSTANCE: Final = {"error": "account-in-other-instance"}
NO_EMAIL: Final = {"error": "The credentials body must be a JSON object with an email"}
# wire-0.3/error-not-bound.json: the brain's own word for "no account to act on".
NOT_BOUND: Final = {"error": "not-bound"}


async def legacy_account(client: BrainClient, headers: Mapping[str, str]) -> str | None:
    """The account a legacy route acts on: the first-bound one (0.3), or the one (0.2.x).

    Only production has a 0.2.x brain (no `/v1/accounts`, 404); the sandbox's 404 is refused.
    """
    reply = await client.request("GET", ACCOUNTS_PATH)
    if reply.status == HTTPStatus.NOT_FOUND and client.instance.is_production:
        return LEGACY_ACCOUNT
    require_ok(reply)
    account = first_bound(parse_accounts(reply.json_object()).accounts)
    return None if account is None else account.id


async def phone_account(client: BrainClient, headers: Mapping[str, str]) -> str | None:
    """The account this install is bound to (None when unbound), from `GET /v1/phone/link`.

    A 0.2.x brain's 404 is relayed as the phone routes relay it: 501 `brain-too-old`.
    """
    reply = await client.request("GET", f"{PHONE_PATH}/link", headers=headers)
    require_ok(reply)
    link = reply.json_object()
    account = link.get("account")
    if link.get("bound") is not True or not isinstance(account, Mapping):
        return None
    account_id = account.get("id")
    if not is_account_id(account_id):
        raise BrainBadReply("The brain's link names no valid account")
    return str(account_id)


def fixed_account(account_id: str) -> AccountResolver:
    """An account route's resolver: the path's own (already validated) account id."""

    async def resolve(client: BrainClient, headers: Mapping[str, str]) -> str | None:
        return account_id

    return resolve


async def _prepare(
    view: BrainView, request: web.Request
) -> tuple[Target, bytes, str] | web.Response:
    """The request's target, its body and the body's email, or the refusal (nothing forwarded)."""
    target = view.target(request)
    if isinstance(target, web.Response):
        return target
    body = await view.body_of(request)
    if isinstance(body, web.Response):
        return body
    try:
        return target, body, email_from_body(body)
    except InvalidCredentialsBody:
        return json_response(view, NO_EMAIL, HTTPStatus.BAD_REQUEST)


async def save_credentials(
    view: BrainView, request: web.Request, path: str, resolver: AccountResolver
) -> web.Response:
    """Steps 1-4 of the module docstring."""
    prepared = await _prepare(view, request)
    if isinstance(prepared, web.Response):
        return prepared
    target, body, email = prepared
    instance = target.instance
    registry = await async_get_registry(target.hass)
    async with registry.lock:
        fingerprint = registry.fingerprint(email)
        if registry.held_elsewhere(instance, fingerprint):
            LOGGER.info(
                "Refused a ChargePoint sign-in for %s: that account is in the other instance",
                instance.label,
            )
            return json_response(view, ACCOUNT_IN_OTHER_INSTANCE, HTTPStatus.CONFLICT)
        token = registry.reserve(instance, fingerprint)
    try:
        account = await view.resolve(resolver, target)
        if isinstance(account, web.Response):
            return account
        if account is None:
            LOGGER.debug("%s: no account to save the credentials for", view.url)
            return json_response(view, NOT_BOUND, HTTPStatus.CONFLICT)
        upstream = Upstream("POST", path, body=body)
        reply = await view.send(target, upstream)
        if isinstance(reply, web.Response):
            return reply
        if 200 <= reply.status < 300:
            async with registry.lock:
                await registry.async_record(instance, account, fingerprint)
        return view.answer(target, upstream, reply)
    finally:
        registry.release(token)


async def forget_credentials(
    view: BrainView, request: web.Request, path: str, resolver: AccountResolver
) -> web.Response:
    """The brain forgets the account's credentials; a 2xx drops the fingerprint seen before."""
    target = view.target(request)
    if isinstance(target, web.Response):
        return target
    account = await view.resolve(resolver, target)
    if isinstance(account, web.Response):
        return account
    registry = await async_get_registry(target.hass)
    async with registry.lock:
        seen = None if account is None else registry.record_of(target.instance, account)
    upstream = Upstream("DELETE", path)
    reply = await view.send(target, upstream)
    if isinstance(reply, web.Response):
        return reply
    if account is not None and seen is not None and 200 <= reply.status < 300:
        async with registry.lock:
            await registry.async_drop_if(target.instance, account, seen)
    return view.answer(target, upstream, reply)
