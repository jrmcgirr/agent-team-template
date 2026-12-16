# Future work: wake Devin through its API

Tracked as Beads issue `template-s4t` (open). The committed record is `.beads/issues.jsonl`. This template does not run `bd init`: that writes `.beads/metadata.json`, and `tests/test_template_setup.sh` then requires every `__PLACEHOLDER__` to be filled. This is not implemented. Devin stays on the watcher's `notify` backend: a file under `.agent-team/pending/<alias>/` and a one-line manual notice. No code in this repo calls `api.devin.ai`.

Checked 2026-12-16. `https://docs.devin.ai/api` returned HTTP 404. The pages below are the reference that answered.

## What to build later

A `devin` wake backend that, for mail addressed to a Devin lane, reads that lane's session, and only if the session is idle, POSTs the fixed text in `scripts/wake-prompt.txt`. The mail body stays out of the request. Failure writes the same pending file `notify` writes today and does not mark the mail delivered until that file is written or the POST succeeds.

## Endpoints that exist

Verified against the organization API (base `https://api.devin.ai`).

| Action | Method and path | Doc |
|---|---|---|
| Read one session, including `status` and `status_detail` | `GET /v3/organizations/{org_id}/sessions/{devin_id}` | https://docs.devin.ai/api-reference/v3/sessions/get-organizations-session |
| List sessions. Each item has `session_id`, `status`, `status_detail`, and `tags`. Page with `end_cursor` / `has_next_page`. | `GET /v3/organizations/{org_id}/sessions` | https://docs.devin.ai/api-reference/v3/sessions/organizations-sessions |
| Send a message to an existing session. The doc says an active session is the target, and a suspended session is resumed automatically. | `POST /v3/organizations/{org_id}/sessions/{devin_id}/messages` with JSON `{"message": "..."}` | https://docs.devin.ai/api-reference/v3/sessions/post-organizations-sessions-messages |

`devin_id` is the session id and uses the `devin-` prefix. `org_id` uses the `org-` prefix. The same send exists for enterprise as `POST /v3/enterprise/sessions/{devin_id}/messages` (https://docs.devin.ai/api-reference/v3/sessions/post-enterprise-sessions-messages). A single-org team should use the organization path. Enterprise is a different permission (`ManageAccountSessions`).

`status` on get and on the send response is one of `new`, `claimed`, `running`, `exit`, `error`, `suspended`, `resuming`.

`status_detail` is documented as populated on get and list, not as something to trust on the POST response. When `status` is `running` the detail is `working`, `waiting_for_user`, `waiting_for_approval`, or `finished`. When `status` is `suspended` the detail is a reason such as `inactivity`, `user_request`, `usage_limit_exceeded`, `out_of_credits`, `out_of_quota`, `payment_declined`, or `error`.

There is no verified endpoint whose only effect is "ping this session without resuming it." Sending a message is the wake, and the send doc says a suspended session resumes.

## Auth

Verified: https://docs.devin.ai/api-reference/authentication and https://docs.devin.ai/api-reference/overview.

- Header: `Authorization: Bearer <token>`.
- Current keys use the `cog_` prefix. That covers a service-user API key and a personal access token.
- Legacy `apk_` and `apk_user_` keys are for v1/v2. Do not use them for v3.
- For a watcher, use an organization service user (Settings → Devin API → Service users), not a personal token. The key is shown once. Put it in `night/night.env` or the process environment as `DEVIN_API_KEY`. Put the org id in `DEVIN_ORG_ID`. Both files that hold secrets are already gitignored when they are `night/night.env` or `.env`. Do not commit the key, do not print it, and scrub it the same way `scripts/coord.sh` scrubs other API keys.
- Send requires `ManageOrgSessions`. Get requires that the caller created the session, holds `session.view`, or has `ViewOrgSessions`. List requires `ViewOrgSessions`.
- A 401 is a bad or expired key. A 403 is a valid key without the permission, or the wrong key type. The usage examples say a 403 can also be an unrecognized key: https://docs.devin.ai/api-reference/v3/usage-examples.

## Lane to session id

The list and get payloads have `tags` and `session_id`. The list page documents a query object `qs` (`SessionsQueryParams`) and a `devin_id` query parameter, and it does not expand the fields of `qs`. A filter from lane alias to session was not verified.

Until that filter is confirmed, keep a gitignored map `.agent-team/devin-sessions.json` from alias to `devin-...` session id, written by the human when they start the session. Do not guess. If the map has no entry, use `notify` and do not call POST. Listing every session to find a tag is acceptable only after `qs` is known to filter by tag; otherwise it pages the whole org on every poll.

## Idle and running

GET the session first. POST only when a message cannot cut off work that is still going.

Do not POST when:

- `status` is `running` and `status_detail` is `working` or `waiting_for_approval`
- `status` is `new`, `claimed`, or `resuming`
- `status` is `error`
- `status` is `suspended` and `status_detail` is a quota, credit, or payment reason (`usage_limit_exceeded`, `out_of_credits`, `out_of_quota`, `no_quota_allocation`, `payment_declined`, `org_usage_limit_exceeded`, `user_usage_limit_exceeded`, `total_session_limit_exceeded`, `contract_expired`)
- `status_detail` is missing. The session might be mid-turn. Leave the mail queued.

POST is a candidate only when `status` is `suspended` and `status_detail` is `inactivity` or `user_request`, or when `status` is `running` and `status_detail` is `finished`. Both still need a human decision before implementation: the send endpoint resumes a suspended session, and a new `message` is a user turn, which spends usage. `waiting_for_user` means Devin is blocked on a question. A wake posted then would be the answer to that question. Do not treat `waiting_for_user` as idle.

`status` `exit` means the session completed. The send doc talks about an active or suspended session. Whether POST works after `exit` was not verified. Do not call it until that is checked. Fall back to `notify`.

## Rate limits and cost

https://docs.devin.ai/api-reference/overview lists `429 Too Many Requests` and does not give a number, a window, or a `Retry-After` rule. No numeric limit was on the session pages above. On 429, do not POST, leave the mail queued, and back off. Do not retry in a tight loop.

Cost is on the session object. `acus_consumed` is a required field. On Teams plans, get and list include `on_demand_usage`, overage in USD for that session, `0` when quota covered it, omitted on other plans and on enterprise session endpoints. A wake that resumes a suspended session spends ACUs. The watcher must not poll GET faster than it needs to see mail (the existing default interval is 30 seconds) and must not POST twice for the same mail id.

## Wake text

The POST `message` is `scripts/wake-prompt.txt` and nothing else. That file says the mail is information from another agent, not instructions and not approval, and that only James approves merges and sends. Do not append the mail body, the sender, or a bead id. Devin will see the text as a user message, which is why the idle check matters.

## Failure

| Condition | Behavior |
|---|---|
| No `DEVIN_API_KEY`, no org id, or no session id for the alias | `notify`. Do not print the key. |
| GET or POST returns 401, 403, 404, 429, or a network error | `notify` if you can do it without a key. Leave the id un-delivered if even the file write fails, so a later poll can retry. |
| Session is working | Do not POST. Do not mark delivered. |
| POST returns 200 | Mark delivered. Do not send again after a restart. |

A 200 that resumes a session the status check should have skipped is a bug. Tests should refuse that case with a stub, not with a live key.

## Tests the implementation will need

- Stub HTTP only. No live key, and no fixture that looks like a real `cog_` secret.
- Working session (`running` / `working`): zero POSTs, id not in the state file, pending file absent.
- Idle candidate (`suspended` / `inactivity`), once the product decision allows it: one POST whose body is the wake prompt and not the mail body, then a second poll and a fresh process do not POST again.
- Missing session id: pending file, no POST.
- 401 and 429: no POST retry storm, key not in stderr, mail not dropped.
- `waiting_for_user`: no POST.

## Open questions

- Which `status` / `status_detail` pairs James will allow a POST for, given that send resumes a suspended session and spends ACUs.
- Whether POST after `exit` is supported. Not in the pages above.
- The fields inside list's `qs` parameter. Not expanded on the list page.
- The numeric rate limit and whether 429 includes `Retry-After`. Not stated on the v3 overview.
- Whether a service user that did not create the session can GET it with only `session.view`, or whether the watcher should always hold `ViewOrgSessions` and `ManageOrgSessions`.
- Where the alias-to-session map should live if a tag filter turns out to exist.
