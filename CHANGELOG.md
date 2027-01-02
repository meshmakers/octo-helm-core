# Changelog

## Unreleased

### Fixed (AB#10485, security): the core Traefik body-size Middleware streams responses
- **octo-mesh, Traefik only: `<release>-body-size` buffers the request only.** The buffering Middleware held every
  response back until its end (Traefik buffers responses unless told otherwise), where ingress-nginx streamed them:
  file downloads, SSE and SignalR arrived only when complete. It now sets `disableResponseBuffer: true`, as the Pro
  charts do (octo-helm-pro#27), and bounds the memory of a buffered request body with `memRequestBodyBytes` from the
  new value **`ingress.traefik.memRequestBodySize`** (nginx size syntax, default `1m`; empty or removed also means
  `1m`; `0`, more than `64m`, a fraction, an unreadable size and a non-map `ingress.traefik` fail the render; a value
  above the body limit renders as the limit). The rest of a body up to
  `proxyBodySize` is spooled to a temporary file of the Traefik pod. With ingress-nginx the manifests are
  byte-identical to before. Render tests section 10d (Tyr follow-up F2).
  **Release order:** a helm-core train before prod-1 switches to Traefik.
- **octo-mesh-communication-operator, Traefik only: RBAC for `traefik.io` `middlewares`.** A `Role` plus
  `RoleBinding` `<fullname>-operator-middlewares` (`templates/operator-middleware-role.yaml`) grants `get`, `list`,
  `watch`, `create`, `patch`, `update` and `delete` on `middlewares` of `traefik.io` in `operator.deploymentSiteNamespace`
  and in the namespaces of the new value **`operator.ingress.middlewareNamespaces`** (default `[]`), bound only to the
  operator's ServiceAccount, never in the ClusterRole, also with `rbac.scope: cluster` (Tyr). The operator can then
  write a body-size Middleware per workload by server-side apply (octo-communication-operator, AB#10485 F1); without it
  such a deploy fails closed. Named verbs, Middlewares only; a namespace that is no DNS label, or a non-list value,
  fails the render. Rendered only when the controller is Traefik; under ingress-nginx the operator chart is
  byte-identical to before. **Merge order:** this chart before the operator release that writes Middlewares. Render
  tests in the operator account section; the nginx Ingress is now also checked against `tests/golden/ingress-nginx.yaml`.

### Added (AB#11302)
- **octo-mesh: value `services.assetRepository.blueprintSnapshots.enabled`** (YAML boolean, unset by default), rendered as
  `OCTO_BLUEPRINTSNAPSHOTS__ENABLED` on the asset repository only when it is set: the switch of the backups a blueprint
  update writes before its first change. Unset renders the same manifests as before, and the service keeps them off. A value
  that is not a YAML boolean, an unknown key under `blueprintSnapshots`, a non-map `blueprintSnapshots`, a look-alike key and
  the value at another place fail the render. **Release order:** this chart before any cluster values set the key, since an
  older chart ignores it. Render tests section 44.

### Added (AB#10485, security): path backends of the octo-ondemand guard
- **octo-mesh-communication-operator: `operator.ingress.onDemand.platformServices`** (default `[]`, RFC 1035 labels,
  a malformed entry fails the render). The ValidatingAdmissionPolicy `<fullname>-<namespace>-ondemand-ingress` now
  refuses an `octo-ondemand` Ingress in `deploymentSiteNamespace` whose path backend names `activatorService` (always)
  or a listed platform Service; the default-backend annotation stays the only place that names the activator. Which
  Service of its own release a path names is checked by the operator (AB#10485 O3). New cases in `render-tests.sh`
  and `ondemand-guard-e2e.sh`.

### Added (AB#10485, security): HTTP activator under Traefik
- **octo-mesh-communication-operator: `operator.ingress.onDemand`** (`activatorService`, `proxyReadTimeout` `600`,
  `proxySendTimeout` `600`, `proxyBodySize` `300m`, `otherOperatorNamespaces`). With `activatorService` set and the
  controller `traefik`, the chart renders `OPERATOR__INGRESS__ONDEMAND__*` and the operator pins every workload
  Ingress to the class `octo-ondemand` (Traefik's ingress-nginx provider) with the activator as `default-backend`.
  Every value is checked with the operator's own rules (Service name, whole seconds, size); a malformed value, or
  `activatorService` under nginx, fails the render. Under ingress-nginx both charts render byte-identically to before.
- **octo-mesh-communication-operator: ValidatingAdmissionPolicy `<fullname>-<namespace>-ondemand-ingress`**
  (`templates/ondemand-ingress-guard.yaml`), rendered whenever the controller is Traefik: `octo-ondemand` Ingresses
  only in `deploymentSiteNamespace` (while the activator is set), there exactly the four pinned annotations, no other `nginx.ingress.kubernetes.io/*`, `traefik.ingress.kubernetes.io/*` or
  `kubernetes.io/ingress.class`, no `spec.defaultBackend`, no resource backend; no legacy class annotation naming
  `octo-ondemand`; the IngressClass `octo-ondemand` only with the controller `meshmakers.io/octo-ondemand`, never as
  default class, and no other class with that controller. In `otherOperatorNamespaces` this policy lets
  `octo-ondemand` Ingresses through **without any content check**: list there only namespaces that hold another
  communication operator whose own release renders this guard for its namespace. `failurePolicy: Fail`; needs Kubernetes 1.30 or later.
  `src/octo-mesh/tests/ondemand-guard-e2e.sh` runs it against a real API server in a throwaway kind cluster.
- **octo-mesh: `services.communication.activatorEnabled: true` renders under Traefik again** (the render failure of
  the previous entry below is lifted); the activator works there once the operator chart sets
  `operator.ingress.onDemand.activatorService`.

### Fixed (AB#10485, security)
- **octo-mesh, Traefik: no plain-HTTP CORS route when the Ingress router is TLS-only.** With
  `traefik.ingress.kubernetes.io/router.tls` true (`true`, `True`, `TRUE`, `1`, `t`, `T`; a mixed case such as `tRuE`
  counts too, fail closed) or any `router.tls.*` sub-key with a value (`certresolver`, `options`, `domains.*`) on the
  Ingress, `<release>-cors-http` is no longer rendered: it would have been the only router serving an allowlisted
  Origin over plain HTTP. Every `traefik.ingress.kubernetes.io/router.*` key the chart reads (`tls`, `tls.*`,
  `entrypoints`, `middlewares`) is read case-insensitively through one helper (`octo-mesh.traefik-router-annotations`),
  because Traefik matches the key after its prefix case-insensitively: `Router.TLS` and `router.TLS.certResolver` make
  the router TLS-only, `router.EntryPoints` keeps the CORS copies off `web`, and `Router.Middlewares` is carried to the
  CORS routes and written as the one lower-case key on the Ingress. The plain-HTTP `/metrics` guard stays (it only answers 404).
- **octo-mesh, Traefik: the `/metrics` guard and the CORS allowlist also hold on plain HTTP.** The guard and CORS
  IngressRoutes are rendered a second time without `tls` (`<release>-metrics-guard-http`, `<release>-cors-http`):
  Traefik serves a route with a `tls` block on TLS only, while the Ingress router also serves the `web` entry point,
  so on a Traefik without the web-to-websecure redirect `http://<host>/metrics` reached the service unguarded.
  `tests/traefik-e2e.sh` now probes plain HTTP too (it fails against the previous chart).
- **octo-mesh: `services.communication.activatorEnabled: true` fails the render under Traefik.** The HTTP activator is
  wired through the nginx `default-backend` annotation, which has no Traefik equivalent yet and which the operator
  leaves out under Traefik; the flag would do nothing. It stays available with ingress-nginx.
- **octo-mesh-communication-operator: `operator.ingress.controller`, always rendered as
  `OPERATOR__INGRESS__CONTROLLER`.** Explicit `nginx` or `traefik`, or derived from `operator.ingress.className` as
  the octo-mesh chart does; any other value fails the render (a typo no longer reaches the operator). Also with
  `operator.ingress: {}` or `null` (then `nginx`).
- **Render tests: AB#11834 host-key contract.** `src/octo-mesh/tests/host-key-contract.sh` (run by `render-tests.sh`)
  sets every string value of octo-mesh, octo-mesh-demo-app and octo-mesh-schema-provider to a sentinel host and fails
  when a key the communication controller does not read as a host (`tests/workload-host-key-rule.txt`, mirrored from
  its `WorkloadHostnameClaims.cs`) puts a host into an Ingress or IngressRoute.

### Added (AB#10485, security)
- **octo-mesh: Traefik variant of the ingress, without configuration snippets.** New value `ingress.controller`
  (`nginx` or `traefik`; empty derives it from `ingress.className`, a class name containing `traefik` means Traefik).
  With Traefik the chart renders no snippet: the `/metrics` 404 guard (AB#5868) is an IngressRoute per host with the
  same case-insensitive path regex and an `ipAllowList` middleware that admits no client and answers 404; the CORS
  allowlist `ingress.cors.allowedOrigins` (AB#7265) is an IngressRoute per host and origin that matches the exact
  `Origin` header and sets `Access-Control-Allow-Origin` and `Vary: Origin` also on Traefik's own 502/503; the body
  size (`ingress.proxyBodySize`, or an explicit `nginx.ingress.kubernetes.io/proxy-body-size`) is a buffering
  middleware. ingress-nginx annotations are left out of the Traefik Ingress. Needs Traefik v3.6.2 or later.
  **No change for ingress-nginx:** with the default `className: nginx` the chart renders the same manifests as before
  (render tests section 10d; `tests/traefik-e2e.sh` checks the Traefik objects against Traefik v3.6.2 and v3.8.3 in
  kind).

### Added (AB#11825)
- octo-mesh: value `services.<key>.progressDeadlineSeconds` for every service Deployment. Rendered as
  `spec.progressDeadlineSeconds` only when set (whole seconds 1-3600, `null` = unset); a string, fraction, 0, a
  negative number or more than 3600 fail the render with the key in the message. Unset, the manifests are the same as
  before and Kubernetes keeps its default of 600 s. Lets a cluster give a slow but healthy start (long tenant
  initialization) more time before the rollout counts as failed. Render tests section 43.

### Changed (AB#11745, security)
- **`services.communication.workloadAllowList.clusterSecretTenantImages`: a repository may carry a registry host.**
  A workload with cluster secrets whose image lives in another registry than the cluster's can no longer set
  `image.privateRegistry` itself. The cluster can now list its full repository, e.g.
  `registry.example.com/meshmakers/adapter`, for its tenant. The entry renders only when the host, written in lower
  case, equals an `imageRegistries` entry without a path after normalization (trailing `/`, case, Docker Hub aliases to
  `docker.io`), and, in the communication operator chart, while `operator.imageRegistry` is empty. A longer or shorter
  host, an unlisted port, an entry with a namespace path, a tag, digest, scheme, user info, `..` or blank fail the
  render, in Audit and in Enforce. Host-less entries render as before. Both charts check the entries with the same
  template, `workload-allow-list.tenant-image-repository`; it matches the operator's start validation.
  **Release order:** the communication operator with the same rule (octo-communication-operator AB#11745) before any
  cluster values list a repository with a host, since an older operator refuses such an entry at start. Render tests
  section 42.

### Changed (AB#11755)
- octo-mesh: `OTEL_DOTNET_AUTO_TRACES_ADDITIONAL_SOURCES` of every service now lists the `ActivitySource` `Meshmakers.Octo.DistributionEventHub`, so the trace of a call over the bus (send and process span) is exported. No value to set.

### Fixed (AB#11695)
- **octo-mesh: value `services.bot.indexUpgrade.maxConcurrent`, the emergency stop of the bot index upgrade.** Rendered as
  `OCTO_INDEXUPGRADE__MAXCONCURRENT` on the bot deployment only when it is set; `0` is rendered too and stops every index
  upgrade after the rollout of bot-services, also a job a system administrator started while the window is off
  (octo-bot-services AB#9301). Until now the chart refused the key. A negative number, a fraction, text (also a quoted
  `"0"`) and a number above 2147483647 fail the render with the key in the message. **New refusals:**
  `services.bot.maxConcurrent`, `services.indexUpgrade`, and `indexUpgrade` or `maxConcurrent` at the values root (any
  casing) fail the render instead of being ignored, so a values file with such a stray key, which rendered before, now
  stops the deployment. Without these keys the chart renders the same manifests as before. **Release order:** this chart
  before any cluster values set the key, since an older chart fails the render on it. Render tests section 24a.

### Fixed (AB#11614)
- **octo-mesh-app: `hostNetwork: true` uses the Deployment strategy `Recreate`**, as `persistence` already did. With
  `RollingUpdate` the new pod of a hostNetwork app started while the old one still held its ports on the node; on a
  single-node edge cluster it never got ready and `--rollback-on-failure` rolled the upgrade back, so a config or secret
  change never reached the app. Now the old pod stops first (the app is down until the new pod is ready). The chart has
  no strategy value of its own, so nothing overrides it. Workloads without hostNetwork render byte-identical
  manifests. Render tests section 5 check the exact strategy block.

### Added (AB#10378, security)
- **New chart `octo-mesh-app`**: a generic chart for an OctoMesh Application or edge adapter deployed by the
  communication operator. `configFile.name` / `configFile.content` (filled by the communication controller from the
  workload's config entity) and `configFiles` go into a ConfigMap mounted read-only at `configMountPath`, with a
  `checksum/config` pod annotation; `secretEnv.<NAME>` and `secretFiles.<name>` accept only the operator's
  `valueFrom.secretKeyRef` envelope (a plain value fails the render) and become env `secretKeyRef`s and projected
  secret volume items (mode 0400, `secretFilesMountPath`); `octoSecretsChecksum` (the operator's salted HMAC) becomes
  `checksum/secrets`. Optional `persistence` (PVC, kept on uninstall, Deployment strategy `Recreate`), `hostNetwork`
  (with `ClusterFirstWithHostNet`) and a `validator`: a pre-install/pre-upgrade hook Job that checks the new config
  before the Deployment is touched (a failing Job aborts the upgrade, the running pod stays untouched, also with
  `Recreate`), plus the same check as an init container.
  Render tests `src/octo-mesh-app/tests/render-tests.sh`, run by the pipeline; packaged and published like the other
  charts.
- **octo-mesh-communication-operator:** the operator role grants named verbs on `persistentvolumeclaims` (both scopes)
  for the PVC of `octo-mesh-app`, and `get/list/watch/create/update/patch/delete` on `batch/jobs` for its validator hook Job (Helm 4 applies server-side, a PATCH). No right on namespaces: the operator deploys into the site namespace and never
  creates one (decided by Odin 2026-12-21). Render tests section 37.

### Changed (AB#11347)
- **octo-mesh-communication-operator: the read guard values say "limits", not "caps".** The comments of
  `operator.runtimeReadGuardDefaultTake` / `runtimeReadGuardMaxResultTake` (values.yaml, README, templates) describe the
  rule of the adapters with AB#11347: a node read without `take` is complete or fails, it is never cut; in `Warn` the
  values are planned limits; set them only when every mesh and EDA adapter of the cluster has the rule, because older
  adapters cut. Text only: the chart renders the same manifests.

### Added (AB#10774, security)
- **`services.communication.workloadAllowList.clusterSecretTenantImages`** (empty by default) in the octo-mesh and the
  communication operator chart: entries `{tenantId, repository}` name, per tenant, the one image repository its
  workloads with `ReceivesClusterSecrets` may set in their own values (`image.repository` exactly, `image.tag` a plain
  tag; the registry stays the cluster's). The operator chart renders
  `OCTO_WORKLOADALLOWLIST__CLUSTERSECRETTENANTIMAGES__<i>__TENANTID` / `__REPOSITORY`; the octo-mesh chart only checks
  the entries (the controller ignores them). A repository with a registry host, port, tag or digest, a single path
  component, a missing or non-plain tenant id, an unknown key and a duplicate fail the render. **Release order:** this
  chart before any cluster values set the key, since an older chart fails the render on it. Render tests section 41.

### Fixed (AB#11233)
- **octo-mesh-communication-operator: the operator runs under a ServiceAccount of its own.** The chart renders the account
  (named like the operator, `fullnameOverride`), the operator pod uses it, and the `ClusterRoleBinding` or, with
  `rbac.scope: namespace`, the `RoleBinding` names only it. Until now the rights were bound to `default`, the account every
  workload pod of the namespace runs as unless its chart renders one. No new value, so an upgrade with `--reuse-values`
  works; the binding keeps its name and its subject is replaced in place. `fullnameOverride: default` fails the render.
  The pod names the account in `serviceAccountName` and in the deprecated `serviceAccount`, so that a rollback to an
  earlier chart removes both and does not leave the pod on a deleted account.
  On ServiceAccounts the role now grants `get`, `list`, `watch`, `create`, `update`, `patch` and `delete` instead of
  `*`, in both scopes. Only the `impersonate` verb is removed: the `*` on Secrets still lets the operator mint a token
  for any ServiceAccount in its scope (with `rbac.scope: cluster`, of every namespace) through a Secret of type
  `kubernetes.io/service-account-token`, which is the same reach the `impersonate` verb gave.
  **Breaking:** whatever else used the rights of `default` in the operator's namespace loses them, and a role binding
  created by hand for the operator must name the new account. Image pull secrets attached to `default` no longer reach the
  operator pod (use `imagePullSecrets`). Roll out together with the operator version that refuses workloads naming a
  ServiceAccount from outside their own release, or before it.
  After a rollback an empty account name or `default` on the operator Deployment is correct. README section "ServiceAccount of the operator"; render tests section 37.

### Added (AB#11165, security)
- **octo-mesh-communication-operator: value `operator.mcpServerAllowList`** (empty by default), rendered as
  `OPERATOR__MCPSERVERALLOWLIST` only when set: an operator with AB#11165 passes it to every `octo-mesh-adapter`
  workload as `--set mcpServerAllowList`, also when it is empty, so no ValueOverride or ValuesYaml of an adapter
  entity can name an MCP server that receives the adapter's service-account or delegated tokens. Anything but a
  string, and an `mcpServerAllowList` key anywhere else in the values, fail the render. Empty renders nothing, so no
  manifest changes. **Rollout precondition of the adapter with AB#11165:** each cluster sets the list (its MCP
  service, e.g. `https://mcp.<domain>`), or the System.Ai.Knowledge `McpToolCall@1` pipelines fail and
  `LlmQuery@1` / `AnthropicAiQuery@1` nodes with an MCP identity run without MCP tools. README table; render tests
  section 32d. No cluster values change here. **Release order:** the mesh adapter chart and image with AB#11165
  first, then this chart and the operator: the operator refuses every mesh adapter release that does not render
  `OCTO_ADAPTER__MCPSERVERALLOWLIST` with the cluster's value, so a workload pinned to an older adapter chart is
  refused on its next deploy until it moves to the new chart. An unpinned mesh adapter whose installed chart does
  not render the list is moved to the newest chart by the operator's first reconciliation (an exception to
  AB#4955, which keeps the installed chart version on a reconciliation).

### Added (AB#11227)
- **octo-mesh: values `dataPermissions.defaultReadMode` and `communicationReadAuthorization.mode`** (both `AuditOnly` by
  default), the two read modes of the read gate (AB#10501). `dataPermissions.defaultReadMode` (per-service override
  `services.<engine host>.defaultReadMode`) is rendered as `OCTO_DATAPERMISSIONS__DEFAULTREADERS__MODE` on the engine
  hosts assetRepository, bot, communication and aiServices, like `defaultWriteMode`;
  `communicationReadAuthorization.mode` as `OCTO_COMMUNICATIONREADAUTHORIZATION__MODE` on communication. Values `Off`,
  `AuditOnly` or `Enforce` as a string; unset or `""` renders `AuditOnly`; any other value, a YAML boolean, an override
  on a service without the engine and a misplaced `defaultread`/`readauth` key fail the render. **Breaking with
  `Enforce`:** a caller (user or client) without a role of the type's reader set reads no entity of a type no enforced
  data policy governs (0 rows, subscriptions and stream-data reads refused), and a caller of the controller's read
  endpoints without a reader role (`CommunicationManagement`, `TenantManagement`, `Development`, `WorkloadDeployment`,
  `TenantReader`) gets 403. Switch a cluster only after a clean AuditOnly log (AB#11226). The rendered environment
  changes on every engine host (explicit `AuditOnly`), so an upgrade restarts those pods once without a change in
  behaviour.

### Added (AB#11141)
- **octo-mesh-communication-operator: values `operator.runtimeReadGuardMode`, `operator.runtimeReadGuardDefaultTake` and
  `operator.runtimeReadGuardMaxResultTake`** (all empty by default), rendered as `OPERATOR__RUNTIMEREADGUARDMODE`,
  `OPERATOR__RUNTIMEREADGUARDDEFAULTTAKE` and `OPERATOR__RUNTIMEREADGUARDMAXRESULTTAKE` only when set: an operator with
  AB#11141 projects them into every workload as `runtimeReadGuard.mode` / `defaultTake` / `maxResultTake` (lowest layer)
  and passes the mode as the lower bound `runtimeReadGuard.minimumMode` to the `octo-mesh-adapter` and `octo-eda-adapter`
  charts (a per-adapter override may raise the mode, never lower it). The mode must be `Off`, `Warn` or `Enforce` as a
  string, each cap a whole number from 1 to 2147483647; anything else, also a YAML boolean, and a `readguard` key
  anywhere else in the values fail the render. Empty renders nothing, so no manifest changes. **Breaking with `Enforce`:
  the operator refuses the deploy of every adapter of those charts whose rendered release does not run `Enforce` (chart
  versions that do not read `runtimeReadGuard.minimumMode` yet) - such an adapter keeps its running revision; release
  those charts first.** README table; render tests section 32c. No cluster values change: AB#10749 sets them.

### Added (AB#10818)
- **octo-mesh: value `services.identity.clientProvisioning.allowedRoleNames`** (list, default `[]`), rendered as
  `OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDROLENAMES__<index>` on the identity service only
  (`Identity:ClientProvisioning:AllowedRoleNames`, System.Identity 3.11.0): the role names a holder of the identity role
  `ClientProvisioning` may give with `Client.AddRole` to a client it provisioned itself; the only production content is
  `AgentSessionReporter` (agent host enrolment). Empty renders nothing, so the manifests of a cluster that does not set it
  are unchanged (the provisioner then assigns no role: fail-closed, enrolment fails at add-role). An entry that is not a
  role name (letters, digits, dot, dash, underscore, 3 to 64 characters), a well-known platform role (`TenantManagement`,
  `UserManagement`, `SecretManagement`, `AdminPanelManagement`, `AiBudgetAdmin`, `ClientProvisioning`) and a non-list
  value fail the render. README section; render tests section 33. No cluster values change here.

### Added (AB#10868)
- **octo-mesh: value `services.bot.fixupScripts.enabled`** (YAML boolean, default `false`), rendered as
  `OCTO_BOT__FIXUPSCRIPTS__ENABLED` on the bot only, always (`"false"` unless the value is `true`): the switch of the bot's
  fixup script run (`Bot:FixupScripts:Enabled`). A fixup script runs with the bot's MongoDB admin account; while the switch
  is off the bot refuses `run-fixup-scripts` and a queued fixup job runs no script. Every bot Deployment gets the new
  variable with `"false"`, which matches the bot's own default. A non-boolean value (also a quoted `"true"`), an unknown
  key under `fixupScripts`, a non-map `fixupScripts`, a look-alike key under `services.bot`, the value on another service
  or at the root fail the render, also with `deploy: false`. README section; render tests section 36. No cluster values
  change here.

### Added (AB#10746)
- **octo-mesh: values `services.assetRepository.runtimeQueryGuard.mode` and `.maxPageSize`**, rendered as
  `OCTO_RUNTIMEQUERYGUARD__MODE` and `OCTO_RUNTIMEQUERYGUARD__MAXPAGESIZE` on the asset repository only (section
  `RuntimeQueryGuard`, AB#8793): the mode of the unbounded runtime-entity query guard (`Off`, `Warn` or `Enforce`) and its
  page limit. Defaults `Warn` / `1000` = the service's code defaults, so no cluster changes behaviour; until now the chart
  rendered neither variable and no cluster could be switched to `Enforce`. A mode other than exactly `Off`, `Warn` or
  `Enforce` (also an unquoted `Off`, a number, `enforce`), a page size that is not a whole number from 1 to 2147483647, a
  non-map `runtimeQueryGuard`, an unknown key under it, a look-alike key under `services.assetRepository` and the value
  on another service fail the render, also with `deploy: false`. README section with the switch and rollback per cluster
  (AB#8903); render tests section 35. No cluster values change here.

### Changed (AB#6550)
- **octo-mesh: the blueprint catalog variables (`OCTO_PrivateOctoGitHubBlueprints__*`) are now rendered for the
  communication controller too**, from the same values `services.assetRepository.blueprintCatalog` (shared template
  `octo-mesh.blueprint-catalog-env`). The controller reads the seed of every installed blueprint that carries a pipeline
  role grant (AB#6550); with the engine defaults instead of the asset repository's catalogs, a blueprint installed from
  another catalog left every grant of the tenant inert. The asset repository renders byte-identical; no new value, no
  secret, no cluster values change (test-2, test-2 dev and staging-1 set the key under `assetRepository` and reach the
  controller with it). Render tests section 34.

### Added (AB#10089)
- **octo-mesh: value `services.identity.clientProvisioning.allowedClientIdPrefixes`** (list, default `[]`), rendered as
  `OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDCLIENTIDPREFIXES__<index>` on the identity service only
  (`Identity:ClientProvisioning:AllowedClientIdPrefixes`, AB#10427): the client id prefixes under which a holder of the
  identity role `ClientProvisioning` may create clients; the agent host channel (AB#10089) needs `agent-host-`. Empty
  renders nothing (the role admits nothing), so the manifests of a cluster that does not set it are unchanged. A prefix
  under 3 characters, one covering a reserved family (`xt_`, `octo-`), a non-list value and any other key under
  `clientProvisioning` fail the render. README section; render tests section 33. No cluster values change here.

### Added (AB#10577)
- **octo-mesh: values `dataPermissions.typeRolesMode` and `communicationWriteAuthorization.mode`.**
  `dataPermissions.typeRolesMode` (`Off`, `AuditOnly` or `Enforce`) renders
  `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__TYPEROLESMODE` on assetRepository, bot, communication and aiServices - the mode
  of the engine's per-type writer sets (the deploy-deciding System.Communication types need CommunicationManagement or
  TenantManagement, message 179); per-service override `services.<service>.typeRolesMode`.
  `communicationWriteAuthorization.mode` (`LogOnly` or `Enforce`) renders `OCTO_COMMUNICATIONWRITEAUTHORIZATION__MODE`
  on assetRepository and communication. Both are unset by default and then render nothing: the services keep exactly
  today's behaviour (`AuditOnly` / `LogOnly`) and no deployment changes. An invalid value, a YAML boolean, a number, an
  override on a service without the engine, another key under `communicationWriteAuthorization` and a misplaced or
  misspelled key (gate key scan: `typerolesmod`, `writeauthori`) fail the render. `dataPermissions` now accepts the
  keys `defaultWriteMode` and `typeRolesMode`. README section with the arming checks and the rollback; render tests
  section 32. No cluster values change: arming is AB#9354.
- **octo-mesh-communication-operator: value `operator.typeRolesMode`** (`Off`, `AuditOnly` or `Enforce`, empty by
  default) rendered as `OPERATOR__TYPEROLESMODE`; an operator with AB#10577 projects it into every workload as
  `dataPermissions.typeRolesMode` and passes it as the mesh adapter's lower bound `dataPermissions.minimumTypeRolesMode`
  (a per-adapter override may raise the mode, never lower it). Empty renders nothing. Invalid values, YAML booleans and a
  `typerolesmod` key anywhere else in the values fail the render. Breaking once set: workloads of octo-mesh-adapter
  charts before AB#10577 are refused (they keep their running revision); upgrade those charts first. Render tests
  section 32b.

### Added (AB#10093)
- **octo-mesh: value `dataPermissions.defaultWriteMode`** (`Off`, `AuditOnly` or `Enforce`, chart default `AuditOnly`,
  the engine default), rendered as `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__MODE` on every service that hosts the runtime
  engine: assetRepository, bot, communication and aiServices. It sets the mode of the engine's default writer rule
  (octo-construction-kit-engine AB#10093): a caller without a role of the type's writer set may not write an entity of a
  type no enforced data policy governs, and REST `Models/ImportRt` needs DataModelManagement or TenantManagement.
  `AuditOnly` logs every write `Enforce` would refuse and refuses nothing; `Off` is the emergency exit. Per-service
  override `services.<service>.defaultWriteMode` (unset or `""` takes the global value) to roll one service back alone.
  An invalid value, a YAML boolean or number, an override on identity or platformServices (they write only through
  system sessions, which the rule never judges) or studio (no engine) and a misplaced or misspelled key anywhere in the values tree fail the render. The default pod specs of the
  four services gain the variable (rendered `AuditOnly`, no behaviour change); services built before AB#10093 ignore
  it. Set `Enforce` per cluster only after a clean AuditOnly log. Another key under `dataPermissions` and a
  `dataPermissions` that is not a map fail the render too. Render tests in `src/octo-mesh/tests/render-tests.sh` (31).
- **octo-mesh-communication-operator: value `operator.defaultWriteMode`** (default empty), rendered as
  `OPERATOR__DEFAULTWRITEMODE` only when set: the operator (AB#10093) projects it into every workload as
  `dataPermissions.defaultWriteMode`, which the mesh adapter renders as `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__MODE`, and
  passes it as every mesh adapter's lower bound: a per-adapter ValueOverride may raise the mode, never lower it below
  the cluster's (empty = lower bound `AuditOnly`), so this value is the only roll-back lever for the adapters. Set it to the same mode as `dataPermissions.defaultWriteMode`, or the adapters stay on
  AuditOnly. An invalid value, a YAML boolean and a `defaultwrit…` key anywhere in the operator values tree other than
  `operator.defaultWriteMode` (e.g. `dataPermissions.defaultWriteMode` copied from octo-mesh) fail the render;
  setting or changing it redeploys every workload once. Render tests (31b). **Breaking with Enforce: the operator refuses the deploy of every workload of the octo-mesh-adapter chart that does not render the mode (octo-mesh-adapter charts before AB#10093, which ignore `dataPermissions.minimumWriteMode`) - such a workload keeps its running revision; upgrade those charts first.**

### Security (AB#10420)
- **octo-mesh-communication-operator: `operator.assetRepositoryServiceUri`** - AB#10420 (security, follow-up of AB#10404): plain http to the asset repository URI is accepted only for `<service>.<namespace>(.<label>)*.svc.cluster.local`. A bare service name (`http://asset-repo/`) and a short `*.svc` name (`http://asset-repo.octo.svc/`) are refused now: they go through the DNS search domains of the node (`ndots:5`) and can resolve to an off-cluster host, which would receive the service-account token in clear text. No cluster uses them (every value is `*.svc.cluster.local` or https). Same rule in the operator, the mesh adapter, the adapter chart and the operator chart (octo-helm-core). Residual risk the URL cannot close: every name with fewer than `ndots` (5) dots, `<service>.<namespace>.svc.cluster.local` included, is first tried with the search domains of the pod and the node, also for an existing Service, so a search domain with a wildcard record can answer before the cluster DNS; an ExternalName Service under that name points at an external host. Prefer https; a cluster domain other than `cluster.local` needs https. The render fails for such a value (`src/octo-mesh/tests/render-tests.sh`, 9c).

### Added (AB#10423)
- **octo-mesh-communication-operator: value `operator.workloadCommandConcurrency`** (default `4`), rendered as
  `OPERATOR__WORKLOADCOMMANDCONCURRENCY`: how many workload commands (helm deploy, undeploy, scale) of different releases
  the operator runs at the same time; commands of one release always run one after the other. `1` runs every command one
  after the other (the behaviour before AB#10423) and is the per-cluster rollback lever; above 1 one slot is kept for new
  deployment sites. A whole number from 1 to 64; anything else fails the render. `null` renders nothing and keeps the
  operator's own default. The default pod spec gains the variable (rendered `4`); changing it restarts the operator pod. Needs an operator with AB#10423
  (meshmakers/octo-communication-operator#54); older operators ignore the variable. Render tests in
  `src/octo-mesh/tests/render-tests.sh` (9a2).

### Added (AB#10274 piece C)
- **octo-mesh-communication-operator: value `services.communication.workloadAllowList`**, the same value path as the
  octo-mesh chart, rendered as `OCTO_WORKLOADALLOWLIST__*` on the operator (`MODE`, `HELMREPOSITORIES__<i>`,
  `IMAGEREGISTRIES__<i>`, `CLUSTERSCOPEDCHARTS__<i>__REPOSITORYURL` / `__CHARTNAME`). One values file per cluster
  (for example `clusters/<cluster>/values-workload-allow-list.yaml`, passed to both CD runs as an extra values file)
  drives the controller's check of the values and the operator's check of the rendered manifest. New key
  `clusterScopedCharts` ([{repositoryUrl, chartName}]): the charts whose manifest may contain cluster-scoped objects.
  `clusterSecretCharts` is checked but not rendered on the operator. The render fails like the octo-mesh chart's (unknown
  key, wrong shape, duplicate, invalid mode, Enforce without a Helm repository, an allow-list-like key anywhere else in
  the values tree), and also on Enforce without an image registry and on any other key under `services` or
  `services.communication`. Both charts accept only https Helm repositories and, in mode Enforce, refuse a public registry where anyone
  publishes (docker.io, ghcr.io, quay.io, gcr.io and *.gcr.io, *.pkg.dev, public.ecr.aws, registry.gitlab.com, codeberg.org, gitea.com; with or without a port; ttl.sh even with a path; a deny list, not exhaustive) without a namespace path; in Audit such an entry renders and NOTES.txt
  warns, so an Audit list being narrowed (test-2: `docker.io`) never breaks a deploy. Needs an
  operator with AB#10274 piece C; an older operator ignores the variables. Unset renders `Audit` and changes nothing.
- **octo-mesh: `services.communication.workloadAllowList.clusterScopedCharts`** is accepted and checked like
  `clusterSecretCharts`, but not rendered for the controller (it is the operator's list), so the shared file renders in
  both charts.

### Added (AB#9563)
- **communication operator chart: value `operator.assetRepositoryServiceUri`**, rendered as
  `OPERATOR__ASSETREPOSITORYSERVICEURI` only when set. The operator projects it into every workload's values as
  `assetRepositoryServiceUri`; the mesh adapter chart renders it as `OCTO_ADAPTER__ASSETREPOSITORYSERVICESURI` and its
  `DeployPipeline@1` node then deploys through the CK method `System.Communication/Pipeline.Deploy-1` instead of the
  REST call (per adapter; a per-adapter ValueOverride still wins). A value that is not an absolute http(s) URL without
  user info, query or fragment fails the render; plain `http` is accepted only for a cluster-internal host (`*.svc`,
  `*.svc.cluster.local` or a bare service name without dots that starts with a letter), a public host needs `https` because the adapter sends its
  service-account token to this URL; the host is a host name or IPv4 of letters, digits, `.` and `-`
  with an optional numeric port (no IPv6 literal, backslash, `%` or control character); the render error never prints
  the value. Needs a communication operator with AB#9563; older operators ignore
  the variable. Set it per cluster from the cluster's asset repository URL (octo-mesh-deployment values next to
  `communicationControllerUri`, e.g. `http://octo-mesh-asset-rep-services.octo.svc.cluster.local/`; an edge cluster uses
  the central public https URL). Setting or changing the value changes the desired state of every workload on the
  cluster, so the next reconciliation redeploys each of them once; a running adapter gets the value with that redeploy. Not set on any cluster here; the cluster values follow with the release trains. Rides
  with the next chart version (no version bump in this change).

### Added (AB#10274)
- **octo-mesh: value `services.communication.workloadAllowList`** (`mode`, `helmRepositories`, `imageRegistries`,
  `clusterSecretCharts`), rendered on the communication controller as `OCTO_WORKLOADALLOWLIST__*`: the allow-list of
  Helm repositories, image registries and cluster-secret charts tenant workloads may deploy (security pieces B and D).
  `mode: Audit` (default) changes no deploy and logs every deploy `Enforce` would refuse; `Enforce` refuses it. The
  render fails on an unknown key, a wrong shape, a duplicate, a repository that is not an absolute URL (or carries user
  info, a query or a fragment), a registry without a registry host, `Enforce` without a Helm repository, a
  `false`, `0` or other non-text mode, and a `workloadAllowList`-like key anywhere else in the values (also a plural
  `workloadsAllowList` or a bare `allowList` section). Needs a controller with AB#10274 pieces B and D; an older
  controller ignores the variables. Clusters that do not set it render `Audit` and change nothing.

### Fixed (AB#10273)
- **octo-mesh-demo-app dev charts pin the matching libraries image.** The chart's `appVersion` is the image tag it pulls
  (`image.tag` stays empty). A main build packaged it with this repository's own build number, which names an unrelated
  octo-frontend-libraries image (or none). A main build now pins the newest succeeded main build of
  `octo-frontend-libraries-CI` (its build number is the image tag), resolved by `devops-build/resolve-demo-app-image-tag.sh`
  (tests in `devops-build/tests/`, run by the CI). Release builds keep their own number (the release train tags both
  repositories with the same version); other branches too. No image key in any values: the tag stays the chart's.

### Added (AB#10273)
- **octo-mesh-demo-app: value `defaultTenant`** (default empty), rendered as `DEFAULT_TENANT`; empty falls back to the
  `tenantId` the communication operator injects for the workload. The app then opens that tenant's Runtime Browser and
  shows only it in the menu (octo-frontend-libraries AB#10273). With neither value it renders an empty `DEFAULT_TENANT`
  and the app stays the demo app. A value that is not a tenant id (`^[a-z0-9][a-z0-9_-]*$` after trim and lower case)
  fails the render, because the value is written into the app's `config.json`.
- **Upgrade note (octo-mesh-demo-app):** the communication operator injects `tenantId` for every workload, so an
  operator-deployed demo app switches to data-app mode (signs in to its own tenant, which needs that tenant's OIDC
  client for the app) when its Application moves to this chart version. Set `useWorkloadTenant: false` in the
  Application's values (or a ValueOverride `useWorkloadTenant` = `false`) to keep demo mode; any value other than
  true or false fails the render.
- **octo-mesh: `services.platformServices.publicUri` as the workload placeholder `{{service.platformServices}}`**
  (`OCTO_COMMUNICATIONCONTROLLER__SERVICEURLS__PLATFORMSERVICES` on the communication controller, only when the URI is
  set). The data app System.Ai.Starter 1.3.0 seeds reads its `_configuration` endpoint through it, so the seed stays
  cluster-portable. Needs a controller with the `ServiceUrls` map (existing); clusters without the value fail such a
  deploy with an unknown placeholder.

### Added (AB#9576)
- **octo-mesh: value `services.studio.assistantMode`** (`"off"` default | `agent`), rendered as `ASSISTANT_MODE=agent` on
  the Refinery Studio only for `agent`; the Studio entrypoint writes it into the runtime config key `assistantMode` and
  the assistant panel and starter onboarding talk to the AI service's agent conversations. `off` renders nothing, so
  clusters that do not set it are unchanged. Any other value (also `fake`, the local in-memory agent) fails the render.
  Rendered only with `services.studio.deploy: true`. Needs a Studio with AB#9576. The test-2 value follows in
  `octo-mesh-deployment`.

### Added (AB#10170)
- **octo-mesh: value `services.studio.adoBaseUrl`** (default empty), rendered as `ADO_BASE_URL` on the Refinery Studio
  only, which its entrypoint writes into the runtime config key `adoBaseUrl`: the Decisions page links `AB#<id>` request
  references to `<adoBaseUrl>/_workitems/edit/<id>` (AB#10169). Empty or blank renders nothing (references stay plain
  text); the value is trimmed; anything but `https://<host>[:port][/path]` (DNS-label host, port 1-65535, RFC 3986 path characters
  without `$ ( )`; no user info, query, fragment, quote, backslash, blank or `$(VAR)` reference) fails the render, so the value can never break or extend the Studio's
  `config.json`. Rendered only with `services.studio.deploy: true`. Needs a Studio with AB#10169; older Studios ignore the
  variable. The test-2 value follows in `octo-mesh-deployment`.

### Added (AB#10133)
- **octo-mesh: value `services.communication.operatorHubIdentity`** (`mode` LogOnly | Enforce, `centralClientIds`,
  `edgeOperators[].clientId` with `sites[].tenantId` / `deploymentSiteRtId`), rendered as
  `OCTO_OPERATORHUBIDENTITY__MODE`, `__CENTRALCLIENTIDS__<i>` and `__EDGEOPERATORS__<i>__...` on the communication controller
  only. Only the operators' own identities (client-credentials token of the system tenant, client id listed) may use
  `/operatorHub`; an edge operator may register only its listed (tenant, site) pairs. Default `LogOnly`, no list. A mode other than
  LogOnly or Enforce, an unknown key, a wrong shape, an empty or duplicate client id, a client listed as central and edge, and
  `Enforce` without a central client id fail the render, also with `services.communication.deploy: false`. Needs a controller with
  AB#10133; older controllers ignore the variables. The cluster values follow in `octo-mesh-deployment`.

### Added (AB#8452)
- **communication operator chart 0.14.0: value `operator.llmGatewayUrl`**, rendered as `OPERATOR__LLMGATEWAYURL` only when
  set. The operator projects it into every workload's values as `llmGatewayUrl`, the cluster default of the central-key
  LLM gateway the mesh adapter renders as `OCTO_ADAPTER__LLMGATEWAYURL`; a per-adapter ValueOverride still wins. A value
  that is not an absolute http(s) URL without user info, query or fragment fails the render. Needs a communication operator with AB#8452; older operators
  ignore the variable. Not set on any cluster here; the cluster values follow in `octo-mesh-deployment`.

### Documentation (AB#9058)
- **octo-mesh: REST deprecation wave `StreamDataWave4` documented** in `values.yaml` and the README: the asset repository's
  16 stream-data archive endpoints served by the Archive methods take their `Deprecation` date from
  `restDeprecation.waves.StreamDataWave4.since` (set at rollout) and send no `Sunset` header while
  `restDeprecation.waves.StreamDataWave4.sunset` stays empty (to be announced). No template change, no default value: the
  existing generic `restDeprecation.waves.<wave>` rendering covers the wave.

### Added (AB#8897)
- **octo-mesh: value `services.assetRepository.runtimeQuery.maxTimeMs`** (default `120000`, `0` = off), rendered as
  `OCTO_RuntimeQuery__MaxTimeMs` on the asset repository only: the server-side time limit of runtime-entity queries
  (MongoDB `maxTimeMS`, error `ASSET1008` / `504`). A negative value, a fraction, text or a value above `2147483647`
  fails the render, also with `services.assetRepository.deploy: false`; `null` renders nothing (service default). Any other key under
  `runtimeQuery` (e.g. `maxTimeMS`) and a `runtimeQuery` that is not a map (`false`, `0`, `""`, text) fail the render.
  Needs an asset repository with the time limit; older
  versions ignore the variable.

### Added (AB#9319)
- **octo-mesh: values `services.bot.indexUpgrade.schedule` (`Immediate` | `Window`), `.window.enabled`, `.window.cron`
  and `.window.maxDuration`.** Render `OCTO_INDEXUPGRADE__SCHEDULE`, `OCTO_INDEXUPGRADE__WINDOW__ENABLED`,
  `OCTO_INDEXUPGRADE__WINDOW__CRON` and `OCTO_INDEXUPGRADE__WINDOW__MAXDURATION` on the bot deployment, each only when
  set; unset (default) renders nothing and bot-services keeps its code default (Window, window off: no index is built),
  so no installation changes without a value. Invalid values, misspelled or unknown keys and `indexUpgrade` on another
  service fail the render, also with `services.bot.deploy: false`. Needed for the paging index upgrade of
  octo-bot-services AB#9118; production clusters are switched on only after the developer's go per cluster, the cluster
  values follow in `octo-mesh-deployment` (first test-2 with `schedule: Immediate`).
### Added (AB#9309)
- **octo-mesh: value `services.communication.hubAuthorization.adapterPoolMode` (`LogOnly` | `Enforce`).** Renders
  `OCTO_ADAPTERPOOLHUBAUTHORIZATION__MODE` on the communication controller only (`/adapterPoolHub` gate,
  `AdapterPoolHubAuthorization:Mode`); chart default `LogOnly`, identical to the code default, so no installation
  changes its behaviour without a value (the controller deployment gets the new variable and rolls once). Unset or
  empty renders `LogOnly`; any other value (also a YAML boolean) fails the render, also when the controller is not
  deployed. A non-map `hubAuthorization`, unknown keys under `services.communication.hubAuthorization` and any
  pool-hub-like key (`adapterpool`/`hubauthori`, ignoring casing and separators) anywhere else in the values tree fail
  the render. Needed for the per-cluster switch to
  `Enforce` (AB#9199); the cluster values follow in `octo-mesh-deployment`.

### Added (AB#9310)
- **octo-mesh: value `services.assetRepository.enforceMutationScope` (`true` | `false`).** Renders
  `OCTO_GRAPHQL__ENFORCEMUTATIONSCOPE` (`GraphQl:EnforceMutationScope`, AB#4973) on the asset repository only; chart
  default `false`, identical to the service default (log-first), so no installation changes its behaviour without a
  value (the asset repository deployment gets the new variable and rolls once). Unset, null or empty renders `false`;
  anything but a YAML boolean fails the render, also when the asset repository is not deployed; any
  mutation-scope-like key (`mutations?scop`, ignoring casing and separators) anywhere in the values tree other than
  `services.assetRepository.enforceMutationScope` fails the render (misspelled, nested, other service, root). Needed for the per-cluster switch
  (AB#9199); the cluster values follow in `octo-mesh-deployment`.

### Added (AB#9295)
- **octo-mesh: value `services.assetRepository.streamDataReadEnforcement` (`Off` | `Warn` | `Enforce`).** Renders
  `OCTO_STREAMDATAREADAUTHORIZATION__ROLEENFORCEMENT` on the asset repository only (stream-data read gate of
  octo-asset-repo-services AB#8559); chart default `Warn`, identical to the code default, so no installation changes
  its behaviour without a value (the asset repository deployment gets the new variable and rolls once). Unset or empty
  renders `Warn`; any other value fails the render, also when the asset repository is not deployed, and the key on any
  other service fails the render. Needed for the per-cluster switch to `Enforce` (AB#9199, switch plan AB#9296); the
  cluster values follow in `octo-mesh-deployment`.

### Added (AB#9027)
- **octo-mesh: value `tenantAuthorization.tenantGenerationEnforcement` (`LogOnly` | `Enforce` | `Disabled`) with the
  per-service override `services.<service>.tenantGenerationEnforcement`.** Renders
  `OCTO_TENANTAUTHORIZATION__TENANTGENERATIONENFORCEMENT` on identity, assetRepository, bot, communication and
  aiServices (the services that run the tenant generation check of octo-common-services AB#8999); chart default
  `LogOnly`, identical to the code default, so no installation changes without a value. Unset or empty renders
  `LogOnly` (override: the global value); any other value fails the render, also an override on a service without the
  check. Needed for switch S2 of the Enforce plan (AB#9000); the cluster values follow in `octo-mesh-deployment`.

### Added (AB#9017)
- **octo-mesh: identity values `services.identity.userTokenEnforcement` (`LogOnly` | `Enforce`) and
  `services.identity.serviceTokenEnforcement` (`LogOnly` | `Enforce` | `Disabled`).** Render
  `OCTO_TENANTAUTHORIZATION__USERTOKENENFORCEMENT` / `OCTO_TENANTAUTHORIZATION__SERVICETOKENENFORCEMENT` on the identity
  deployment; chart default `LogOnly` for both (the service's code default is `Enforce`). Invalid values fail the render.
  Needed before octo-identity-services #305, which turns on the tenant check of identity's own API (before #305 the
  values have no effect). Rollout plan, follow-up in `octo-mesh-deployment`: test-2 sets `Enforce`, staging-1/prod-1/prod-2
  keep `LogOnly` for the first release (AB#9000). An empty value renders `LogOnly`; a boolean or number fails the render
  (also for the existing assetRepository/communication `userTokenEnforcement`).
  `Disabled` (service tokens only) skips the check without logging and is an emergency exit only.

### Added (AB#8797)
- **octo-mesh: value `clusterDependencies.tenantDatabasePrefix`** (MongoDB tenant-database prefix, Epic AB#4944).
  Renders `OCTO_SYSTEM__TENANTDATABASEPREFIX` on every core service only when set; empty (default) renders nothing and
  every tenant database keeps its name. A second instance on the same MongoDB sets e.g. `dev_`: new tenants without an
  explicit database name get `dev_<tenantId>`, explicit names without the prefix are refused. Needs services with
  octo-construction-kit-engine-mongodb AB#8797.
- **octo-mesh-communication-operator: value `operator.clusterDependencies.tenantDatabasePrefix`.** Renders
  `OPERATOR__CLUSTERDEPENDENCIES__TENANTDATABASEPREFIX` only when set; the operator projects it into every workload as
  `clusterDependencies.tenantDatabasePrefix` (octo-communication-operator AB#8797). Mirror the core chart's value.

### Added (AB#8603)
- **octo-mesh: identity value `services.identity.methods.enablePasswordMethods` (`true` | `false`).** Renders
  `OCTO_Methods__Identity__EnablePasswordMethods` on the identity deployment only when set; unset keeps the service
  default (`false`). A non-boolean value fails the render. `true` offers the password/secret CK methods
  (`User.ChangePassword`, `User.SetPassword`, `User.ResetPassword`, `User.CreateUser`, `Client.AddSecret`,
  `Client.RemoveSecret`) on the bus for the GraphQL gateway. Switch per cluster with the cluster owner's go in
  `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml` (test-2 first).

### Added (AB#8415)
- **octo-mesh: REST deprecation wave dates `restDeprecation.waves.<wave>.since|sunset` (`yyyy-MM-dd`).** Renders
  `OCTO_RestDeprecation__Waves__<wave>__Since|Sunset` on every service only when set; the services send the
  `Deprecation` / `Sunset` headers of the REST endpoints marked with that wave (octo-common-services
  `docs/rest-deprecation.md`). Default `{}`: no variable, no date. An invalid wave name or date fails the render.
  First wave: `IdentityUsers1` (identity role and merge endpoints): since `2026-11-08` (first prod delivery of r3.5.68),
  sunset date to be announced (Gerald 2026-11-11: no fixed compatibility window, Gerald decides the date once the
  migration functions are implemented; until then `sunset` stays empty and no `Sunset` header is sent), set for all
  clusters in `octo-mesh-deployment/base/values-octo-mesh.yaml`.

### Added (AB#8305)
- **octo-mesh: identity value `services.identity.shadowUserCleanup` (`Off` | `DryRun` | `Apply`).** Renders
  `OCTO_IDENTITYAPIAUTHORIZATION__SHADOWUSERCLEANUP` on the identity deployment only when set; unset keeps the
  service default (`Off`). Invalid values fail the render. It removes rights-less `xt_` shadow users left over by
  refused token exchanges (see octo-identity-services); switch per cluster, `DryRun` first, in
  `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml`, and back to unset after `Apply`.

### Added (AB#8339)
- **octo-mesh: identity value `services.identity.crossTenantAncestry` (`Warn` | `Enforce`).** Renders
  `OCTO_IDENTITYAPIAUTHORIZATION__CROSSTENANTANCESTRY` on the identity deployment only when set; unset keeps the
  service default (`Warn`). Invalid values fail the render. `Enforce` lets only tenant-registry ancestors act as
  cross-tenant ancestors (see octo-identity-services); switch per cluster in
  `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml`.

### Added (AB#8280)
- **octo-mesh: CK method idempotency fingerprint key for the asset repository.** New values
  `services.assetRepository.methods.idempotency.fingerprint.currentId` (public key id) and
  `secrets.methodsFingerprintCurrentSecret` (base64 of at least 32 random bytes). The secret goes into the
  `<fullname>-backend` Secret and reaches only the asset repository as
  `OCTO_METHODS__IDEMPOTENCY__FINGERPRINT__CURRENT__ID` / `__SECRET` (`secretKeyRef`). Both unset (default) renders
  exactly as before; one without the other, a malformed id or a short/unresolved secret fails the render. All replicas
  share the key. Clusters set the id in `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml`; the secret comes from
  Vault at deploy time.

### Added (AB#8165)
- **octo-mesh: identity value `services.identity.adminRoleMigration` (`Off` | `DryRun` | `Apply`).** Renders
  `OCTO_IDENTITYAPIAUTHORIZATION__ADMINROLEMIGRATION` on the identity deployment only when set; unset keeps the
  service default (`Off`). Invalid values fail the render. It moves existing tenant admins from directly assigned
  roles to `TenantOwners` membership (see octo-identity-services); switch per cluster, `DryRun` first, in
  `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml`.

### Added (AB#8093)
- **octo-mesh: identity values `services.identity.secretManagementRoleEnforcement` (`Warn` | `Enforce`, AB#5861)
  and `services.identity.dataProtection.encryptExistingKeys` (`true` | `false`, AB#5530).** They render
  `OCTO_IDENTITYAPIAUTHORIZATION__SECRETMANAGEMENTROLEENFORCEMENT` and
  `OCTO_IDENTITY__DATAPROTECTION__ENCRYPTEXISTINGKEYS` on the identity deployment only when set; unset keeps the
  service defaults (`Warn`, `false`). Invalid values fail the render. Clusters switch them in
  `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml`.

### Security (AB#7265)
- **octo-mesh: the ingress no longer reflects the request `Origin` and no longer sets
  `Access-Control-Allow-Credentials: true`.** The former default `configuration-snippet` (commit df97f23, "Emit CORS headers on ingress error responses") set `Access-Control-Allow-Origin: $http_origin` + `Access-Control-Allow-Credentials: true` on every
  response of every host of the chart (connect, assets, bots, communication). Because tenant workloads run
  same-site (`<app>-<tenant>.<cluster-domain>`), any such page could read cookie-authenticated responses of
  logged-in users of other tenants. CORS for proxied responses is now solely the application's policy
  (known client origins, no credentials).
- New optional `ingress.cors.allowedOrigins` (default `[]`): exact SPA origins for which nginx adds
  `Access-Control-Allow-Origin: <origin>` (never credentials) and `Vary: Origin`, so the SPA still sees the real
  502/503 during a rollout. Entries are validated (no wildcards, paths or quotes). List only origins you control,
  e.g. `https://studio.<cluster-domain>`.
- Rollout: clusters get the fix with the next octo-mesh chart release; per-cluster values may set
  `ingress.cors.allowedOrigins` to keep readable 502/503 for Studio.
