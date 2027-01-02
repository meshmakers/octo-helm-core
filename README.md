# OctoMesh Helm Charts

This repository contains the helm charts for OctoMesh. The charts are hosted on GitHub pages and can be accessed using the following URL:

```bash
https://meshmakers.github.io/charts
```
# About OctoMesh

OctoMesh is at the forefront of data infrastructure innovation, enabling organizations to build decentralized data architectures that are both scalable and resilient. With OctoMesh, you can connect disparate data sources with unprecedented ease, ensuring that your data is accessible, secure, and compliant across the board.

# Getting started

There are several helm charts available in this repository:
1) octo-mesh: The core services of OctoMesh. This is typically installed centrally and supports multiple tenants.
2) octo-mesh-crds: This chart contains all custom resource definitions (CRDs) required by OctoMesh Communication Operator
3) octo-mesh-communication-operator: This chart contains the OctoMesh Communication Operator, which is responsible for managing adapters on edge clusters.
4) octo-mesh-demo-app: This chart contains the OctoMesh demo app.
5) octo-mesh-app: A generic chart for Applications and edge adapters the communication operator deploys: a config
   file rendered from a mesh entity (ConfigMap), secrets only from the release's operator Secret (env and files),
   optional PVC and optional hostNetwork (both with Recreate strategy), a validator hook Job that refuses a bad config before
   the running pod is touched, and a restart on config
   or secret change. Values and their contract: `src/octo-mesh-app/values.yaml`.

Adapter charts now live in their respective adapter repositories and are published from there:
- `octo-mesh-adapter` — published by [`octo-mesh-adapter`](https://github.com/meshmakers/octo-mesh-adapter)
- `octo-eda-adapter` — published by [`octo-adapter-eda`](https://github.com/meshmakers/octo-adapter-eda)

To use the charts, add the repository to your helm configuration:

```bash
helm repo add meshmakers https://meshmakers.github.io/charts
helm repo update
```

## Setup octo-mesh core services

OctoMesh needs a running MongoDB and RabbitMQ instance, for stream data CrateDB is required. An ingress controller routes the public hosts: Traefik v3.6.2 or later, or ingress-nginx (still the chart default, retired upstream). Cert Manager or valid public certificates are required for HTTPS.

Summarized, the following prerequisites are required to install OctoMesh:
1) Ingress controller: Traefik (see [Ingress controller](#ingress-controller)) or ingress-nginx
2) Cert Manager
3) MongoDB
4) RabbitMQ
5) CrateDB

For support to set up the prerequisites, please contact us at [support@meshmakers.io](mailto:support@meshmakers.io)

If you have the prerequisites ready, you can install the core services using the following steps:

### Ingress controller

The chart writes its one Ingress for ingress-nginx or for Traefik (AB#10485). `ingress.controller` (`nginx` or
`traefik`) picks it; empty (default) derives it from `ingress.className`: a class name that contains `traefik` means
Traefik. The default stays `className: nginx`, which renders exactly what earlier chart versions rendered.

With Traefik the chart renders no configuration snippet. The rules of the nginx snippet become Traefik objects of the
release (needs Traefik v3.6.2 or later with the `kubernetesCRD` and `kubernetesIngress` providers):

| Rule | ingress-nginx | Traefik |
|------|---------------|---------|
| `/metrics` answers 404 on every host (AB#5868) | snippet `return 404` | IngressRoute `<release>-metrics-guard`: path regex `(?i)^/+metrics(/.*)?$`, priority 100000, Middleware `ipAllowList` with `rejectStatusCode: 404` that admits no client |
| CORS allowlist `ingress.cors.allowedOrigins`, also on 502/503 (AB#7265) | snippet `more_set_headers` | IngressRoute `<release>-cors`: one route per host and origin matching the exact `Origin` header (priority 50000), Middleware `<release>-cors-<n>` with `customResponseHeaders` |
| Body size `ingress.proxyBodySize` (AB#6174) | `proxy-body-size` | Middleware `<release>-body-size` (`buffering.maxRequestBodyBytes`, `memRequestBodyBytes` from `ingress.traefik.memRequestBodySize`, `disableResponseBuffer: true`) on the Ingress and the CORS routes |

Notes for the switch:

- ingress-nginx annotations in `ingress.annotations` are left out of the Traefik Ingress. Only
  `nginx.ingress.kubernetes.io/proxy-body-size` is read: it sets the body size limit, as it overrides
  `ingress.proxyBodySize` with nginx. Timeouts, buffer sizes and request buffering are Traefik entry point or
  ServersTransport settings of the cluster, or `traefik.ingress.kubernetes.io/*` annotations here.
- The buffering middleware reads a body up to the limit before it forwards it (nginx does too unless
  `proxy-request-buffering: off`). `ingress.proxyBodySize: ""` or `"0"` removes the limit and streams the body; the
  services keep their own limits.
- It buffers the request only (AB#10485): `disableResponseBuffer: true`, so downloads, SSE and SignalR responses are
  streamed as with ingress-nginx instead of being held back until their end. A request body is kept in memory up to
  `ingress.traefik.memRequestBodySize` (nginx size syntax, default `1m`; empty or removed also means `1m`; `0`, more
  than `64m`, a fraction or an unreadable size fails the render; above the body limit it renders as the limit) and spooled to a temporary file of the Traefik pod beyond that, so
  a 110m upload does not take 110 MiB of Traefik memory. ingress-nginx ignores the value.
- Middlewares named in `traefik.ingress.kubernetes.io/router.middlewares` stay on the Ingress, after the body size
  middleware, and are added to the CORS routes, so an allowlisted `Origin` does not skip them.
  `router.entrypoints` and `router.tls.certresolver` are carried over to the IngressRoutes as well.
- Traefik's own CORS fields (`accessControlAllowOriginList`) are not used: with them Traefik answers every preflight
  request itself, for any origin, instead of the application.
- The IngressRoutes use the release's TLS secret, or with `ingress.tlsExtra` the certificates Traefik already holds.
- Checks: `src/octo-mesh/tests/render-tests.sh` (section 10d) renders both variants; `src/octo-mesh/tests/traefik-e2e.sh`
  runs the Traefik objects against a real Traefik in a throwaway kind cluster.

#### HTTP activator under Traefik (`octo-ondemand`)

The HTTP activator (`services.communication.activatorEnabled`, AB#4923) holds the first request to a hibernated
workload while it wakes. With ingress-nginx the operator projects the `nginx.ingress.kubernetes.io/default-backend`
annotation through `operator.ingress.annotations`. Under Traefik it runs on its own Ingress class (AB#10485):

- Traefik serves the class `octo-ondemand` through its ingress-nginx provider (`providers.kubernetesIngressNGINX` with
  `ingressClass: octo-ondemand`, `controllerClass: meshmakers.io/octo-ondemand`, `ingressClassByName: true`,
  `watchIngressWithoutClass: false`, plus an IngressClass `octo-ondemand` with that controller; octo-tools
  `kubernetes/traefik-values.yaml`). That provider honours `default-backend` and the proxy timeouts.
- The operator chart sets `operator.ingress.onDemand.activatorService` to the communication controller Service in
  `operator.deploymentSiteNamespace` (with `operator.ingress.controller: traefik`; set under nginx it fails the
  render). The operator then pins every workload Ingress to `octo-ondemand` with exactly four annotations:
  `default-backend` = that Service, `proxy-read-timeout` / `proxy-send-timeout` (`600`) and `proxy-body-size`
  (`300m`). A workload value that adds any other `nginx.ingress.kubernetes.io/*`, `traefik.ingress.kubernetes.io/*`
  or `kubernetes.io/ingress.class` annotation refuses that workload's deploy.
- Because that provider also honours dangerous annotations (`auth-url`, `server-alias`, snippets, another
  `default-backend`), the operator chart renders, whenever the controller is Traefik, the ValidatingAdmissionPolicy
  `<fullname>-<release namespace>-ondemand-ingress` (cluster-wide, `failurePolicy: Fail`, binding `Deny`; Kubernetes
  1.30 or later): `octo-ondemand` only in `deploymentSiteNamespace` (while the activator is set), there exactly the
  four pinned values, no other such annotation, no `spec.defaultBackend`, no resource backend; nowhere the legacy
  class annotation naming `octo-ondemand`; an IngressClass named `octo-ondemand` exactly when its controller is
  `meshmakers.io/octo-ondemand`, and never the default class.
- Path backends: no path (`spec.rules[].http.paths[].backend.service.name`) of an `octo-ondemand` Ingress in
  `deploymentSiteNamespace` may route to `activatorService` (always, also with an empty list) or to a Service of
  `operator.ingress.onDemand.platformServices` (default `[]`; the communication controller's other Services, RFC 1035
  labels, a malformed entry fails the render). The policy cannot see which release renders a Service: that a path
  names only a Service of the workload's own release is the operator's check of the rendered manifest. With an empty
  list only the activator Service is refused server-side.
- `operator.ingress.onDemand.otherOperatorNamespaces` lets `octo-ondemand` Ingresses in the listed namespaces
  through **without any content check** of this policy (no pinned values, `auth-url`, snippets and other annotations
  are not refused there). List only namespaces that hold another communication operator whose own release renders
  this guard for its namespace; never a tenant or application namespace. Every Traefik operator release on the
  cluster must list the namespaces of all the others, otherwise their deploys are refused (fail closed).
- Every ingress-enabled workload moves to `octo-ondemand`, AlwaysOn ones too: the operator does not know a
  workload's lifecycle mode. An adapter pool with an Ingress in a separate platform namespace (operator setting
  `PlatformNamespace`, not rendered by this chart) is refused by the policy there (fail closed); keep pools in
  `deploymentSiteNamespace` under Traefik with the activator.
- Checks: `render-tests.sh` (operator section) renders values, env and the policy; `src/octo-mesh/tests/ondemand-guard-e2e.sh`
  runs the policy against a real API server in a throwaway kind cluster (abuse cases V1-V8 of AB#10485).

### Generate a new key pair for the Identity Server

Create Private/Public Key

```bash
openssl req -x509 -newkey rsa:2048 -sha256 -keyout IdentityServer4Auth.key -out IdentityServer4Auth.crt -subj "/CN=<identity URI>" -days 10950 -passout pass:"<password>"
```

Create PFX

```bash
openssl pkcs12 -export -out IdentityServer4Auth.pfx -inkey IdentityServer4Auth.key -in IdentityServer4Auth.crt -passin pass:"<password>" -passout pass:"<password>"
```

### Create a values-file to configure OctoMesh
See the [values.yaml](src/octo-mesh/values.yaml) file for configuration options.
Examples are available in the [example's](src/examples) directory.

### Install OctoMesh core services

Execute the following command to install OctoMesh

```bash
helm upgrade --install --namespace octo --create-namespace --values ./src/examples/aks-cert-manager-sample.yaml --set-file services.identity.signingKey.key=IdentityServer4Auth.pfx <releaseName> meshmakers/octo-mesh
```

Custom root certificates can be added to the secrets using the `--set-file secrets.rootCa=<rootCa.crt>` flag.

```bash
helm upgrade --install --namespace octo --create-namespace --values local-cluster-sample.yaml --set-file services.identity.signingKey.key=IdentityServer4Auth.pfx --set-file secrets.rootCa=rootca.crt octo-mesh meshmakers/octo-mesh
```

It is also possible to set the image tag for the services using the `--set services.<service>.image.tag=<tag>` flag.

```bash
helm upgrade --install --namespace octo --create-namespace --values rke2-local-values.yaml --set-file services.identity.signingKey.key=IdentityServer4Auth.pfx --set-file secrets.rootCa=root-ca-collection.crt --set services.identity.image.tag="0.0.2406.3001" octo-mesh meshmakers/octo-mesh
```

### SECRET attribute key ring (AB#5536)

Every engine-hosting service of the `octo-mesh` chart (identity, asset repository, bot, communication controller, platform services, AI services) receives the key ring for the `SECRET` attribute value type through the shared `octo-mesh.system-env` block:

| Environment variable | Configuration key | Source |
|---|---|---|
| `OCTO_SECRETENCRYPTION__KEYS__<kid>` (one per key, e.g. `..._KEYS__k1`) | `SecretEncryption:Keys:<kid>` | backend Secret, key `secretEncryptionKey-<kid>` |
| `OCTO_SECRETENCRYPTION__ACTIVEKEYID` | `SecretEncryption:ActiveKeyId` | plain value |
| `OCTO_SECRETENCRYPTION__LEGACYV1KEY` | `SecretEncryption:LegacyV1Key` | backend Secret, key `communicationInstanceSecretKey` |

No new value is required: by default the existing `secrets.communicationInstanceSecretKey` is key `k1` (active) and the legacy `enc:v1` key. For a key rotation set `secrets.secretEncryptionKeys` (replaces the derived ring — list `k1` too while it is still needed) and `secrets.secretEncryptionActiveKeyId`; the procedure is in `octo-mesh-deployment/docs/VAULT-SETUP.md`. The key id keeps its case in the variable name, so it matches the `enc:v2:<kid>:` header the engine writes.

Workloads deployed by the communication operator receive the same ring when their Adapter has `ReceivesClusterSecrets=true`; set `operator.clusterSecrets.instanceSecretKey` on the operator chart to the same value (optional override: `operator.clusterSecrets.secretEncryptionKeys` / `secretEncryptionActiveKeyId`).

**Missing-key guard (opt-in).** `secrets.secretEncryptionRequired: true` (octo-mesh) and `operator.clusterSecrets.secretEncryptionRequired: true` (operator) make `helm template`/`upgrade` fail when the key ring is empty or the instance secret is not a base64-encoded 32-byte key — including an unresolved Azure DevOps macro such as `$(VAULT_instance_secret_key)`. The default `false` keeps the previous behaviour (empty ring renders nothing, services start, only SECRET access fails), so clusters without an instance secret and edge operators that run without a key ring by design keep deploying. Enable it per cluster once Vault `instance_secret_key` is verified and backed up.

### Bot persistence and artifact storage (AB#5560)

The bot keeps pre-sweep secret dumps, tenant dumps and restore uploads. Without configuration they live in the container's temp directory and are lost on every restart. Three optional blocks under `services.bot` change that; all are off by default and the chart then renders exactly as before.

| Value | Effect |
|---|---|
| `persistence.enabled` (+ `storageClass`, `accessMode` = `ReadWriteOnce`, `size` = `10Gi`, `existingClaim`, `mountPath` = `/data/octo-bot`) | PVC `<release>-bot-services-data` (or the existing claim) mounted at `mountPath`; sets `OCTO_BOT__SECRETSWEEP__BACKUPSTORAGEPATH=<mountPath>/secret-backups` and, unless an object store is configured, `OCTO_ARTIFACTSTORAGE__PROVIDER=FileSystem` with `OCTO_ARTIFACTSTORAGE__FILESYSTEM__ROOTPATH=<mountPath>/artifacts`. `ReadWriteOnce` requires `replicaCount: 1` and `recreateStrategy: true` (render fails otherwise). |
| `scratch.enabled` (+ `mountPath` = `/tmp`, `sizeLimit` = `20Gi`, `medium`, `ephemeralVolume.{enabled,storageClass,size}`) | `emptyDir` with `sizeLimit` (or a generic ephemeral volume) for mongodump output, tus uploads and downloads, so large files do not fill the node disk. |
| `artifactStorage.provider` = `FileSystem` \| `S3` \| `AzureBlob` | `OCTO_ARTIFACTSTORAGE__*` for the platform artifact store (AB#5561): `INSTANCEPREFIX` (default: release name), `S3__{SERVICEURL,CRATEDBSERVICEURL,REGION,BUCKET,FORCEPATHSTYLE,SERVERSIDEENCRYPTION}` (`artifactStorage.s3.crateDbServiceUrl`: the endpoint under which the CrateDB nodes reach the same store for the archive `COPY TO` / `COPY FROM`, set it when that endpoint differs from `serviceUrl`; rendered whenever it is set), `AZUREBLOB__{ACCOUNTURL,CONTAINER,USEMANAGEDIDENTITY}`. |

Credentials are only referenced from an existing Secret, never put into values: `s3.existingSecret` with `accessKeyIdKey` / `secretAccessKeyKey` (defaults `accessKeyId` / `secretAccessKey`; without a Secret the AWS SDK default chain applies), `azureBlob.existingSecret` with exactly one of `connectionStringKey` / `accountKeyKey`. For AKS workload identity set `azureBlob.useManagedIdentity: true`, `azureBlob.workloadIdentityClientId` and `services.bot.serviceAccount.create: true` (or `serviceAccount.name` of an existing, federated account); the pod gets the label `azure.workload.identity/use: "true"` and the created ServiceAccount the `azure.workload.identity/client-id` annotation.

Retention stays in the application (`Bot:SecretSweep:BackupRetentionDays` = 7, `Bot:FileRetentionHours`); bucket/container lifecycle rules are the backstop and belong to the infrastructure. Keep the PVC out of volume snapshots and DR backups. Concept: `octo-construction-kit-engine/docs/secret-sweep-dump-storage.md`.

### Identity REST API role check (AB#5859)

The identity service requires tenant roles on its tenant REST API: `UserManagement` for users, roles and groups; `TenantManagement` or `UserManagement` for clients, identity providers and the other tenant administration endpoints.

| Value | Default | Environment variable |
|---|---|---|
| `services.identity.apiRoleEnforcement` = `Enforce` \| `Warn` | `Enforce` | `OCTO_IDENTITYAPIAUTHORIZATION__ROLEENFORCEMENT` |

`Enforce` rejects callers without the required role (403). `Warn` is the emergency exit / transition switch: such callers are let through and the service logs `would be denied with RoleEnforcement=Enforce (AB#5859)`. Use it only until the missing role assignments are fixed, then switch back to `Enforce`. Any other value fails the render.

### Identity secret management and Data Protection key encryption (AB#5861, AB#5530)

Both values are rendered on the identity deployment **only when set**; unset keeps the service default, so no installation changes without a value.

| Value | Default (unset) | Environment variable |
|---|---|---|
| `services.identity.secretManagementRoleEnforcement` = `Warn` \| `Enforce` | not rendered (service default `Warn`) | `OCTO_IDENTITYAPIAUTHORIZATION__SECRETMANAGEMENTROLEENFORCEMENT` |
| `services.identity.dataProtection.encryptExistingKeys` = `true` \| `false` | not rendered (service default `false`) | `OCTO_IDENTITY__DATAPROTECTION__ENCRYPTEXISTINGKEYS` |

`secretManagementRoleEnforcement`: `Warn` still lets `TenantManagement`/`UserManagement` callers write API secrets and logs `would be denied with SecretManagementRoleEnforcement=Enforce (AB#5861)`; `Enforce` accepts only the `SecretManagement` role. `apiRoleEnforcement: Warn` also relaxes it. Any other value fails the render. Switch per cluster after the precheck in `octo-identity-services/docs/rollout-identity-rest-role-enforcement.md`.

`dataProtection.encryptExistingKeys`: `true` encrypts new Data Protection keys with the platform key ring and rewrites every stored plain key encrypted at startup; identity refuses to start without a `SecretEncryption` key. Switch on per cluster only after every identity pod runs an image with the decryptor (`octo-identity-services/docs/rollout-identity-dataprotection-encryption.md`). Setting it back to `false` does not decrypt stored keys. A non-boolean value fails the render.

### Identity admin role migration (AB#8165)

| Value | Default (unset) | Environment variable |
|---|---|---|
| `services.identity.adminRoleMigration` = `Off` \| `DryRun` \| `Apply` | not rendered (service default `Off`) | `OCTO_IDENTITYAPIAUTHORIZATION__ADMINROLEMIGRATION` |

Moves existing tenant admins from directly assigned roles to `TenantOwners` membership. `DryRun` only logs, per tenant, the subject ids that would join the group and the direct roles that would be removed. `Apply` makes users, `xt_` users and external tenant user mappings that hold `TenantManagement` and `UserManagement` directly members of `TenantOwners` and removes a direct role only when `TenantOwners` carries it; clients and groups are not migrated, a second run changes nothing. It changes role data: set it per cluster, `DryRun` first, `Apply` only with the go of the cluster owner. Any other value fails the render. In a values file write `adminRoleMigration: "Off"` with quotes: an unquoted `Off` is a YAML boolean and fails the render.

### Identity shadow user cleanup (AB#8305)

| Value | Default (unset) | Environment variable |
|---|---|---|
| `services.identity.shadowUserCleanup` = `Off` \| `DryRun` \| `Apply` | not rendered (service default `Off`) | `OCTO_IDENTITYAPIAUTHORIZATION__SHADOWUSERCLEANUP` |

Removes cross-tenant shadow users (`xt_`) that refused token exchanges left behind and that hold no right: no role, no group, no other association, no external tenant user mapping for them, not the source of a mapping elsewhere, and no password, two-factor, login, token or claim. Identity runs it once per start, two minutes after it. `DryRun` only logs, per tenant, every candidate (rtId, user name, creation date), the skip reasons of the other `xt_` users and a summary. `Apply` deletes the candidates through the identity user store and writes one audit event per deleted user; a second run finds nothing. It deletes identity data: set it per cluster, `DryRun` first, `Apply` only after the DryRun list is reviewed, then remove the value again (runbook in `octo-identity-services/docs/authentication.md`). Any other value fails the render. In a values file write `shadowUserCleanup: "Off"` with quotes: an unquoted `Off` is a YAML boolean and fails the render.

### Identity cross-tenant ancestry (AB#8339)

| Value | Default (unset) | Environment variable |
|---|---|---|
| `services.identity.crossTenantAncestry` = `Warn` \| `Enforce` | not rendered (service default `Warn`) | `OCTO_IDENTITYAPIAUTHORIZATION__CROSSTENANTANCESTRY` |

Decides whether the tenant registry or a tenant's own OctoTenant identity providers say who is an ancestor — for the provisioning source users, the tenant switch / token exchange and the cross-tenant login. `Warn` keeps the behaviour before AB#8339 and logs every ancestor the registry does not confirm (`allowed by CrossTenantAncestry=Warn ... (AB#8339)`, with both tenant ids); `Enforce` accepts only registry ancestors and refuses provisioning writes with a non-ancestor source (403) and OctoTenant providers with a non-ancestor parent (400). Switch per cluster in `octo-mesh-deployment/clusters/<c>/values-octo-mesh.yaml` after the inventory and the Warn log are reviewed (see `octo-identity-services/docs/authentication.md`, *Registry Decides Cross-Tenant Ancestry*). Any other value fails the render.

### Identity client provisioning prefixes (AB#10427, AB#10089)

| Value | Default | Environment variable |
|---|---|---|
| `services.identity.clientProvisioning.allowedClientIdPrefixes` (list) | `[]`, nothing rendered | `OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDCLIENTIDPREFIXES__<index>` (identity only) |

The prefixes under which a service client holding the identity role `ClientProvisioning` may create, update and delete
clients (only clients it created itself, as role-less `client_credentials` clients). Empty: the role admits nothing, so
provisioning is off. The agent host channel of the AI service (AB#10089) needs `["agent-host-"]`. A prefix shorter than 3
characters or one that covers a reserved family (`xt_`, `octo-`) fails the render (the service would ignore it); so does
any other key under `clientProvisioning`. Identity reads the value at start (the CD rollout restarts it); rollback =
remove the entry and run the CD again. An identity image without AB#10427 ignores the variable. Service side:
`octo-identity-services` `ClientProvisioningRules`.

| Value (AB#10818) | Default | Environment variable |
|---|---|---|
| `services.identity.clientProvisioning.allowedRoleNames` (list) | `[]`, nothing rendered | `OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDROLENAMES__<index>` (identity only) |

The role names the provisioner may give with `Client.AddRole` to a client it provisioned itself (System.Identity 3.11.0).
Empty: it assigns no role (fail-closed; agent host enrolment fails at add-role). Production content: `["AgentSessionReporter"]`.
A platform role name (`TenantManagement`, `UserManagement`, `SecretManagement`, `AdminPanelManagement`, `AiBudgetAdmin`,
`ClientProvisioning`) fails the render. Rollback = remove the entry and run the CD again. An identity image without
AB#10818 ignores the variable.

### Identity password methods on the bus (AB#8603)

| Value | Default (unset) | Environment variable |
|---|---|---|
| `services.identity.methods.enablePasswordMethods` = `true` \| `false` | not rendered (service default `false`) | `OCTO_Methods__Identity__EnablePasswordMethods` |

`true` offers the identity CK methods that carry a password or secret (`User.ChangePassword`, `User.SetPassword`, `User.ResetPassword`, `User.CreateUser`, `Client.AddSecret`, `Client.RemoveSecret`) on the message bus, so the asset repository GraphQL gateway can call them. `false` or unset: the gateway answers `METHOD_HANDLER_NOT_AVAILABLE`; the REST facades (`POST users`, `POST users/ResetPassword`, account pages) keep working local only in either state. Identity reads the value at start, so the CD rollout restarts it. Switch on per cluster only with the cluster owner's go (test-2 first, then staging-1, prod-1, prod-2); rollback = `false` (or unset) and a CD run. A non-boolean value (also a quoted `"true"`) fails the render. Service side: `octo-identity-services/docs/configuration.md`.

### REST deprecation wave dates (AB#8415)

REST endpoints that a CK method replaces are marked with `[OctoRestDeprecated(Wave = "<wave>")]`. Their `Deprecation`
and `Sunset` headers take the dates from `restDeprecation.waves.<wave>.since|sunset` (`yyyy-MM-dd`, UTC), rendered as
`OCTO_RestDeprecation__Waves__<wave>__Since|Sunset` on every service. Unset = no header. Rule: `since`
is the delivery day of the release that contains the wave on prod; the `sunset` date is to be announced — Gerald decides it
once the migration functions are implemented (2026-11-11, no fixed compatibility window), until then it stays empty and no
`Sunset` header is sent; removal after the sunset only on the `octo.rest.deprecated.calls` evidence. Waves: `IdentityUsers1`
(since `2026-11-08`, sunset to be announced, set for all clusters in `octo-mesh-deployment/base/values-octo-mesh.yaml`);
`StreamDataWave4` (asset repository: the 16 stream-data archive endpoints served by the Archive methods; `since` is set at
rollout, sunset to be announced). Details: octo-common-services `docs/rest-deprecation.md`.

### SignalR hub authorization mode (AB#5063, AB#5059)

The communication controller gates `/{tenantId}/adapterHub` and `/operatorHub` with a staged check. The chart renders the mode of each hub explicitly on the controller deployment:

| Value | Default | Environment variable |
|---|---|---|
| `services.communication.hubAuthorization.adapterMode` = `LogOnly` \| `Enforce` | `LogOnly` | `OCTO_ADAPTERHUBAUTHORIZATION__MODE` |
| `services.communication.hubAuthorization.operatorMode` = `LogOnly` \| `Enforce` | `LogOnly` | `OCTO_OPERATORHUBAUTHORIZATION__MODE` |
| `services.communication.hubAuthorization.adapterPoolMode` = `LogOnly` \| `Enforce` (AB#9309) | `LogOnly` | `OCTO_ADAPTERPOOLHUBAUTHORIZATION__MODE` |

`LogOnly` changes no connection outcome; every connection an enforcing run would refuse is logged and counted (`octo.communication.hub.authorization.decisions`, `outcome=would_refuse`). `Enforce` refuses those connections. Any other value fails the render. Switch per cluster only after the LogOnly evidence is clean — runbook: `octo-communication-controller-services/docs/runbooks/hub-authorization-enforce-rollout.md`. The operator hub additionally needs every operator to authenticate (`operator.authentication.*` on the operator chart, below).

`adapterPoolMode` (AB#9309) gates `/adapterPoolHub`: under `LogOnly` a pool member may connect without a token or register into another tenant's pool (counted with `octo_hub_name="adapterPoolHub"`); `Enforce` refuses both. The chart default `LogOnly` is the controller's code default, so no installation changes its behaviour without a value (the controller deployment gets the new variable and rolls once). An unset or empty value renders `LogOnly`; any other value, also a lower-case mode or a YAML boolean (an unquoted `On`/`Off`/`yes`/`no` in a values file), fails the render. The value is validated also when the communication controller is not deployed. Fail-closed key checks: `hubAuthorization` must be a map (also `false`, `0` or `""` fail); any key under `services.communication.hubAuthorization` other than `adapterMode`, `operatorMode` and `adapterPoolMode` (e.g. a misspelled `adapterPoolMod` or `AdapterPoolMode`) fails the render; and the whole values tree (every depth, lists included, also outside `services`) is scanned for keys whose name, ignoring casing and every character other than letters and digits, contains `adapterpool` or `hubauthori` — every such key that is not exactly `services.communication.hubAuthorization` or `services.communication.hubAuthorization.adapterPoolMode` fails the render (e.g. `services.communication.adapter_pool_mode`, `services.identity.adapterPoolMode`, `tenantAuthorization.adapterPoolMode`, a root-level `hubAuthorization` block, or a single key with dots such as `services.communication.hubAuthorization.adapterPoolMode: Enforce` at the root of a values file — a key containing a dot never counts as the nested path). Switch per cluster by the plan of AB#9309 (values in `octo-mesh-deployment`). Rollback: set the value back to `LogOnly` and roll the controller deployment.

### User-token tenant gate mode (AB#6834)

Asset repository and communication controller reject (or, in `LogOnly`, only log) a user token issued for tenant A that calls a route of tenant B. The chart renders the mode of each service explicitly on its deployment (identity: next section; every other service keeps its code default, `Enforce`):

| Value | Default | Environment variable |
|---|---|---|
| `services.assetRepository.userTokenEnforcement` = `LogOnly` \| `Enforce` | `LogOnly` | `OCTO_TENANTAUTHORIZATION__USERTOKENENFORCEMENT` |
| `services.communication.userTokenEnforcement` = `LogOnly` \| `Enforce` | `LogOnly` | `OCTO_TENANTAUTHORIZATION__USERTOKENENFORCEMENT` |

`LogOnly` (the default, identical to the services' code default, so no installation changes without a value) denies nothing and logs `would be denied`. `Enforce` answers such calls with 403. Any other value fails the render. The SignalR hubs are not part of this gate; see the hub authorization mode above.

Rollback: set the value of the affected service back to `LogOnly` and roll the deployment; each service is switched independently. Switch per cluster only after the LogOnly warnings are clean - rollout steps and checks: runbook in `octo-communication-controller-services` (AB#6833).

### Identity tenant authorization modes (AB#9017)

From octo-identity-services #305 (AB#9017) on, identity's own API runs the tenant check of `TenantAuthorizationMiddleware` on bearer tokens: a token issued for tenant A that calls an identity route of tenant B. The service's code default is `Enforce` for both token kinds; the chart renders both modes explicitly on the identity deployment with the chart default `LogOnly`, so an installation without a value only logs. On an identity version before #305 the variables are bound but have no effect: the check never runs there, whatever the mode says.

An unset or empty value renders `LogOnly`; a YAML boolean or number fails the render like any other invalid value.

| Value | Default | Environment variable |
|---|---|---|
| `services.identity.userTokenEnforcement` = `LogOnly` \| `Enforce` | `LogOnly` | `OCTO_TENANTAUTHORIZATION__USERTOKENENFORCEMENT` |
| `services.identity.serviceTokenEnforcement` = `LogOnly` \| `Enforce` \| `Disabled` | `LogOnly` | `OCTO_TENANTAUTHORIZATION__SERVICETOKENENFORCEMENT` |

`LogOnly` denies nothing and logs every call an enforcing run would refuse. `Enforce` answers it with 403 (a service token is let through when its client is in `TenantAuthorization:CrossTenantServiceClientIds`). `Disabled` (service tokens only, as in octo-common-services `ServiceTokenTenantEnforcementMode`) skips the check without logging; it is an emergency exit only, because it hides the inventory. Any other value fails the render. The service-token mode is rendered on identity only; asset repository and communication controller keep their code default (`Enforce`) for service tokens.

Rollout plan (AB#9000; values in `octo-mesh-deployment`, a follow-up of this chart change): test-2 sets both to `Enforce`; staging-1, prod-1 and prod-2 stay on `LogOnly` for the first release with #305 and are switched per cluster once the LogOnly warnings are clean. Rollback: set the value back to `LogOnly` and roll the identity deployment.

### Tenant generation check mode (AB#9027)

Access tokens issued by identity since AB#8997 carry `tenant_gen`, the creation time of their tenant; older tokens carry
none. The services compare it with the current generation of the tenant (octo-common-services AB#8999,
`docs/tenant-generation-check.md`). Under `Enforce` a token whose `tenant_gen` is missing or differs is refused (e.g. a
token of a deleted tenant presented to a new tenant with the same id); under `LogOnly` it is only logged and counted.
The chart renders the mode on every service that runs the check: identity (also its token grants), asset repository,
bot, communication controller and AI services. Platform services runs no tenant gate and studio is a frontend; neither
gets the variable.

| Value | Default | Environment variable |
|---|---|---|
| `tenantAuthorization.tenantGenerationEnforcement` = `LogOnly` \| `Enforce` \| `Disabled` | `LogOnly` | `OCTO_TENANTAUTHORIZATION__TENANTGENERATIONENFORCEMENT` |
| `services.<service>.tenantGenerationEnforcement` (`identity`, `assetRepository`, `bot`, `communication`, `aiServices`) | unset = the global value | same variable, on that service only |

`LogOnly` (the default, identical to the code default) refuses nothing; tokens without or with a different `tenant_gen`
are logged (`This would be denied with TenantGenerationEnforcement=Enforce`) and counted
(`octo.tenant_auth.generation_checks`). `Enforce` refuses them (403, `METHOD_FORBIDDEN`, `invalid_grant`) and answers
503 when the generation cannot be read. `Disabled` turns the check off without log or metric; it is an emergency exit
only. An unset or empty value renders `LogOnly` (override: the global value); any other value, also a YAML boolean or
number, fails the render. All values are validated once per render, also for services that are not deployed; the global
value is validated even when every service overrides it, and an override on a service without the check (e.g.
`platformServices`, `studio`) fails the render.

Switch per cluster only by the plan `octo-common-services/docs/tenant-generation-enforce-plan.md` (AB#9000, switch S2):
all services of a cluster in one CD run, together with the same value in the reporting, MCP and AI charts
(`octo-helm-pro`). Rollback: set the value back to `LogOnly` and roll the deployments.

### Stream-data read gate mode (AB#9295)

From octo-asset-repo-services #158 (AB#8559) on, a stream-data read of the asset repository (the transient queries
`simple`, `aggregation`, `groupingAggregation`, `downsampling` and the persisted `streamDataQuery`) needs one of the
tenant roles `StreamDataReader`, `StreamDataWriter` or `StreamDataAdmin`. The chart renders the mode explicitly on the
asset repository deployment, and on no other service:

| Value | Default | Environment variable |
|---|---|---|
| `services.assetRepository.streamDataReadEnforcement` = `Off` \| `Warn` \| `Enforce` | `Warn` | `OCTO_STREAMDATAREADAUTHORIZATION__ROLEENFORCEMENT` |

`Warn` (the default, identical to the service's code default, so no installation changes its behaviour without a value)
lets the read through and logs it as "would be denied" (at most once per caller, tenant and query kind per hour).
`Enforce` refuses a caller without a stream-data role (GraphQL error `StreamDataReadRoleRequired`). `Off` skips the
role check (the behaviour before AB#8559). An unset or empty value renders `Warn`; any other value, also a lower-case
mode or a YAML boolean, fails the render. The value is validated also when the asset repository is not deployed, and
the same key on any other service fails the render, as does a misspelled key under `services.assetRepository` (any key
containing `streamDataRead` in any casing that is not exactly `streamDataReadEnforcement`). On an asset repository
before #158 the variable is bound but has no effect. In a values file write `streamDataReadEnforcement: "Off"` with quotes: an unquoted `Off` is a YAML boolean and fails
the render.

Switch per cluster only after the `Warn` log names no caller that still needs a role, by the switch plan of AB#9296
(values in `octo-mesh-deployment`). Rollback: set the value back to `Warn` and roll the asset repository deployment.

### Bot index upgrade schedule (AB#9319)

From octo-bot-services AB#9118 on, bot-services rebuilds the paging indexes of every tenant in the shape
`{ckTypeId, attr…, _id, rtState}` with one Hangfire job per tenant (octo-bot-services `docs/index-upgrade.md`). When it
builds is set per cluster; the chart renders each variable on the bot deployment only, and only when its value is set:

| Value | Default | Environment variable |
|---|---|---|
| `services.bot.indexUpgrade.schedule` = `Immediate` \| `Window` | unset | `OCTO_INDEXUPGRADE__SCHEDULE` |
| `services.bot.indexUpgrade.window.enabled` = `true` \| `false` (YAML boolean) | unset | `OCTO_INDEXUPGRADE__WINDOW__ENABLED` |
| `services.bot.indexUpgrade.window.cron` (Hangfire cron, UTC, e.g. `"0 1 * * *"`) | unset | `OCTO_INDEXUPGRADE__WINDOW__CRON` |
| `services.bot.indexUpgrade.window.maxDuration` (.NET TimeSpan string, e.g. `"04:00:00"`, `"1.00:00:00"`) | unset | `OCTO_INDEXUPGRADE__WINDOW__MAXDURATION` |
| `services.bot.indexUpgrade.maxConcurrent` (whole number from `0` to `2147483647`, not quoted; `0` = emergency stop, AB#11695) | unset | `OCTO_INDEXUPGRADE__MAXCONCURRENT` |

Unset (the default) renders nothing, and the service keeps its code default: `Window` with the window off, so no index
is built. `Immediate` builds after every deploy (after a start delay) and for created or attached tenants; `Window`
builds only inside the window the cron opens, and only with `window.enabled: true`. These set values fail the render
with the key in the message: a schedule other than `Immediate` or `Window` (also lower case or empty), a
`window.enabled` that is no YAML boolean (also the string `"true"`), an empty or blank `window.cron` and a
`window.maxDuration` that is no TimeSpan of the form `[d.]hh:mm[:ss[.fffffff]]` longer than zero (at most 7 day
digits, so it stays below the .NET TimeSpan maximum), and a `maxConcurrent` that is negative, a fraction, above
`2147483647` or no number (also the string `"0"`, so do not use `--set-string`). For `window.cron` the chart checks only that it is a non-empty
string; bot-services (Hangfire) validates the cron expression at start, and with an invalid one no window opens. The
values are checked once per render, also with `services.bot.deploy: false`; a misspelled or unknown key (for example
`services.bot.indexupgrade` or `window.enable`), an `indexUpgrade` or `window` that is no map, and `indexUpgrade` on any
other service fail the render as well, instead of being ignored. So does the emergency stop one level off, in
any casing: `services.bot.maxConcurrent`, `services.indexUpgrade`, and `indexUpgrade` or `maxConcurrent` at the root of
the values.

**Emergency stop: `services.bot.indexUpgrade.maxConcurrent: 0`** (AB#11695). `maxConcurrent` is the number of tenants
rebuilt at the same time across all replicas; unset, the service uses `1`. `0` builds nothing, whatever the schedule. It
is the only value that also stops a job a system administrator started for one tenant (octo-bot-services AB#9301):
`window.enabled: false` does not.

To stop the index upgrade of a cluster:

1. Set `services.bot.indexUpgrade.maxConcurrent: 0` in the values file of the cluster.
2. Roll out bot-services (`helm upgrade` or the octo-mesh CD of the cluster). The variable reaches bot-services only at
   its start, so changing only the values file stops nothing.
3. After the rollout, check that the bot Deployment has `OCTO_INDEXUPGRADE__MAXCONCURRENT` with the value `0` and that
   its pod has restarted. Without the variable the stop is not set.

What happens then:

- **A running job** builds no further collection. It sees the stop only between two collections. When its current
  collection ends within the shutdown timeout of bot-services (Hangfire's default, a matter of seconds), the run is
  recorded as `Interrupted` and the requeued job ends `Deferred` without a build. Otherwise bot-services stops without
  waiting for it: the run still shows `Running` until Hangfire requeues the job some minutes later, and then ends
  `Deferred` without a build. `Running` shortly after the rollout is therefore no sign that the stop failed. A longer
  `terminationGracePeriodSeconds` does not change this. An index build already sent to MongoDB may go on there (up to
  about 14 minutes for a very large collection).
- **Queued jobs** end `Deferred` without a build after the restart, and a new manual start is refused.
- **To go on**, remove the value (or set `1` or more) and roll out again. A later window, sweep or manual start
  completes the tenants; no index is dropped before its replacement exists.

Switch a production cluster on (`schedule: Window` with `window.enabled: true`) only after the developer's go for that
cluster and after measuring the duration on a copy (rollout procedure in octo-bot-services `docs/index-upgrade.md`). The
cluster values live in `octo-mesh-deployment`.
### Bot fixup scripts switch (AB#10868)

A fixup script is a MongoDB shell script stored in a tenant's `System.Bot/Fixup` entities; `RunFixupScripts` runs it with
the bot's MongoDB admin account. The bot runs none unless the cluster switches it on:

| Value | Default | Rendered variable (bot only, always) |
| --- | --- | --- |
| `services.bot.fixupScripts.enabled` = `true` \| `false` (YAML boolean) | `false` | `OCTO_BOT__FIXUPSCRIPTS__ENABLED` = `"false"` / `"true"` |

While it is `false`, `POST {tenantId}/v1/jobs/run-fixup-scripts` answers `400 FixupScriptsDisabled` and a queued fixup
job runs no script. A value that is not a YAML boolean (also a quoted `"true"`), a key under `fixupScripts` other than
`enabled`, a `fixupScripts` that is no map, a look-alike key under `services.bot` (`FixupScripts`, `fixup_scripts`,
`fixupScript`), the value on another service or at the root fail the render, also with `deploy: false`. Render tests
section 36. Switch a cluster on only with the developer's go for that cluster; no cluster values change here.

### GraphQL mutation scope gate (AB#9310)

The asset repository requires the scope `octo_api` on the token of a generic GraphQL mutation once its configuration
key `GraphQl:EnforceMutationScope` is `true` (AB#4973; CK method calls need `octo_api` regardless). The chart renders
the setting explicitly on the asset repository deployment, and on no other service:

| Value | Default | Environment variable |
|---|---|---|
| `services.assetRepository.enforceMutationScope` = `true` \| `false` | `false` | `OCTO_GRAPHQL__ENFORCEMUTATIONSCOPE` |

`false` (the default, identical to the service's default, so no installation changes its behaviour without a value;
the asset repository deployment gets the new variable and rolls once) lets the mutation run and logs a warning ("GraphQL
mutation by subject '…' without the 'octo_api' scope — would be rejected once GraphQl:EnforceMutationScope is
enabled"). `true` refuses it with the forbidden error code. Only a YAML boolean is accepted: an unset, null or empty
value renders `false`; anything else, also the quoted string `"true"` or a number, fails the render. The value is
validated also when the asset repository is not deployed. The whole values tree (every depth, lists included, also
outside `services`) is scanned for keys whose name, ignoring casing and every character other than letters and digits,
contains `mutationscop` or `mutationsscop`: every such key that is not exactly
`services.assetRepository.enforceMutationScope` fails the render, e.g. `enforceMutationScop`, `enforceMutationsScope`,
`enforce_mutation_scope`, `services.assetRepository.graphQl.enforceMutationScope` (the configuration key path), the
key on another service, or an `assetRepository` block that slipped to the root of a values file; a single key containing dots (`services.assetRepository.enforceMutationScope: true` at the root of a values file) never counts as the nested path and fails too.

Switch per cluster only after the 7-day log query names no legitimate client without `octo_api`, by the plan of
AB#9310 (values in `octo-mesh-deployment`). Rollback: set the value back to `false` and roll the asset repository
deployment.

### Default writer rule of the runtime engine (AB#10093)

The runtime engine lets a caller (user or client) write an entity of a type that no enforced data policy governs only
with a role of the type's writer set (TenantManagement, Development, DataModelManagement, CommunicationManagement;
DashboardManagement for System.UI, BotManagement for System.Bot, ReportingManagement for System.Reporting). Writes
through a `writeAccess` channel stay role-free; an admission by principal kind alone needs the role too. REST
`Models/ImportRt` needs DataModelManagement or TenantManagement under the same mode. Details: octo-construction-kit-engine
`docs/data-permissions.md`. The chart renders the mode explicitly on every service that hosts the engine:

| Value | Default | Environment variable |
|---|---|---|
| `dataPermissions.defaultWriteMode` = `Off` \| `AuditOnly` \| `Enforce` | `AuditOnly` | `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__MODE` |
| `services.<service>.defaultWriteMode` (`assetRepository`, `bot`, `communication`, `aiServices`) | unset = the global value | same variable, on that service only |

`AuditOnly` (the default, identical to the engine's default) refuses nothing and logs every write `Enforce` would refuse
(`DataPermissions.DefaultWriteViolation` with subject, principal kind, roles, type, operation and path). `Enforce` refuses
it (message 178 `RtDefaultWriteDenied`; ImportRt answers 403 `ImportRtRoleRequired`). `Off` is the emergency exit and
hides the inventory. An unset, null or empty value renders `AuditOnly`; any other value, also a YAML boolean or number,
fails the render, also when the service is not deployed. An override on identity or platformServices (they write
only through system sessions, which the rule never judges) or studio (no engine) fails the render, and the values tree is scanned like the gates above: a key containing `defaultwrit` (ignoring
casing and separators) anywhere but at the two legal paths fails it, e.g. `dataPermissions.defaultWriters.mode` (the
configuration key path); any other key under `dataPermissions` and a `dataPermissions` that is not a map fail it too.
The MCP and AI services (octo-helm-pro charts `octo-mesh-mcp` and `octo-mesh-ai`, value `dataPermissions.defaultWriteMode`)
and the mesh adapters carry the same mode; the adapters get it from the communication operator chart's
`operator.defaultWriteMode` (below), which the operator projects into every workload. Set all of them per cluster, or an
engine host stays on AuditOnly.

Switch a cluster to `Enforce` only after a clean AuditOnly log (values in `octo-mesh-deployment`); staging-1, prod-1 and
prod-2 need the developer's go. Rollback: set the value back to `AuditOnly` and roll the services.

### Write guards: per-type writer sets and communication write authorization (AB#10577)

Two more write guards run in audit mode until a cluster is armed:

- **Per-type writer sets** (engine `DataPermissions:DefaultWriters:TypeRolesMode`): the deploy-deciding
  System.Communication types (DeployableWorkload and its derived types, DeploymentSite, HelmRepositoryConfiguration,
  ServiceAccountConfiguration) are written only with CommunicationManagement or TenantManagement, on every write path
  of every engine host (GraphQL, ImportRt, MCP, mesh adapter). `Enforce` refuses such a write (message 179; the asset
  repository's GraphQL code `CommunicationManagementRequired`).
- **Communication write authorization** (`CommunicationWriteAuthorization:Mode`): read by the asset repository (with
  `Enforce` it raises the four System.Communication writer sets to `Enforce`, whatever `typeRolesMode` says) and by the
  communication controller (its REST write policy answers 403 to a caller without a writer role).

| Value | Default | Environment variable |
|---|---|---|
| `dataPermissions.typeRolesMode` = `Off` \| `AuditOnly` \| `Enforce` | unset (`""`): nothing rendered, engine default `AuditOnly` | `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__TYPEROLESMODE` on `assetRepository`, `bot`, `communication`, `aiServices` |
| `services.<service>.typeRolesMode` (same four services) | unset = the global value | same variable, on that service only |
| `communicationWriteAuthorization.mode` = `LogOnly` \| `Enforce` | unset (`""`): nothing rendered, service default `LogOnly` | `OCTO_COMMUNICATIONWRITEAUTHORIZATION__MODE` on `assetRepository` and `communication` |

Unset values render nothing, so an upgraded chart changes no deployment and the services keep exactly today's
behaviour. An invalid value, a YAML boolean (write `"Off"` in quotes), a number, an override on a service without the
engine, any other key under `communicationWriteAuthorization`, and a key that looks like either value
(`typerole…`, `…writeauth…`, ignoring casing and separators) anywhere but at the legal paths fail the render,
also when the service is not deployed. Outside Helm only the asset repository takes an unknown
`CommunicationWriteAuthorization:Mode` as `Enforce`; the communication controller binds it as an enum (an unknown name
fails its options binding, an undefined number runs as `LogOnly`), so keep the values in the charts.

The value must reach every engine host of a cluster: the octo-helm-pro charts `octo-mesh-mcp`, `octo-mesh-ai` and
`octo-mesh-reporting` take `dataPermissions.typeRolesMode`, the mesh adapters get it from the communication operator
chart's `operator.typeRolesMode` (below). Arm a cluster only by AB#9354: test-2 first, every further cluster with
Gerald's go, each after its audit log is clean. Before arming, check in Dash0 that the audit holds no legitimate caller
that `Enforce` would refuse: the log lines "Default writer rule (AuditOnly, not blocked)" with writer set `type`
(audit event `DataPermissions.DefaultWriteViolation`, counter `octo.datapermissions.default_write.decisions` with
`writer_set=type`, `outcome=would_deny`) and the communication controller's lines "Communication write call without a
writer role would be refused when CommunicationWriteAuthorization:Mode is Enforce". Rollback: set the values back to
`AuditOnly` / `LogOnly` (or remove them) and roll the services. The full runbook is octo-mesh-deployment
`docs/WRITE-GUARDS.md`. Render tests: `src/octo-mesh/tests/render-tests.sh` sections 32 and 32b.

### Runtime query time limit (AB#8897)

The asset repository sends every runtime-entity query and count (by type, by id, by type with navigation, by CK
interface) to MongoDB with a server-side time limit (`maxTimeMS`). A query that runs longer is stopped on the database
and answered with the coded error `ASSET1008` (GraphQL) or `504` problem details (REST) instead of keeping the service
busy; above 80 % of the limit the service logs a warning. The limit applies per database operation (page and count of a
paged query each get the full limit). Blueprint installs and CK migrations run without the limit.

| Value | Default | Environment variable |
|---|---|---|
| `services.assetRepository.runtimeQuery.maxTimeMs` | `120000` (2 min) | `OCTO_RuntimeQuery__MaxTimeMs` |

Whole milliseconds from `0` to `2147483647`; `0` switches the limit off. A negative value, a fraction or text fails the
render, also when the asset repository is not deployed (`deploy: false`); `null` renders no variable, so the service
default (120000) applies. Any other key under `runtimeQuery` (for example MongoDB's spelling `maxTimeMS`) fails the
render instead of being ignored, and so does a `runtimeQuery` that is not a map (`false`, `0`, `""`, text). Raise it per cluster only for a measured
reason (the query durations of that cluster).

### Unbounded runtime query guard (AB#10746)

The asset repository flags a runtime-entity query at the GraphQL API boundary that asks for no page size (`first`) or
for one above the limit (section `RuntimeQueryGuard`, AB#8793; octo-asset-repo-services `docs/runtime-query-guard.md`).
`Off` checks nothing; `Warn` lets the query run and writes one warning plus the metric
`octo_asset_runtime_query_unbounded_total` per query; `Enforce` refuses it with `ASSET1007` before the entities are read.

| Value | Default | Environment variable |
|---|---|---|
| `services.assetRepository.runtimeQueryGuard.mode` = `Off` \| `Warn` \| `Enforce` | `Warn` | `OCTO_RUNTIMEQUERYGUARD__MODE` |
| `services.assetRepository.runtimeQueryGuard.maxPageSize` | `1000` | `OCTO_RUNTIMEQUERYGUARD__MAXPAGESIZE` |

Both are always rendered on the asset repository only; the defaults equal the service's code defaults, so a cluster
that sets nothing behaves as before. An unset, `null` or empty `mode` renders `Warn`, an unset or `null` `maxPageSize`
renders `1000`. The render fails, also when the asset repository is not deployed (`deploy: false`), on: a mode other
than exactly `Off`, `Warn` or `Enforce` (another casing such as `enforce`, a number, a boolean); a `maxPageSize` that is
not a whole number from `1` to `2147483647` (`0`, negative, a fraction, text; the service would silently fall back to
`1000` below `1`); a `runtimeQueryGuard` that is not a map; any other key under it; a key under `services.assetRepository`
that looks like it but is not exactly `runtimeQueryGuard` (`RuntimeQueryGuard`, `runtime_query_guard`,
`runtimeQueryGaurd`); and the value under any other service. In a values file write `mode: "Off"` with quotes: an
unquoted `Off` is a YAML boolean and fails.

**Switching a cluster** (AB#8903): set the value in `octo-mesh-deployment/clusters/<cluster>/values-octo-mesh.yaml`

```yaml
services:
  assetRepository:
    runtimeQueryGuard:
      mode: "Enforce"
```

and roll it out with the octo-mesh CD. test-2 first; staging-1, prod-1 and prod-2 only with the human's go for that
cluster. Rollback: set `mode: "Warn"` (or remove the key) and run the octo-mesh CD again. The service reads the options
per query; the changed environment variable restarts the asset repository pods with the rollout.

### Backups of blueprint updates (AB#11302)

The asset repository can save the values a blueprint update or install overwrites before the first change
(octo-asset-repo-services `docs/blueprint-snapshots.md`). With backups on, an operation that cannot save them stops before
it changes anything, unless the caller accepts to go on without a backup.

| Value | Default | Rendered variable (asset repository only, only when set) |
| --- | --- | --- |
| `services.assetRepository.blueprintSnapshots.enabled` = `true` \| `false` (YAML boolean) | unset | `OCTO_BLUEPRINTSNAPSHOTS__ENABLED` = `"true"` / `"false"` |

Unset or `null` renders nothing: the manifests stay as before and the service keeps its own default, which is off. The
render fails, also with `deploy: false`, on a value that is not a YAML boolean (also a quoted `"true"`), a key under
`blueprintSnapshots` other than `enabled`, a `blueprintSnapshots` that is no map, and a look-alike key
(`BlueprintSnapshots`, `blueprint_snapshots`, `blueprintSnapshot`) or the value at the root, under `services` or on another
service. Render tests section 44.

Switch a cluster on only when the conditions in that document are met: every service that reads runtime entities withholds
the saved content, and the engine follows the same rule for revived archived entities. Test clusters first; a production
cluster only with the developer's go. Saved values stay readable after the switch is turned off again.

### Refinery Studio: Azure DevOps link base (AB#10170)

The Decisions page of Refinery Studio links a decision request's `AB#<id>` reference to
`<adoBaseUrl>/_workitems/edit/<id>` (Studio runtime config key `adoBaseUrl`, AB#10169).

| Value | Default | Environment variable |
|---|---|---|
| `services.studio.adoBaseUrl` | `""` | `ADO_BASE_URL` (studio only) |

Set it to the Azure DevOps project URL, for example `https://dev.azure.com/meshmakers/OctoMesh`. Empty (or blank)
renders no variable and the references stay plain text. The value is trimmed; anything but `https://<host>[:port][/path]`
(host of DNS labels, port 1-65535, path of RFC 3986 path characters without `$`, `(` and `)`, so no user info, query,
fragment, quote, backslash, blank or `$(VAR)` reference)
fails the render: the Studio entrypoint pastes the value raw into a JSON string of `config.json`, and Studio ignores a
value that is no valid https URL. It is a plain value, not a secret, and is rendered only when the studio is deployed
(`services.studio.deploy: true`).

### Refinery Studio: assistant mode (AB#9576)

Switches the Studio assistant (the Cmd/Ctrl+J panel and the first-run onboarding of starter tenants) per cluster
(Studio runtime config key `assistantMode`).

| Value | Default | Environment variable |
|---|---|---|
| `services.studio.assistantMode` | `"off"` | `ASSISTANT_MODE` (studio only, rendered for `agent` only) |

`agent` renders `ASSISTANT_MODE=agent`: the assistant talks to the agent conversations of the cluster's AI service
(`services.aiServices`, which must run the agent runner). `off` (also empty, or an unquoted `off` that YAML reads as
`false`) renders nothing, so the Studio entrypoint keeps its default `off` and manifests of clusters that do not set the
value stay unchanged. Any other value fails the render, also `fake`: the in-memory agent is for local development only.
The value is trimmed and rendered only when the studio is deployed (`services.studio.deploy: true`).

### Render octo-mesh chart template locally and display the output

```bash
helm template --namespace octo --values local-cluster-sample.yaml --set-file services.identity.signingKey.key=IdentityServer4Auth.pfx --set-file secrets.rootCa=rootca.crt octo-mesh ../octo-mesh
```

## Setup OctoMesh Demo App

OctoMesh Demo App shows the possibilities for the frontend UI provides

### Create a values-file to configure demo app
See the [values.yaml](src/octo-mesh-demo-app/values.yaml) file for configuration options.
Examples are available in the [example's](src/examples) directory.

### Render octo-mesh-demo-app chart template locally and display the output

```bash
helm template --namespace octo --values demo-app-sample.yaml mydemoapp ../octo-mesh-demo-app
```

### Install OctoMesh Excel Add-in

```bash
helm upgrade --install --namespace octo --create-namespace --values office-values.yaml --set image.tag="0.0.2406.3001" mesh-add-in meshmakers/octo-mesh-office
```

## Setup OctoMesh Communication Operator

OctoMesh Communication Operator is responsible for managing adapters on edge clusters. The operator requires octo-mesh-crds to be installed.

### Create a value file to configure OctoMesh Communication Operator
See the [values.yaml](src/octo-mesh-communication-operator/values.yaml) file for configuration options.
Examples are available in the [example's](src/examples) directory.

### Generate CA and server certificates

For webhooks to work, the operator requires a CA certificate and key, as well as a server certificate and key. The following command can be used to generate the certificates:

```bash
octo-cli -c GenerateOperatorCertificates -o . -n octo-operator-system -s octo-mesh-op1-communication-operator
```
-n is the namespace where the operator is installed, -s is the name of the operator server, it is the combination of the release name and "communication-operator".

### Install OctoMesh CRDs

```bash
helm install --namespace octo-operator-system octo-mesh-crds ./octo-mesh-crds/
```

### Install the OctoMesh Communication Operator

```bash
helm install --namespace octo-operator-system --values ./examples/operator-sample.yaml --set-file serviceHooks.caKey=examples/ca-key.pem --set-file serviceHooks.caCrt=examples/ca.pem --set-file serviceHooks.svcKey=examples/svc-key.pem --set-file serviceHooks.svcCrt=examples/svc.pem octo-mesh-op1 --set "octo-mesh-crds.enabled=false" ./octo-mesh-communication-operator/
```
The operator requires the CRDs to be installed, but they are installed by default. To disable install the CRDs, set the `octo-mesh-crds.enabled` value to `false`.

```bash
helm install --namespace octo-operator-system --values ./examples/operator-sample.yaml --set image.tag=0.0.2408.23001-main  --set-file serviceHooks.caKey=examples/ca-key.pem --set-file serviceHooks.caCrt=examples/ca.pem --set-file serviceHooks.svcKey=examples/svc-key.pem --set-file serviceHooks.svcCrt=examples/svc.pem octo-mesh-op1 ./octo-mesh-communication-operator/
```

### ServiceAccount of the operator

The chart renders a ServiceAccount for the operator, named like the operator (`fullnameOverride`, default `communication-operator`), in the release namespace. The operator pod runs as that account, and the `ClusterRoleBinding` (or the `RoleBinding` with `rbac.scope: namespace`) names only it. The account `default` gets no rights: workloads share the namespace and run as `default` unless their chart renders an account. No value selects the account, and `fullnameOverride: default` fails the render, also with white space around it.

On ServiceAccounts the role grants `get`, `list`, `watch`, `create`, `update`, `patch` and `delete`, in both scopes. That is what helm needs for charts that render an account. It is not `*`, because `*` includes the `impersonate` verb. Only that verb is removed; the operator can still act as a ServiceAccount in another way. The role keeps `*` on Secrets, so the operator can create a Secret of type `kubernetes.io/service-account-token` annotated with any ServiceAccount in reach of the role (with `rbac.scope: cluster` those of all namespaces) and read the token the token controller writes into it. That is the same reach the `impersonate` verb gave. The operator also creates workloads, so treat its account as being as privileged as every ServiceAccount in its scope.

Under Traefik (`operator.ingress.controller: traefik`, or a `operator.ingress.className` that contains `traefik`) the chart also renders a `Role` and `RoleBinding` `<fullname>-operator-middlewares` with `get`, `list`, `watch`, `create`, `patch`, `update` and `delete` on `middlewares` of the API group `traefik.io` (AB#10485): the operator writes a body-size Middleware per workload by server-side apply and deletes it with the workload. They are rendered in `operator.deploymentSiteNamespace` and in each namespace of `operator.ingress.middlewareNamespaces` (default none), never as part of the ClusterRole, also with `rbac.scope: cluster`, so the operator cannot write Middlewares in the Traefik namespace or in other namespaces. No other `traefik.io` kind and no `*`; a namespace that is no DNS label fails the render. Within those namespaces the operator can also write Middlewares it did not create (for example the core chart's, when it runs there), as it can Ingresses, Services and Secrets. Under ingress-nginx nothing of it is rendered.

**Upgrade from a chart that bound `default`.** Nothing to set; `--reuse-values` works too, because there is no new value. The binding keeps its name and role, and helm replaces its subject in place, so `default` loses the rights with the upgrade. The operator pod that still runs as `default` loses them at that moment, and the new pod has them from its start, so the operator is without rights for the length of its own restart (about 21 seconds on a test cluster). A workload deploy that runs in this window can fail; upgrade while none is running, and use `--wait` so that a new pod that does not start is noticed. A `helm rollback` to the earlier revision, also the automatic one of `--atomic`, binds `default` again and deletes the operator's account. The operator pod must then run as `default` too: the chart renders the account in `serviceAccountName` and in the deprecated `serviceAccount`, because the API server fills in the second field and helm removes only what it rendered. Check it after a rollback with `kubectl get deployment <operator> -o jsonpath='{.spec.template.spec.serviceAccountName}'`; an empty output or `default` is correct, any other name points to a deleted account, and no operator pod can start.

Check before the upgrade:

- Role bindings you created yourself for the operator, for example for a distinct platform namespace with `rbac.scope: namespace`: their subject must be the operator's account, not `default`.
- Image pull secrets attached to the `default` account: the operator pod no longer uses them. Set `imagePullSecrets` in the values.
- A ServiceAccount with the operator's name that does not belong to the release: helm refuses the upgrade.
- Pods other than the operator that used the rights of `default`: they lose them.

An operator version with the matching check also refuses workloads that name a ServiceAccount from outside their own release. Roll out both together, or the chart first: the chart alone takes the rights from `default` but does not stop a workload from naming the operator's account, and the operator version alone leaves the rights on `default`.

### Operator authentication against the controller (AB#5062)

The operator logs in with client credentials before it connects to `/operatorHub`. Optional: without these values nothing is rendered and the operator connects anonymously, which only works while the controller runs `operatorMode: LogOnly`.

| Value | Environment variable |
|---|---|
| `operator.authentication.issuerUri` (empty = `operator.authUri`) | `OPERATOR__AUTHENTICATION__ISSUERURI` |
| `operator.authentication.tenantId` (required when configured; the system tenant, e.g. `octosystem`) | `OPERATOR__AUTHENTICATION__TENANTID` |
| `operator.authentication.clientId` + `clientSecret` → chart-owned Secret `<fullname>-operator-auth`, **or** `operator.authentication.existingSecret` (keys `existingSecretClientIdKey` = `clientId`, `existingSecretClientSecretKey` = `clientSecret`) | `OPERATOR__AUTHENTICATION__CLIENTID` / `__CLIENTSECRET` (secretKeyRef) |

The client must be a confidential `client_credentials` client with scope `octo_api` in that tenant (`octo-cli -c AddClientCredentialsClient`, without `--autoProvision`). Setting both credential sources, only one half of `clientId`/`clientSecret`, or credentials without a tenant id or issuer fails the render. Use a generated secret (e.g. `openssl rand -hex 32`): the pod carries a salted sha256 of the chart-owned credentials as a checksum annotation, so a change restarts the operator pod. An `existingSecret` must exist in the release namespace, otherwise the pod fails with `CreateContainerConfigError`; after rotating an `existingSecret`, restart the deployment manually.

### Forcing the classic watch mode (AB#6901)

| Value | Default | Environment variable |
|---|---|---|
| `operator.forceClassicWatch` | `false` | `OPERATOR__FORCECLASSICWATCH` (rendered only when `true`) |

The operator asks the API server for a consistent watch start and falls back to classic list+watch (`resourceVersion=0`) on its own when the API server refuses it (AB#6898). Setting `operator.forceClassicWatch: true` starts in classic mode from the first request and logs a WARN at startup. It is an incident lever for a cluster known to refuse the consistent start, not a default: leave it `false` elsewhere. The value must be `true` or `false` (a string `"false"` stays off, anything else fails the render); changing it restarts the operator pod. Enabling it on a cluster is a separate decision per cluster.

### Workload command concurrency (AB#10423)

| Value | Default | Environment variable |
|---|---|---|
| `operator.workloadCommandConcurrency` | `4` | `OPERATOR__WORKLOADCOMMANDCONCURRENCY` (rendered unless `null`) |
| `operator.defaultWriteMode` | `""` | `OPERATOR__DEFAULTWRITEMODE` (rendered only when set; AB#10093: `Off`, `AuditOnly` or `Enforce`, projected into every workload as `dataPermissions.defaultWriteMode`, which the mesh adapter renders as `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__MODE`, and the lower bound of every mesh adapter: a per-adapter ValueOverride may raise the mode, never lower it; empty keeps the engine default `AuditOnly` (lower bound `AuditOnly`); any other value, a YAML boolean (quote `"Off"`) or a `defaultwrit…` key anywhere in the values tree other than `operator.defaultWriteMode` (e.g. a root-level `dataPermissions.defaultWriteMode` copied from octo-mesh) fails the render; setting or changing it redeploys every workload on the cluster once; needs an operator with AB#10093. **Breaking with Enforce: the operator refuses the deploy of every workload of the octo-mesh-adapter chart that does not render the mode (octo-mesh-adapter charts before AB#10093, which ignore `dataPermissions.minimumWriteMode`) - such a workload keeps its running revision; upgrade those charts first.**) |
| `operator.typeRolesMode` | `""` | `OPERATOR__TYPEROLESMODE` (rendered only when set; AB#10577: `Off`, `AuditOnly` or `Enforce`, the mode of the engine's per-type writer sets in the workloads, projected into every workload as `dataPermissions.typeRolesMode`, which the mesh adapter renders as `OCTO_DATAPERMISSIONS__DEFAULTWRITERS__TYPEROLESMODE`, and passed as every mesh adapter's lower bound (`--set dataPermissions.minimumTypeRolesMode`): a per-adapter ValueOverride may raise the mode, never lower it; empty projects nothing and passes no bound (the adapters keep the engine default `AuditOnly`, no workload changes); any other value, a YAML boolean (quote `"Off"`) or a `typerolesmod…` key anywhere in the values tree other than `operator.typeRolesMode` fails the render; setting or changing it redeploys every mesh adapter workload once; needs an operator with AB#10577. **Breaking once set: the operator refuses the deploy of every octo-mesh-adapter workload whose chart predates AB#10577 (an AB#10093 chart refuses the unknown key `dataPermissions.typeRolesMode`; an older chart renders no mode, which an `Enforce` bound refuses) - such a workload keeps its running revision; upgrade those charts first.**) |
| `operator.runtimeReadGuardMode` | `""` | `OPERATOR__RUNTIMEREADGUARDMODE` (rendered only when set; `Off`, `Warn` or `Enforce` as a string, the node read guard of the adapters; projected into every workload as `runtimeReadGuard.mode` (lowest layer) and passed to the `octo-mesh-adapter` and `octo-eda-adapter` charts as the lower bound `--set runtimeReadGuard.minimumMode`: a per-adapter ValueOverride may raise the mode (Off < Warn < Enforce), never lower it. Any other value, also an unquoted `Off` (a YAML boolean), fails the render. **Breaking with `Enforce`:** the operator refuses the deploy of every adapter of those charts whose rendered release does not run `Enforce` - adapter chart versions that do not read `runtimeReadGuard.minimumMode` yet; such an adapter keeps its running revision. Release those charts first.) |
| `operator.runtimeReadGuardDefaultTake` / `operator.runtimeReadGuardMaxResultTake` | `""` | `OPERATOR__RUNTIMEREADGUARDDEFAULTTAKE` / `OPERATOR__RUNTIMEREADGUARDMAXRESULTTAKE` (rendered only when set; the limits of node reads of the adapters, projected into every workload as `runtimeReadGuard.defaultTake` / `runtimeReadGuard.maxResultTake` (lowest layer; a per-adapter ValueOverride may set other limits). In `Enforce` a node read without `take` is complete up to the limit and fails above it, it is never cut; in `Warn` they are planned limits that change no result. Set them only when every mesh and EDA adapter of the cluster has this rule: older adapters cut results as soon as a limit is set. A whole number from 1 to 2147483647, else the render fails.) |
| `operator.mcpServerAllowList` | `""` | `OPERATOR__MCPSERVERALLOWLIST` (rendered only when set): the MCP servers the mesh adapters of this cluster may send a service-account or delegated caller token to (`McpToolCall@1`, `LlmQuery@1`, `AnthropicAiQuery@1`), base URLs separated by comma, semicolon or space, e.g. `https://mcp.<domain>`. The operator passes it to every `octo-mesh-adapter` workload as `--set mcpServerAllowList`, **also when it is empty**, so no ValueOverride or ValuesYaml of an adapter entity can set the list, and refuses a mesh adapter release that does not render `OCTO_ADAPTER__MCPSERVERALLOWLIST` with exactly this value (an older adapter chart that does not render it included). **Empty (default): no MCP token leaves the adapters** - the shipped System.Ai.Knowledge `McpToolCall@1` pipelines fail, and `LlmQuery@1` / `AnthropicAiQuery@1` nodes with an MCP identity run without MCP tools. Set it per cluster in the values of the operator release (not in the values file the octo-mesh release shares, whose gate-key-scan refuses the key), never as a chart default. Anything but a string, and an `mcpServerAllowList` key anywhere else in the values, fails the render; the adapter checks the entries (https only, plain http only on loopback). |

How many workload commands (helm deploy, undeploy, scale) of different releases the operator runs at the same time; commands of one release always run one after the other. With a value above 1 one slot is kept for the workloads of new deployment sites, so other commands use value-1 slots. `1` runs every command one after the other, the behaviour before AB#10423: it is the per-cluster rollback lever. A whole number from 1 to 64; anything else fails the render. `null` renders nothing and the operator keeps its own default (4). The first upgrade to this chart adds the variable to the operator pod spec; changing the value restarts the operator pod. Needs an operator with AB#10423; older operators ignore the variable.

The three `operator.runtimeReadGuard*` values stay empty in the chart: set them only in the cluster values. Setting or changing any of them changes the desired state of every workload, so each workload of the cluster redeploys once. A `readguard` key anywhere else in the values (for example `runtimeReadGuard.mode` copied from the octo-mesh chart) fails the render.

### Cluster default of the LLM gateway (AB#8452)

| Value | Default | Environment variable |
|---|---|---|
| `operator.llmGatewayUrl` | `""` | `OPERATOR__LLMGATEWAYURL` (rendered only when set) |
| `operator.assetRepositoryServiceUri` | `""` | `OPERATOR__ASSETREPOSITORYSERVICEURI` (rendered only when set; AB#9563: projected as `assetRepositoryServiceUri`, the mesh adapter then deploys pipelines through `Pipeline.Deploy-1`; not an absolute http(s) URL without user info, query or fragment fails the render; plain http only to a cluster-internal host `<service>.<namespace>.svc.cluster.local` (no bare service name, no short `*.svc` name, they can resolve off-cluster through the DNS search domains; residual risk the URL cannot close: every name with fewer than `ndots` (5) dots, `<service>.<namespace>.svc.cluster.local` included, is first tried with the search domains of the pod and the node, also for an existing Service, so a search domain with a wildcard record can answer before the cluster DNS; an ExternalName Service under that name points at an external host. Prefer https; a cluster domain other than `cluster.local` needs https), a public host needs https because the adapter sends its service-account token there; the host is a name or IPv4 of letters, digits, `.` and `-` with an optional numeric port; the error never prints the value; setting or changing it redeploys every workload on the cluster once) |

The operator projects the value into every workload's Helm values as `llmGatewayUrl`. The mesh adapter chart renders it as `OCTO_ADAPTER__LLMGATEWAYURL`, the address `AnthropicAiQuery@1` with `keySource: Central` sends its model calls to. It is the lowest value layer: a per-adapter ValueOverride with Path `llmGatewayUrl` still wins, so existing overrides keep working. Set it only on a cluster whose central-key gateway is open; empty renders nothing and the central-key path fails closed as before. Anything but an absolute `http(s)` URL without user info, query or fragment (the form the adapter accepts) fails the render. Setting or changing it changes the desired state of every workload on the cluster, so the next reconciliation redeploys each of them once. A running adapter gets the value with its next deploy, not at once.

### Running multiple operators on one cluster (edge devices)

When deploying multiple operator instances onto the same Kubernetes cluster — typically one per target communication controller on an edge device — each instance must be isolated to its own namespace. Otherwise all operators watch every `DeploymentSite` CR cluster-wide and race on reconciliation.

Two values switch the chart from cluster-wide to namespace-scoped mode:

| Value | Default | Namespace-scoped mode |
|-------|---------|------------------------|
| `rbac.scope` | `cluster` | `namespace` — emits `Role` + `RoleBinding` in `.Release.Namespace` instead of `ClusterRole` + `ClusterRoleBinding` |
| `operator.watchNamespace` | _(empty — watch all)_ | namespace name — sets `OPERATOR__WATCHNAMESPACE`, restricting the CR watcher to that namespace |

Example: install one operator per target cluster, each into its own namespace:

```bash
helm install --namespace octo-mesh-test-2 --create-namespace \
  --set rbac.scope=namespace \
  --set operator.watchNamespace=octo-mesh-test-2 \
  octo-mesh-op-test-2 ./octo-mesh-communication-operator/

helm install --namespace octo-mesh-prod-1 --create-namespace \
  --set rbac.scope=namespace \
  --set operator.watchNamespace=octo-mesh-prod-1 \
  octo-mesh-op-prod-1 ./octo-mesh-communication-operator/
```

The two operators stay completely isolated — their RBAC reaches only their own namespace and names only their own ServiceAccount, and the watcher only sees `DeploymentSite` CRs in that namespace.

### Install Schema Provider

Schema Provider is a small container that provides construction kit schema files as a Web API.

### Create a value file to configure Schema Provider
See the [values.yaml](src/octo-mesh-schema-provider/values.yaml) file for configuration options.
Examples are available in the [example's](src/examples) directory.

### Render octo-mesh-schema-provider chart template locally and display the output

```bash
helm template --namespace octo --values schema-provider-sample.yaml schema-provider ../octo-mesh-schema-provider
```
## Release downtime of the Recreate services (identity, asset repository, bot, communication, platform services)

These services run with `recreateStrategy: true` (`strategy: Recreate`) because their command consumers declare
fixed-name **exclusive** RabbitMQ queues (`AddCommandConsumer`, `Temporary = true`): a second pod cannot declare the
queue while the old one holds it (`RESOURCE_LOCKED 405`), so a RollingUpdate or a second replica deadlocks
(reproduced on test-2, AB#6592). They are therefore down from the moment the old pod stops until the new pod is Ready.
Until the event hub no longer needs exclusive command queues, the chart shortens that window:

- **Image pre-pull** (`services.<key>.prePull.enabled`, default `false`): renders a DaemonSet `<service>-pre-pull`
  that pulls the service image onto every node (init container `/bin/true` + pause container). It only helps when
  it is rolled **before** the Deployment. The CD template `octo-mesh-deployment/pipelines/templates/helm-deploy-octo-mesh.yml`
  does that automatically: it renders `templates/pre-pull-daemonset.yaml`, applies it, waits for the DaemonSet rollout
  and only then runs `helm upgrade`. A cluster opts in through its values file, nothing else changes. Optional per
  service: `prePull.nodeSelector`, `prePull.tolerations`, `prePull.maxUnavailable` (default `100%`).
- **Faster Ready detection**: startup probe every 2 s (300 tries = the former 600 s budget) and readiness probe
  every 3 s with 10 failures (30 s tolerance as before) instead of 5 s / 10 s.

- **Progress deadline** (`services.<key>.progressDeadlineSeconds`, default unset, AB#11825): renders
  `spec.progressDeadlineSeconds` on that service's Deployment only when it is set, a whole number of seconds from 1
  to 3600 (anything else fails the render; `null` = unset). Unset, Kubernetes keeps its default of 600 s, and a
  rollout whose pod needs longer to become Ready (a slow tenant initialization keeps `/healthz/ready` at 503) is
  reported as `Progress deadline exceeded`, which fails `helm upgrade --wait` and `kubectl rollout status` although
  the pod becomes Ready later. Set it above the time a slow but healthy start needs, and keep the helm `--timeout`
  of the CD at or above it.

The application start itself is not shortened by the chart: the shared startup initialisation
(`DefaultConfigurationInitializationService` in `octo-common-services`) checks CK model upgrades, migrations and
bootstrap blueprints for every tenant before the host starts listening, so the time grows with the number of tenants.

Render tests (no cluster needed): `src/octo-mesh/tests/render-tests.sh`.
