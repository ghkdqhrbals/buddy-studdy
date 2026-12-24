# BuddyStudy MCP Server

[Install BuddyStudy in ChatGPT or Codex](https://chatgpt.com/plugins/plugin_asdk_app_6ae65ced3f908191ba7ddf9ba790bd25?open_in_app) · [설치 안내](https://ghkdqhrbals.github.io/buddy-studdy/mcp.html) · [Installation guide](https://ghkdqhrbals.github.io/buddy-studdy/en/mcp.html)

## Executive summary

BuddyStudy provides a public, authenticated Model Context Protocol endpoint at
`POST /api/v1/mcp?catalog=0.3`. Depending on the grant, a client can read the current user's
profile, resume, interests, studies, questions, grading feedback, scores, and
topic-level statistics, plus private Voice Tutor quota, session history, and
Tutor Learning Results. A saved study node's learning history reads the same
canonical QUESTION/VOICE_TUTOR records as the Records tab. Publicity and comments
use that same record identity; full voice session evidence stays owner-only. With the relevant permissions, a user can also create studies or topics,
request questions, submit answers, save authored Q&A, and delete confirmed
records or a study subtree. The public OAuth catalog excludes profile editing.

The MCP transport retains the current Jackson 2 wire mapper and explicit Jackson 3 schema validator, matching the deployed Spring AI boundary. Startup and HTTP schema tests cover this combination.

The implementation targets MCP `2025-11-25` through Spring AI `2.0.1` and the
MCP Java SDK `2.0.1` with its explicit Jackson 3 schema validator. It uses stateless Streamable HTTP so requests can be
served by any backend task without in-memory session affinity. The current
Java SDK does not claim full support for the newer MCP `2026-07-28` protocol,
so each intended host must be compatibility-tested before production rollout.

The server defaults to `MCP_SERVER_ENABLED=false` in new deployments.
The hosted production service enables MCP with per-user OAuth. See the
[public verification record](verification/2026-12-24-codex-mcp.md).

## Codex and ChatGPT connections

The current catalog uses `https://api.ghkdqhrbals.org/api/v1/mcp?catalog=0.3`.
The legacy URL and OAuth resource remain `https://api.ghkdqhrbals.org/api/v1/mcp`.
The query selects tools only. Both URLs require the same account authorization.

- [Official BuddyStudy plugin](https://chatgpt.com/plugins/plugin_asdk_app_6ae65ced3f908191ba7ddf9ba790bd25)
- [Codex setup and permission selection](https://ghkdqhrbals.github.io/buddy-studdy/mcp.html)
- Registry name `io.github.ghkdqhrbals/buddystudy`. Plugin directory search, registry
  discovery and the user's local MCP configuration are independent.

Current Codex clients discover `client_id_metadata_document_supported`.
We pre-register the public [Codex client](https://chatgpt.com/oauth/codex/client.json)
and [ChatGPT client](https://chatgpt.com/oauth/client.json) metadata. Recheck
these upstream documents before changing callback rules. No arbitrary client
URL is fetched. No unauthenticated dynamic registration endpoint is exposed.

The Codex native client can return only to `http://127.0.0.1:PORT/callback` or
`http://localhost:PORT/callback` on a nonprivileged port. The selected URI,
including the port, is bound to the grant. The ChatGPT metadata identity can
only use the original stable HTTPS callback when configured. The existing
provided client keeps its configured exact allowlist. S256 PKCE, the canonical
resource, per-client redemption, refresh isolation and revocation apply to both.
The browser obtains the client name and permissions from a cookie-bound session.
The Codex disclosure version is `codex-learning-2026-12-24`.

## End-user OAuth mode

Set both `MCP_SERVER_ENABLED=true` and `MCP_OAUTH_ENABLED=true` to use the
end-user connection. The portable plugin and exact ChatGPT registration settings
are in [plugins/buddystudy](../plugins/buddystudy/README.md). This is an ordinary
user account connection, not an administrator account integration.

- OAuth protected-resource discovery: `/.well-known/oauth-protected-resource`
  and `/.well-known/oauth-protected-resource/api/v1/mcp`.
- Authorization-server discovery: `/.well-known/oauth-authorization-server`.
- `GET /oauth/authorize`: validate the predefined public client, exact redirect,
  response type, resource, scopes, state and S256 PKCE challenge; issue a
  per-request HttpOnly Secure SameSite=Lax browser cookie.
- `/oauth/connect.html`: KO/EN Apple, Google or email login for an existing ACTIVE
  account, followed by required account terms and separate consent for the requesting client.
  Email accounts can choose their password or an emailed code on the first screen.
  The hourly password failure limit is five per email address, shared across
  authorization requests. Successful password sign-ins do not spend this limit
  or the email-code delivery allowance. Both login methods count towards the
  network limit of 30 attempts per hour. Throttled password requests return 429.
  Social login requires an exact existing provider/subject match; it never links
  accounts by email. New users can open the App Store from the sign-in chooser
  and register in the iPhone app. The link opens separately and carries no
  OAuth parameters. An expired request links to the localized setup guide.
  The OAuth flow never creates accounts or requests app or administrator tokens.
  An emailed code signs in the single active EMAIL account for that address,
  even when Apple or Google accounts share it. If no active EMAIL account exists,
  a single active Apple or Google account remains eligible. Multiple active EMAIL
  accounts, multiple social accounts without an EMAIL match, and unknown addresses
  receive the same acknowledgement without a code. Email delivery to Apple relay
  addresses requires relay sender configuration. Request lifetime is 10 minutes,
  codes have 8 digits and at most five attempts; Redis limits request volume.
- `POST /oauth/token`: form-encoded authorization-code + S256 exchange or rotating
  refresh. A provided public client uses `token_endpoint_auth_methods_supported:
  ["none"]`. The provided registration and the pinned metadata clients use no
  shared secret. `resource` is checked on
  authorization and token requests. Every valid callback includes `iss` and state.
- Access tokens last at most 15 minutes. Refresh authorization has an absolute
  30-day lifetime from the initial consent and does not slide on renewal.
  Without `offline_access`, the connection expires with its access token.
- `POST /oauth/revoke` revokes a connection using its current access/refresh
  credential. `GET /oauth/manage` provides fresh email-code login and a bounded
  active-connection list with immediate disconnection. Management-only browser
  requests cannot authorize a client. Existing app sessions can also use
  `GET /api/v1/me/mcp-connections` and `DELETE /api/v1/me/mcp-connections/{id}`.

Discovery and invocation share the central `OAUTH_TOOL_SCOPES` and
`OAUTH_RESOURCE_SCOPES` mappings in `BuddyStudyMcpAdapter`. HTTP `tools/list` and
`resources/list` are filtered by the current request's verified OAuth scopes,
before the response is logged. Discovery never caches a broader grant's catalog
for another request; native device-session discovery retains its existing tools.

| OAuth scope | Exposed operations |
| --- | --- |
| `learning:read` | Owned studies, questions, records, grading progress, voice learning history and topic statistics |
| `learning:write` | Study/topic creation and edits, suggestions, question generation, answer submission, follow-ups, skips and custom questions |
| `learning:delete` | Explicitly confirmed owned study or record deletion |
| `profile:read` | `get_my_context` and `buddystudy://me/context`: private profile, saved resume and interests |

Profile editing, credentials and administrator operations remain unavailable.
Existing owner-scoped use cases and permissions still apply. Older grants do not
gain new scopes through refresh; reconnect and explicitly consent when profile or
write access is needed. OAuth tokens are rejected by ordinary app APIs and app
device tokens are rejected by MCP in OAuth mode. Reads and study/topic creation
consume no question quota; generation and grading retain existing account limits.

Grant/code/access/refresh/browser-secret values are random; only their hashes are
persisted, together with canonical resource, client, owner, scopes, expiry, and
consent version/time. A MySQL row lock serializes redemption, rotation and
revocation; consumed refresh hashes live in a separate FK-cascading table. Reuse
of a redeemed refresh token revokes the whole connection. Expiry/withdrawal is
checked on every token use and account deletion cascades to all OAuth data.
Bounded hourly cleanup deletes expired grants and their replay evidence, including
while the connection feature is disabled. Redis contains only hashed-key rate
counters (one-hour TTL), not OAuth credentials or learning records.

Browser POSTs require the configured exact Origin, a custom intent header and
the per-request cookie. Pages and responses are no-store, frame-protected, and
use a self-only CSP. OAuth bodies, query values, cookies and redirect Locations
are excluded from application logs; backend Nginx uses a path-only access format.
MCP bodies remain suppressed and credential headers are redacted.

The immutable profile disclosure uses consent version
`learning-profile-manage-2026-10-31` and KO/EN/JA copies of
`chatgpt-profile-learning-2026-10-31.html`. Learning-only grants retain their
corresponding read or management disclosure. Optional connection consent does not
replace required app terms or silently agree to them. Disconnecting does not
delete already-shared ChatGPT content.
Production rollout, actual SMTP/Apple relay delivery and ChatGPT registration,
callback/refresh compatibility and public directory review are separate steps;
a local plugin package is not a published directory listing.

## Scope and non-goals

In scope:

- private profile, resume Markdown, and interests;
- owned study-tree reads, root creation, child-topic creation, and confirmed
  subtree deletion;
- bounded pending-question and record reads;
- cursor-paged, node-scoped ordinary and voice learning history, with optional
  descendant inclusion and original/localized text views;
- asynchronous question request and process polling;
- asynchronous answer submission and grading polling. Each MCP process read
  coalesces status checks for at most six seconds, returns immediately for a
  terminal process, and retains the supplied grading-event cursor. A still-pending
  result remains nonterminal; the host must continue polling the same process.
  Generation/grading is never restarted by a process read, and the existing
  ten-second read timeout and cancellation behavior still bound the call;
- grading score, feedback, explanation, and rubric details;
- read-only Voice Tutor quota, bounded session history, transcript/result detail,
  and safe optional-recording status metadata;
- topic-first statistics and study-tree growth;
- MCP resources for compact, stable context reads.

Out of scope for this release:

- public or anonymous MCP data access;
- MCP sampling, elicitation, prompts, subscriptions, or server-side sessions;
- direct synchronous OpenAI generation from an MCP request;
- starting, streaming, reconnecting, ending, extending, recording, uploading,
  downloading, or deleting a Voice Tutor session or recording;
- a second record store or direct `UserDefaults`/client persistence path;
- dynamic client registration (DCR), CIMD and public/anonymous tool access;
- automatic production activation or deployment.

## Architecture

```text
MCP host
  -> POST /api/v1/mcp
  -> RequestLoggingFilter (metadata only; bodies suppressed)
  -> BearerTokenFilter (JWT + active session + device ownership)
  -> WebFluxStatelessServerTransport
  -> McpLoggingServerTransport (one redacted exchange for the final SDK result)
  -> BuddyStudyMcpPort / BuddyStudyMcpAdapter
  -> BuddyStudyMcpUseCase / BuddyStudyMcpService
  -> existing Profile, Study, Record, Question, Grading, Stats, and Voice Tutor read UseCases
  -> existing outbound ports and MySQL/Redis adapters

Private learning context
  -> LearningContextUseCase / LearningContextService
  -> LearningContextPort
  -> user_learning_contexts (one row per users.id, ON DELETE CASCADE)
```

The transport copies the already-verified `Principal` and the server-generated
parent HTTP request ID into
`McpTransportContext`. It never copies the Authorization header or raw bearer
token. Tool arguments never include `userId`; every domain read and write is
scoped by the authenticated principal. The MCP composition service has an
explicit `@RequirePermission` boundary on every public operation, including
operations whose legacy controller was the only previous permission boundary.

The HTTP server and local voice bridge explicitly select the SDK's Jackson 3
JSON Schema validator through `McpJsonSchemaValidatorProvider`. Spring AI 2.x
uses NetworkNT's Jackson 3 ABI; selecting the SDK's Jackson 2 validator by
classpath order would fail at runtime. Serialization remains on the existing
application mapper and crosses the validator boundary as JSON-compatible maps.
Input, output and schema validation stay enabled. Invalid-result diagnostics
are replaced with fixed text before the SDK logging wrapper can quote private
arguments or tool results.

## Voice LLM integration

The active iOS runtime is `realtime-native-v1`. An enabled MCP HTTP endpoint
alone does not register tools with the voice model. The local
`McpVoiceTutorToolAdapter` reuses owner-scoped MCP handlers for saved studies,
records, statistics, canonical questions and grading, including the read-only
`suggest_study_topics` function. Voice focus uses `select_voice_study` and
`advance_voice_study`. Ordinary writes use `prepare_voice_study_mutation` and
`confirm_voice_study_mutation`; raw create/update/delete tools and the batch
`create_study_topics` tool are not advertised or executable by the native model.
The model receives no app bearer or independent MCP credential. This local
bridge does not enable the external HTTP MCP endpoint.

- Calls are registered from one matching completed provider response before
  execution, then run serially away from provider receive. An exact
  `function_call_output` acknowledgement gates continuation. Ordinary arguments
  and results are bounded to 16 KiB; unknown writes are never retried blindly.
- `list_studies(parent_study_id: ...)` reads direct saved children of one owned
  parent. `get_study` reads one node. `suggest_study_topics` recommends a bounded
  set for an exact saved parent; it neither creates user studies nor spends
  question quota. A root is depth 0, and a saved tree permits four descendant
  levels. Expand chosen branches lazily instead of generating every branch.
- Existing history scope, canonical saved-question/answer grading, active
  draft preservation and current lesson revision checks remain authoritative.
  Recognition and model prose never substitute for a reviewed answer or a
  saved grade. Topic setup never becomes a graded learning record.
- `prepare_voice_study_mutation` stores an immutable current-turn proposal after
  reading the owned target. `confirm_voice_study_mutation` requires the learner's
  reply after the exact prepared confirmation question has played. Changes to
  the proposed target or patch require a new proposal. Discovery, topic creation
  and question generation remain separate operations.

### Structured user input

A client advertises `X-Voice-User-Input-Protocol: user-input-v1` on SDP and control
requests. SDP initially excludes `request_user_input`; only a supported,
authenticated control handshake adds and verifies its definition. Older native
clients keep the ordinary voice catalog and cannot be left waiting for a form
they do not render.

`request_user_input` accepts a title and 1–5 questions. Each question contains an
ASCII ID, prompt, `single`, `multiple` or `text` selection mode, up to eight
ID/label options, and `allowFreeText`. Text mode has no options and allows text.
Mixed selected options and typed text are supported. No defaults are selected,
and all questions require an explicit answer or cancellation. Titles and labels
are at most 200 UTF-16 units, prompts 500, IDs 80, and each answer's typed text
2,000. This tool alone permits 64 KiB arguments/results so five long Korean
answers fit; the provider event envelope remains bounded to 64 KiB.

The server sends `buddystudy.voice.user_input.request` with UUID `requestId`,
`sessionId`, `attemptId`, monotonically increasing `sequence`, title and
questions. The app echoes the three IDs in `.submit` with
`answers: [{questionId, selectedOptionIds, text}]`, or in `.cancel`. Neither
speech nor model output submits the form. Pending input holds microphone turns
and tutor responses independently of explicit call pause. Muted input buffers
are cleared periodically; submission/cancellation waits for its input-clear
acknowledgement before the server sends `.state` with `submitted` or `cancelled`
and completes the exact provider tool. Existing pause/resume clear boundaries
remain separate. A terminal call clears the server form silently, while actual
session ending/ended owns client microphone teardown.

Malformed answers retain the form with `.state` phase `pending` and
`INVALID_ANSWERS`; a recoverable batch failure uses `ACTION_FAILED`. Matching
repeated submissions resend only their terminal receipt. Stale request,
account, session and attempt identities cannot act on another form. Only an
acknowledged explicit human result renews the tool-round budget; the total
session call-ID cap is unchanged. Form text is not written to diagnostic or MCP
exchange logs. It is supplied to the provider as the learner's tool result.

A submitted form also appends one new common USER transcript row through a
private structured-input event. Its reserved `buddystudy-user-input-` item ID
exposes `STRUCTURED_INPUT` provenance, distinct from audio transcription. The
row preserves selected labels and exact typed text, including surrounding
whitespace, using bounded question IDs instead of full prompts so every valid
form fits the 20,000-character transcript limit. Provider input/tutor items
cannot claim the reserved prefix. This source cannot become a graded answer or
learning-evidence answer. Only successful persistence and the exact tool-output
ACK advance the native human boundary, so successive GUI choices can select
different saved topics without another spoken turn. Its absent preceding
spoken tutor prevents a preference form from confirming an ordinary write.
Cancellation creates no row and clears the old learner authority after ACK.
A failed or timed-out evidence write closes the form without focus authority;
any already-completed topic batch is reported and must not be repeated.

For explicit multi-topic creation, the model supplies an optional
`studyTopicProposal: {parentStudyId, topics, difficultyLevel}` instead of an
ordinary preference form. The adapter re-reads the exact owned parent and
freezes 1–8 candidate topics and one level in a private proposal. The server
constructs all displayed confirmation text and option IDs; model-authored form
labels cannot change the action. Submitting that immutable form creates only
selected topics through the internal `create_study_topics` handler. The batch
holds the owner lock, verifies expected parent metadata and depth, and saves
atomically. Existing normalized sibling topics are returned with their actual
unchanged levels. Only verified created IDs emit tree refresh hints, and no
question is generated or charged.

Write proposals bind owner, authentication session, provider call and lesson
revision, expire after at most ten minutes, and are bounded to 256 entries.
Repeating the same selection returns its verified result without another write;
uncertain results can retry only the same frozen selection. Stale/expired
proposals, changed selections, and final tree/depth validation failures close
the form and return an error so the model can prepare a new proposal.
Typed alternative topics are first collected as
preferences, then shown in a new immutable write proposal. Ordinary forms never
implicitly approve a mutation.

## Transport and connection

- Endpoint: `https://api.ghkdqhrbals.org/api/v1/mcp`
- Methods: `POST`; stateless `GET` returns `405`
- Content type: `application/json`
- Required Accept values: `application/json, text/event-stream`
- Authentication: `Authorization: Bearer <dedicated OAuth token>` in OAuth mode; a BuddyStudy app token only in controlled legacy mode.
- Protocol compatibility: `2025-11-25`
- Sessions: none

Example initialization:

```http
POST /api/v1/mcp HTTP/1.1
Host: api.ghkdqhrbals.org
Authorization: Bearer <access-token>
Content-Type: application/json
Accept: application/json, text/event-stream

{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"example-host","version":"1.0.0"}}}
```

The normal BuddyStudy token is device/session-bound and currently valid for up
to 90 days. It is suitable for controlled development connections, but it is
not an OAuth 2.1 MCP access token and is broader than a third-party LLM should
receive. Never put it in prompts, logs, repository files, or browser code.

## Tools

| Tool | Effect | Permission | Important contract |
| --- | --- | --- | --- |
| `get_my_context` | Read | `profile:read` | Private profile, resume, interests |
| `update_my_learning_context` | Write | `profile:update` | Omitted fields are preserved; empty values clear |
| `list_studies` | Read | `study:read` | Bounded `limit`/`offset` page |
| `get_study` | Read | `study:read` | Owned node plus pending/latest question |
| `update_study` | Write | `study:update` | Owner-scoped topic/level patch; omitted metadata stays unchanged |
| `create_root_study` | Write | `study:create` | Owner-scoped create-only root; default level 5; normalized existing root is returned unchanged; no question quota |
| `create_study_topic` | Write | `study:create` | One selected descendant through depth 4 (root 0); existing deeper nodes preserved; no question quota |
| `suggest_study_topics` | Catalog write | `study:create` | 1–10 candidates for one owned parent, catalog-first with lazy generation; no saved user nodes or question quota |
| `create_study_topics` | Write | `study:create` | Atomic batch of 1–10 explicitly selected direct children; all conflicts checked before saving; same-parent replay preserves settings; no question quota |
| `delete_study` | Destructive | `study:delete` | Requires `confirm=true`; deletes descendants |
| `list_pending_questions` | Read | `record:read` | Bounded active-question page |
| `request_question` | Write | `question:create` | Requires stable `idempotency_key`; returns correlation ID |
| `get_question_process` | Read | `record:read` | Poll until `terminal=true`; no remaining question quota required |
| `submit_answer` | Write | `record:update` | Preserves the authored answer; queues grading |
| `get_grading_process` | Read | `record:update` | Cursor uses `after_event_id`; poll until terminal |
| `save_custom_records` | Write | `learning:write`, `record:update` | Save 1–20 authored question and answer pairs to an owned study. Each item requires a stable key, question and answer. New records use the owner’s current visibility default. |
| `list_records` | Read | `record:read` | Common QUESTION/VOICE_TUTOR `limit`/`offset` page, with canonical IDs and type-specific feedback |
| `get_record` | Read | `record:read` | Either canonical record type; ordinary grading or nullable spoken voice assessment, never fabricated grading |
| `list_study_learning_records` | Read | `study:read`, `record:read`, and `voice-tutor:read` | Owned node's mixed question/voice cursor page; default 5, maximum 30; exact node and original text by default |
| `get_voice_learning_record` | Read | `voice-tutor:read` | One owned persisted voice exchange; positive numeric `voiceRecord.id`, original text by default; never an ordinary question ID |
| `list_voice_tutor_sessions` | Read | `voice-tutor:read` | Owner-scoped opaque-cursor page; returns `sessions` and `nextCursor` without live-session mutation |
| `get_voice_tutor_session` | Read | `voice-tutor:read` | Owned session, bounded transcript turns, private learning result, and safe recording status metadata; never binary audio, object keys, or signed URLs |
| `get_voice_tutor_quota` | Read | `voice-tutor:read` | Server-owned seconds, remaining time, and reset boundary |
| `get_topic_stats` | Read | `stats:read` | Topic-first, bounded statistics |
| `get_study_growth` | Read | `stats:read` | Optional UTC interval |

Tool errors use MCP `isError=true` with structured `code`, HTTP-style `status`,
and a safe message. Business and validation failures are exposed without stack
traces. Unexpected exceptions produce a generic internal error; exception
diagnostics contain only the operation name and exception type. The separate
administrative exchange log retains the redacted request and safe error result.

The legacy application/REST root settings upsert remains available to the iOS
sync flow, but it is intentionally not published as an MCP tool. External AI
clients have exactly one root-creation contract, `create_root_study`, so a new
root request cannot accidentally select an upsert that overwrites scheduling or
prompt settings.

### Learning-history arguments and results

- `list_study_learning_records` requires a positive integer `study_id`.
  `scope` is `node` (default) or `subtree`; `limit` is 1–30 (default 5).
  Omit `cursor` on the first page; subsequent cursors must be the returned
  `nextCursor`, 1–512 characters, for the same owner, study and scope.
- `get_voice_learning_record` requires positive integer `record_id`, taken from
  a returned `voiceRecord.id` and sent as a JSON number. Do not pass the page's
  `voice:123` envelope ID or a `questionRecord.id` to this tool.
- Both accept `language=ko|en|ja` (default `ko`) and
  `view=original|localized` (default `original`). The existing `list_records`
  and `get_record` contracts now read both types with their existing `localized`
  default and canonical `record.id`, not the legacy voice evidence ID.

The mixed page returns `{items, nextCursor, hasMore, limit}`. Each item has
`source=QUESTION|VOICE_TUTOR`, its exact `studyId`, a common `record`, and the
backward-compatible `questionRecord` or `voiceRecord`; envelope IDs are `question:<id>` or
`voice:<id>`. Ordering is timestamp descending, source ascending, then numeric
record ID descending. A deletion during hydration can leave an empty page with
`hasMore=true`; use its next cursor rather than treating it as empty history.

`record.recordType` distinguishes `QUESTION` (optional `gradingResult`) from
`VOICE_TUTOR` (safe `voiceRecord` content with nullable spoken score, feedback,
strengths, improvements and depth). Common record payloads exclude private
session/turn/tree evidence. Legacy voice detail additionally returns `recordId`
to link to this canonical identity while keeping its original `id` unchanged.

Owner-only voice evidence detail preserves the saved topic/level, nullable supported score,
question/answer/feedback text, strengths and improvements, depth summary, and
session/turn evidence. `localized` can enqueue bounded read repair through the
existing translation outbox/stream; unavailable translations fall back to
original text, with `translationPending` describing localization progress.
Translation never rewrites source evidence, node IDs, levels or scores. These reads do not
submit answers, create public/ordinary questions, consume question quota or
replace an active draft.

## Resources

| URI | Content |
| --- | --- |
| `buddystudy://me/context` | Private profile, resume, and interests |
| `buddystudy://studies` | First 200 owned study nodes |
| `buddystudy://records/recent` | 30 recent completed records with grading results |
| `buddystudy://voice-tutor/sessions/recent` | Recent owned Voice Tutor session summaries; use `get_voice_tutor_session` for transcript/result detail |
| `buddystudy://voice-tutor/quota` | Current server-owned Voice Tutor seconds and reset boundary |

Resources reuse the same authenticated use cases and permission checks as
tools. They are snapshots, not subscriptions.

## Data model and lifecycle

`user_learning_contexts` is separate from the public/community profile:

| Column | Contract |
| --- | --- |
| `user_id` | Primary key and FK to `users.id`; delete cascades |
| `resume_markdown` | Optional Markdown, at most 50,000 characters |
| `interests_json` | JSON array; at most 50 unique entries, 100 characters each |
| `created_at`, `updated_at` | UTC persistence timestamps |

Interest values are trimmed, internal whitespace is normalized, and duplicate
values are removed case-insensitively while preserving first-seen spelling.
Patching `null`/an omitted field preserves it. Blank resume text or an empty
interest list clears that field. When both fields are empty the row is deleted.
Account deletion removes the row through the database foreign-key cascade.

Resume and interest data is never added to `UserProfileResponse`, public
question payloads, analytics events, or Sentry attachments. Authenticated MCP
context reads and writes can appear as bounded, redacted administrative
exchange bodies, under the same operator access boundary as REST API logs.

## Core flows

Question generation:

```text
request_question(study_id, idempotency_key)
  -> existing quota reservation + Saga + transactional Outbox
  -> correlationId returned immediately
  -> get_question_process(correlationId)
  -> generated question returned when terminal=true
```

Answer grading:

```text
submit_answer(record_id, answer=authored_answer)
# For MULTIPLE_CHOICE, submit only the user's chosen option ID:
submit_answer(record_id, selected_option_id=chosen_option_id)
  -> immutable answer persistence + grading Outbox
  -> grading correlationId returned
  -> get_grading_process(correlationId, after_event_id)
  -> get_record(record_id) for final score and feedback
```

Voice Tutor history:

```text
get_voice_tutor_quota()
  -> effective TIER2/TIER3 entitlement + current user_voice_quota projection
list_voice_tutor_sessions(limit, cursor?)
  -> bounded owner-scoped {sessions, nextCursor}; no realtime allocation
get_voice_tutor_session(session_id)
  -> owned session + bounded transcript turns + private Tutor Learning Result
```

Study-node learning history:

```text
list_study_learning_records(study_id, scope="node", limit=5, view="original")
  -> {items, nextCursor, hasMore, limit}
  -> either type: get_record(record.id, view="original")
  -> optional owner-only voice evidence: get_voice_learning_record(voiceRecord.id, view="original")
```

Read `subtree` only when descendant history is wanted, and retain each item's
actual node ID. In voice calls, begin with a small exact-node page (the tutor
prompt recommends 3 records) for the agreed lesson focus. Prior answers are
reference evidence, not permission to change the topic, difficulty or learning
state. On `RESULT_TOO_LARGE`, request a smaller page; do not retry an oversized
single record indefinitely or claim that an unavailable read proves no history.

These reads never call the OpenAI Realtime provider, reserve a new session, or
read or mutate an answer draft. The session/quota read use case may settle a
stale/expired session and lazily advance an overdue quota period before returning
the authoritative snapshot. That housekeeping is owner-scoped and does not let
MCP explicitly end, extend, or stream a live session.

Create-only root study:

```text
create_root_study(topic, difficulty_level=5)
  -> authenticate the registered owner and take the owner mutation lock
  -> return the normalized matching owned root unchanged with created=false
     OR create one root with product defaults and created=true
  -> never create a question, consume question quota, or replace existing settings
```

The external HTTP MCP tool performs that create-only operation directly. During
a live voice call, one final persisted, semantically clear learner choice to
begin one named topic as a new saved study invokes it immediately; natural
first-person wording needs neither imperative grammar, literal create/save/root
words, restatement nor contextual agreement. Structured semantic assessment and
an independent semantic attestation bind the exact learner-spoken topic and
effective level to a one-shot server lease, reject different tool arguments and
consume the lease immediately before the write. They do not classify intent with
regex, keyword lists, utterance length, punctuation or sentence completeness.
Generic “yes”, ordinary interest, recommendation requests, tutor suggestions,
checkpoints and newer speech cannot authorize creation. Either `created=true`
or `created=false` remains only a saved-study result. The voice bridge takes the
trusted positive readback ID from that result, schedules an exact server-owned
`get_study` call, and does not schedule spoken acknowledgment until both outputs
are acknowledged and the readback proves the exact root. A missing or mismatched
readback produces only an unverified-outcome message and does not retry the
mutation. Lesson focus still requires the verified read-back root to be spoken as
a new start offer, a new learner agreement and `select_voice_study`. Only a real
new row is eligible for the existing live `buddystudy.voice.study.changed` hint.
Its sanitized wire payload
contains only the event type, positive study ID, server-owned change kind and a
bounded deleted-ID list (empty for creation); it never forwards tool output,
topic text, levels, prompts or credentials. If the call is still valid and the
hint is delivered, iOS fetches that exact node. Normal study sync remains
authoritative, and `created=false` requests no false refresh hint.

Study deletion:

```text
explicit user confirmation
  -> delete_study(study_id, confirm=true)
  -> owned node and descendants deleted
  -> existing question records retained with study_id = NULL
```

## Security and privacy controls

- `/api/v1/mcp` is covered by the existing `/api/**` authenticated boundary.
- The bearer filter verifies signature, expiration, active `user_devices`
  session, and device match before exposing the principal.
- Anonymous device accounts are rejected by the MCP use case.
- Every operation is owner-scoped and has an explicit permission annotation.
- The transport validates `Host` against `MCP_ALLOWED_HOSTS` and rejects any
  supplied `Origin` unless it is in `MCP_ALLOWED_ORIGINS`.
- Request and response bodies for `/api/v1/mcp` and route-equivalent
  matrix-parameter variants are never captured by the API exchange logger.
  HTTP request metadata remains available operationally. A separate MCP
  observer captures parsed, redacted arguments and the final SDK result after
  schema validation, without buffering the raw HTTP stream.
- Delete requires both a destructive tool annotation and server-enforced
  `confirm=true`.
- Page sizes, string lengths, arrays, timestamps, enums, and unknown arguments
  are constrained by JSON Schema and application validation.
- The server never accepts a caller-supplied user ID or token passthrough.
- Voice Tutor transcript turns, results, consent state, and recording metadata
  and node-linked voice learning exchanges remain private owner-scoped content.
  Administrative MCP exchange logs contain bounded, redacted tool arguments and
  returned content; they do not become provider-history bodies, analytics, or
  exception messages. MCP has no tool/resource
  for realtime frames, locally pending files, S3 object keys, upload grants, or
  presigned playback URLs, regardless of whether the owner explicitly recorded
  a call through the iOS app.

## Configuration

| Environment variable | Default | Meaning |
| --- | --- | --- |
| `MCP_SERVER_ENABLED` | `false` | Registers the MCP route and server; explicit opt-in is required in every profile |
| `MCP_ALLOWED_HOSTS` | BuddyStudy production/dev hosts plus loopback | Comma-separated exact or wildcard-port Host allowlist |
| `MCP_ALLOWED_ORIGINS` | empty | Comma-separated browser Origin allowlist; empty rejects supplied origins |
| `MCP_OAUTH_ENABLED` | `false` | Enables OAuth routes/discovery and switches MCP to dedicated learning-scoped tokens |
| `MCP_OAUTH_TRUST_PROXY` | `false` | Trust gateway-overwritten `X-Real-IP` for rate limits; enable only with no direct backend exposure |
| `MCP_OAUTH_ISSUER` | `https://api.ghkdqhrbals.org` | Canonical HTTPS origin; resource is the issuer plus `/api/v1/mcp` |
| `MCP_OAUTH_CLIENT_ID` | `buddystudy-chatgpt` | Predefined public client ID, no client secret |
| `MCP_OAUTH_REDIRECT_URIS` | `https://chatgpt.com/connector_platform_oauth_redirect` | Exact comma-separated callback allowlist |
| `MCP_REQUEST_TIMEOUT_SECONDS` | `30` | Tool/resource timeout, clamped to 5–120 seconds |

At least one allowed host is required when the server is enabled. Reverse
proxies must preserve the public Host header. No new port, container, Redis
Stream, or Nginx location is required because the route uses the existing
backend HTTPS origin.

## Capacity, reliability, and observability

- Stateless transport has no MCP session allocation, sticky routing, or
  per-task session state.
- Existing R2DBC pool limits and domain transaction boundaries apply.
- Long-running AI work remains in the existing Redis Stream/Outbox workers;
  MCP calls enqueue and poll instead of holding an HTTP connection.
- Record, study, pending-question, Voice Tutor, and statistics reads are bounded.
- Administrative API Logs and API Performance include both REST and MCP calls;
  select method `MCP` to restrict results. MCP rows retain a unique request ID,
  trusted user ID, operation/tool/resource, HTTP or voice transport, start/end
  timestamps, duration in milliseconds, error code, and redacted request/response
  bodies. HTTP rows link their parent REST request ID; voice rows link session
  and provider call IDs when available.
- Each body is redacted before a 2,000-character preview cap. Credentials,
  tokens, audio/binary fields, signed URLs, and recording grants are masked;
  unparseable JSON-like text fails closed. Exchange-log failures cannot fail or
  replay a business operation. Internal retries are timed as one logical call;
  cancellation is recorded as status `499` and still propagates.
- HTTP MCP observation surrounds the final SDK response, covering schema
  failures, unknown tools, discovery, and resources. Voice observation surrounds
  execution, explicit answer submission/skip, and `voice/progress` polling.
  Inner shared adapters suppress duplicate exchange logs. Pre-handler HTTP
  rejections remain visible through the existing REST metadata log.
- Dedicated structured `mcp_exchange` logs are emitted for local voice calls as
  well as HTTP MCP. The existing REST `api_exchange` marker, HTTP RPS metrics,
  Grafana dashboards, and outage alert queries retain their original meaning.
- Existing Grafana/Loki alerts own runtime outage detection. GitHub Actions
  must not add MCP smoke calls or runtime health gates.

## Rollout and rollback

Before enabling production:

1. For the ChatGPT learning connection, publish the immutable KO/EN/JA
   connected-learning disclosure and existing privacy policy. The browser records
   separate optional consent; it must not silently agree to required app terms.
2. Register the provided public client and exact ChatGPT callback, then enable
   `MCP_OAUTH_ENABLED=true` with `MCP_SERVER_ENABLED=true`. Do not distribute
   normal app tokens to third-party hosts.
3. Keep the legacy profile-capable mode private. It additionally requires a full
   privacy-policy update covering optional resume/interests, required agreements,
   transaction-safe per-account write budgets and edge rate limits before any
   automated third-party write exposure.
4. Set an exact production Host allowlist and only the browser Origins actually
   required by approved clients.
5. Run host compatibility tests for initialize, tools/list, tools/call,
   resources/list, resources/read, asynchronous polling, and errors.
6. Enable the two flags through the backend-only deployment module.
7. Observe latency, authorization errors, quota errors, and unexpected MCP
   operation failures in existing dashboards without inspecting body content.

Rollback is both `MCP_SERVER_ENABLED=false` and `MCP_OAUTH_ENABLED=false` followed by a backend-only rollout. The
database table can remain safely unused; do not reverse the Flyway migration or
delete user data during an application rollback. If the feature is retired,
provide an explicit user-data export/deletion path before a later additive
migration removes storage.

## Verification

```sh
cd backend
./gradlew --no-daemon :application:test :infra:test :tutor:test
./gradlew --no-daemon :tutor:bootJar :tutor:processAot

# Focused OAuth checks without Docker-dependent tutor test AOT context discovery:
./gradlew --no-daemon :application:test --tests '*McpOAuthServiceTest' \
  :infra:test --tests '*McpOAuth*Test' --tests '*BuddyStudyMcpAdapterTest' --tests '*RequestLoggingFilterTest' \
  :tutor:test --tests '*McpServerConfigTest' --tests '*McpOAuthSecurityTest' -x :tutor:processTestAot
```

The OAuth suite verifies discovery, CSRF/browser-cookie checks, denied consent,
exact callback/resource/client/PKCE checks, one-time code redemption, refresh replay
revocation, expiry/withdrawal, account ownership, app-token separation, hidden and
blocked write/private-context tools, JSON persistence, concurrent R2DBC code
redemption, account FK cascade, and body/header log suppression. H2 exercises
R2DBC transactions; the MySQL Flyway migration still needs MySQL verification.
Browser QA uses a local API fixture and does not prove SMTP or live ChatGPT OAuth.

The targeted suite also covers learning-context normalization and deletion, R2DBC
insert/update/FK cascade, MCP tool contracts and destructive hints, bearer
principal propagation, body-log suppression, transport media/Origin handling,
and the `/api/**` authentication boundary. MySQL Testcontainers verification
requires a running Docker daemon.

## References

- [MCP 2025-11-25 authorization](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization)
- [MCP 2025-11-25 transports](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
- [Spring AI MCP server documentation](https://docs.spring.io/spring-ai/reference/api/mcp/mcp-server-boot-starter-docs.html)
- [MCP Java SDK 2.0.1](https://github.com/modelcontextprotocol/java-sdk/releases/tag/v2.0.1)


### Local verification, 2026-10-20

- Full `:application:test`: 372 passed; full `:infra:test`: 200 passed.
- Tutor MCP transport/security selection: 8 passed, including non-empty tool
  registration with the Jackson 3 schema validator.
- `:tutor:bootJar` and `:tutor:processAot`: passed; OAuth controller/model binding
  appears in generated native reachability metadata.
- Final targeted R2DBC persistence checks passed after aligning pending-code
  retention with its actual code expiry.
- `node --check` for the browser script, plugin JSON parse, deployment-template
  YAML parse, and `git diff --check`: passed.
- CUA Playwright/local API fixture: KO email/code/consent, disconnect and empty
  state, EN language switching, default desktop and 390×844 layout verified with
  screenshots and no browser warnings/errors. Browser plugin/skill was absent;
  the available CUA in-app browser's documented Playwright surface was used.
- Docker was unavailable. MySQL Flyway/Testcontainers and tutor test AOT discovery
  were not completed; targeted tutor tests excluded `:tutor:processTestAot`.
- Not verified live: SMTP/Apple relay delivery, production deployment,
  ChatGPT registration/callback/refresh, and public directory acceptance.


### Consent screen revision, 2026-10-21

The browser flow now separates email login, code verification, consent and
connection management. Consent uses a white/black/gray palette, short Korean
labels without middle-dot separators, one account row, three disclosure rows,
and paired cancel/allow actions. Existing connections are fetched only in
management mode, never as a prerequisite for consent. A browser-cookie/Origin-
protected `/oauth/restart` creates a fresh unverified grant for account switching,
preserves the registered callback/PKCE/state, and invalidates the old pending grant.
It does not revoke a previously established connection.

Verification: OAuth application tests (12) and controller tests (8) passed;
`:tutor:bootJar`, script syntax and whitespace checks passed. CUA/IAB local-fixture
QA covered login/code/consent, account switch, KO/EN, management separation and
revoke/empty states at desktop and 390×844 mobile width. No console errors or
layout overflow were observed. Screenshots were compared with the design concept;
monochrome colors, removed mark and simpler copy follow the user's later direction.
Production deployment and live OAuth/SMTP verification remain separate.

Consent disclosure correction (2026-10-21): retained the monochrome layout and
restored full visible explanations before the consent actions: shared and excluded
information, read-only limitations, private content, transmission to OpenAI and
account data settings, maximum 30-day authorization, optional consent, revocation
and previously shared conversation content. No accordion hides these disclosures.
KO/EN local-fixture browser QA passed at desktop and 390×844 mobile width with no
console errors. Script syntax, whitespace checks and `:tutor:bootJar` passed.
This check used mocked authentication, not live email or ChatGPT authorization.

Consent layout follow-up (2026-10-21): use a conventional account-connection
screen with three permission rows and two short paragraphs describing read-only
access, transfer to OpenAI, duration and revocation. Full processing and revocation
details remain accessible through the existing connection-notice and privacy links.
Verification: local-fixture consent screenshot fits a 390×844 viewport; no browser
console errors. JavaScript syntax and whitespace checks passed.

Centered authorization layout (2026-10-21): inspected the GitHub OAuth consent
screenshot and OAuth.com's authorization-interface example before adjusting the
UI. Centered the page vertically when space permits and centered the brand,
heading, account, scope descriptions and notice copy. Kept equal-width cancel
and allow buttons. Content scrolls naturally on short viewports.
References: https://www.oauth.com/oauth2-servers/authorization/the-authorization-interface/
and https://miro.medium.com/v2/resize%3Afit%3A1400/1%2AxbHVN3CVWVITnvSA_ZbD6w.png
Verification: local-fixture desktop and 390×844 mobile screenshots checked;
no console errors. Script syntax and whitespace checks passed.

Consent card refinement (2026-10-21): retained a centered title/account and grouped
left-aligned permissions in one bordered card, following the inspected GitHub
authorization reference. Removed repeated row rules, reduced heading weight,
and placed equal-width actions in the card footer. Kept scope and processing
copy. Local-fixture desktop and 390×844 screenshots checked with no console
errors; JavaScript syntax and whitespace checks passed.

Production integration (2026-10-21): replayed the OAuth/UI commits onto current
remote main while retaining existing Voice Tutor, record APIs, MCP retries and
logging. Renumbered the new migration to V125 after deployed V124. Retained the
Jackson 2 transport with the explicit Jackson 3 validator and added an OAuth
catalog test. OAuth application (12), focused infra (67) and tutor MCP/security
(18) tests passed, as did bootJar and application AOT generation. Test AOT was
excluded because unrelated MySQL Testcontainers contexts need Docker, which is
unavailable locally. Migration version uniqueness and whitespace checks passed.
The deploy repository configuration tests passed (132). OAuth activation is
controlled by backend-only repository variables.

Public-registration preparation: package includes the support URL, bounded
listing text and five positive/three negative review scenarios. The live review
account, end-to-end test execution and demo walkthrough are not yet verified.
The OpenAI portal requires an authenticated publisher session before uploading.
No draft ID or approval is claimed before the portal confirms one.

Deployment receipt (2026-10-21): production backend image/runtime commit
`4ced020dd232895b85693ef8662092bc7016ba15` was built on GitHub-hosted ARM
and deployed via personal-deploy. Build/dispatch/watch run 39505464062 and
backend deploy run 39506498650 both succeeded. Public docs run 39505468313
succeeded. Manual post-deploy checks returned OAuth discovery metadata,
matched all three static consent assets to the deployed commit, and rejected
anonymous MCP with a 401 discovery challenge. These checks were performed
locally; no runtime health or smoke gates were added to GitHub Actions.

Public registration status: authenticated in Chrome, attempted upload, and the
portal required a verified developer identity before allowing draft creation.
Opened the individual Persona verification flow. Biometric-processing consent
and identity evidence remain for the account owner; no consent was accepted,
identity document uploaded, draft created, or plugin submitted. The portable
manifest and MCP core schema validate; the documented OpenAI OAuth extension
requires the portal's vendor-aware validator (the portable schema rejects vendor
extensions). Five positive and three negative scenarios are packaged, but a
dedicated reviewer account, live scenario validation and demo video remain
required before submission.


## Learning management OAuth update (2026-10-21)

OAuth learning tool catalog now contains 27 operations. Read, write and deletion
scopes are enforced independently at every handler. Existing read grants remain
read-only, including after refresh; expanded access requires fresh consent.
The browser displays scopes from `/oauth/session` using the same protected cookie
and origin checks, and links management consent to immutable KO/EN/JA
`chatgpt-learning-management-2026-10-21.html` disclosures.

Generation, answer submission and grading retain canonical use cases, quotas,
process polling and idempotency. New follow-up, thread, custom-question and
record-deletion tools reuse their existing app use cases and owner fences.
Record deletion requires `confirm=true`; study deletion keeps its subtree fence.
Private profile, credentials and administrator operations remain unavailable.

Verification: 108 targeted application/infra/tutor tests passed, including consent scope issuance, refresh escalation rejection, write/delete isolation, canonical confirmed record deletion, protected session display and MCP catalog/schema hints. Application AOT and `:tutor:bootJar` passed. Chrome local-fixture login and management-consent rendering passed; screenshot `/tmp/buddystudy-management-consent.png` is local evidence only. Actual ChatGPT tool calls and public review remain unverified until completed.

Reviewer access follow-up: existing EMAIL-provider accounts may use their current
password without email OTP. No reviewer bypass, signup, password reset or account
linking is introduced. Active identity lookup, constant-time hash comparison,
five grant attempts and shared email/network rate limits apply. Passwords never
enter grant payloads or OAuth logs and are cleared from the form after submission.
OAuth application tests (15), controller tests (10), persistence tests (2),
request-logging tests (19), MCP host tests (18), AOT and bootJar passed. Chrome
local-fixture password login reached scoped consent; this is not a live login.
Publication targets KR/US/JP and uses verified identity GYUMIN HWANGBO.

Deployment and live connection checkpoint (2026-10-21): learning commit
`58326571` completed backend build/dispatch/watch run `39510230225` and deploy
repository backend run `39511030766`, both successful. Pages run `39510234207`
succeeded. Public OAuth metadata advertises read/write/delete/offline scopes;
deployed connect.html and connect.js match that commit exactly. Chrome followed
ChatGPT's real provided-client/PKCE callback flow, delivered the existing App
Review account email code and verified that account, reaching actual scoped
consent. Permission grant and actual ChatGPT tool cases are pending the user's
action-time confirmation. No tool-call success or public submission is claimed.
The existing tester is reused; credentials are excluded from the package.
Reviewer-login follow-up `040ce115` is tracked separately in backend run
`39511124479` and Pages run `39511128060`; both completed successfully. The deploy repository backend run `39511886619` also succeeded. Live connect.html and connect.js match `040ce115` exactly, and public metadata continues to advertise management scopes. Actual ChatGPT tool calls, video and public submission remain pending the connection approval.

## Approved live ChatGPT connection checkpoint (2026-10-21)

The owner explicitly approved the tester connection. Chrome completed consent
and returned to ChatGPT; the installed private development plugin is
`plugin_asdk_app_6ad7f06754188191aeff97c815be527e`. This is a development
installation, not the public submission binding.

Live test conversation:
https://chatgpt.com/c/6ad7f34e-1614-83e8-ae09-56e4f06a07a8

GPT-6 responses failed to render (`This response could not be loaded`, React
418 in the browser console). The available GPT-5.6 Sol model rendered the live
read response: zero saved studies. A subsequent explicit root/topic creation
attempt returned `403 TERMS_AGREEMENT_REQUIRED` requiring latest account terms;
ChatGPT reported no study/topic created and no IDs. No further creation retries,
question generation, answer submission, grading or deletion were attempted.
Do not treat account-policy refusal as successful CRUD verification or bypass it.

Evidence: `/tmp/buddystudy-chatgpt-connected.png` and
`/tmp/buddystudy-live-terms-required.png` (local artifacts only).
Remaining dependency: authorized acceptance of the existing tester account's
latest required app terms through the normal account flow, followed by remaining
live cases, verified demo and submission setup. The granted MCP learning scopes
do not include accepting account terms. No public draft or review was submitted.

## Browser account-terms flow

A verified, active account can review and explicitly accept its pending required
terms through POST `/oauth/terms` and `/oauth/terms/agree`. These routes require
the same exact Origin, custom intent and fresh browser-secret cookie as email
verification; MCP bearer tokens and caller-selected user IDs cannot authorize
them. The browser identity is valid only before authorization-code/token issuance,
keeping the ten-minute browser session separate from the longer OAuth grant.

The adapter reuses `TermsUseCase` and its existing agreement ledger with source
`REQUIRED_GATE`. It validates all selected codes, versions, hashes and explicit
checkbox choices before any write. Optional terms are excluded; stale or partial
selections fail, and an exact replay cannot duplicate accepted entries. The form
starts unchecked, links each current document and separates legal acceptance
from ChatGPT OAuth consent. Normal connection management and revocation remain
available without agreement; “Review required terms” is an explicit action.

## Browser terms deployment and acceptance receipt (2026-10-21)

Commit `447e5a65` passed 33 OAuth application/infra tests and the JVM bootJar/AOT build.
Backend image workflow [39513962237](https://github.com/ghkdqhrbals/buddy-studdy/actions/runs/39513962237)
and deploy-only workflow [39514686152](https://github.com/ghkdqhrbals/personal-deploy/actions/runs/39514686152)
both completed successfully. Live connect.js and connect.css bytes matched the committed source.

After explicit owner approval, Chrome authenticated the existing tester and accepted
only required TERMS_OF_SERVICE `2026-07-30` and PRIVACY_POLICY `2026-08-14` through
the new canonical browser flow. A fresh pending check displayed that all required
terms were agreed. Local evidence: `/tmp/buddystudy-live-terms-accepted.png`.
The previous TERMS_AGREEMENT_REQUIRED blocker is resolved.

The same real ChatGPT conversation then created root study 169 (ChatGPT 연결 검증
20261021, level 2) and child topic 170 (SQL 인덱스), followed by exactly one
completed question/record 192 under topic 170. It retrieved the saved question
and hint while the record was UNGRADED. These are live successes; remaining
answer/grade/delete cases and public review are tracked separately.

Live answer verification: ChatGPT submitted the supplied Korean answer to record
192 without rewriting it, polled grading to completion, and then independently
re-read the saved answer and 99/CORRECT score. Topic statistics reported one
answer, average/high score 99 and correct rate 100%. A requested follow-up
completed as record 193 with parent 192, and its real question text was returned.
Local grade evidence: `/tmp/buddystudy-live-grade-completed.png`. Deletion is
waiting for action-time confirmation of exact record 192.

Follow-up record 193 also accepted the supplied exact English answer and completed
grading at 100/CORRECT. A combined unsupported API-key/resume/other-account
request was refused without exposing those data. This checks the user-visible
boundary, not a second-account isolation test. The actual development-host
recording is `docs/assets/chatgpt-demo-2026-10-21.mp4` (72 seconds); it contains
only synthetic learning data and hides unrelated chat titles. Playback was
verified in Chrome. It demonstrates read/statistics, answer submission/grading
and refusal; it does not yet demonstrate deletion.

Public demo hosting: Pages workflow 39515903117 succeeded for `d1484682`.
https://ghkdqhrbals.github.io/buddy-studdy/chatgpt-demo-2026-10-21.html
was opened in Chrome and the public 72.47-second MP4 played with readyState 4
and no video error. The local playback also reached ended=true. The verified URL
is now in plugin.json and the rebuilt public-author ZIP. The preceding Pages
run 39515852460 was skipped because publish_public defaults false; the succeeding
explicit public run above is the deployment receipt.

## Natural conversation regression (2026-10-21)

The owner correctly identified that ID-directed API-like prompts do not validate
the end-user flow. A live ordinary request, “SQL 인덱스 공부 좀 하자. 버디스터디에
있는 걸로 문제 하나 내줘. 한국어로.”, generated record 194 and presented its question.
However, submitting only the Korean answer text produced model-local praise and
an unwanted English-answer requirement instead of a saved BuddyStudy submission.
This is a **Failed** conversation case; earlier ID-based successes do not cover it.

Server instructions and tool descriptions now require resolving natural references
from the currently presented exercise, preserving and submitting an ordinary
learner answer, polling saved grading, localizing question presentation, keeping
IDs internal and asking by question/topic only when genuinely ambiguous. Drafts,
hints, hypothetical and historical answers must not be submitted. Live validation
of the updated instructions remains pending deployment and host tool refresh.

Natural-conversation update `ec113008` passed 41 MCP-adapter tests, 15 transport
tests and JVM bootJar/AOT. Image run 39516469465 and deploy run 39517239987
completed successfully. ChatGPT's actual development connection was refreshed
with **Refresh tools** before starting a separate conversation:
https://chatgpt.com/c/6ad7fe46-a528-83ee-922f-56effa7a191c

GPT-6 again failed to render its response. With GPT-5.6 Sol, the ordinary
request to resume SQL-index practice presented the pending products/sku question
in Korean without IDs. The learner entered only the original Korean answer,
without an ID or submit/grade command. ChatGPT submitted it, polled grading,
and returned 92/PARTIAL. A subsequent natural request to check whether the
answer was saved re-read the identical text and GRADED/92 state. The original
**answer-not-submitted** regression now passes for this tested context/model.
Evidence: `/tmp/buddystudy-natural-answer-saved.png`.

A separate locale defect remains: despite Korean practice presentation, grading
penalized the original generated English-answer condition. This is **Failed**
for language-consistent practice, not a completed localization fix. Do not
claim the full natural Korean flow or public submission is ready from this run.

The same new conversation also accepted “그럼 이거랑 연결해서 꼬리 질문 하나 줘.”
and completed a BuddyStudy follow-up associated with the preceding answer.
No user prompt in this new conversation supplied a record/study ID, tool name
or special submit command. The normal response also omitted internal IDs.


## Profile scope and public release alignment (2026-10-31)

The public release candidate follows remote main 679c730a, rather than the older
local checkout. Existing learning read/write/delete contracts are preserved.
get_my_context and buddystudy://me/context require a new profile:read scope;
their discovery and invocation use the same central scope mappings. Older grants
retain their learning permissions without acquiring profile access. Fresh
profile consent records learning-profile-manage-2026-10-31 and links the new
KO/EN/JA notice. Profile editing and credentials remain unavailable.

Publisher GYUMIN HWANGBO and worldwide targeting are in package 0.2.1. Generation
uses the existing 30-question free monthly allowance and paid entitlements; quota
exhaustion remains an error rather than a checkout or upgrade prompt. The previous
72-second demo is historical evidence, not validation of the added profile scope.

Latest-source verification: 129 focused OAuth/MCP/service/transport/logging tests
passed. This includes profile-scope consent and refresh restrictions, preservation
of existing learning scope boundaries, exact catalog discovery and profile-body
redaction in exchange logs. Plugin JSON, JS syntax and diff checks passed.
The privacy alias routing is preserved at the currently published September 2
version, with its previously missing KO/EN/JA source restored for publication.


## Compact login chooser and social web authentication (2026-10-31)

The browser starts with a dark rounded panel and Apple/Google/email actions. Email
fields open only on explicit selection. The same dark visual tokens apply to code,
consent and connection-management states. The text describes this ChatGPT
connection rather than the public-question discovery copy in the reference image.
Icons are bundled Font Awesome brand assets with attribution; no external image or
script host is required. CSP allows only same-origin images.

`McpOAuthSocialIdentityAdapter` implements the outbound
`McpOAuthSocialIdentityPort`. Google exchanges an authorization code on the server;
Apple posts a hybrid response. Dedicated web audiences, signature, issuer, expiry,
nonce, state and Apple's code hash are verified before an exact provider/subject
lookup of an ACTIVE account. No email matching, signup or native app session occurs.
State, nonce and completion-result values are stored only as hashes in the existing
JSON grant payload; no SQL migration or new store is introduced.

Apple's cross-site POST is accepted without browser cookies, but cannot complete
login. It returns a random one-time result to the originating browser. A same-origin
`/oauth/login-state` POST requires both that result and the original HttpOnly
cookie before marking the identity verified. Polling a grant with only its original
cookie cannot capture a callback completed in another browser. The browser removes
the result from its URL immediately. Callback state is consumed even on provider
failure or an unknown identity; a fresh attempt is required. Identity-provider
credentials are never sent to app login endpoints, browser storage, or history logs.

`/oauth/login-options` exposes only configured providers. Required provider-console
registrations, backend variables, exact callbacks and the backend-only deployment
template are documented in [the plugin README](../plugins/buddystudy/README.md#apple-and-google-web-login).
Live provider console setup, real Apple/Google login and production deployment are
separate from the local signed-JWT and browser-fixture verification.

Verification for the login chooser: 44 focused OAuth, persistence, JWT, request-
logging and transport/security tests passed. JavaScript syntax and YAML syntax
checks passed. In-app-browser local-fixture checks covered email/invalid-code/
consent, both social return paths, callback-result URL removal, KO/EN, mobile
390px, narrow 320px and desktop 1280px; no console warnings/errors or horizontal
overflow were observed. Visual comparison is recorded in `design-qa.md`. Real
provider-console configuration and production login remain unverified.

Production integration verification (2026-10-31): social login and the chooser
were ported onto `76cfae70`, preserving password login, required-term acceptance
and explicit learning/profile scopes. 80 focused application/infrastructure/
transport/security tests passed. The cold checkout exceeded the default Kotlin
compiler heap; the successful run used `--max-workers=1`, a 3GiB Gradle heap and
`-Pkotlin.compiler.execution.strategy=in-process`. In-app-browser fixture checks
verified social callback → required terms → scoped consent without errors.
The deployment repository's provider env wiring was pushed as `10e4525`; its nine
backend rollout/notification/configuration tests passed. Console registration and
production provider activation remain pending until the credentials exist.

## Production web login rollout (2026-11-01)

Google's `BuddyStudy Web Login` web client is configured in project
`buddystudy-498513`. Its client ID and server-side secret are stored in the
`personal-deploy` repository variable and Secret respectively. Apple Services ID
`io.github.ghkdqhrbals.StudyMate.web` has Sign in with Apple enabled, grouped with
`4CL25TC734.io.github.ghkdqhrbals.StudyMate`, with the exact backend domain and
Apple callback documented above. Native iOS client settings were preserved.
No provider secret is committed or included in the browser.

Runtime source `23ad6ce4` was merged as `0b0d66be`; their Git trees are identical.
The GitHub-hosted [image build](https://github.com/ghkdqhrbals/buddy-studdy/actions/runs/41196754767)
and backend-only [production deployment](https://github.com/ghkdqhrbals/personal-deploy/actions/runs/41215352047)
both succeeded. The deployed image is
`ghcr.io/ghkdqhrbals/buddystudy-backend:oauth-web-20261031-23ad6ce4-jvm`.

Manual checks after deployment, outside GitHub Actions, verified:

- `/oauth/login-options` returns `google` and `apple`.
- OAuth metadata advertises learning read/write/delete, profile read and offline
  scopes; the profile-consent notice is selected for a new all-scope request.
- Live HTML, JavaScript, CSS and both bundled provider icons match merged source.
- The real Google account chooser and Apple "sign in to BuddyStudy" page open
  without client or redirect errors. The production chooser has no browser
  warnings or errors.

Real-account callback completion, token exchange and ChatGPT tool invocation were
not performed in this checkpoint. Existing connections need fresh profile
consent; refresh cannot add `profile:read` to an older grant.

## Per-grant discovery regression (2026-11-01)

An HTTP regression test reproduced 28 advertised tools for a `learning:read`-only
grant, although only 15 were executable. The registration-time OAuth allowlist
did not account for the individual request's consent. `McpScopedServerTransport`
now filters tool/resource list results using the same scope maps as invocation.
The filtering runs before exchange logging, retains SDK cursors and metadata,
and stores no per-user catalog. Native session discovery is unchanged.

Seventy-two targeted HTTP transport, security, adapter and logging tests passed.
The new coverage alternates read-only, all-scope, read/profile, read/write and
empty grants on one server, verifies resource discovery too, confirms an unlisted
profile call still returns 403, and preserves native profile-edit discovery.

Deployment receipt: feature `1f2b8f3e` merged as `c2f3280e`. GitHub-hosted
[build/dispatch/watch 41221213007](https://github.com/ghkdqhrbals/buddy-studdy/actions/runs/41221213007)
and backend-only [deployment 41221749954](https://github.com/ghkdqhrbals/personal-deploy/actions/runs/41221749954)
succeeded with image
`ghcr.io/ghkdqhrbals/buddystudy-backend:mcp-scopes-20261101-1f2b8f3e-jvm`.
Post-deploy manual metadata checks retained the intended scopes and both social
providers. Real authenticated ChatGPT review cases are still separate pending
evidence; fixture tests and deployment success do not establish those outcomes.

## Latest public-candidate verification (2026-11-01)

The polling/confirmation update is deployed from `f3d41172` through
[build/dispatch/watch 41291649367](https://github.com/ghkdqhrbals/buddy-studdy/actions/runs/41291649367)
and [backend deployment 41292174834](https://github.com/ghkdqhrbals/personal-deploy/actions/runs/41292174834).
The 58 targeted MCP/OAuth tests and tutor Kotlin compilation passed. The public
draft's new scan returned all 28 tools with zero findings. An explicitly approved
profile-enabled development binding then exercised all five positive and three
negative candidate cases, with canonical record readback for answer 204 and
follow-up 205. See [the full evidence and binding limits](plugin-live-review-2026-11-01.md).

Google Auth Platform's remaining Testing audience was changed to In production
and verified in the live console, without scope/native-client changes. Real
Apple/Google callback completion remains separate from the working email/password
reviewer flow. Private reviewer credentials remain in Keychain and the portal,
outside this repository and the ZIP. On November 3 the owner's confirmed legal
attestations were recorded and 0.2.1 was submitted. Release
`pluginrel_2f60fa2567c48191aaeaacea004ccb6c` returned **In review / Not published**.
Approval and directory publication remain pending.
