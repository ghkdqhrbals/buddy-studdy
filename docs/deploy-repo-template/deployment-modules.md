# BuddyStudy Deployment Modules

Deployments are split by runtime ownership. Do not combine unrelated modules in
one workflow run just because they share a host.

## Modules

| Module | Workflow | Trigger | Runner | Owns |
| --- | --- | --- | --- | --- |
| MCP Registry | `Publish BuddyStudy MCP Registry metadata` | manual on application main | GitHub-hosted | Public server.json metadata only |
| Backend API | `Deploy BuddyStudy Backend` | `backend-image-published`, manual | EC2 self-hosted | Docker Swarm backend service rollout, backend env including MCP and Voice Tutor runtime settings, fixed backend nginx route, standard application/runtime metrics, backend-log multiline collection |
| Translation server | `Deploy BuddyStudy Translation Server` | manual | EC2 self-hosted | Internal LibreTranslate runtime and persisted `ko`, `en`, `ja` model cache |
| Backend network | `Configure BuddyStudy Backend Network` | manual | EC2 self-hosted | Redis administrator ingress on the backend security group |
| Database cutover | `Migrate BuddyStudy PostgreSQL To MySQL` | manual, one-time | EC2 self-hosted | PostgreSQL backup, MySQL import, row-count and reference validation, automatic pre-cutover rollback |
| Flyway V32 recovery | `Repair BuddyStudy Backend Flyway V32` | manual, one-time | EC2 self-hosted | Guarded removal of only the failed V32 history row and V32 partial check constraints |
| Backend administrator recovery | `Reset BuddyStudy Backend Administrator` | manual, one-time | EC2 self-hosted | Activate only the fixed `admin` monitoring operator and replace its BCrypt password hash |
| iOS TestFlight | `Release iOS App` | `v*`, manual | GitHub-hosted macOS | Release planning, signed IPA build, artifact retention, TestFlight upload, and guarded internal-only AdMob test distribution as separate jobs |
| iOS public release announcement | `Announce iOS App Store Release` and `Notify BuddyStudy Deployment Status` | manual, repository dispatch | GitHub-hosted Ubuntu | Verify the released build and Korean storefront, send to Slack and record delivery |
| Monitoring receiver | `Deploy BuddyStudy Monitoring on MacBook Air` | manual | MacBook Air self-hosted | API Logs, API Performance, TestZone UI, deployment history, Grafana, Loki, ERROR-log Slack alerting, monitoring auth and access audit, and the backend/FRC maintenance operator UI |
| Redis Stream operations | `Deploy RedisStreamScope on MacBook Air` | manual | MacBook Air self-hosted | RedisStreamScope runtime, persisted SQLite/config volume, production Redis connection, and attachment to the existing monitoring gateway |
| Monitoring routing | `Deploy BuddyStudy Monitoring Routes on MacBook Air` | manual | MacBook Air self-hosted | Routingflare routes for the monitoring UI, Grafana, and RedisStreamScope |
| TestZone execution | `Deploy BuddyStudy TestZone on MacBook Air` | `testzone-image-published`, manual | MacBook Air self-hosted | k6 runner, script/project/run storage, InfluxDB, approved disposable test components |
| TestZone legacy component logging | `Migrate TestZone Component Logging` | manual, one-time | MacBook Air self-hosted | Read-only audit and guarded log-driver-only recreation of the exact legacy PostgreSQL and Redis TestZone components |
| MacBook Air Docker capacity | `Maintain MacBook Air Docker Capacity` | manual, weekly | MacBook Air self-hosted | Docker daemon readiness/recovery, host and Docker capacity diagnostics, and reclamation of old unreferenced images and all unused build cache older than seven days |
| MacBook Air host pressure diagnostics | `Diagnose MacBook Air Host Pressure` | manual, incident-only | MacBook Air self-hosted, normal labels | Read-only physical-memory, VM-page, memory-pressure, swap, data-volume, and process RSS/virtual-size snapshot only |
| MacBook Air Docker RCA | `Diagnose MacBook Air Docker RCA` | manual, incident-only | MacBook Air self-hosted, normal labels | Bounded read-only Docker/Kubernetes resource evidence, macOS memory events, and sanitized recent diagnostic reports only |
| MacBook Air Kubernetes retirement | `Retire MacBook Air Docker Desktop Kubernetes` | manual, two-run, one-time | MacBook Air self-hosted, temporarily isolated retirement label | Read-only exact-plan audit, encrypted rollback backup, quiesced legacy workload shutdown, and Docker Desktop Kubernetes disablement only |
| Health monitor | Cloudflare Worker workflow | manual or source workflow | GitHub-hosted | Explicit diagnostic endpoint only; production scheduled checks are disabled |

Explicit release tags provide a CLI-independent deployment entry point:

- `deploy/backend-*` builds and deploys the backend module.
- `deploy/testzone-*` builds and deploys the TestZone execution module.
- `deploy/monitoring-*` dispatches the monitoring receiver deployment.

The tags are intentional release commands. Ordinary branch pushes do not deploy
runtime modules. Backend, monitoring, and TestZone source workflows wait for the matching
private deploy workflow and fail when that deploy does not complete
successfully; a successful dispatch alone is not reported as a successful
deployment.

## Rules

- The backend workflow reads the boolean repository variable
  `BUDDYSTUDY_MULTIPLE_CHOICE_ENABLED` (default `false`), validates it, and writes
  it into the backend runtime `.env`. Enabling it affects only generation admitted
  through the multiple-choice-aware API contract or capable scheduled delivery;
  API requests without `X-BuddyStudy-API-Version: 3` retain the legacy contract.
  Do not force-update older iOS builds for this rollout. Build/deploy the backend
  with the flag off, distribute the capable iOS release, and then enable the flag
  through another backend-only deployment. Existing questions and recorded choices
  survive disabling the generation flag.

- A workflow must deploy one module. If two modules need to change, run two
  workflows.
- LibreTranslate is an internal-only runtime on `buddystudy-net`. Its workflow
  owns the `buddystudy-libretranslate` container and model volume; the backend
  workflow only injects
  `BUDDYSTUDY_TRANSLATION_BASE_URL=http://buddystudy-libretranslate:5000`.
  When Swarm is active, the translation workflow also attaches the same
  standalone container to `buddystudy-swarm-net` so translation redeploys do
  not disconnect the backend service.
  The translation workflow pins a multi-architecture image and never publishes
  the service port on the host.
- A job must have a module-specific name such as `deploy_backend` or
  `deploy_monitoring`.
- The iOS release workflow remains an iOS-only module. It separates release
  planning, the signed IPA build, TestFlight upload, App Review build mapping,
  and completion reporting into dependent jobs so each failure boundary is
  visible without combining backend, monitoring, or admin deployment. Review
  candidates update localized TestFlight notes, select the exact processed
  build on the editable App Store version, and read the relationship back
  before the workflow reports success.
- A manually dispatched iOS AdMob test build must set `admob_test_mode=true`
  and use only Google's exact iOS demo app ID and image Native demo unit ID
  (`ca-app-pub-3940256099942544/3986624511`). It must never use Google's
  separate Native Video demo unit (`ca-app-pub-3940256099942544/2521693316`). When
  `app_review_candidate=true`, it remains eligible for App Store Connect review
  and does not export with `testFlightInternalTestingOnly=true`; when false,
  the workflow must verify `buildAudienceType=INTERNAL_ONLY` before adding the
  exact build to an internal tester group. Production releases continue to
  reject every Google demo publisher identifier.
- The iOS archive uses the installed Apple Distribution certificate and App
  Store provisioning profile with manual signing. Archive creation must not
  ask Apple to create or revoke development certificates; the App Store
  Connect API key is reserved for upload and version-management operations.
- Manual iOS releases expose `publish_status` (default `true`). Setting it to
  `false` skips the personal-deploy status dispatch and all Slack updates from
  its monitor. Signing, archive/export verification, artifact retention and the
  existing upload/review controls still apply. To prepare an artifact without
  upload or status messages, set `upload_to_app_store_connect=false`,
  `app_review_candidate=false`, `admob_test_mode=false`, and
  `publish_status=false`. Tags retain status publication; when enabled, a
  failed status dispatch still blocks the build.
- iOS archives and exported IPAs must include nonempty microphone and camera
  purpose strings because the linked realtime SDK references protected APIs.
  Conversations remain audio-only and never request camera access. Build
  labeling checks failed Build Upload records when a Build resource has not
  appeared, reporting Apple validation errors without waiting for the timeout.
- Backend image build remains in the app repository on GitHub-hosted runners.
  The JVM image compiles Kotlin in the Gradle process with a 6 GiB heap and one
  worker, avoiding the default compiler heap exhaustion in the infrastructure
  module. This build-only budget does not change container runtime limits.
- The stateless MCP endpoint is part of the Backend API module and remains
  disabled in production unless the repository variable
  `MCP_SERVER_ENABLED=true`. Enabling it must not add a container, route,
  workflow health check, or monitoring deployment; the backend workflow injects
  the public backend Host allowlist and existing Grafana/Loki monitoring owns
  runtime detection. The checked-in Kubernetes/k3s manifests also pin
  `MCP_SERVER_ENABLED=false`; a local or alternate deployment must opt in
  explicitly regardless of the active Spring profile.
- End-user ChatGPT OAuth belongs to that same Backend API module. Keep
  `MCP_OAUTH_ENABLED=false` until the immutable connected-learning disclosure
  is published and the exact ChatGPT callback is registered. Enabling it requires
  both `MCP_SERVER_ENABLED=true` and `MCP_OAUTH_ENABLED=true`; it restricts MCP
  to dedicated OAuth tokens and enforces `learning:read`, `learning:write`,
  `learning:delete` and `profile:read` separately for the requested capabilities. The backend workflow injects `MCP_OAUTH_ISSUER` from
  `BACKEND_DOMAIN`, a provided public `MCP_OAUTH_CLIENT_ID` (default
  `buddystudy-chatgpt`), and exact comma-separated `MCP_OAUTH_REDIRECT_URIS`.
  Browser sign-in options additionally use repository variables
  `MCP_OAUTH_GOOGLE_CLIENT_ID` (Google Web application client) and
  `MCP_OAUTH_APPLE_CLIENT_ID` (Apple Services ID), plus the repository secret
  `MCP_OAUTH_GOOGLE_CLIENT_SECRET`. Unconfigured providers stay hidden. Register
  `https://<BACKEND_DOMAIN>/oauth/social/google/callback` with Google and
  `https://<BACKEND_DOMAIN>/oauth/social/apple/callback` with Apple. Group the Apple
  Services ID with the existing iOS primary App ID to preserve provider subjects.
  These are backend-only environment settings; no monitoring rollout or runtime
  workflow check is added. Google exchanges codes server-side; Apple verifies its
  signed hybrid response and code hash. Neither provider's credentials are stored
  in browser storage or logged. The ChatGPT public-client PKCE flow is unchanged.
  The workflow also sets `MCP_OAUTH_TRUST_PROXY=true` because its gateway
  overwrites `X-Real-IP` and the backend service is not exposed directly; leave
  this false for directly reachable servers. For the ChatGPT public client, PKCE S256
  replaces a client secret. Never use wildcard callbacks. No
  monitoring/container/port/SSH changes are needed. The backend Nginx access
  format records `$uri` rather than full request URLs so OAuth codes and state
  cannot leak into access logs. OAuth bodies, queries, cookies and redirect
  Locations are excluded from application logs. SMTP and Redis remain the
  existing backend dependencies; Redis only stores hashed-key rate counters.
- Backend images support `native` and `jvm` runtime modes from one Dockerfile.
  JVM is the default for tag-triggered and manually dispatched releases. A
  manual image build may explicitly select native. Every build stamps the
  runtime into `io.buddystudy.backend.runtime` and dispatches that value with
  the immutable runtime-qualified image reference (`<tag>-native` or
  `<tag>-jvm`). The
  unqualified tag remains a compatibility alias. The deploy workflow verifies
  the label before rollout, so changing runtime does not change the backend
  environment or routing contract.
- Production may explicitly select the JVM runtime without changing the API or
  routing contract. The backend image workflow must receive
  `backend_runtime=jvm`; the deploy workflow verifies that runtime label before
  replacing the container.
- EC2 self-hosted runners are deploy-only. They pull images and restart
  containers, but must not compile backend code or build Docker images.
- Manual backend deployments expose `notify_slack` (default `true`). Set it to
  `false` to omit the Slack result message while retaining deployment-history
  events. Repository-dispatch behavior remains unchanged. When an explicit
  deployment branch is needed, build the source image with
  `dispatch_deploy=false`, record its immutable runtime-qualified image and
  digest, then dispatch `deploy-backend.yml` at the reviewed deployment ref.
  A repository dispatch always uses the deploy repository's default branch;
  do not use that route when its workflow still contains runtime health gates.
  For the 1.2.0 preparation, `codex/personalized-feed-rollout` starts from the
  previously successful deployment configuration `9f49905e`, preserving its
  removal of health gates. Keep `promote_swarm=false` for an ordinary rollout.
  For the notification-open fix, `codex/notification-open-deploy-20261108`
  starts from the current private deploy `main`, removes dependency readiness
  probes and Swarm runtime waits, and includes the template's manual Slack opt-out.
  It retains the current MCP/OAuth,
  social sign-in, voice, Promtail, and proxy settings; the older personalized-feed
  ref predates these settings and must not be used for this release.
- Backend administrator recovery requires the exact `RESET admin` confirmation
  and a temporary cost-12 BCrypt hash in
  `ADMIN_RECOVERY_PASSWORD_BCRYPT_HASH`. It must never accept or print a
  plaintext password, and the temporary secret must be deleted after a
  successful reset.
- The backend application is a single-replica Docker Swarm service named
  `buddystudy_backend`. Updates use `start-first`, the image dependency health
  check, a five-second post-readiness monitor window, and automatic rollback.
  These are runtime policies owned by Swarm. The deployment workflow verifies
  that the service specification references the requested release and prints
  task metadata without waiting for replicas, task health, or update completion.
  Workflow success means the release configuration was submitted; Grafana
  reports runtime outages. A single Swarm node provides
  deployment continuity, not host-level high availability.
- The backend task is limited to 1.25 GiB memory and reserves 512 MiB so the
  old and new task can overlap on the 4 GiB EC2 host without allowing two JVMs
  to consume the entire machine. JVM heap remains 50% of its container limit.
- Nginx routes to the fixed `buddystudy_backend:8080` service name on the
  attachable `buddystudy-swarm-net` overlay. Ordinary backend updates never
  rewrite the upstream. The first migration is staged with the old route
  intact and requires one explicit `promote_swarm=true` run after the staged
  task has been inspected. Promotion routes to that existing task without
  resubmitting the stack.
- Before pulling a backend release, the backend deploy removes only Docker
  images that are not referenced by any container. This keeps the small EC2
  disk from accumulating superseded release images without touching running
  or rollback containers.
- Backend application deploys preserve the existing Redis container and data
  volume. Redis must not be recreated as part of a backend rollout because the
  resulting dependency outage makes Swarm reject otherwise healthy backend
  tasks.
- Monitoring dashboards, the TestZone browser UI, Loki, and Grafana are
  deployed by the monitoring workflow. TestZone's execution service and
  InfluxDB are deployed by the TestZone workflow. Backend deploys must not
  recreate any of them. Backend deploys also preserve EC2 Promtail and legacy
  monitoring containers; monitoring installation, configuration, and removal
  belong to a separate monitoring workflow.
- MacBook Air Docker storage remains module-owned even though monitoring,
  TestZone, and Redis Stream Scope share one Docker Desktop VM. Each
  module configures the Docker `local` log driver at 10 MiB times three files
  for the containers it owns; the monitoring gateway additionally rotates its
  structured access log at 8 MiB and error log at 2 MiB, retaining three
  archives of each. Monitoring owns Loki's seven-day retention, TestZone owns
  its 30-day InfluxDB retention and run artifacts, and Redis Stream Scope owns
  its persistent application volume. One module may report the other
  modules' directory/container sizes for capacity diagnosis, but it must not
  delete or recreate their containers, volumes, or persisted data.
- Host-wide Docker storage reclamation belongs only to `Maintain MacBook Air
  Docker Capacity`; monitoring, TestZone, and Redis Stream Scope deployments
  must not perform it. The maintenance workflow runs weekly or manually,
  recovers Docker Desktop when its daemon is unavailable, reports host and
  Docker storage before and after maintenance, prunes only images older than
  seven days that are unreferenced by every running or stopped container, and
  prunes all unused build cache only after it is older than seven days. It never
  prunes active/in-use build cache, containers, volumes, networks, TestZone
  artifacts, Loki data, Grafana data, incident records, or host files. Removed
  images are recoverable by pulling them again from their registries, and
  removed build cache is recreated by rebuilding. Any data retention policy
  change remains owned by its module's separate workflow.
- Attended application-memory incident diagnosis belongs only to the manual
  `Diagnose MacBook Air Host Pressure` workflow on the normal
  `macbook-air,buddystudy` labels. It does not enter the retirement-label or
  Full Disk Access procedure. It reads only fixed, individually bounded macOS
  physical-memory, VM-page, memory-pressure, swap, data-volume, and
  process-table counters. Each utility has an eight-second deadline and a
  one-MiB live stdout cap; exceeding either terminates and reaps only that new
  isolated diagnostic child group. Reports retain aggregate byte counts and
  bounded executable basenames—never paths, environment values, or command
  lines. The workflow performs no Docker API/CLI call, daemon wakeup, health
  check, Docker/runtime restart, stop, force-quit, prune, or data mutation, and
  can submit its snapshot after Docker Desktop exits.
- Docker Desktop root-cause evidence collection belongs only to the manual
  `Diagnose MacBook Air Docker RCA` workflow on the exact normal
  `macbook-air,buddystudy` runner labels. Each fixed command is independently
  bounded and a missing, unresponsive, TCC-protected, or failed probe is
  reported as unavailable rather than becoming a runtime health gate. The
  snapshot records the allowlisted macOS product/build version, Docker
  Desktop app/CLI versions and tolerant known-engine status; current Docker
  component RSS, virtual size, and oldest/newest elapsed runtime, including
  the exact `com.apple.Virtualization.VirtualMachine` component;
  `docker stats --no-stream` resource values; only fixed Compose/Kubernetes
  ownership labels from `docker ps`; Docker Desktop Kubernetes pod restart
  counts, last termination times, and Warning-event reason/count/time columns;
  six hours of macOS unified evidence split into an indexed exact
  `loginwindow` application-size probe and a narrow system
  kernel/memorystatusd/runningboardd/watchdogd memory probe; and current/previous Desktop
  boot logs limited to that same six-hour window. Unified logs have a
  20-second/32-MiB live bound and Desktop logs a 15-second/16-MiB live bound.
  Desktop boot logs classify memory/OOM, error/fatal, no-space, I/O,
  read-only-filesystem, invalid-configuration, lifecycle/startup-failure,
  daemon/socket, timeout/deadline, VM exit/crash, and Kubernetes/etcd signals.
  Only allowlisted categories plus sanitized unit/component, first/latest time,
  a normalized 16-hex fingerprint, and count are retained; the raw message is
  discarded.
  The four user/system `DiagnosticReports` and `Retired` roots are inspected in
  a separate 20-second child so a protected-path consent stall cannot block the
  job. Directory entries are streamed with a 4,096-entry limit per root and a
  128-candidate newest-file heap; neither discovery list can grow without a
  bound. Only recent bounded JetsamEvent, memory-resource, ResourceException,
  Docker, com.docker, or Virtualization `.ips`/`.diag` candidates are parsed.
  Jetsam resident pages are converted with that snapshot's page size;
  each Docker-containing coalition's current bytes include all of that
  coalition's members and are summed only within the same snapshot. A separate
  `dockerNamedProcessCurrentBytes` value is explicitly not described as a
  coalition total.
  `lifetimeMax` is retained per process and is never summed across processes
  because it can represent different instants. Docker component names remain
  recognizable; unrelated process and coalition identities are one-way
  pseudonymized. Consecutive `loginwindow` `Sampling App: Docker Desktop`,
  `setting rSize`, and `app size string` records are correlated within 60
  seconds, retaining only allowlisted Docker identity, numeric bytes, time, and
  delta—never the raw messages. Sanitized incident timestamps are correlated to the nearest
  Desktop boot signal, Kubernetes container termination, or Warning-event time
  with an absolute delta, making restart churn around a peak visible without
  retaining an event message. The report never retains raw log/report lines, PIDs, container
  IDs, environment values, mounts, paths, arbitrary label values, arguments,
  backtraces, or device identifiers. It never runs Docker diagnose/gather or
  support upload, and performs no restart, stop, force-quit, reset, prune,
  delete, rollout, scale, or other runtime mutation.
  Docker stats remain container-level: child processes such as a TestZone k6
  run are attributed to the parent service and cannot appear as an independent
  container row.
  Zero parsed DiagnosticReports means only that the bounded probe found no
  readable matching artifact; it must never be interpreted as proof that no
  OOM occurred.
- Docker Desktop Kubernetes retirement belongs only to the manual
  `Retire MacBook Air Docker Desktop Kubernetes` workflow. Its first run is
  read-only; a second apply run requires both the exact confirmation and the
  independent desired-state digest. It accepts only the local
  `docker-desktop` context, the `buddystudy` namespace, and the explicitly
  recorded `default/buddystudy-redis-stream-coordinator` Deployment. Unknown
  user workloads, active Jobs, standalone Pods, ReplicationControllers, and
  DaemonSets fail closed. Apply repeats inventory, digest, blocker, settings,
  Docker.raw-path, and unrelated Docker identity checks immediately before
  mutation. The apply order is CronJob suspend, an immediate active-Job race
  check, writer scale down, logical PostgreSQL/MySQL backups and a Redis
  `SAVE` RDB that passes remote `redis-check-rdb`, data-workload scale down,
  quiesced external hostPath archives, encrypted/HMAC bundle sealing, graceful
  Desktop stop, and a verified FileVault-protected APFS Docker.raw clone before
  the one existing Kubernetes settings key is atomically disabled. Dynamic
  PVCs, VM-local hostPaths, etcd, Secrets, and cluster metadata are covered by
  that verified clone. A post-disable failure enters guarded best-effort
  restoration of Docker.raw, settings, replicas, and CronJob state; an
  incomplete rollback retains recovery copies and keeps the runner isolated.
  The Docker Desktop UI remains the
  vendor-supported settings path; direct settings-store editing is an audited
  deploy-runner fallback. macOS protects Docker's App Group data, so the
  workflow does not offer or trust a per-process interactive-consent flag: the
  headless launchd runner and isolated child process groups cannot prove one
  responsible-app lifetime across the separate audit and apply processes.
  There is no partial `prepare-ui-stop` mode because logical dumps without the
  full Docker.raw clone would abandon dynamic-PVC/etcd/Secret recovery and
  automatic workload restoration. The retirement job requires the dedicated
  `macbook-air-k8s-retirement` runner label. Before an attended run or dispatch,
  the deployment controller confirms that no retirement job is queued, uses
  the repository runner-label REST API to replace only the custom
  `macbook-air,buddystudy` labels with that unique label, and verifies it
  server-side. This drains new ordinary assignments; any job assigned before
  the swap finishes before the controller rechecks `busy=false`. Only then does
  the operator stop the listener and verify it offline. Other Air workflows
  keep requiring both normal labels, so their queued jobs cannot enter the FDA
  window. The operator then manually gives Terminal temporary Full Disk Access,
  runs the existing listener in that exact Terminal with foreground
  `exec ./run.sh`, and completes the separate preflight and apply runs without
  restarting that Terminal/listener. The read-only run is an empirical
  protected-path open/stat/read gate, not proof that later clone, write, or
  rollback will succeed. Cleanup is foreground-listener exit, FDA removal,
  complete Terminal restart, remote restoration of normal labels, and only
  then `svc.sh start`/`status` from an unprivileged Terminal. An incomplete
  rollback leaves the normal listener offline. Never grant a generic
  interpreter permanent access, edit labels manually, or use `tccutil`,
  TCC-database edits, SIP changes, dialog automation, or a private Docker API.
  The dedicated repository recovery key must match its
  read-back-verified copy in the Air login Keychain before any workload is
  changed. External hostPath disappearance/symlinks and insufficient space for
  a 12 GiB base reserve plus staging/ciphertext coexistence fail closed. The
  read-only command uses at most three Kubernetes inventory batches, one external-path
  size batch, 20-second API request timeouts, a 12-minute internal deadline,
  and a 15-minute Actions watchdog. Its fixed progress stages expose elapsed
  seconds only and separately identify settings, Docker storage, FileVault,
  source planning, external-path validation, and capacity checks. Settings,
  DataFolder/Docker.raw, and external paths are touched only by isolated
  10-second Python probes. External paths also have a 90-second aggregate
  preflight budget and a 90-second cumulative re-probe budget during quiesced
  archives. They reject traversal/case aliases at every component, symlinks, paths outside the
  exact runner home, `/Volumes` mount roots, and either-direction overlap with
  the retirement backup root before backup. Workflow `exec`
  forwarding plus isolated child process groups
  ensure timeout/cancellation kills and reaps pipe-holding descendants. The
  Docker-storage probe uses fd-relative no-follow metadata/open operations,
  rejects non-regular settings files before nonblocking open, verifies
  pre/post-open inode identity, and checks exact Darwin path spelling with
  `F_GETPATH`; it no longer enumerates every ancestor or repeats an absolute
  `lstat`. Fixed settings/raw probe start-complete stages and allowlisted
  candidate/substep reason codes localize a failure without logging a path;
  settings traversal substeps use only a bounded component ordinal and the
  fixed action `stat`, `open`, or `verify`. Unknown child data becomes
  `storage-probe/protocol-invalid`. Its inner deadline remains eight seconds
  inside the existing ten-second parent bound.
  The 12-minute overall deadline is preflight-only. The apply path retains a
  six-hour Actions envelope; termination enters guarded rollback, and
  Docker/raw/settings plus cluster-state restoration always precede the
  separately bounded best-effort failure-bundle seal/cleanup. The module never
  resets Desktop, force-kills it,
  removes or prunes containers/networks/volumes, deletes Kubernetes storage or
  namespaces, uploads backup artifacts, prints secret payloads, or performs a
  runtime health gate.
- Legacy `buddystudy-testzone-postgres` and `buddystudy-testzone-redis`
  containers are migrated only through the workflow-dispatch-only TestZone
  component logging migration. Its default `apply=false` mode performs an
  in-memory, secret-free preflight. The explicit apply mode serializes with the
  normal TestZone deploy, preserves each inspected immutable image ID and
  actual named or anonymous volume identity at `/var/lib/postgresql/data` or
  `/data`, and changes only Docker logging to `local` with 10 MiB times three
  compressed files. Auto-removing containers and stale backups from any prior
  run fail preflight. It preserves the original running/stopped state, uses
  60-second graceful stops and run-ID-suffixed
  backups, rolls every changed container back on create/config/start failure,
  and removes accepted backups without `-v`. No volume is copied, removed, or
  pruned. The brief restart and unrecoverable removal of retired `json-file`
  history are disclosed in the workflow summary; no runtime health, HTTP, or
  database check gates the migration.
- Maintenance windows are backend application state. The authenticated
  monitoring UI writes through the backend admin API, the backend persists the
  schedule and localized notices, and then publishes the current policy to
  Firebase Remote Config. iOS consumes only Firebase Remote Config. Monitoring
  must not deploy a separate service-status server or expose a public status
  endpoint.
- Backend deployment uses Redis Streams directly through the application
  consumers. It must not provision a separate stream coordination service,
  related containers, networks, routes, secrets, or readiness settings.
- Active Redis Stream keys are event-specific and must follow
  `<business-domain>.<data-type>.<event-type>.<version>`. Deployment may keep
  the five former `buddystudy-*-v1` keys readable only while their pending
  entries drain; it must never publish new events to those legacy keys.
- Backend deployment owns one Redis runtime with AOF `everysec`, RDB snapshots,
  a retained Docker volume, and a password stored in AWS Secrets Manager.
  Redis publishes host port `6379`; the separate backend-network workflow
  restricts that port to the same approved administrator CIDRs as MySQL. Redis
  starts before the backend; Actions verifies only configured port publication.
  It does not probe MySQL queries or Redis process survival. Application
  readiness and Grafana verify runtime behavior.
- Scheduler readiness includes every registered managed job, all of which are
  expected to succeed within the readiness freshness window. Admin analytics
  aggregation is an authenticated on-demand backend operation and is not
  registered as a scheduled or manually retryable batch job.
  The answer-grading watchdog is a frequent critical job and belongs in the
  default monitored list. Apple payment evidence is recovered by the
  `billing-fulfillment-recovery` and `billing-subscription-event-projector`
  managed jobs, which also belong in the default
  monitored list so a verified charge cannot remain unfulfilled silently.
  RevenueCat webhook recovery requires `REVENUECAT_WEBHOOK_SIGNING_SECRET` in
  the `buddystudy/prod` AWS Secrets Manager application secret in
  `ap-northeast-2`. The backend workflow reads the current secret for every
  rollout and injects it into the production service environment. Store the
  complete RevenueCat integration HMAC signing secret as plain text, without
  Base64 decoding or removing a prefix; the Authorization header value and
  RevenueCat API key are separate credentials. After updating this field,
  redeploy the backend module and retry the failed RevenueCat deliveries.
  Subscription reconciliation additionally
  requires `REVENUECAT_PROJECT_ID` and `REVENUECAT_SERVER_API_KEY`.
  `REVENUECAT_APP_ID` is optional scoping metadata; an empty app ID accepts all
  HMAC-authenticated apps in the BuddyStudy RevenueCat project and still rejects
  unknown products or account tokens. The webhook is the primary new-purchase and lifecycle input and uses
  the same provider transaction idempotency key as the backward-compatible
  direct JWS synchronization path. The iOS app always uses the App Store
  `appl_` public SDK key. App Review candidate and ordinary TestFlight Release
  builds default to the production API, and a new version/build clears stale
  developer routing before its first request. The production RevenueCat webhook
  integration must therefore deliver both App Store Production and Sandbox
  events to the production endpoint with its existing HMAC secret. Do not leave
  a second Sandbox-only development integration delivering those same events,
  because duplicate delivery would split one purchase lifecycle across two
  ledgers. The development endpoint remains scoped to Xcode-local billing.
- Runtime health checks are not GitHub Actions deploy gates. GitHub Actions
  validates image/config submission and Nginx syntax only. Docker Swarm owns
  task health, replacement ordering, and rollback; Grafana owns continuous
  outage alerting. Admin container deployments verify only the configured image;
  they must not use container state, readiness, or an HTTP check as an Actions
  success condition. A successful workflow is reported as staged, promoted, or
  submitted rather than as runtime-health completion.
- Backend workflow lifecycle events are written to the monitoring TestZone
  store with the stable `<deploy-repository>:<run-id>` key. Start and terminal
  events update one record containing source, image, runtime, actor, phase,
  duration, and Actions URL. The browser reads this bounded history through the
  authenticated monitoring gateway. Event ingestion is exposed only on the
  exact POST route `/deployment-events/events` and requires the dedicated
  `MONITORING_DEPLOYMENT_INGEST_TOKEN`; it does not expose Docker control or
  replace Grafana runtime alerting.
- Shared infrastructure changes, such as nginx routing needed by multiple
  modules, must be called out in the workflow summary and kept backwards
  compatible with currently running containers.

## Change Routing

- Backend Kotlin/API/env changes: build backend image, then run backend deploy.
- LibreTranslate image, language-model, or container changes: run the
  translation-server deploy independently. Deploy it before a backend release
  that first depends on its Docker network address.
- Backend runtime secrets are read by the backend deploy workflow from AWS
  Secrets Manager. The `buddystudy/prod` application secret owns
  `OPENAI_API_KEY_USER`, `OPENAI_API_KEY_SYSTEM`, `REDIS_PASSWORD`,
  `APNS_AUTH_KEY_BASE64`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID`,
  `APNS_ENV`, `FIREBASE_PROJECT_ID`, `FIREBASE_SERVICE_ACCOUNT_JSON_BASE64`,
  `SMTP_HOST`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, and `SMTP_FROM`.
  The Firebase service account must be limited to reading and updating Remote
  Config templates. The two OpenAI keys must be present and different:
  post-study topic suggestions use only the system key, while question
  generation, embeddings, translation, answer feedback, grading, Voice Tutor
  realtime relay, and Tutor Learning Result summaries use only the regular
  user-content key. No third Voice Tutor-specific OpenAI key is supported.
  Required values must be validated before writing the
  container env file so an optional Spring config import cannot silently start
  a partially configured backend. SMTP values are also injected explicitly so
  email signup cannot deploy with an empty sender. APNs and SMTP credentials
  must not be duplicated in GitHub Actions Secrets.
- Voice Tutor runtime configuration belongs to the Backend API module. Its
  deployment-repository workflow must carry the same voice environment mapping
  and scoped stream/control/SDP routes as the template. Updating this source
  template alone does not update `personal-deploy`. On 2026-09-14, production
  returned HTTP 200 with `reason=UNAVAILABLE` because that workflow had omitted
  the voice variables entirely. The runtime therefore used its default-off
  flag. Keep explicit activation in repository variables, validate boolean
  values, and report only the non-secret activation flags in deployment output.
  A successful status response with UNAVAILABLE is not a network failure.
  The correction and verification are recorded in
  [voice availability incident](../voice-availability-2026-09-14.md).
  Its
  additive settings are `VOICE_TUTOR_ENABLED`, `OPENAI_REALTIME_MODEL`,
  `OPENAI_REALTIME_VOICE`, `VOICE_TUTOR_MAX_SESSION_SECONDS`,
  `VOICE_TUTOR_CONNECT_TIMEOUT_SECONDS`, `VOICE_TUTOR_RESPONSE_TIMEOUT_SECONDS`,
  `VOICE_TUTOR_HEARTBEAT_LEASE_SECONDS`,
  `VOICE_TUTOR_CONTINUOUS_SPEECH_INTERVENTION_SECONDS`,
  `VOICE_TUTOR_SESSION_RECOVERY_POLL_MS`,
  `VOICE_TUTOR_SESSION_RECOVERY_INITIAL_DELAY_MS`,
  `VOICE_TUTOR_SESSION_RECOVERY_BATCH_SIZE`,
  `VOICE_TUTOR_SUMMARY_MODEL`, `VOICE_TUTOR_SUMMARY_PROMPT_VERSION`,
  `VOICE_TUTOR_SUMMARY_RECOVERY_POLL_MS`,
  `VOICE_TUTOR_SUMMARY_RECOVERY_INITIAL_DELAY_MS`,
  `VOICE_TUTOR_SUMMARY_RECOVERY_BATCH_SIZE`,
  `VOICE_TUTOR_SUMMARY_PROCESSING_LEASE_SECONDS`,
  `VOICE_TUTOR_SUMMARY_MAX_ATTEMPTS`,
  `VOICE_TUTOR_SUMMARY_RETRY_INITIAL_DELAY_MS`,
  `VOICE_TUTOR_SUMMARY_RETRY_MAX_DELAY_MS`,
  `VOICE_TUTOR_TRANSCRIPT_MAX_CHARS`, `VOICE_TUTOR_TRANSCRIPT_MAX_TURNS`, optional
  `VOICE_TUTOR_PUBLIC_BASE_URL`, `VOICE_TUTOR_RECORDING_ENABLED`,
  `VOICE_TUTOR_RECORDING_BUCKET`, `VOICE_TUTOR_RECORDING_REGION`, optional
  `VOICE_TUTOR_RECORDING_KMS_KEY_ID`, `VOICE_TUTOR_RECORDING_RETENTION_DAYS`,
  `VOICE_TUTOR_RECORDING_PRESIGN_SECONDS`, `VOICE_TUTOR_RECORDING_MAX_BYTES`,
  `VOICE_TUTOR_RECORDING_RETENTION_ENABLED`,
  `VOICE_TUTOR_RECORDING_RETENTION_BATCH_SIZE`,
  `VOICE_TUTOR_RECORDING_RETENTION_MAX_ROWS_PER_RUN`,
  `VOICE_TUTOR_RECORDING_UPLOAD_COMPLETION_SAFETY_SECONDS`,
  `VOICE_TUTOR_RECORDING_RETENTION_CRON`, and
  `VOICE_TUTOR_RECORDING_RETENTION_ZONE`. `deploy-backend.yml` reads each as an
  optional GitHub Actions repository variable and writes the resolved value to
  the generated runtime `.env`. The deployment template deliberately defaults
  both `VOICE_TUTOR_ENABLED` and `VOICE_TUTOR_RECORDING_ENABLED` to `false`
  until their legal release checklists are complete; after legal approval, set
  each repository variable explicitly to `true`. Enabling recording without a
  bucket fails deployment validation. The remaining deployment defaults mirror the application contract:
  `gpt-realtime-2.1`, `marin`, `3600`, `15`, `60`, `12`, `5000`, `5000`, `100`,
  `gpt-5.4`, `voice-tutor-summary-v2`, `5000`, `5000`, `10`, `300`, `3`, `400`,
  `2000`, `100000`, `2000`, an empty public base URL, an empty private bucket,
  `ap-northeast-2`, SSE-S3 when no KMS key is supplied, `30`, `300`,
  `134217728`, `true`, `100`, `1000`, `300`, `0 * * * * *`, and `UTC`, in that
  order. The 3,600-second call ceiling follows
  the provider's 60-minute Realtime session limit; the independently
  configurable plan allowance remains 3,600 seconds (60 minutes) by
  default. The generated Nginx route performs authenticated WebSocket upgrades
  for both the legacy `/stream` fallback and the WebRTC `/control` sideband,
  disables proxy buffering, and keeps a 4,000-second idle ceiling. A separate
  audio-SDP-only `/webrtc` route caps the request body at 64 KiB and uses a
  310-second edge timeout, slightly above the backend's hard-clamped 300-second
  provider negotiation maximum, so backend cleanup retains ownership of calls
  whose OpenAI negotiation times out.
  The regular server-only `OPENAI_API_KEY_USER` from the existing AWS
  application secret serves both realtime relay and result summarization; no
  Voice Tutor key or third OpenAI key is created. Private recording objects use
  deterministic owner/session prefixes, never public URLs, and a single mixed
  AAC-in-M4A object per session. The backend instance role needs only
  `s3:PutObject`, `s3:GetObject`, `s3:DeleteObject`, and
  `s3:DeleteObjectVersion` on the recording prefix plus `s3:ListBucket` and
  `s3:ListBucketVersions` constrained to that prefix. Version-aware deletion is
  required even when bucket versioning is currently disabled so a future bucket
  setting cannot strand noncurrent recordings. Configure bucket lifecycle to
  expire current versions, noncurrent versions, and delete markers no later than
  `VOICE_TUTOR_RECORDING_RETENTION_DAYS`; the application retries do not replace
  this storage-level backstop. When a customer-managed KMS
  key is configured, also grant the minimum encrypt/decrypt/data-key permissions
  for that key. Keep S3 Block Public Access enabled. Do not clear the bucket
  setting merely because new recording capture is disabled: retention and
  account-withdrawal cleanup still need it until all existing objects are gone.
  The configured bucket/region and deterministic key-prefix schema are part of
  the durable cleanup contract. Do not rotate them while recording metadata or
  prefix tombstones exist unless a migration keeps the old namespace reachable
  by the cleanup worker; changing only the environment would strand old targets.
  The retention job runs every minute because it also owns durable, FK-free
  post-withdrawal prefix tombstones. It retries each prefix minutely through the
  configured safety deadline after the latest possible signed PUT expiry and
  daily forever afterward; tombstones are permanent and are never removed after
  a successful delete. Owner-deleted recording keys use the same minute-to-daily
  indefinite retry cadence while their metadata exists. Tombstone upserts commit independently before relational withdrawal,
  so initial S3 failure or an outer cleanup rollback cannot erase the retry;
  ordinary object retention can be disabled without disabling these withdrawal
  retries.
  This feature adds no
  container, monitoring module, deployment workflow, or runtime health-check
  gate. Monthly per-tier seconds remain database/admin-owned.
- MySQL credentials and connection URLs are owned by the
  `buddystudy/prod/mysql` secret. It contains `dbname`, `username`,
  `password`, `jdbcUrl`, and `r2dbcUrl`; the deploy workflow reads both JDBC
  and R2DBC settings from that secret. A legacy host password file is migrated
  into the secret once and is not the continuing configuration source.
- Production MySQL administration uses host port `3306`, restricted by the EC2
  security group to approved administrator CIDRs. The backend deploy verifies
  the existing MySQL container has that host-port binding. When it is missing,
  the workflow recreates only the container after verifying that
  `/var/lib/mysql` is backed by the persistent `buddystudy-mysql-data` volume;
  it never removes the volume.
- Production Redis administration uses host port `6379`, password
  authentication, and the same approved administrator CIDRs as MySQL. Run
  `Configure BuddyStudy Backend Network` before publishing the Redis port; it
  removes stale Redis CIDRs, mirrors the MySQL `3306` CIDRs, and does not alter
  unrelated ports or security groups.
- Both native and JVM backend images ship MySQL Flyway scripts at
  `/app/db/migration-mysql`. Both normal deployment and the one-time cutover
  bootstrap use `filesystem:/app/db/migration-mysql`, so schema discovery has
  the same behavior in both runtime modes and does not depend on native-image
  classpath resource scanning.
- The one-time PostgreSQL cutover preserves every question row. Legacy
  questions may reference a study, user, or concept that was already deleted
  before foreign keys existed; only those missing nullable references are
  normalized to `NULL`. The migration summary records each normalization count,
  while source and destination table counts must still match exactly.
- Production does not run a custom MySQL metrics container. Database pressure
  is observed through the backend's standard Micrometer R2DBC pool gauges,
  including allocated, acquired, idle, pending, and configured maximum
  connections. Adding a database exporter requires an explicitly approved
  Prometheus-compatible metrics backend; do not emulate one with a custom
  Docker CLI polling script.
- Backend exceptions logged at `ERROR` include the throwable and bounded
  operation identifiers. EC2 Promtail joins each Java stack trace into one Loki
  event, extracts `level=ERROR`, and preserves the full event for Grafana.
  Sentry receives the same ERROR and throwable through its Spring Boot 4
  Logback integration. `SENTRY_DSN` is supplied only through the backend deploy
  secret, and PII capture remains disabled. The backend application does not
  receive a Slack webhook and never sends operational alerts directly.
- Deployment notifications use the dedicated `DEPLOY_SLACK_WEBHOOK_URL` Slack
  app identity. Backend deployment posts the same compact attachment pattern as
  iOS: one status line with environment and runtime, followed by the deploy run
  and source commit links. It does not override the Slack app identity, include
  emoji, repeat the image reference, or render action buttons.
  A successful Swarm rollout is reported as `배포 완료` only after the rollout
  waiter reaches `rollout-completed`; intermediate submission states must not
  be presented as completion.
  `SLACK_WEBHOOK_URL` remains only a migration fallback.
- [iOS release notifications](#ios-release-notifications) use the private
  deployment repository for Slack delivery and release history.
- The backend deploy temporarily retains the `buddystudy-profile-photos`
  volume for legacy-file cleanup. New profile-photo uploads are disabled;
  saving a pixel avatar or deleting an account removes the user's legacy file.
- Grafana/Loki/API Logs/TestZone UI changes: run the monitoring deploy.
  The app repository dispatches this module through
  `monitoring-source-published` when an explicit `deploy/monitoring-*` tag is
  pushed.
  Grafana persists writable runtime state in the `buddystudy-grafana-data`
  Docker volume; dashboards and provisioning files remain read-only bind
  mounts from the monitoring release. Dashboard JSON files are replaced
  atomically and do not restart Grafana, Loki, or either gateway. The workflow
  compares service configuration before deployment and recreates only the
  service whose Loki, Grafana provisioning, Promtail, or nginx configuration
  actually changed. This prevents routine dashboard releases from producing
  transient Grafana query 502 responses. Every monitoring deploy synchronizes the
  persisted `admin` account password with `GRAFANA_ADMIN_PASSWORD`; changing
  the GitHub Actions secret therefore also changes the existing Grafana
  account instead of affecting only first initialization. The deploy records a
  bounded Grafana and monitoring gateway startup log for incident diagnosis
  without using either log as a health gate. Anonymous Grafana access stays
  disabled, and the deployment does not force a protected file dashboard as
  the anonymous home page. Unauthenticated visits therefore reach Grafana's
  login screen instead of rendering a dashboard shell that fails with
  `Unauthorized`. Grafana Live accepts WebSocket connections only from
  `https://grafana.lowfidev.cloud`, matching the public gateway origin. The
  dedicated Grafana gateway restores `grafana.lowfidev.cloud`, HTTPS, and
  port 443 after Routingflare consumes the original host header. This keeps
  Grafana Live origin checks aligned with its public HTTPS `root_url`.
  Grafana also provisions a Loki alert for backend `level=ERROR` events and
  sends it to the `BuddyStudy Slack` contact point through the dedicated
  `GRAFANA_SLACK_WEBHOOK_URL`. Grafana's built-in Slack receiver is not used
  because it forces the clickable message title to the static alert-rule
  `GeneratorURL`. A custom webhook payload instead renders only the concise
  incident summary with error class, Trace / Request ID, event time, and a
  `Grafana 로그 보기` link. These are individual log-event notifications, so the
  Slack integration disables resolved messages and the payload selects only
  `.Alerts.Firing`, including in mixed groups. Expiry from the Loki query window
  is not incident recovery. Condition-based recovery alerts must use a separate
  contact point; the internal Codex receiver retains its existing webhook
  lifecycle contract. Deployment validates the Slack suppression settings from
  the provisioned file without probing running services.
  The custom payload writes its Go-template locals as
  `$$name`; Grafana provisioning reduces those to literal `$name` instead of
  interpreting them as environment-variable references. API alert links query the
  exact `requestId`; background alert links query the original
  millisecond-precision timestamp and logger. Both links carry an absolute Loki
  range from two minutes before to two minutes after the event, so reopening a
  Slack notification does not move the search window to the current time.
  The webhook secret belongs to the `BuddyStudy Grafana` Slack app and is
  installed specifically to `#error` (`C0BRMLFMH9V`). Slack app Incoming
  Webhooks cannot change channels from the JSON payload, so do not add a
  misleading `channel` field or reuse the deployment notification webhook.
  The parser accepts both the application and worker-thread brackets in Spring
  log prefixes and excludes entries unless the timestamp plus request ID or
  logger were extracted. A malformed log line therefore cannot collapse into
  an unlabeled alert that builds an Explore query from `[no value]`. If Grafana
  itself emits an evaluation alert without a concrete log identity, Slack does
  not fabricate a log or alert-rule link and the Codex incident receiver rejects
  it instead of searching or dispatching unrelated ERROR logs.
  A compact `Grafana 로그 보기` hyperlink targets the Loki ERROR
  event without printing the raw Explore URL in the message. API and background
  failures are separate alert rules so request metadata is never fabricated for
  scheduler, stream-consumer, or application-startup failures.
  Loki and Sentry retain the full stack and diagnostic context. The link does
  not depend on the Logs Drilldown volume API. This Grafana path is the only
  production path from backend application errors to Slack. The same contact
  point also sends an HMAC-signed request over the private Monitoring Docker
  network to `buddystudy-incident-receiver`. The receiver deduplicates the
  Grafana alert instance, reads bounded redacted Loki context and the latest
  successful backend deployment SHA, then dispatches
  `codex-incident-autofix` to the source repository. The Codex job is
  read-only with respect to GitHub, full backend verification runs in a
  separate job, and only a final isolated job may open a labeled Draft PR.
  It never merges or deploys automatically. Configure
  `GRAFANA_INCIDENT_HMAC_SECRET` and `CODEX_AUTOFIX_GITHUB_TOKEN` in the
  private deploy repository, and `OPENAI_API_KEY_CODEX_AUTOFIX` plus the
  optional `CODEX_AUTOFIX_SLACK_WEBHOOK_URL` in the source repository.
  Monitoring stores only hashes of the Grafana Slack webhook and incident HMAC
  secret on the host; rotating either secret forces the Grafana container to be
  recreated so provisioned contact points cannot retain stale credentials.
  The Server Dashboard supports fixed and explicit From/To time ranges and
  reads the same structured Micrometer runtime samples as the provisioned
  Grafana Server Runtime dashboard. The same module publishes the fixed,
  collapsible monitoring navigation and Settings. Access & Audit records access
  to the monitoring workspace itself, not application API traffic. Monitoring
  Nginx writes a bounded structured log for page views, denied authentication,
  and TestZone mutations; a module-local Promtail forwards it to Loki. Passwords
  and request bodies are never logged, and high-cardinality values such as IP,
  username, and path remain JSON fields instead of Loki labels.
  The same authenticated gateway serves one React monitoring shell for API
  Logs, API Performance, TestZone, Deployments, Users & Quotas, Redis Streams,
  Access & Audit, Administrators, and Settings. It proxies `/backend/api/` to
  the backend admin API. The React shell owns a single login page and redirects
  an unauthenticated visit back to its original destination after login. The
  backend database stores administrator accounts as BCrypt hashes; the legacy
  environment administrator is imported on its first successful login.
  The gateway resolves the public backend origin through Docker DNS on each
  request cache interval so a backend address change does not leave the
  long-running monitoring container pinned to a stale upstream IP.
  The deploy restarts Docker Desktop when its daemon is unavailable, bounds
  Docker calls and their child processes, validates Nginx configuration before
  replacement, and records the applied gateway-config hash only after the
  replacement succeeds. If a normal restart cannot stop orphaned Docker
  helpers, the workflow uses Docker Desktop's scoped force-stop before starting
  the daemon again. Docker Desktop starts without the Actions runner tracking
  identifier so job cleanup cannot terminate the recovered daemon.
  Every monitoring deployment recreates only the API Dashboard gateway and its
  log-rotation sidecar after Docker is ready. This gives Nginx a fresh private
  bridge endpoint after a Docker Desktop restart while leaving Loki, Grafana,
  Promtail, and the incident receiver untouched unless their config or bounded
  logging policy changed. The workflow reports filesystem, Docker, monitoring,
  and TestZone capacity before submission, leaves host-wide Docker storage
  reclamation to `Maintain MacBook Air Docker Capacity`, and does not use HTTP
  or container-health checks as an Actions gate.
  Monitoring Nginx validates that same bearer session before forwarding Loki
  and TestZone requests, so dashboard Basic Auth and `.htpasswd` deployment
  secrets are not used. Deployments auto-refreshes every ten seconds and keeps
  a maximum of 500 workflow records in TestZone's persisted data directory.
  Users & Quotas provides bounded user search, 20-row pagination,
  membership-tier allowance editing, recurring per-user tier/allowance
  overrides, and a separate question-limit override that expires at the
  selected user's next quota reset.
  These controls are internal-only and must not be linked from the consumer
  app.
- Membership schema or quota API changes require a backend image/deploy first.
  Deploy the monitoring module separately after the backend rollout when the
  Users & Quotas UI changes; do not combine the two rollouts into one job.
- TestZone runner, InfluxDB integration, k6 validation, or component catalog
  changes: build `buddystudy-testzone`, then run the TestZone deploy.
  The deploy owns persistent local InfluxDB/component credentials under
  `MACBOOKAIR_TESTZONE_ROOT`. Target URL and all load settings are stored in
  the user-authored JavaScript and executed without runner-side injection.
- Monitoring hostname or port changes: run the monitoring routing workflow
  after the owning runtime deploy. Routingflare maps
  `monitoring.lowfidev.cloud` to the monitoring nginx gateway and
  `grafana.lowfidev.cloud` to Grafana's dedicated gateway port, and
  `redis.lowfidev.cloud` to the existing monitoring Nginx container's
  RedisStreamScope listener on `127.0.0.1:3002`. RedisStreamScope itself
  remains reachable only on the shared private monitoring Docker network and
  persists application state in
  `buddystudy-redisstreamscope-data`. The Grafana
  gateway proxies Grafana and redirects legacy custom-dashboard paths such as
  `/system.html` to `monitoring.lowfidev.cloud`. The targets stay on separate
  ports because Routingflare's filtering proxy consumes the original `Host`
  header before forwarding to a local origin.
  The routing job also provisions both Cloudflare Tunnel CNAME records,
  enables Routingflare autostart, removes orphaned local connectors for the
  named tunnel, clears their stale Cloudflare connection records, and
  updates Routingflare before relaunching the menu-bar app through macOS
  Launch Services and starting one connector. Keeping the proxy current avoids
  invalid hop-by-hop response headers, while the clean process context lets the
  app and its tunnel outlive GitHub Actions orphan-process cleanup. This
  prevents both post-deploy 502 responses and requests alternating between
  current and obsolete ingress configurations.
- RedisStreamScope runtime changes: run `Deploy RedisStreamScope on MacBook
  Air` independently, then run the monitoring routing workflow only when the
  public hostname or origin port changed. The deploy pulls an immutable
  multi-architecture GHCR digest on the MacBook Air; it does not build source
  on the self-hosted runner. The checked-in manual default pins
  RedisStreamScope `v2.4.2` at multi-architecture digest
  `sha256:b912d963abbb54759cb1b383f2c298c0dd7f1256a231e0102802e1c9307aa1e0`;
  future upgrades must update the version and immutable digest together. The
  production Redis node list and password come
  from the standalone `RSC_REDIS_HOST` and `RSC_REDIS_PASSWORD`. Public traffic passes
  the existing monitoring Nginx gateway and uses RedisStreamScope's own session
  authentication. GitHub Actions submits the container without using an HTTP
  health check as a deployment gate.
- Cloudflare Health Monitor changes: deploy the Cloudflare Worker only.
  `SCHEDULED_CHECKS_ENABLED=false` is the production default; Grafana owns
  continuous outage alerting so Cron cannot consume Workers KV writes.
- Portfolio runtime or hostname changes: run
  `portfolio-site/scripts/setup-routingflare.sh` on the owning Mac. The
  production process is supervised by `launchd`, and Routingflare maps
  `buddystudy.lowfidev.cloud` to the local origin. This operation must not
  deploy the backend or monitoring stack.
- Nginx public routing changes: update the owning module workflow template and
  state which module is responsible for reloading nginx.

ChatGPT OAuth activation is backend-only. The deploy workflow passes
`MCP_SERVER_ENABLED`, `MCP_OAUTH_ENABLED`, the predefined public client and exact
callback allowlist to the runtime. Production repository variables enable both
flags; no monitoring module or runtime smoke gate is added. New deployments apply
`V125__mcp_oauth_grants.sql` after the existing V124 migration.

## iOS release notifications

1. **Release plan.** With `publish_status` enabled, `Release iOS App` sends
   the plan through `reusable-deployment-status.yml`. The optional
   `slack_notes_ko` input accepts a short list of changes. If blank, the
   receiver reads only `ko.whatsNew` from the release commit's
   `app-store/metadata/version-localizations.json` when the project version
   matches. Keep that copy current for every version. Missing or mismatched
   metadata leaves a link to the source. TestFlight and review notes are
   never used as public copy.
2. **Build.** The private `Notify BuddyStudy Deployment Status` workflow
   posts the plan in #dev. It watches the original Actions run and adds IPA,
   archive, TestFlight and failure updates in the same thread. App Store
   Connect acceptance of a binary does not imply public availability.
   `publish_status=false` suppresses these automatic updates.
3. **Public release.** Run
   [Announce iOS App Store Release](https://github.com/ghkdqhrbals/buddy-studdy/actions/workflows/ios-release-summary.yml)
   on main with the marketing version. A preview is the default. Turn on
   `publish` for explicit delivery. The app repository verifies the selected
   build on the released iOS version through App Store Connect and matches
   its original TestFlight upload by run number. It passes only release
   identifiers to the private receiver. Check the receiver run for the
   preview or final delivery result. The receiver requires a matching Korean
   App Store listing and release date and uses its public notes. If the
   storefront has not caught up yet, retry after the update appears.
4. **History.** Only the private receiver's announcement job has repository
   contents write permission. It creates `ios/<version>.json` on the private
   `ios-release-history` branch before sending. The version file acts as an
   atomic reservation. A confirmed response records the Slack timestamp.
   Never retry a reserved release until the channel has been checked.
   Existing historical or sent receipts suppress repeat posts.

The private repository owns `DEPLOY_SLACK_BOT_TOKEN` (write-only),
`DEPLOY_SLACK_CHANNEL_ID` and the plan-only webhook fallback. The app
repository keeps its existing App Store Connect key and dispatch token.
Copy the receiver workflow and matching scripts and tests together. Run
`python3 -B -m unittest discover -s docs/deploy-repo-template/tests -p test_notify_ios_release.py`
and `ruby scripts/test/ios_store_release_test.rb` before changing the contract.

## MCP Registry

The application repository owns `.github/workflows/publish-mcp-registry.yml`.
Its copy here documents the module boundary. Keep the workflow in the application
repository because GitHub OIDC attests the publisher namespace and repository.
Use a new metadata version for a changed release. Verify the deployed MCP endpoint
and login manually before dispatch. Run
`gh workflow run publish-mcp-registry.yml --ref main -f version="$(jq -r .version server.json)"`.
Only identical active releases can be retried at the same version. Check the exact
name and remote URL in the public registry after publication. This workflow does
not start a backend rollout or publish an OpenAI plugin.
