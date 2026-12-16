# Organization Control — Roadmap

Execution tracker for this repository only. Architecture lives in
`scnehaux-architecture`; nothing here overrides a SAD, an ADR, or a standard.

Week numbers are relative to the first build week, not calendar dates.

## Position in the build order

**This is the repository with the most buildable surface and the fewest blockers.**
It touches Keycloak nowhere, so no proof-of-concept answer gates any of it. Its only
cross-repository dependency is `foundation-platform`, which lands first.

## Design status

Each design's version is in its own `doc_meta` and is not repeated here, because a copy of it
went stale on every change.

| TDD | Subject | Status |
| :-- | :-- | :-- |
| `TDD-organization-control-001` | Tenant isolation, Row-Level Security, and grant derivation | approved |
| `TDD-organization-control-002` | Membership authority, revocation, projection publication | approved |
| `TDD-organization-control-003` | Organization, Tenant, and Workspace lifecycle | approved |
| `TDD-organization-control-004` | Invitation, onboarding correlation, and offboarding obligations | approved |
| `TDD-organization-control-005` | Dead-letter resolution, scope and limits | approved |

**No design now contradicts another, and none contradicts the implementation.** Every
departure Weeks 1 and 2 recorded has been folded back into the design that was wrong, with
the reasoning kept rather than summarised away — the sections below still name what changed
so the history is readable, and the designs are the current statement. Five disagreements
were closed:

| Was | Resolved by |
| :-- | :-- |
| `operation.offboarding_obligation` declared without `tenant_id` in 004, while 001 requires one on every table in an RLS schema | 004 §"Why the obligation carries `tenant_id`": the column, the composite foreign key that keeps the copy honest, and the `UNIQUE (tenant_id, offboarding_id)` on the parent it needs |
| The retirement event named `tenant.offboarding.retired` in 004 and `tenant.lifecycle.retired` in 003 | 003's name, in both documents. An event type says what happened to which aggregate; the cause is carried by the correlation identifier |
| `tenant_security_version` and `workspace_tenant_scope_unique` each declared by both 002 and 003 | 003 is the sole declaring authority, stated in its §Purpose. 002 records the dependency in a table instead |
| 002 §Revocation incremented `tenant_security_version` when "the revocation is tenant-wide", contradicting its own §Data Model and 003's increment table | Removed. A Membership revocation reads the version and carries it. 002 explains why incrementing it would make one person's revocation invalidate every cached context in the Tenant |
| 001 wrote both binding signatures as `fn func(pgx.Tx) error` against `*Pool` | 001 §"The Single Binding Path": `db.Tx`, the two distinct pool types, and why the binding is `set_config(..., true)` rather than literal `SET LOCAL` |

Three implementation decisions the designs had not stated are now stated in them: restore
clears `suspended_at`, every Tenant transition is provider-scoped and why, and the
provisioning transitions publish nothing by design.

A sixth disagreement was closed in the governance repository, because it was not local to
this one. 001 and 002 sat below `1.0.0` while carrying `status: approved`: Semantic
Versioning, which GDC-000 §2.6 mandates, reserves major version zero for initial
development where anything may change, and `approved` means approved for implementation.
An implementer reading 0.4.0 was told the contract may move underneath their code while
the same document's status told them it would not — and code was already written against
both. Both are now `1.0.0`, along with the four other designs across `identity-control`
and `identity-kernel` that carried the same contradiction.

GDC-000 §2.6 states the rule as item 6, the Baseline Stability Mandate, and the
`approved_version_not_stable` fitness function enforces it, so a baseline status at major
version zero now fails CI rather than waiting to be noticed. `chartered`, `draft`, and
`proposed` are deliberately left free to sit at `0.y.z` — twelve chartered SADs are
correctly there, and a rule that moved them would destroy the signal it exists to protect.

**The design gate is therefore met:** all four designs at `1.0.0`, all four
non-contradicting, all four passing the governance linter.

Design 003 closed the gap that blocked the first migration. Design 002 writes a
composite foreign key against `workspace.workspace (tenant_id, workspace_id)` and carries
`tenant_security_version` in every Membership event; 003 supplies both tables, both state
machines, the `UNIQUE` constraint that composite key depends on, and the authoritative list
of which transitions move the security version.

## Week 1 · Database and isolation

Atlas migrations under ADR-GLB-004 and STD-GLB-002, run by `organization_migrator`.

- ✅ Schemas `organization`, `tenant`, `workspace`, `membership`, `invitation`,
  `operation`, `projection`, plus `platform` from the shared module
- ✅ `membership.membership` with the composite foreign key and the partial unique index
- ✅ `tenant_security_version` and `membership_version`
- ✅ Row-Level Security: enabled and forced, tenant and provider policies, `WITH CHECK`
  mirroring `USING`
- ✅ `organization_rt` and `organization_provider_rt`, neither owning a table nor holding
  `SUPERUSER`, `BYPASSRLS`, `CREATEROLE`, or `LOGIN`; asserted against the catalog in CI
- ✅ `db.WithTenantScope` and `db.WithProviderScope` as the only paths that set scope

**Exit:** cross-tenant denial proven by tests executed as `organization_rt`; an unset
binding raises an error rather than returning an empty set; `SET LOCAL app.` appears in
no package other than `db`.

**Met.** Twelve assertions run as the runtime login roles rather than on an
owning connection, which is what `TDD-organization-control-001` requires and what makes them
evidence: a read bound to Tenant A sees none of Tenant B and exactly one Tenant row, an insert
carrying another Tenant's identifier is refused by `WITH CHECK`, an update cannot move a row
across Tenants, an unbound query raises rather than returning empty, and a second transaction
on the same pooled connection raises — proving `SET LOCAL` reverted.

Verified non-vacuous. Removing `FORCE` from one table failed the structural assertion; dropping
one policy failed both it and the read assertion. Re-running `-stage=post` restored them, which
also demonstrates the stage is self-healing.

The third clause was open at the end of Week 1 because `db.WithTenantScope` did not exist yet. The
binding was issued inline by the isolation suite, which is honest for a test of the policy and is
not the production path. Week 2 closed it: it added the two functions and the architecture test that
`SET LOCAL app.` appears nowhere else (see Week 2 below). Kept as history.

### What building it found

| Finding | Consequence |
| :-- | :-- |
| `operation.offboarding_obligation` carries no `tenant_id` in `TDD-organization-control-004`, while `TDD-001` requires one on every table in an RLS schema and has its test reject a table without one | The two designs contradict each other, and the rule wins: RLS evaluates a predicate per row and cannot follow a join, so a policy on the parent protects nothing here. `tenant_id` is denormalized onto the child, and a composite foreign key to `(tenant_id, offboarding_id)` on the parent keeps the copy honest — a row cannot claim a Tenant its offboarding does not belong to. Recorded as a departure below |
| Atlas rejects a multi-schema HCL source against a schema-scoped dev URL | identity-control bounds Atlas with one `search_path`; this service cannot. Both URLs are database-scoped and `atlas.hcl` bounds the scope with `schemas` and `exclude` instead |
| Neither `schemas` nor `exclude` prevented `DROP SCHEMA "public" CASCADE` | The same plan identity-control produced, for the same reason: in database scope an existing schema absent from the source reads as drift. `public` is now declared and managed empty, which is both true and useful — a table appearing there is drift, and Atlas reports it |
| Atlas refuses to apply against a database it considers unclean, and `exclude` does not affect that check | The pipeline order differs from identity-control's. Roles are cluster objects so creating them leaves the database clean; Atlas runs second; the `platform` schema is applied third rather than first, because it would otherwise make the database unclean before Atlas ever ran |
| The `tenant_security_version` column and the `workspace_tenant_scope_unique` constraint are each declared in two TDDs | Applied as SQL in the order the designs state, the second declaration fails. The declarative schema resolves it by construction — each is declared once in `schema.hcl` — and the duplication is recorded here rather than silently deduplicated |

### Departures from the designs — Week 1, now folded back in

Both were resolved in the designs on 2026-08-23. Kept here because the reasoning is the
part worth keeping, and because a reader comparing an older design version to this code
needs to know which way the disagreement went.

**`WithTenantScope` and `WithProviderScope` carry `db.Tx`, not `pgx.Tx`.**
`TDD-organization-control-001` v0.1.0 wrote both signatures as `fn func(pgx.Tx) error`.
`arch.json` denies this repository any import of pgx, and foundation-platform's db package
exists so a driver type never reaches a domain signature — replacing the driver is then one
module's change rather than every consumer's. The disagreement was the type name and never
the shape. **Design corrected in v0.2.0**, which also records the two distinct pool types and
why the binding is issued as `set_config(..., true)` rather than as literal `SET LOCAL`.

**`operation.offboarding_obligation` carries `tenant_id`.**
`TDD-organization-control-004` v1.1.0 declared it without one. Adding it was the smaller
change: the alternatives were to exclude the table from the RLS set, which
`TDD-organization-control-001` explicitly refuses, or to leave it in an RLS schema
unprotected, which is the failure that design exists to prevent. The composite foreign key
is what makes the denormalized column safe rather than a second source of truth.
**Design corrected in v1.2.0**, including the `UNIQUE (tenant_id, offboarding_id)` on the
parent that the composite key requires.

## Week 2 · Authority and revocation

- ✅ Membership state machine, refusing every transition outside the diagram
- ✅ Revocation transaction: status, version increments, and the priority outbox append in
  one commit
- ✅ Suspend, restore, and their events
- ✅ Tenant suspension incrementing `tenant_security_version` — and restore incrementing it too
- ✅ Accepted timestamp on every acknowledgement
- ✅ `db.WithTenantScope` / `db.WithProviderScope` as the only paths that bind scope, with the
  architecture test that `SET LOCAL app.` appears nowhere else — the clause Week 1 left open

**Exit:** injecting a failure after the status change and before the outbox append rolls
back both; `membership_version` never decreases.

**Met, and asserted by failing inside the window it protects.** Both services carry a
`beforeAppend` seam that is nil outside tests. With a failure injected there, the Membership
revocation leaves the status, `membership_version`, and the outbox exactly as they were, and
the Tenant suspension leaves the status, `version`, and `tenant_security_version` unchanged
with no row in `platform.outbox`. Each test then removes the injection and repeats the
transition, so the rollback is shown to have left the row usable rather than merely unchanged
— a row left locked or half-written would pass the first half of that assertion.

`membership_version` is walked across grant → suspend → restore → revoke and asserted to
increase at every step, with one event per transition on one aggregate. The increment is
`membership_version = membership_version + 1` in the same statement as the status change
rather than a value computed in Go, so two concurrent transitions cannot both write the
version they read.

Both suites connect as `organization_app` and `organization_provider_app` — login roles
inheriting the runtime roles — never as the owner. On an owning connection the cross-Tenant
assertions would pass while proving nothing.

### What building Week 2 found

| Finding | Consequence |
| :-- | :-- |
| `TDD-organization-control-003` names the retirement event `...tenant.lifecycle.retired`; `TDD-organization-control-004` names the same fact `...tenant.offboarding.retired` | The 003 name is used. An event type says what happened to which aggregate; naming it after the process that caused it gives one fact two types depending on how it arose, and the cause is already carried by the correlation identifier. Recorded as a departure below |
| Tenant retirement increments `tenant_security_version` and its event is *not* on the priority lane | Consistent, and it reads like an oversight, so there is a test named after it. The only way into `retired` is from `offboarding`, which already published a priority event and already froze context — by the time a Tenant retires there is no access left to withdraw. What is enforced instead is that the lane agrees with the event's own classification: a name containing `security` and a standard-lane append cannot coexist |
| `organization_rt` holds no `SELECT` on `organization.organization`, so the activation precondition on the sponsoring Organization is not evaluable on a tenant-scoped connection | `TenantService` binds to the provider pool. This is not a convenience: it is the only binding under which the checks `TDD-organization-control-003` §"Tenant Activation" requires can run, and it brings the mandatory reason and recorded evidence with it |
| `event.ParseSource` requires an absolute-path URI reference; `"scnehaux/organization-control"` is rejected | The source is `/systems/organization-control`, declared once in `internal/system` rather than per publishing package. A duplicated system identity fails no compiler — it surfaces as two sources in a consumer's stream for one system |
| Two Tenant transitions publish the same event type | Deliberate, per 003 §"Published Events": `tenant.security.suspended` is the security *consequence*, emitted for `active → suspended` and for either entry into `offboarding`. The payload carries the status, so a consumer that must tell them apart still can. The Membership suite's "one event type per action" assertion is therefore not repeated for Tenant |

### Deliberately not exposed yet

The Tenant state machine is whole — every transition in the 003 diagram is in the table, and
a test walks the full cross product of actions and states. `TenantService` exposes three of
them: `Activate`, `Suspend`, `Restore`.

`begin-offboarding` and `retire` are transitions here and commands elsewhere.
`TDD-organization-control-004` assigns both to `OffboardingService`: each is a stage of a
process that also creates an `operation.offboarding` row, raises obligations across domains,
and — for the freeze — suspends every Membership in the Tenant. A version of either that
moved only the Tenant row would look complete and leave access running, so `arch.json` gives
`internal/tenant` no edge to `internal/membership` and the commands wait for the package that
owns the rest of the work.

`provision` and `fail` are the provisioning-correlation transitions and publish nothing. That
silence is a declared set rather than an absent map key, and a test asserts an action cannot
be in neither: no context exists to invalidate before a Tenant has ever been active, and no
consumer projects a Tenant that has never existed to it.

### Departures from the designs — Week 2, now folded back in

All four were resolved in the designs on 2026-08-23, in the same pass as the Week 1 pair.

**The retirement event is `com.scnehaux.organization.tenant.lifecycle.retired`.** The two
designs disagreed; the reasoning is in the finding above and beside the table in
`internal/tenant/state.go`. **004 corrected in v1.2.0**, which also records why retirement
increments the security version and still travels the standard lane.

**A Membership revocation reads `tenant_security_version` and does not increment it.** 002
v0.3.0 incremented it "if the revocation is tenant-wide", contradicting its own §Data Model
and 003's increment table. The phrase was ambiguous in a way that mattered: a *Tenant-wide
Membership* is one scoped to the Tenant rather than to a Workspace, which is a property of
one relationship and not a Tenant-wide event. Incrementing on it would make one person's
revocation invalidate every cached context for every Principal in the Tenant, and in a busy
Tenant the counter would move constantly — which destroys what a cheap staleness test is
for. **Design corrected in v0.4.0.**

**`suspended_at` is cleared on restore.** Neither design said. The column records when the
*current* suspension began, and left populated it would make a restored Tenant
indistinguishable from a suspended one to every report and alert that filters on it — which
is the reading someone will take, because a non-null timestamp named `suspended_at` says the
Tenant is suspended. The history of past suspensions belongs to the event stream, which is
the record that is supposed to be append-only. **Stated in 003 v1.2.0** §Data Model.

**Every Tenant mutation requires the `version` the caller was shown, and every one is
provider-scoped.** 003 §"API / Interface" stated the version rule for the HTTP surface only;
it is enforced in the service, so the check cannot be bypassed by a second caller of the same
method. The provider binding is forced rather than chosen: `organization_rt` holds no `SELECT`
on `organization.organization`, so the activation precondition on the sponsoring Organization
is not evaluable on a tenant-scoped connection at all. **Both stated in 003 v1.2.0**, along
with the check order and the evidence obligations the provider path carries.

## Week 3 · Projection publication

- ✅ `projection.consumer` registry with declared freshness and stale behavior
- ✅ Snapshot generation, high-water mark, paging, admission control
- ✅ The projection routes — `POST /v1/projections/snapshot`, `POST /v1/projections/reconcile`
  and `GET /v1/projections/consumers/{consumer_id}` for consumer status, served since the
  Week 4 composition root (TDD-organization-control-002 §API / Interface). The snapshot route is a `POST`
  at that path, not the `GET .../organization/snapshot` first planned here. identity-control
  calls it, and `deploy-dev`'s wiring job proves the call across the stacks
- ✅ Bootstrap contract: a cursor without a snapshot mark is refused
- ✅ Reconciliation comparing authority against reported projection state

**Exit:** a consumer that has not registered receives no projection; a snapshot plus the
events after its mark reconstruct the authoritative set with no gap and no duplicate.

**Met, with one clause of the contract corrected rather than satisfied as written.** Twelve
assertions run as `organization_provider_app`. An unregistered consumer is refused with
`ErrNotRegistered` and a registered one is served, so the refusal is the registration check
rather than a broken snapshot. A progress report before any snapshot is refused, and accepted
immediately after `Bootstrap`. Keyset paging returns every seeded row exactly once, every page
of one snapshot carries the same mark, and continuing without carrying that mark is refused
rather than served with a fresh one.

Each page is read in a read-only `REPEATABLE READ` transaction with the mark taken in the same
transaction as the rows. Under `READ COMMITTED` each statement takes its own snapshot, so a
mutation committing between the two reads would produce rows that omit a Membership and a mark
claiming its event was already represented.

### What building it found

| Finding | Consequence |
| :-- | :-- |
| The bootstrap contract's "events at or below the mark are acknowledged as already represented by the snapshot" is unsound | `platform.outbox.sequence` is allocated by `nextval` at INSERT, not at COMMIT, so a transaction can hold sequence 103 while a later one takes 104 and commits first. A snapshot in that window reports mark 104 and cannot see the row at 103 — nor its Membership, same transaction. Discarding at the mark drops the only event that would ever deliver it, and nothing reports the loss. `TestAMutationInFlightDuringASnapshotIsNotSilentlyLost` holds a transaction open across a snapshot and reproduces it: mark 104, held sequence 103, row absent. TDD-002 v1.1.0 amends step 4 — the consumer applies every buffered event and decides by version comparison, which is the rule this design already stated everywhere else |
| `projection.consumer` had no column to hold a snapshot mark, while the bootstrap contract required refusing a report without one | The rule had nowhere to read from. `snapshot_mark BIGINT` added to `schema.hcl` and to TDD-002; the migration is `20260826071822_add_projection_snapshot_mark.sql` |
| `com.scnehaux.organization.projection.reconciled` has five segments; `event.ParseType` requires six or seven and reserves the fifth for the event's class | The design's name could not express a classification at all. Now `...projection.repair.reconciled`. `repair` and not `security`, because the fifth segment routes the dispatch lane and a large sweep on the reserved lane would delay the live revocations it exists for |
| `SET TRANSACTION ISOLATION LEVEL` is refused once any statement has run, and the scope binding is a statement | The snapshot variant had to live in `internal/db` so isolation is set before the binding. `WithProviderSnapshot` also declares `READ ONLY`: a read-only transaction cannot take the mark and then write below it |
| `db.Pool` exposes only `InTx`, and `arch.json` denies this repository the driver | Holding a transaction open across a snapshot needs a goroutine and two channels in the test. That is the correct trade — the one thing this test needs is the one thing production code must never do |
| A snapshot mark of `0` is legitimate and indistinguishable from an omitted field on an `int64` | `SnapshotRequest.Mark` is a `*int64`. With a plain value, the second page of the first snapshot a deployment ever takes would be refused |

### Departures from the designs, recorded in Week 3

**The high-water mark is a progress coordinate, not a discard boundary.** Reasoning above and
in TDD-002 §"Why the mark is not a discard boundary". Making the mark exact would take
transaction-id arithmetic against the snapshot's `xmin` or a lock serialising every outbox
append against every snapshot; the second buys a property nothing needs, at the price of a
global serialisation point on the mutation path.

**Reconciliation publishes one event per sweep, on a fresh aggregate.** A finding-per-event
stream would let a consumer apply half a sweep and report itself reconciled. The aggregate is
per sweep rather than derived from the consumer name, so sweeps for one consumer are not
partition-ordered — ordering is carried by `mark` in the payload, the same rule that governs
every other event here. Ordering nothing relies on is a constraint to maintain, not a
guarantee to gain.

**Findings are sorted, security first.** Go randomises map iteration deliberately, so an
unsorted result would make two sweeps over identical state return different output — which
breaks the idempotence this design requires and makes a diff of two runs meaningless.

## Week 4 · Lifecycle and offboarding

- ✅ Organization, Tenant, and Workspace command surfaces — the services, their state machines,
  and their HTTP routes, served since the composition root below
- ✅ Invitation intent, expiry, and identity-onboarding correlation
- ✅ Offboarding: access freeze, obligation tracking, staged retirement
- ✅ Provider administration paths with reason, approval, and evidence — every cross-Tenant
  path runs through `db.WithProviderScope`, which refuses a blank reason and refuses to
  proceed when the access record cannot be written
- ✅ `:verify` with its rate signal — the service, the measurement, and the routes
- ✅ Composition root and the HTTP surface — `cmd/organization-control` listens, and
  `internal/httpapi` routes 53 endpoints: 50 authenticated, one anonymous, two probes
- ✅ Tenant intake and the `ProvisioningCoordinator` — `POST /v1/tenants` creates a Tenant
  in `requested`, records its desired provisioning state, and publishes it in one
  transaction; the coordinator owns the three transitions between `requested` and
  `provisioning` and correlates the realized status back by correlation identifier

**Exit:** offboarding is resumable and infers completion from no single response;
`:verify` call rate is measured per consumer.

**Both met at the service layer.** Resumability is asserted by failing between a stage's work
and the column that records it: the stage does not move, the timestamp stays null, no event is
published, and the retry succeeds — then a second advance from a stage that has moved on is
refused. Completion comes from the obligation registry and from a recorded deprovisioning
outcome, never from one response: `unresolved` and `failed` both hold retirement, and they are
distinguished because an operator waits on one and investigates the other. The `:verify` rate is
per consumer and per interval, with the numerator counted here and the denominator arriving in
the consumer's own progress report.

**There is now a running service.** `cmd/organization-control` opens two pools as two login roles,
builds the ten services and the privileged-access recorder, and serves three muxes: probes with no
authentication, one anonymous route, and the authenticated API behind scope resolution. Verified by
running it rather than by reading it — `/healthz` and `/readyz` answer 200 with no credential, an
unauthenticated `POST /v1/memberships` answers 401, and `POST /v1/invitations/lookup` answers 200
with a body identical for two different tokens and 400 for a malformed one.

**The Tenant lifecycle is now whole.** `internal/tenant` declared `requested`, `provisioning`,
`failed` and the `provision` and `fail` transitions, and `Service` exposed only `Activate`,
`Suspend`, and `Restore` — so the front half of the state machine was reachable in `Resolve` and
unreachable in practice, which is why `tenant.lifecycle.requested` was declared and never
published. `Service.Request` and `Coordinator` close it, and the path is asserted end to end:
intake → dispatch → realized → activation, with two events published across the whole of it.

**What is not done, stated plainly:**

- ~~**`Idempotency-Key` is honoured but not yet required.**~~ Required on every command from
  2026-10-07 (backlog item 34, TDD-organization-control-003 1.10.0 §The `Idempotency-Key` Is
  Required on Commands).
- ~~**The response is recorded after the domain transaction, not inside it.**~~ Recorded inside it
  from 2026-10-07 for every command whose effect commits in one transaction (TDD-organization-control-003
  1.11.0 §The Response Is Recorded with the Effect). No `Within` variants were needed. The handler puts
  a renderer in the context (`httpapi.answer`), the service hands its result to `db.Respond` as the
  last step of its transaction, and the claim, the effect and the response commit together. A process
  dying between the commit and the reply now leaves a key a retry replays. Three commands span several
  transactions and keep the old window, each named with its reason in `internal/httpapi/commands_test.go`:
  batch execution, the offboarding freeze batch and the offboarding cancellation. A fourth, consumer
  retirement, answers 204 with no body to record.
- ~~Request validation happens inside the domain transaction.~~ Audited 2026-10-07: every command
  already refused a malformed request before opening a transaction, except a Membership grant, whose
  checks ran inside `GrantWithin`. `Grant` now runs them first (`TestAMalformedCommandOpensNoTransaction`).
  The checks left inside a transaction depend on stored state or the database clock: a resumed batch's
  `fail_on_errors`, and a waiver's expiry.

The invitation flow closed the second-to-last item. Its exit property is SAD-004 §5.5 — Membership
activates on the join of two independent facts and neither alone activates anything — and the suite
takes that sentence apart: a valid token presented before verification is refused, a verification
for an identifier other than the invited one is refused, a verification correlated to no invitation
is refused, and only both together produce a Membership. Failure injected between the invitation's
state change and the grant rolls back both, and the retry succeeds.

### Where the designs and the implementation disagree — audited 2026-08-28

Checked mechanically rather than asserted: every `com.scnehaux.*` event type in the designs
against every one in the code, every `internal/*` package the designs name against the packages
on disk, and every column the designs declare against `schema.hcl`.

| Finding | Resolution |
| :-- | :-- |
| Three events published by code and declared by no design: `organization.registry.restored`, `workspace.lifecycle.restored`, `tenant.offboarding.released` | Added to the Published Events lists in 003 and 004 with the reasoning. A consumer reading the design would not have known to expect them, which is the whole purpose of that list |
| Four events declared and not published: three `membership.invitation.*`, and `tenant.lifecycle.requested` | All four now published. The three invitation events came with the invitation flow; `tenant.lifecycle.requested` came with Tenant intake, where it doubles as the desired-state publication — no event drift remains in either direction |
| `internal/db`, `internal/controldb`, and `internal/system` exist and appeared in no component table | Added to TDD-001 §"Packages". A reader who met `TenantPool` in a service signature had no design that mentioned it |
| `internal/invitation` named by 004 and absent from disk | Built since, with the invitation flow (Week 4 above) |
| Every schema column the designs declare | Present in `schema.hcl`; no drift |

### What building the HTTP surface found

Four defects, each of which would have shipped as something that looked like it worked.

| Finding | Resolution |
| :-- | :-- |
| **`db.PrivilegedRecorder` had no implementation.** The interface makes a recorder a mandatory argument to `NewProviderPool`, which reads as an enforced control — but every implementation in the repository was a test fake that discarded its argument. PAD-PLT-002 §3.3 invariant 22 was satisfied by the type system and by nothing that survived a restart | `internal/access` writes `audit.privileged_access` in its own transaction, so evidence survives a domain rollback. Asserted against the engine as the provider login role |
| **Every validation failure was an unclassified 500.** The services returned bare `errors.New` for a missing field, so a caller who omitted `provenance` was told the service was broken rather than that the request was | An `ErrInvalid` sentinel per package, 54 sites wrapped. Constructor guards and stored-value decoders deliberately keep their 500s: those are a process built wrong and a row that should not exist |
| **The provider role could rewrite and delete its own audit trail.** `grants.sql` grants DML on every table in every owned schema, which on the evidence table hands the role being audited the ability to amend the evidence | `REVOKE SELECT, UPDATE, DELETE` on `audit` from `organization_provider_rt`, leaving INSERT. Found by querying `has_table_privilege` after the first clean deploy, not by reading the file |
| **The composition root would not have started.** `verify.New` refuses to build without a `ClaimRequirement`, and the first version of `main.go` passed none | `httpapi.Requirement` applies the same function the middleware uses to build the caller, so the verifier and the mapper cannot drift apart |

A fifth was caught by an existing control rather than by me: the evidence table was first written into
`operation`, and `-stage=post` refused the deploy because `rls.sql` checks that every table in an RLS
schema carries a non-nullable `tenant_id`. The rule's own hint prescribed the fix — a table that is
not tenant-scoped belongs in a schema outside the RLS set — so the table moved to a new `audit`
schema rather than the invariant growing a carve-out. That check had never fired before.

### What building the provisioning path found

One live defect and four places where the design stops short of what an implementation has to decide.
All five were recorded rather than resolved quietly, because four of them are design amendments. The
four are in TDD-organization-control-003 from 1.13.0 (2026-10-09).

| Finding | Resolution |
| :-- | :-- |
| **`unresolved` was never produced by any code.** `internal/offboarding` refuses retirement on an unresolved deprovisioning — SAD-004 §7.5, because a timeout is not proof the target did nothing — and nothing in the repository could ever set the state. The gate was correct, tested against a hand-written row, and unreachable in production | `Coordinator.SweepUnresolved` ages unanswered requests in **both** directions, since the timeout is a property of the correlation table rather than of one flow. The offboarding gate is now reachable by the mechanism that is supposed to reach it |
| **The design's API list names no provisioning-correlation route**, while requiring realized-status correlation and giving this service no inbound transport but HTTP | Four routes added, mirroring `POST /v1/offboardings/{id}/deprovisioning`, which already reports the other direction's outcome. All four are on the authenticated provider surface: a callback exempted for an external system's convenience would let anyone holding a correlation identifier declare a Tenant's boundary built, and activation reads exactly that statement |
| **The machine has no `requested -> failed` edge**, but a provisioning system can refuse before the dispatch was recorded | The refusal walks the declared path, `provision` then `fail`, which is safe precisely because both are silent and neither increments the security version. Adding the missing edge would have been the smaller diff and the larger change: the machine is asserted as one table, and an edge added for one caller is inherited by every other |
| **The shared `Payload` cannot carry a desired profile**, and `tenant.lifecycle.requested` is the desired-state publication — the event by which the external system learns what to build | `RequestedPayload` embeds `Payload` so the five common fields are unchanged for any consumer projecting Tenants, and adds the profile, the region, and the two correlation identifiers. Widening the shared payload instead would have made every lifecycle event carry an empty display name |
| **"Match by correlation identifier" does not say what happens when it matches two Tenants**, which it does whenever one call creates two | Refused as ambiguous rather than resolved by taking the most recent. Resolving the newest would silently mark the wrong Tenant's boundary as built |

**The design amendments this implied are made** (TDD-003 1.13.0): the four provisioning routes in
§"API / Interface", the `requested -> failed` answer in §"Tenant State Machine", the desired-state
payload in §"Published Events", and the ambiguous-correlation rule in §"Provisioning Correlation".

### What wiring idempotency found

| Finding | Resolution |
| :-- | :-- |
| **The claim had nowhere correct to live in the obvious design.** A middleware can only claim in a transaction of its own, which commits separately — so a key held by a mutation that then rolled back refuses every retry of a request that never happened, and says "already in progress" while doing it | The claim travels in the context and is made by `internal/db` inside the scoped transaction every service already opens. The services never see it, which is what stops one being written without honouring it. Proven by moving the claim out and watching `TestAFailedMutationReleasesItsKey` fail with exactly that message |
| **`Complete` needs the HTTP response, which the service layer does not have.** The two halves of one guarantee sit in two layers | The claim is transactional and the completion is not. Documented as a window rather than hidden: a crash in between refuses later retries instead of replaying them, and the mutation still happened once. The alternative was a `Within` variant on thirty methods |
| **A replay is not byte-identical.** `platform.idempotency_key.response_body` is `jsonb`, so PostgreSQL sorts object keys and drops whitespace | Asserted semantically rather than by bytes, and stated in the README. Changing the column to `text` to make a byte comparison pass would trade the store's rejection of a malformed document for a guarantee no client should rely on |
| **The two conflicts were first mapped to `VersionConflict`**, whose title is "The record changed since it was read" — false for a reused key, and it points the caller at re-reading the resource, which is the wrong fix | foundation-platform already declares `IdempotencyKeyConflict` and `RequestInProgress`. Found by reading the response body in the by-hand walkthrough rather than by reading the mapping table |
| **One request can open two scoped transactions.** `internal/invitation` binds a tenant pool and a provider pool, and the second claim would read its own uncommitted first claim and refuse the request as in progress | The claim carries a consumption flag: the first transaction to reach it claims, the rest skip. Asserted by `TestOneRequestOpeningTwoScopesClaimsOnce` |

## Dead-letter resolution · closed 2026-09-24

✅ **Built and proven across real processes.** `TDD-organization-control-005` is the current statement of
the design. It covers:

- **Resolution:** `REPLAYED`, only on the active consumer's `consumer_applied` receipt. `SUPERSEDED`
  was added afterwards as backlog item 1, on the same receipt for a newer version of the Membership.
- **Provider API:** replay and resolve endpoints.
- **The `organization_resolution_rt` role:** it may update only the four resolution columns, through its
  own credential.
- **Two audit records:** the attempt is written before the transaction, the outcome inside it.

The closing evidence is foundation-reference CI run 36026176642, at organization-control `7aa69d7`,
foundation-reference `3fff642`, and foundation-platform `v0.2.7` (producer) / `v0.2.6` (consumer). The
review record is `RESPONSE-7` through `RESPONSE-26` in the architecture-description workspace.

Nothing here reopens without a concrete violation of that contract. An improvement goes in the backlog
below.

## Backlog after dead-letter resolution

Ordered. None of the open items blocks this service's production gate, but each has a named
failure it prevents. The Source column gives the review record that decided the item.

✅ is built. ☑ is closed by a recorded decision not to build, with the condition that reopens it.
Item 10 lives in the identity repositories, item 11 in foundation-platform, and items 15, 16 and 18
mostly in foundation-reference. They are listed here so the whole P1 backlog reads from one table.

Items 11 to 18 were recorded as P1 in the review record but were missing from this table until
2026-09-27, when every `RESPONSE-*` was swept for P1:

- items 14 to 18 are the P1 list of the Proof A rounds, RESPONSE-7 to RESPONSE-10;
- items 11 to 13 are findings recorded during P0, RESPONSE-15 to RESPONSE-19;
- `first_failed_at` taking `now()`, P1 in RESPONSE-16 and RESPONSE-17, is tracked in
  foundation-platform's ROADMAP.

| # | Item | Why | Source |
| :-- | :-- | :-- | :-- |
| 1 | ✅ **`SUPERSEDED` resolution** | Built. A dead letter closes as `SUPERSEDED` on the active consumer's `consumer_applied` receipt for a newer version of the same Membership, with versions read from `membership.membership_event` rather than stream positions, which a replay reassigns (TDD-005 §The resolution predicate). Without it, an overtaken event could never resolve, and estate-wide debt blocked every projection-backed check permanently | RESPONSE-23, RESPONSE-24 |
| 2 | ✅ **`grantcheck`** | Built. `tools/grantcheck` derives which role runs which statement from the code, and PostgreSQL judges each one as that role: a missing grant fails on every derived path, and a grant nothing needs is reported (TDD-001 §Grant Derivation). Runs in CI, with a mutation for each direction | RESPONSE-22 |
| 2a | ✅ Narrow the `grants.sql` schema loop | Done. The loop that gave both runtime roles DML on every owned table is gone; every schema is deny by default and each grant names a table a derived statement needs. The 52 unused grants are revoked, including `DELETE` on every business table and the tenant role's ability to create Tenants. `unused-baseline.txt` is empty (TDD-001 §Roles) | grantcheck |
| 3 | ☑ `RESNAPSHOTTED` resolution: **closed by decision, not built** | Generation replacement must be built in full or not at all, and its case now has an honest path: retire the consumer, rebuild it under a new identity from a fresh snapshot, and waive the old identity's incidents (TDD-005 §Rebuilding a consumer). Not built "just to complete an older checklist". **Reopen when** a consumer cannot afford the rebuild outage | RESPONSE-13, RESPONSE-18, RESPONSE-23 |
| 4 | ✅ `WAIVED` | Done. A waiver records who, why and until when (foundation-platform v0.2.9), never touches the closure, and never clears debt. It silences the stale alert until it expires and lets the payload be disposed. It is refused for the active consumer's incident and for unattributed ones, so it can only cover a retired consumer's incident with no corrective path (TDD-005 §WAIVED) | RESPONSE-11, RESPONSE-12, RESPONSE-18 |
| 5 | ✅ Per-consumer debt attribution | Done. The dispatcher records the refusing consumer (foundation-platform v0.2.8) and the frontier counts a consumer's own dead letters plus unattributed ones; a provider reads the estate. Consumer A's debt no longer refuses consumer B, and a retired consumer's debt stops blocking its replacement (TDD-005 §Scope). Lifting the single-consumer restriction still needs item 6 | RESPONSE-11, RESPONSE-23 |
| 6 | ✅ Multi-consumer delivery | Done. Reopened 2026-10-02: the Identity Control Service is a second projection consumer (ADR-ORG-002 §5.3). foundation-platform v0.3.0 and v0.3.1 deliver one outbox to several named consumers, each with its own delivery, receipt and dead letter (ADR-GLB-018). Registration declares `event_types` and is the subscription; a change or a revival clears the snapshot mark. Retiring abandons what the consumer was owed. `consumer_single_active` is dropped. Frontier, signals and debt are per consumer, and replay, resolve and waive address a dead letter by `(event_id, consumer)`. The post stage refuses any unattributed authority-bearing dead letter (TDD-002 1.6.0 §Consumer Registry, TDD-005 2.0.0) | RESPONSE-14, RESPONSE-15, RESPONSE-23, ADR-GLB-018 |
| 7 | ✅ `platform.delivery_receipt` retention | Done. foundation-platform v0.2.8 prunes a receipt past 90 days only while no incident is open and never one a closure cites; `organization-migrate -stage=maintenance` runs it daily with the outbox partitions and dead-letter disposal, none of which any deployable ran before (README §Building the database). It exits 3 on an incident open past 24 hours | RESPONSE-17, RESPONSE-20, RESPONSE-22 |
| 8 | ✅ Coverage floor for this repository | Done. CI fails below 65% over shipped packages, measured with the integration suites as the real roles (68.3% at introduction), mirroring foundation-platform's mechanism. It bounds what a green falsification run covers (README §Coverage floor) | RESPONSE-22 |
| 9 | ✅ Scheduled cross-repository compatibility runs | Done. Proof A now runs on both sides and against both mains: this repository's `system-proof` job proves every pull request against foundation-reference at a pin, and daily against its main; foundation-reference's `system-proof-main` proves this repository's main daily. Unpinned runs are logged as such and are never closure records; the pins stay (TDD-005 §Testing Strategy) | RESPONSE-24, RESPONSE-25 |
| 10 | ✅ Proof B: Keycloak drift | Done, in `identity-control` (its ROADMAP §Proof B, all seven steps). Drift between registered desired state and live Keycloak is detected, classified, reconciled and shown to converge, on every `deploy-dev` run against a real kernel. A lifespan changed in the console is repaired and attributed through admin events. A redirect URI changed in the console disables the client until an operator lifts it. A change under a drift exception stays until it expires. An unreachable Keycloak is `unresolved`. A Principal whose user is deleted is reported and relinked by an operator under the same `principal_id`. Decided 2026-09-28: desired state in the Control Database, redirect URIs blocked, a one-time script for the registration credential, and portability through an explicit `:relink`. Left outside it: confidential and workload registration, disabling unmanaged clients, and the rest of the Principal sweep. The cross-service test that Memberships survive a relink runs in this repository's `deploy-dev` from 2026-10-07 (`scripts/dev-wiring-proof.ps1` step 5). A Membership granted here to a Principal whose Keycloak user is then deleted and relinked keeps its `principal_id`, status and version here and in identity-control's Tenant context report. The new user joins the Tenant's Organization at the Tenant's next convergence, because a relink marks no Tenant | RESPONSE-4, RESPONSE-23 |
| 11 | ✅ The dispatcher leases rows instead of holding a transaction across delivery | Done in foundation-platform `v0.2.10` (migration `0008`, TDD-foundation-platform-001 §Dispatch). A short transaction leases the batch, publication happens outside any transaction, and each outcome commits on its own, fenced on the lease. The cost is that a crashed dispatcher's rows wait up to 30 s. This repository applies `0008`; the dispatcher is built in foundation-reference, which moved from `v0.2.6` to `v0.2.10` with it. That move also made the running dispatcher name the refusing consumer on a dead letter for the first time: item 5 had only been exercised by module tests. The system proof now asserts it | RESPONSE-15, RESPONSE-16, RESPONSE-17 |
| 12 | ✅ Legacy dead-letter recovery: refused at deploy | Decided 2026-09-28: refuse, with no sanctioned closure. A dead letter from before foundation-platform v0.2.3 may carry no `aggregate_id` or `priority`, so it cannot replay itself. One with no history row cannot be superseded. One naming no consumer, or naming the active one, cannot be waived. An authority-bearing row with all three gaps would block every consumer forever. `-stage=post` now lists such rows and fails. A sanctioned closure was rejected because it would declare authority delivered without evidence (TDD-005 §The superseded case) | RESPONSE-18, RESPONSE-19 |
| 13 | ✅ The dispatcher refuses an unregistered consumer name | Done. `DISPATCH_CONSUMER_NAME`, `REFERENCE_CONSUMER_NAME` and the registered `consumer_id` are set in three places, and a one-character mismatch produced receipts no resolution reads. Decided 2026-09-28: `organization_dispatch_rt` reads `consumer_id` and `retired_at` of `projection.consumer`, and foundation-reference's dispatcher refuses to start when its name is not an active registered consumer (`dispatch.CheckRegistered`). The bootstrap's name was already refused by this service when unregistered. The serving consumer's own name keys only its inbox and is not checked (TDD-005 §Configuration) | RESPONSE-18, TDD-005 §Configuration |
| 14 | ✅ Metrics and alerts for enforcement | Done. Decided 2026-09-28: metrics are exported over OTLP to the Collector (STD-GLB-003), and alert rules live in each repository as Prometheus rule files tested with `promtool`. No deployable exported anything before this, since foundation-platform started no exporter; v0.2.11 adds `observability.Export`. This service exports dispatcher lag per lane, security-debt depth and age, stale dead letters, and each consumer's report age against its budget and its fresh-check ratio (README §Metrics and alerts). foundation-reference exports its refusals by class and a fixed reason code, its intake outcomes, and its projection age against its budget. Each side alerts in its own rule files (here `observability/alerts`, moved from `deploy/alerts` 2026-10-07) at the thresholds SAD-004 §9.3.2 and the TDDs set | RESPONSE-7 to RESPONSE-10 |
| 15 | ✅ Failure injection as repeatable tests | Done. The dead consumer, the timeout before commit and backlog recovery, each observed once by hand during Proof A, are now phases 7 and 8 of foundation-reference's system proof, run on every build. The outage phase found a design defect on its first run. A standard-lane row was dead-lettered at its third attempt, so a two-second consumer restart dead-lettered every queued grant, and that security debt refused every projection-backed check until an operator intervened. Decided 2026-09-28: an outage never dead-letters, in either lane (foundation-platform v0.2.12, TDD-foundation-platform-001 §Dispatch) | RESPONSE-7 to RESPONSE-10 |
| 16 | ✅ Tenant state enforcement at the consumer | Done. foundation-reference applies Tenant events into `projection.tenant`, ordered by `tenant_security_version`, and refuses every member of a Tenant that is not active; the system proof suspends and restores a Tenant on every run. It also acknowledges, without a receipt, the named event types it does not apply, which it had been dead-lettering as poison. Here, Tenant events count as security debt, since a lost suspension withdraws every member, and `tenant.tenant_event` records each one's security version so a suspension overtaken by a restoration closes as `SUPERSEDED` (TDD-005 §The resolution predicate, TDD-003 §Tenant Event History) | RESPONSE-7 to RESPONSE-10 |
| 17 | ✅ A narrow database role for consumer callers | Done. A registered consumer ran as `organization_provider_rt`, so its credential could read and write every table the control plane can. Its seven routes now run on their own pool as `organization_consumer_rt`, under a consumer scope the provider and tenant pools refuse. The role holds `SELECT` on Memberships and Tenants under its own policies, `UPDATE` on four columns of its registry row, and read access to the outbox and dead letters for the frontier; grantcheck derives each grant. It needs its own credential, `ORGANIZATION_CONSUMER_DATABASE_URL`. Building it found a grantcheck defect: a boundary reached through an interface was walked under the caller's role, which the provider and resolution roles' grants had hidden (TDD-001 §Roles, §Grant Derivation) | RESPONSE-7 to RESPONSE-10 |
| 17a | ✅ A consumer token holds no provider authority | Fixed. `requireProvider` checked the scope alone, so a consumer token that added `X-Administrative-Reason` was admitted to every provider route: it could suspend a Tenant, retire an Organization, and close or waive a dead letter. The consumer's client credential was, in effect, the provider's. It now checks the caller's authority. `TestAConsumerIsRefusedOnEveryRouteThatIsNotItsOwn` reads every route from `routes.go` and requires `403` on all but the consumer's seven (TDD-001 §Scope Resolution) | found while starting item 17, 2026-09-27 |
| 18 | ✅ Latency distribution | Done. Phase 9 of foundation-reference's system proof revokes 40 principals and reports p50, p95, p99 and the maximum from each revocation's outbox commit to the consumer's inbox record, on one database clock. It then does the same for 20 more whose first delivery is refused. Either maximum over the 6 s that §Enforcement Budget gives commit-to-claim plus dispatch-to-applied fails the run. The first CI run measured smooth p50 32 ms, p99 99 ms, max 99 ms, and failing p50 260 ms, p99 320 ms, max 320 ms, on localhost. Accept to commit is not measured there. It is measured from 2026-10-07 in this repository's `deploy-dev` (`scripts/dev-wiring-proof.ps1` step 6): 20 revocations a Tenant administrator makes, timed from `accepted_at` to the response (an upper bound on accept to commit, budget 100 ms at p95), to `published_at`, and to identity-control's `consumer_applied` receipt (budget 10 s at the maximum), on the host clock the containers share. The first run (PR #61, `deploy-dev` run 37738457894, 2026-10-08) measured accept to response p50 2 ms, p95 2 ms, max 2 ms; accept to publication p50 807 ms, p95 817 ms, max 832 ms; accept to identity-control applied p50 807 ms, p95 818 ms, max 833 ms. All are inside budget. Publication is stamped after the applied acknowledgement, so the last two differ by the receipt write alone | RESPONSE-7 to RESPONSE-10 |
| 19 | ✅ Reconciliation repairs reach the consumer | Done. Reconciliation published a repair event whose findings carried only versions, so foundation-reference refused it as poison and every repair dead-lettered. Decided 2026-09-28: the finding carries the state it repairs. Each finding carries the authoritative Membership, the withdrawn one for an `extra` authority revoked, or null for one authority never granted (TDD-002 §Reconciliation). foundation-reference applies the sweep in one transaction by the higher-version-wins rule, and refuses a `missing` or `mismatch` finding with no state rather than read it as a removal. Phase 10 of its system proof deletes a served row and invents an active one, then asserts the sweep classifies both and the repair restores the first and removes the second | found while building item 16 |
| 20 | ✅ The access token type is checked | Done. STD-IAM-002 §3.5 step 5 has a verifier refuse a token whose header `typ` is not `at+jwt`, which is what keeps an ID token from passing as an access token. foundation-platform `v0.2.13` carries the check; `ORGANIZATION_TOKEN_TYPE` is `report` by default and `enforce` once the issuer's clients carry `at+jwt`. The dev issuer types its tokens `at+jwt` | scnehaux-architecture #24 |
| 21 | ✅ Provider and consumer authority from the standard's claims | Done. Decided 2026-10-01 (ADR-ORG-001 §5.11, STD-IAM-002 §3.1.1): a caller is read from the standard's claims and this service's own records, never from a role. A provider is a person's token without a Tenant, carrying `acr` and `auth_time`, whose `principal_id` holds a grant in `organization.provider_grant`; a consumer is a workload's token carrying `workload_owner`, whose `principal_id` an active `projection.consumer` row carries. Each is read for every request, so a revoked grant or a retired consumer stops at the next one. The grant is not projected into the kernel, because this service holds it. `organization-control bootstrap-provider` makes the first grant once, recording the operator and the reason. A consumer registers with its `principal_id`, which never changes. Every actor is the `principal_id`, never `sub`. `ORGANIZATION_TENANT_CLAIM`, `ORGANIZATION_PROVIDER_ROLE`, `ORGANIZATION_CONSUMER_ROLE` and `ORGANIZATION_CONSUMER_CLAIM` are gone, and startup refuses them (TDD-001 1.6.0 §Caller Authority, TDD-002 1.5.0) | found while building item 20, 2026-10-01 |
| 22 | ✅ Grant and revoke provider authority through the API | Done. `GET /v1/provider-grants`, `POST /v1/provider-grants` and `POST /v1/provider-grants/{grant_id}/revoke`, each a provider route with a reason, in the provider scope. A grant names the calling provider as `granted_by`; a revocation sets `revoked_at`, `revoked_by` and `revoke_reason`, the three columns the provider role may update, and the grant stays as the record. The authority read counts only active grants, so a revocation stops the next request. One active grant per Principal, by a partial unique index; a revoked Principal may be granted again. The last active grant cannot be revoked, under a lock, so two concurrent revocations leave one (TDD-001 1.7.0 §Caller Authority) | ADR-ORG-001 §5.11, 2026-10-01 |
| 23 | ✅ Eligible provider authority, activated with another provider's approval | Done for `provider:organization-control` (TDD-001 1.8.0 §Provider Activation). A grant is `eligible` or `emergency`, and the bootstrap grant is emergency. An eligible grant confers authority only while an approved activation lasts: at most `ORGANIZATION_PROVIDER_ACTIVATION_MAX` (8h), with a reason. In production another grant holder approves it, and a check constraint holds that in the database. An unapproved request lapses after 24 hours, and the holder or any provider ends an activation early. An eligible caller reaches only `/v1/provider-activations`. Every request an emergency grant authorizes logs WARN, and fewer than two emergency grants in production are reported at startup. Grants and activations for `provider:identity-control` are projected to the Identity Control API (ADR-ORG-002 §5.3, TDD-001 §Provider Authority Projection). An emergency grant is validated by its use: each request it authorizes is recorded, and one unused for 90 days is overdue on `GET /v1/provider-grants:emergency-validation` and logged at WARN by the daily maintenance stage (TDD-001 1.15.0 §Emergency Grant Validation). An eligible holder reads its own unrevoked grants, the `grant_id` it activates, at `GET /v1/provider-activations/grants`, as Entra lists a user's eligible roles under "My roles" (TDD-001 1.16.0, 2026-10-07). The activation screens are built in Organization Experience (SAD-012): provider mode requests and enters an activation, and the approval surface approves or denies others' requests (organization-experience ROADMAP Week 2 and 3) | ADR-ORG-002, 2026-10-02 |
| 24 | ✅ Publish provider authority for the Identity Control API | Done for the producer (TDD-001 1.10.0 §Provider Authority Projection). A grant names `provider:organization-control` or `provider:identity-control`, and the second publishes `provider.lifecycle.granted`, `provider.lifecycle.activated`, `provider.security.ended` and `provider.security.revoked`, each carrying the grant's whole state and a `grant_version`, with a history row for `SUPERSEDED`. Withdrawals take the priority lane, and all four are authority debt. This service's own scope is never published (NIST SP 800-53 AC-6). `POST /v1/projections/provider-authority/snapshot` serves a consumer subscribed to the provider types, and each snapshot answers only its subscribers. The last organization-control grant is still kept. The consumer side is identity-control's | ADR-ORG-002 §5.3 |
| 25 | ✅ Deliver to consumers from this process, as this service's workload | Done (TDD-005 2.2.0 §Technical Context, ADR-GLB-018 §5.4). Each consumer in `ORGANIZATION_DELIVERY_TARGETS` gets a dispatcher here, on the dispatch role's own pool. It uses foundation-platform v0.4.0's `outbox/httpdelivery` and a `clientauth` workload token, so no consumer holds this database's credential and no shared secret authenticates a delivery (STD-IAM-001 §3). A target waits for its consumer's registration. foundation-reference's dispatcher stayed where it was until item 43 retired it, so every consumer is now delivered from here | ADR-GLB-018 §5.4 |
| 26 | ✅ Run on the development server | `deploy/dev` and a root `Dockerfile`, the way every service on the server is deployed (STD-GLB-009 §Development Server Deployment): its own Postgres in a named volume, a one-shot migration job, the service with its dispatcher, and `bootstrap-provider` and `maintenance` as profiled tasks on the migrate image. It joins the kernel's network for Keycloak and identity-control's for delivery and the consumer routes. The runtime login roles moved to `scripts/login-roles.sql`, shared with CI's fixture. The wiring runs as `scripts/dev-wire.ps1`, and `deploy-dev` stands the kernel's, identity-control's and this stack up on every change and nightly, wires them with it, and asserts README step 7 with `scripts/dev-wiring-proof.ps1`: the grant reaches identity-control's projection, the ceremony's grant is retired, both services record the emergency grants' use, and an Organization outage leaves the emergency grant honored. Writing it as a script found the procedure's audience change aimed at `identity-control-caller`, which has no registration; the operator's caller of both APIs is now a registered `dev-provider-caller`. From 2026-10-07 it also proves that a Membership granted here reaches identity-control (step 4). A provider makes a Tenant and its first administrator (item 27). The administrator signs in for the Tenant at `aal2` through a `tenant-scoped` privileged client and grants a Membership with that token. The Membership appears in identity-control's Tenant context report and in the kernel's Organization for the Tenant (ADR-IAM-006). Steps 5 and 6 are items 10 and 18. From 2026-10-20 `deploy-dev` runs identity-control's ceremony with an operator and a distinct witness, `bootstrap.sh <operator> <witness> <reason>` (identity-control #114, `STD-IAM-001 §3.10`), recorded in `deploy/dev/README.md` §Before you start | STD-GLB-009, TDD-identity-control-006 §Operational Notes, STD-IAM-001 §3.10 |
| 27 | ✅ A Tenant administrator is a recorded grant | Done (TDD-001 1.14.0 §The Tenant Administration Grant). Since ADR-IAM-006 the kernel issues a `tenant_id` to every member who signs in for a Tenant, and this service admitted any token carrying one as that Tenant's administrator. A tenant token is now admitted only for a person at `aal2` or higher with `auth_time`, whose `principal_id` holds, in that Tenant, an active Membership, an active Tenant and a grant in `membership.tenant_admin_grant`, read for every request under the Tenant's own policy. A provider grants, lists and revokes at `/v1/tenants/{tenant_id}/administrators`; a first administrator gets a Tenant-wide Membership in the same transaction. The writes run through `db.WithProviderInTenant`, on the tenant pool bound to the Tenant, and two restrictive policies refuse a grant or revocation from any other transaction. Building it found the offboarding freeze route unusable: it reached the tenant pool with a provider scope, which is refused. It now runs through the same function | ADR-ORG-003 |
| 28 | ✅ The read side Tenant and provider administration needs | Done (TDD-002 1.9.0, TDD-003 1.6.0, TDD-004 1.6.0, 2026-10-07). Organization Experience's Week 3 screens (TDD-organization-experience-002: the Organization registry, Tenant lifecycle, Workspaces, Memberships and invitations) list what they administer, and this service served each record only by its identifier, with no Membership read at all. Six reads now: `GET /v1/workspaces`, `GET /v1/memberships`, `GET /v1/memberships/{membership_id}` and `GET /v1/invitations` for a Tenant administrator, the Tenant from the token and Row-Level Security confining the read; `GET /v1/organizations` and `GET /v1/tenants` for a provider, each page recording the access with the caller's reason. Every list takes the STD-GLB-001 1.3.0 §Pagination form identity-control serves: `after` and `limit` (50, at most 100, anything else `400`), keyset order on the UUIDv7 key, filters from a closed set, and `{"<items>": [...], "next": id \| null}`. The same change closes a gap with TDD-002 §API, which requires a version and a reason on every mutation: **a Membership suspend, restore or revoke now requires `{"expected_version": n}`** and answers `409` on a stale one, and a revocation requires `X-Administrative-Reason` from a tenant caller too. The actor, correlation and reason are recorded on the transition's `membership.membership_event` row, which had no column for them. foundation-reference's system proof sends `expected_version` on each revocation, and `systemproof/foundation-reference.rev` has moved past that revision; it was `4a93d9d` then, and is `5653681` from 2026-10-20 (item 59) | TDD-organization-experience-002, TDD-002 §API |
| 29 | ✅ The offboarding read side | Done (TDD-003 1.7.0, TDD-004 1.7.0, 2026-10-07). Organization Experience's Week 4 (TDD-organization-experience-003) presents offboarding as staged and resumable, with an obligation board and an API-computed count on the begin screen, and this service could not serve any of it: no list of offboardings and no path from a Tenant to its own, an obligations read of `"domain/type (state)"` strings with no identifiers, no entry instant for `release`, the deprovisioning state readable only as a retirement refusal, and no count of a Tenant's active Memberships anywhere. Now: `GET /v1/offboardings?after=&limit=&stage=&tenant_id=` in the STD-GLB-001 1.3.0 §Pagination form, each page recording the access; the offboarding view adds `obligations_at` (served from `frozen_at`, one transaction and one instant), `released_at` (a new column, stamped on release), `deprovisioning` (the latest command and its outcome) and `active_memberships`; `GET /v1/offboardings/{id}/obligations` keeps `outstanding` and adds `obligations`, every row with `resolved_by` and `resolved_at` (new columns, recorded by `POST /v1/obligations/{id}/resolve`), overdue open rows first; and `GET /v1/tenants/{id}` adds `offboarding_id` and `active_memberships`. Additive: every field and route a client already reads is unchanged | TDD-organization-experience-003, TDD-organization-experience-001 §Irreversible Operations |
| 30 | ✅ Membership batches, and revocation shown by its evidence | Done (TDD-002 1.10.0, ADR-ORG-004, 2026-10-07). `SAD-004 §8.3` requires bulk operations to validate each item independently and report a per-item outcome, and `TDD-organization-experience-001` asks for a preview, a binding execution, outcomes of succeeded, failed or not attempted, and a revocation presented as accepted, propagating, enforced or over budget. None of it was served. Now: `POST /v1/membership-batches` previews up to 500 suspend, restore or revoke items through the single command's own checks and stores the batch for 15 minutes; `POST /v1/membership-batches/{id}/execute` runs each item in its own transaction held to the version the preview read, with SCIM's `fail_on_errors` and an `Idempotency-Key`; `GET /v1/membership-batches/{id}` reads it. Every transition response names its `event_id`, and `GET /v1/memberships/{id}/enforcement` derives the state from the deliveries, receipts and dead letters of the latest transition, against the 10 s propagation budget. The tenant role gains column-level `SELECT` on `membership.membership_event` and on three platform tables for it. Since closed (item 35, TDD-002 1.13.0): expired previews are purged by the maintenance stage, a batch left `executing` by a request that ended is resumed, and more than 500 items answers `413` naming the limit, through foundation-platform v0.4.1's `PayloadTooLarge` | ADR-ORG-004, SAD-004 §8.3, TDD-organization-experience-001 |
| 31 | ✅ Projection health and the provisioning request, readable | Done (TDD-002 1.11.0, TDD-003 1.8.0, 2026-10-07). `TDD-organization-experience-002` 1.2.0 left two surfaces waiting on this service: no route listed the projection consumers, and `unresolved`, a state of the provisioning request rather than of the Tenant, was not on the Tenant read, so the console could neither disable retry on it nor show a failure's reason. Now: `GET /v1/projections/consumers?after=&limit=&state=active\|retired`, provider-only, in the STD-GLB-001 1.3.0 §Pagination form keyed on `consumer_id`, each page recording the access, each item the single read's shape plus `state`, `retired_at` and a `stale` computed in the read; and `GET /v1/tenants/{id}` adds `provisioning`, the latest provisioning request `{request_id, correlation_id, state, detail, requested_at, resolved_at}` or null, read in the record's transaction. No migration and no new grant: both read tables the provider role already reads. The reconciliation age, not served then, is item 36 | TDD-organization-experience-002 §Projection Health, §Tenant States Are Rendered Individually |
| 32 | ✅ A person lists their own contexts | Done (TDD-001 1.17.0, TDD-002 1.12.0, ADR-ORG-005, 2026-10-07). TDD-002 named `GET /v1/principals/{principal_id}/contexts` and it was never served, and a person signed in without a Tenant and holding no provider grant reached nothing, so Organization Experience asked for a Tenant identifier typed by hand. Now a fourth caller class, the self caller: a human token whose `principal_id` is the path's, admitted to that one route with or without `tenant_id` or a grant. It reads one item per active Membership in an active Tenant, `{membership_id, tenant_id, tenant_display_name, tenant_status, workspace_id, administers}`, in the STD-GLB-001 1.3.0 §Pagination form, as `organization_self_rt`: a role with `SELECT` on named columns of three tables under policies keyed on `app.principal_id`, reached by `SET LOCAL ROLE` from the tenant connections (granted `WITH INHERIT FALSE, SET TRUE`), so no new credential exists. A self read records no privileged access; a provider reads anyone's with a reason, recorded | ADR-ORG-005 |
| 33 | ✅ A mistaken offboarding is cancelled before release | Done (TDD-003 1.9.0, TDD-004 1.8.0, ADR-ORG-006, 2026-10-07). The design called the freeze reversible and nothing reversed it. Now `POST /v1/offboardings/{id}/cancel {"expected_version"}` with a reason, in `freeze` or `obligations` only, ends the offboarding in a terminal `cancelled` stage with who, why and when; returns the Tenant to the status recorded when the offboarding began (`offboarding -> active` publishing `tenant.security.restored`, `offboarding -> suspended` publishing `tenant.security.suspended`, both incrementing the security version, both types every consumer already applies); restores exactly the Memberships the freeze recorded in `membership.offboarding_freeze`, each through the ordinary restore transition after the Tenant's commits; and closes open obligations as `cancelled`. An offboarding begun before the migration has no record and its cancellation is refused. Organization Experience's control for it is built (TDD-organization-experience-003, `apps/admin/src/features/offboarding.tsx`) | ADR-ORG-006 |
| 34 | ✅ The `Idempotency-Key` is required on commands | Done (TDD-003 1.10.0, TDD-001 1.18.0, TDD-002 1.13.0, TDD-004 1.9.0, TDD-005 2.3.0, 2026-10-07). TDD-003 and TDD-002 said every mutation requires the key; it was honoured and optional, so a command retried after a lost response ran twice. Now every command (42 routes: Memberships and batches, Workspaces, invitations, Organizations, Tenants and provisioning dispatch, offboardings and obligations, provider grants and activations, Tenant administrators, consumer registration and retirement) is refused `400` without one, or with a blank one, after the caller's authority and before anything is read. Sixteen `POST` routes honour a key without requiring it, each with its reason in `internal/httpapi/commands.go`: reads in a body, the consumer's protocol reports, the provisioning system's correlated reports, sweeps, reconcile, and the dead-letter acts TDD-005 keeps optional. A test fails on a `POST` classified neither way. The consumer that sent no key on a command changed in lockstep: foundation-reference's system proof sends an `Idempotency-Key` on every `POST`, at the pin `4a93d9d` | draft-ietf-httpapi-idempotency-key-header-07 §2.7 |
| 35 | ✅ Membership batches: purge, resume, and `413` | Done (TDD-002 1.13.0, 2026-10-07). The maintenance stage purges previews expired more than a day ago, as `organization_migrator` through two policies that admit expired previews and no write but the delete. An execution is leased: `lease_id` and `heartbeat_at`, renewed in every item's transaction, which is fenced on the lease. An execute on an `executing` batch whose heartbeat is older than 30 s (longer than any request may live; startup refuses an `HTTP_REQUEST_TIMEOUT` at or above it) takes the lease over and finishes the items with no outcome, each held to its previewed version; one with an outcome is never applied again. The same `Idempotency-Key` adopts its uncompleted claim. More than 500 items is `413` naming the limit (foundation-platform v0.4.1, ADR-ORG-004 §5.1). v0.4.1 also ships platform migration `0010_outbox_delivery_event.sql`, an index on `platform.outbox_delivery(event_id)`, which `organization-migrate -stage=post` applies with the rest of the embedded set | ADR-ORG-004, RFC 7644 §3.7.4 |
| 36 | ✅ Reconciliation age per consumer | Done (TDD-002 1.13.0, 2026-10-07). Every reconciliation run, clean ones included, records `last_reconciled_at`, `_mark` and `_findings` on the consumer, in the transaction that publishes the repair, and the consumer read and list serve them with `reconciliation_age_seconds`. Additive columns, no new grant | TDD-organization-experience-002 §Projection Health |
| 37 | ✅ The isolation posture checked at startup and behind readiness | Done (TDD-001 1.19.0 §Verifying the Posture at Runtime, 2026-10-07). `AssertIsolation` moved to `internal/posture`, a package that reads the catalog and holds no stage SQL, so the serving binary does not import `internal/controldb`. `cmd/organization-control` runs it as the tenant login role before it binds a port and refuses to start on a problem, and `GET /readyz` runs it on every probe, so a replica whose database loses a policy between deploys leaves the load balancer. `TestReadinessAndStartupRefuseAWeakenedDatabase` drops `FORCE` from one table as the service's own role watches; `TestTheRuntimeRoleSeesTheWholePosture` shows that role sees every protected table. grantcheck plans the catalog reads as `organization_rt` | ROADMAP §Debt, `internal/controldb/assert.go` |
| 38 | ✅ The response is recorded with the effect | Done (TDD-003 1.11.0 §The Response Is Recorded with the Effect, 2026-10-07). The window the HTTP surface left between a command's commit and its `Idempotency-Key` completion is closed for every command whose effect commits in one transaction: the service hands its result to `db.Respond`, which renders it with the handler's renderer and completes the claim in that transaction. The provider role gains `UPDATE` on the three completion columns of `platform.idempotency_key` and nothing else. `TestAResponseRecordedWithTheEffectSurvivesACrashBeforeTheReply` commits, skips everything after the commit, and shows the retry replayed; before, the same sequence was refused as in progress. `TestEveryCommandRecordsItsResponseWithItsEffect` holds each new command route to it or to a named reason. Request validation was audited in the same change | draft-ietf-httpapi-idempotency-key-header-07 §2.6, brandur.org/idempotency-keys |
| 39 | ✅ The production gate's five runbooks, and the gaps they found | Written (`docs/runbooks/`, 2026-10-07): revocation not enforced within budget, projection drift repair, provider-access review, stuck offboarding, and dead-letter resolution. The gaps they found are closed (2026-10-09), except one that waits on a decision. An `extra` finding is recorded on the consumer (`last_reconciled_extra_findings`), logged at ERROR and alerted (`ReconciliationExtraFinding`, TDD-002 1.15.0). Accept to enforcement has its own gauge and alerts, the oldest security event a consumer has not applied, at 10 s and 20 s (`AcceptToEnforcement*`). TDD-004's offboarding signals and TDD-003's provisioning signals are gauges read through `operation.lifecycle_signals`, a view of counts naming no row, with alert rules tested by `promtool` (TDD-004 1.11.0, TDD-003 1.13.0); the critical "past the contract deadline" is not alerted because no deadline is recorded. A provider reads the enforcement route at `GET /v1/tenants/{tenant_id}/memberships/{membership_id}/enforcement`, recorded with its reason and the Tenant. `GET /v1/projections/consumers/{consumer_id}/dead-letters` lists a consumer's incidents (TDD-005 2.5.0). `POST /v1/offboardings/{id}/deprovisioning/resend` sends a failed deprovisioning again, never an ambiguous one (TDD-004 1.11.0). `GET`/`POST /v1/tenant-administration-pause` pauses every Tenant administrator's command during a restore, and `restore.sh` records the pause before the service starts (TDD-001 1.22.0). WITH CHECK rejections and unset bindings are counted and alerted (`organization_isolation_refusals_total`, TDD-001 1.22.0). The six remaining runbooks the TDDs require are written: unset binding, WITH CHECK triage, cross-tenant exposure, fresh-check misuse, provisioning, and invitation token enumeration. **Scheduled reconciliation was not built**: who starts a run is a contract with every consumer, and the options with a recommendation were in TDD-002 1.15.0 §Scheduled Reconciliation, waiting on the owner. Decided 2026-10-20 (`ADR-ORG-001 §5.7`) and built: item 53 | STD-GLB-004 §3.15, Google SRE Workbook "On-Call", NIST SP 800-61r3 §2.3 |
| 40 | ✅ The privileged-access record is read and reviewed | Done (ADR-ORG-002 §5.6, TDD-001 1.21.0 §Privileged Access Review, TDD-003 1.12.0, runbook 1.1.0, 2026-10-08). Each row now records the authority it acted on (`emergency`, `activation` with the activation, `eligible`, `consumer`), the one Tenant it named (the Tenant a provider act binds, or the route path's) and the route pattern; `db.ProviderScope` refuses a scope without an authority. A provider in force reads the record (`GET /v1/privileged-access`, keyset by `access_id`, filters `actor_id`, `tenant_id`, `correlation_id`, `authority`, `from`/`to` per STD-GLB-001 1.6.0) and records a review of another provider's access over a period (`POST /v1/privileged-access/reviews`, a command, its `X-Administrative-Reason` the statement, outcome `appropriate` or `escalated`, counts taken in its transaction). The database refuses a review by its own subject. An access unreviewed seven days after it occurred is overdue (CIS 8.11), on `GET /v1/privileged-access:unreviewed` and at WARN from the daily maintenance stage. A Tenant administrator reads the provider rows that named its Tenant (`GET /v1/provider-access`) through `audit.tenant_provider_access`, a `security_barrier` view owned by the migration credential that owns the table, bound by `app.tenant_id`; `organization_rt` holds nothing on the tables. No runtime role updates, deletes or truncates either table, and nothing purges them. Consumer updated in the same change: organization-experience's review screens | NIST SP 800-53 AU-3, AU-6, AU-9(4), AC-5; CIS 8.10, 8.11; Google Access Transparency; Microsoft Customer Lockbox, Entra PIM |
| 41 | ✅ Security versions reconciled after a restore to an older point, for Memberships | Done (TDD-002 1.15.0 §After a Restore to an Older Point, TDD-001 1.22.0 §Pausing Tenant Administration, 2026-10-09). SAD-004 §6.6 forbids a restore that silently rolls a security version back, and §9.1.1 has it reconciled and contained before normal operation. `POST /v1/projections/advance-versions` takes a consumer's report and moves each Membership the consumer holds at a higher version past it, publishing authority's state there, so the consumer applies it and every later change instead of discarding them as already seen. It advances only Memberships the consumer reports active, so what it publishes is never wider than what the consumer holds. The pause is the containment. **Not covered**, with options in TDD-002 for the owner: Tenant security versions and provider grant versions, because the consumer's report carries Memberships only (recommended: extend the report, which changes identity-control and foundation-reference) | SAD-004 §6.6, §9.1.1; NIST SP 800-53 CP-10 |
| 42 | ✅ The periodic sweeps run on a schedule | Done (TDD-003 1.14.0 §Scheduled Sweeps, TDD-004 1.12.0 §Expiry Sweep, provisioning runbook 1.1.0, 2026-10-09). Found after #65: `ORGANIZATION_PROVISIONING_RECONCILE_INTERVAL` was read and validated and nothing used it, `ORGANIZATION_INVITATION_SWEEP_INTERVAL` was named in TDD-004 and read nowhere, and both sweeps ran only when someone called `POST /v1/provisioning/sweep-unresolved` or `POST /v1/invitations/expire-lapsed`. So a deprovisioning with no answer read `requested` rather than ambiguous, and TDD-003's critical "older than two reconcile intervals" could not be alerted. Now the serving process runs both, at start and every interval, on every replica (each is safe to run twice at once), in batches of 100 bounded at 50 per run. They run on the raw provider connections and file no privileged-access record, as the lifecycle gauges, through two `security_barrier` views the migration role owns whose policies admit one transition each: `operation.provisioning_sweep` (`requested` to `unresolved`) and `operation.invitation_expiry` (a lapsed invitation to `expired`, never its target identifier). The routes run the same statements through the same views under a provider scope. Not the daily maintenance stage (a day against 15 minutes and an hour), and not an external scheduler (provider authority is a person's approved activation). Telemetry per sweep: last success and last run timestamps, runs by outcome, rows affected, the interval; `ScheduledSweepStopped` (warning) at two intervals without a success and `ProvisioningUnresolvedCritical` at two reconcile intervals, both with promtool tests. Both intervals refuse less than `1m`. The first CI run showed that a view created by a superuser-run stage, as in CI and `deploy/dev`, applies no policy. All three runtime views, the sweeps' and `operation.lifecycle_signals`, are now owned by `organization_migrator` by name, with column grants, and a test reads through a widened view to prove the policies are what limit them | TDD-003 §Configuration, TDD-004 §Expiry Sweep; Prometheus Alerting "Batch jobs" |
| 43 | ✅ foundation-reference's dispatcher is retired; every consumer is delivered from here | Done 2026-10-15 (TDD-005 2.6.0, ADR-GLB-018 Alternative G as amended). foundation-reference deleted `cmd/foundation-reference-dispatcher` and `internal/dispatch`: a second copy of the publisher on foundation-platform v0.3.1, a static `DISPATCH_DELIVERY_TOKEN` and a credential to this service's database, used only by its system proof and `make dispatch`. Its system proof now starts this service with `ORGANIZATION_DELIVERY_TARGETS=foundation-reference=<proxy>/v1/deliveries`, a 3072-bit workload key it generates, and the dev issuer as the token endpoint, and its acceptance API admits only `REFERENCE_DELIVERY_PRINCIPAL_ID`, as identity-control's does. Two gaps closed with it. The dev issuer serves the client credentials grant (`POST /token`, `devissuer` tag only) and verifies the client assertion against a configured public key (RFC 6749 §4.4, RFC 7523 §3), so the proof obtains its token through the same `clientauth` path a deployment uses; `role=delivery` is gone. `ORGANIZATION_DELIVERY_INTERVAL` and `ORGANIZATION_DELIVERY_IDLE_INTERVAL` (`500ms`, `1s`) are passed to foundation-platform's dispatcher, whose `5s` idle default could exceed TDD-002's 1 s commit-to-claim budget and the proof's 6 s phase-9 limit; an idle interval above `1s` is refused. foundation-platform's defaults are unchanged, with no release. The resolver's refusal for a receipt under another name now names `ORGANIZATION_DELIVERY_TARGETS` rather than `DISPATCH_CONSUMER_NAME`. `systemproof/foundation-reference.rev` points at the foundation-reference pull request that deletes the dispatcher | ADR-GLB-018 §5.4, Alternative G |
| 44 | One workload token per delivery target | Open, deferred by the owner (2026-10-15). This process obtains one access token for its workload client and presents it to every target, so with foundation-reference and identity-control both targets the token's audience has to name both, and a token either consumer receives is also accepted by the other. ADR-GLB-018 §5.4 configures each dispatcher with its consumer's credential. Likely direction: one `clientauth` token source per target, each requesting that consumer's audience with an RFC 8707 `resource` parameter, which needs foundation-platform's `clientauth` to send it and the kernel to map it to an audience (TDD-005 §Technical Context). **Reopen when** a deployment names a second target beside identity-control | ADR-GLB-018 §5.4, RFC 8707 §2 |
| 45 | ✅ A Tenant can be provisioned on the development server | Done (TDD-003 1.15.0, provisioning runbook 1.2.0, 2026-10-19). Reported from the development server: a Tenant requested from Organization Experience stayed `requested`, because no provisioning system runs there and nothing reports an outcome; only the wiring proof reported one, inline. Now `scripts/dev-provisioning.ps1` stands in for the provisioning system: `-Realized`, or `-Failed -Reason`, for a Tenant named by its identifier or correlation identifier, through the same two routes with the operator's provider token. It refuses, sending nothing, unless the Tenant is `provisioning` and its latest request has no outcome (`requested` or `unresolved`), never activates and never retries. `deploy/dev/README.md` §Provisioning a Tenant on the development server is the procedure (start provisioning in the console, run the script, activate in the console), and TDD-003 §Resolving an `unresolved` Request gathers how an `unresolved` request is resolved: by reporting its outcome. `deploy-dev` runs the script on every change (`dev-wiring-proof.ps1` steps 4 and 8). The console's Start provisioning and Retry provisioning are organization-experience's (TDD-organization-experience-002 1.6.0) | The Twelve-Factor App XII, X; STD-GLB-009 1.3.0 |
| 46 | ✅ An offboarding can reach retirement on the development server | Done (TDD-004 1.13.0 §Offboarding on a Development Server, TDD-003 1.16.0, TDD-005 2.7.0, stuck-offboarding runbook 1.3.0, 2026-10-19). Found by an audit of every operator and external transition: on the development server nothing resolves an obligation and nothing reports a deprovisioning outcome, so an offboarding with an obligation never released, and a released one aged to `unresolved` with Retire disabled for good. Now `scripts/dev-obligation.ps1` stands in for the owning domain (`-Domain`, and `-Completed`, `-Waived -Reason` or `-Failed -Reason`, through `POST /v1/obligations/{id}/resolve`, refusing another domain's or a final obligation), and `scripts/dev-deprovisioning.ps1` for the provisioning system's deprovisioning report (`-Realized`, or `-Failed -Reason`, through `POST /v1/offboardings/{id}/deprovisioning`, refusing unless the offboarding is in `release` with a `requested` or `unresolved` deprovisioning). Neither releases, retires or resends. Obligations get no console control, as organization-experience TDD-003 decided; the console sends the resend, the release and the retirement. `deploy/dev/README.md` §Offboarding a Tenant on the development server is the procedure, and §One-off tasks says how to check that the daily `maintenance` cron line is installed and runs. `deploy-dev` runs both scripts on every change (`dev-wiring-proof.ps1` step 9), to retirement | The Twelve-Factor App XII, X; STD-GLB-009 1.3.0 |
| 47 | ✅ The invited person accepts, signed in as themselves | Done (TDD-004 1.14.0, TDD-001 1.26.0, TDD-003 1.17.0, TDD-005 2.8.0, invitation-token-enumeration runbook 1.1.0, 2026-10-19). No invitation could be accepted: acceptance waited for a `verify-identity` fact nothing produced, and it was Tenant-scoped, so it needed a Tenant token the invitee could not hold. **It was also not bound to the caller**: any member of the Tenant holding the token could accept, for whichever Principal a verification recorded. Now `POST /v1/invitations/accept` admits the self caller alone (any human token, with or without `tenant_id`; a workload is `403`). The token selects one row through `organization_self_rt` under a new policy keyed on `app.invitation_token_hash` (`db.WithSelfInvitation`); the Identity Control API is asked whether the caller holds the invited address as a proven address (`POST /v1/principals/{caller}/identifiers:match`, through `internal/identity`, with the dispatchers' workload token); and one transaction in the invitation's Tenant (`db.WithSelfInTenant`) reloads the row by its token hash, checks the Tenant and existing Memberships, creates the Membership for the caller, and publishes `invitation.accepted` and `membership.lifecycle.granted`. Every failed lookup and a mismatch answer one `404`; a refused Tenant or an existing Membership `409`; identity-control unreachable or unconfigured `503`. Refusals are counted (`organization.invitation.acceptances_refused`) and logged with the caller. `POST /v1/invitations/verify-identity` and the `identity_verified` state are removed (migration `20261019120000`); the lookup's `next` is `accept`. `deploy-dev` proves it against the real Identity Control API (`dev-wiring-proof.ps1` step 10). Consumer: organization-experience drops `verify-identity` from its guard and builds the acceptance page in the same change set | ADR-ORG-007; OWASP IDOR Prevention, Forgot Password cheat sheets; WSTG-IDNT-04 |
| 48 | ✅ A problem type of its own for a refused acceptance | Done 2026-10-20 (TDD-004 1.15.0 §API / Interface). foundation-platform v0.5.0 registers `invitation-not-acceptable` (`STD-GLB-001` 1.7.0), and every failed acceptance answers it, `404` with one constant detail. A client branches on the type, not on the status; organization-experience branches on `404` today, which still holds, and moves to the type with its own change | ADR-ORG-007 §5.4 |
| 49 | ✅ Completed idempotency keys expire after 7 days | Done (TDD-003 1.18.0 §Completed Keys Are Kept 7 Days, Then Purged, 2026-10-20). Nothing removed a key, so every recorded response was kept for ever. The daily maintenance stage now calls foundation-platform v0.5.0's `idempotency.PurgeCompleted` with `-idempotency-retention` (default 7 days): within Adyen's 7 to 14 days and above Stripe's 24-hour floor. The 7 days were the owner's window; `STD-GLB-001` 1.8.0 records them as the standard's, "The window is 7 days from completion" (scnehaux-architecture #108, cited in TDD-003 1.18.1). An uncompleted key is never purged; a retry after the window is a new command. Only the migration role purges: no runtime role holds `DELETE` on the table or `EXECUTE` on the function, asserted from the catalog | STD-GLB-001 1.7.0, 1.8.0; draft-ietf-httpapi-idempotency-key-header-07 §2.3 |
| 50 | ✅ Audit records are kept 7 years, then purged | Done (TDD-001 1.27.0 §Privileged Access Review, runbook 1.2.0, 2026-10-20). `audit.privileged_access`, `privileged_access_review` and `organization.emergency_grant_use` were never purged. The maintenance stage now deletes each record older than 7 years on the database clock, and a `BEFORE DELETE` trigger on each table refuses any younger row, with a `BEFORE TRUNCATE` trigger refusing every truncation, for every role, superusers included. A trigger rather than a row-level security policy: a policy binds no superuser and no `TRUNCATE`, and would need a policy for every reader and writer. Retiring a Tenant deletes none of its records (STD-GLB-007 check 4). `STD-GLB-007` 1.2.0 describes this build and cites `TDD-organization-control-001` §Retention, a heading of its own from TDD-001 1.28.0; 1.2.1's enforcement item 4 records this repository as implementing the purge, the triggers and their tests (#75, scnehaux-architecture #109) | STD-GLB-007 1.1.0, 1.2.0, 1.2.1; ADR-ORG-002 §5.6 (amended 2026-10-20) |
| 51 | ✅ The invitation token is never in the idempotency record | Done 2026-10-20 (TDD-004 1.15.0, `STD-GLB-001` 1.7.0). The issue command records its answer without `/token` and answers the token live; a retry with the same key answers the invitation alone. `TestTheIssueRecordHoldsNoToken` and the db suite prove the record and the replay | ADR-ORG-007 §5.5 |
| 52 | ✅ Reporters: the provisioning system and the obligation-owning domains are registered workloads | Done 2026-10-20 (TDD-001 1.27.0 §Reporters, TDD-003 1.18.0, TDD-004 1.15.0). `organization.reporter` and `/v1/reporters`; a workload is admitted on its own report routes alone, from its record; no provider resolves an obligation; the development stand-ins report as development reporters (`scripts/dev-wire.ps1` step 6b). Production needs each external system's workload and owner | ADR-ORG-001 §5.11 |
| 53 | ✅ Consumers reconcile themselves on a declared interval | Done here 2026-10-20 (TDD-002 1.16.0 §Reconciliation Interval): `reconciliation_interval_seconds` at registration (default one day), the consumer admitted on `POST /v1/projections/reconcile` for itself, the age and interval gauges, warning past one interval and critical past two. The schedulers are the consumers', and both are built (TDD-002 1.17.0): identity-control every 15 minutes (identity-control #114), registered here with `reconciliation_interval_seconds` 900 by `scripts/dev-wire.ps1` and `deploy/dev/README.md` step 4; foundation-reference on its declared interval, checked each minute, and off without `REFERENCE_AUTHORITY_BASE_URL` (foundation-reference #30). Until 2026-10-20 this line said they were not built | ADR-ORG-001 §5.7 |
| 54 | ✅ A restore bumps Tenant and provider grant versions | Done 2026-10-20 (TDD-002 1.16.0 §After a Restore to an Older Point): `organization-migrate -stage=restore-bump`, run by `deploy/dev/restore.sh`, adds 10^9, publishes withdrawals only and asks every consumer to reconcile; the drill proves it, identity-control applying a bumped version included. It runs once per restore and is not idempotent: a second run adds the margin and publishes the withdrawals again, harmless but not a no-op (TDD-002 1.17.0, restore runbook 1.3.0) | ADR-ORG-003 §5.5 |
| 55 | ✅ A provider suspends or revokes one Membership inside a Tenant | Done 2026-10-20 (TDD-002 1.16.0 §A Provider Withdraws One Membership): `POST /v1/tenants/{tenant_id}/memberships/{membership_id}/suspend\|revoke`, a provider in force, reason, key and expected version, recorded naming the Tenant; never restore or grant. TDD-001 1.28.0 §Pausing Tenant Administration now records it as the decided containment, where it listed it as an option | ADR-ORG-003 §5.6 |
| 56 | ✅ Resolve an invitation for identity-control's enrolment | Done 2026-10-21 (TDD-004 1.18.0 §API / Interface, TDD-001 1.30.0 §Roles, §Reporters; `api/openapi.yaml` 1.2.0). `POST /v1/invitations/resolve` answers `{"invitation_id", "target_identifier"}` for a `pending`, unexpired invitation and names no Tenant. (a) `invitation:resolve` is the reporter registry's third kind of entry (migration `20261021132136` widens `reporter_reports_check`, squawk and Atlas gates, 5s/60s timeouts per ADR-GLB-004 §5.1); authentication admits that entry on this route alone and refuses it on every other report, and refuses every other caller here. (b) An unknown, expired, revoked or accepted token is one `404` `invitation-not-acceptable` with a constant detail, the same bytes for the same request; a malformed body or token is `400` before any read or record. (c) `db.InvitationResolverScope` opens `db.WithInvitationResolver(token_hash)` alone: one access record first (authority `reporter`, reason `invitation:resolve` per NIST AU-3, no Tenant), then one read-only statement naming no row, as `organization_invitation_resolver_rt`, which the tenant role may SET ROLE to and does not inherit, holds `SELECT (invitation_id, target_identifier)` alone, and reads through `invitation_resolver_read` (bound hash, `pending`, `expires_at > now()`), declared in `posture.AdditionalPolicies` and `posture.RuntimeRoles`; grantcheck derives the role. `scripts/dev-wire.ps1` step 6c registers identity-control's own workload as the entry, and `dev-wiring-proof.ps1` step 11 resolves as it in every `deploy-dev`. identity-control's client is its ROADMAP item 17 | ADR-IAM-011 §5.1, §5.6, §5.7, ADR-ORG-001 §5.11 |
| 57 | ✅ The BFF client is contract-tested against this API specification | Done 2026-10-20 in organization-experience #22: `contracts/organization-control/openapi.yaml`, a copy of `api/openapi.yaml` pinned at `6a36b8d` (`contracts/organization-control/pin.json`), checked in its CI by `pnpm check:api-contract` (`scripts/check-api-contract.mjs`). Recorded here 2026-10-20 as planned; this repository's own test of the schemas against the handlers is item 62 | ADR-GLB-010 §5.1 |
| 58 | ✅ The image build context holds this repository's source and nothing else | Done 2026-10-20 (`ad76d3e`, TDD-001 1.28.0 §The Build Context). `.dockerignore` leaves out the sibling checkouts `deploy-dev` places in the workspace, every `keys/`, `*.pem`, `.env`, a server's `compose.override.yaml` and a local `.token`. Since 2026-10-21 `STD-GLB-009` 3.0.0 §Container Images rule 12 states it, and item 65 checks it in CI | Docker, *Build context* and *Build secrets* |
| 59 | ✅ The system proof pins foundation-reference at `5653681` | Done 2026-10-20. `systemproof/foundation-reference.rev` moves from `de3619a` to `5653681`, the merge of foundation-reference #30, which reconciles on the declared interval and orders a Tenant by (`tenant_security_version`, `tenant_version`) (TDD-002 1.17.0 §Published Events) | ADR-ORG-001 §5.7, ADR-ORG-003 §5.5 |
| 60 | ✅ The designs, runbooks and this plan agree with the architecture of 2026-10-20 | Done 2026-10-20 (scnehaux-architecture #108 audit). TDD-001 1.28.0: §Restore Evidence steps 3a, 4a and 8, the bump in place of "not reconciled", §The Build Context, a §Retention heading, the provider's Membership withdrawal as decided. TDD-002 1.17.0: both schedulers built, foundation-reference ordering a Tenant by the pair, the bump run once. TDD-003 1.18.1: the 7-day window cited from `STD-GLB-001` 1.8.0. TDD-004 1.16.0: `POST /v1/invitations/resolve` planned, and Organization Experience's replay handling cited from organization-experience #22. Restore runbook 1.3.0 and fresh-check runbook 1.0.1: stale "not built" lines. `deploy/dev/README.md`: the 900 s registration and the ceremony's witness. No code and no API shape changed | ADR-ORG-001 §5.7, ADR-ORG-003 §5.5, §5.6, STD-GLB-001 1.8.0, STD-GLB-007 1.2.0, 1.2.1, STD-GLB-009 rule 9, ADR-IAM-011 §5.6, ADR-GLB-004 §5.1 item 2 |
| 61 | ✅ A provider reads one Membership inside a Tenant | Done 2026-10-21 (recorded 2026-10-20, decided 2026-10-21, TDD-002 1.19.0 §A Provider Withdraws One Membership). `GET /v1/tenants/{tenant_id}/memberships/{membership_id}`, with the authority of item 55 and no more: a provider in force, `X-Administrative-Reason`, `db.WithProviderInTenant`, recorded naming the Tenant; one Membership, `404` for one not in that Tenant, a safe `GET` with no `Idempotency-Key`. `membership.Service.GetInTenant` and `providerGetMembership`; `api/openapi.yaml` 1.1.0 `getTenantMembership`. organization-experience #22 found that its provider suspend and revoke screen made the operator type the Membership's identifier and version; its ROADMAP O4a reads the Membership first, in the same change set, with its contract copy pinned to this change | ADR-ORG-003 §5.6 (amended 2026-10-21) |
| 62 | ✅ A contract test of the API specification's schemas against the handlers | Done 2026-10-22 (§API specification, TDD-001 1.32.0 §The Schemas Against the Handlers). Every exchange of the route tests is checked against `api/openapi.yaml`, and every operation's success is exchanged against the integration database (`contract_live_*_test.go`), its request body checked too. A whole run fails when an operation has no checked success or no checked problem. Fixed: an empty snapshot page wrote `null` for its array. Split from item 57 on 2026-10-20, when the client side was built in organization-experience | ADR-GLB-010 §5.1 |
| 63 | ✅ The audit retention clocks follow the standard | Done 2026-10-21 (TDD-001 1.29.0 §Retention). `STD-GLB-007` 1.3.0 says how the 7 years count: an evidence row from when it was written, a row that records something in force from the later of written and ended and never while in force, and a row a decision depends on is state. The three purged tables are evidence rows counted by their newest-evidence column, so no code changes. If a row recording a standing is ever added to the purge, the later-of count applies to it first | STD-GLB-007 1.3.0 §Data Retention Lifecycle |
| 64 | ✅ foundation-reference is drawn as the proof consumer, for development and CI only | Done 2026-10-21 (TDD-005 2.9.0 §Technical Context). `SAD-004` 2.7.0 §4.1 draws it as a container with its own database; production registers no such consumer. No code changes | SAD-004 2.7.0 §4.1, §7.6 |
| 65 | ✅ `.dockerignore` is checked in CI | Done 2026-10-21 (TDD-001 1.29.0 §The Build Context). `scripts/check-dockerignore.sh`, the same file as in identity-kernel and identity-control, and the `dockerignore` job of `ci.yml`; the file already met rule 12, so it gained one line for the check's own scratch directory | STD-GLB-009 3.0.0 §Container Images rule 12, §5 item 9, ADR-GLB-020 |
| 66 | ✅ `deploy-dev` proves the migrate image was built from the commit under test | Done 2026-10-22 (TDD-001 1.31.0 §The Migrate Image and Its Exceptions; STD-GLB-009 §Development Server Deployment, the never-pulled rule). Reason: identity-control's `deploy-dev` run 39735938275 failed on the runner image `ubuntu-26.04`, where a local build carries a registry digest, so "no registry digest" no longer proves "built here". The proof is the `org.opencontainers.image.revision` label, set by compose `build.labels` from `GITHUB_SHA` and read back from the image ID the migrate container runs. `pull_policy` stays asserted. |
| 67 | ✅ A Membership's absent Workspace and end, as the API writes them | Done 2026-10-24 (recorded 2026-10-22, found by item 62; decided by `STD-GLB-001` 2.0.0 and `ADR-GLB-021`, scnehaux-architecture #127). A Membership with no Workspace writes `"workspace_id": null`, and one with no end `"valid_until": null`, both declared `type: [string, "null"]` and still required; a refused context decision leaves `membership_id` out instead of writing the nil UUID. `api/openapi.yaml` 1.3.0 (minor). The live contract exchanges require `null` for each and check those bodies against the schema (TDD-001 1.33.0 §The Schemas Against the Handlers, TDD-002 1.20.0 §API / Interface). organization-experience re-pins the specification and reads `null` as none in the same change set | STD-GLB-001 2.0.0 §A Response Writes an Absent Optional Value as `null`, ADR-GLB-021, ADR-GLB-010 §5.1 |
| 68 | ✅ go-jose v4.1.4 in Atlas | Done 2026-11-10: Atlas 1.3.9 carries go-jose v4.1.6, so the pin moved and the GHSA-mgcc-cww5-fp2q rule went (item 69; TDD-001 1.35.0). Recorded 2026-10-30 | STD-GLB-009 §Container Images rules 4, 5, 7 and 8 |
| 69 | ✅ The findings of 2026-11-06: brotli and compress in Atlas, zlib in the database | Recorded 2026-11-10 (TDD-001 1.35.0 §The Migrate Image and Its Exceptions; ISMS-008 NC-4). The daily scan failed from 2026-11-06 unread. Fixed now: the Atlas pin moved to 1.3.9, the PostgreSQL pin to the 17.11-alpine3.24 rebuild of 2026-11-06 (closing CVE-2026-85091, ISMS-005 T1), and the migrate stage requires zlib 1.4-r0 and musl 1.2.6-r3. Open: brotli v1.2.0 in Atlas (GO-2026-6888, in the KEV), `affected` until **2026-11-20**; compress v1.18.7 (GO-2026-6865) until 2027-01-05; zlib CVE-2026-4738 in the database image until the PostgreSQL 17.12 image, review 2026-11-20. Both Atlas findings to be asked of Ariga with T2. identity-control records the same. Added 2026-11-11: libxslt (CVE-2026-125350, in the KEV) and krb5-libs in the PostgreSQL base; the migrate stage upgrades both, and the database image waits under `affected` rules until 2026-11-14 for the PostgreSQL 17.12 image, or runs an image built from the pin with the upgrade line. Closed here on 2026-11-13: the pin moved to PostgreSQL 17.12, which carries the zlib, libxslt and krb5-libs fixes, and the database exceptions went (TDD-001 1.35.2); each closes on the development server when it runs the new pin (STD-GLB-009 rule 8, ISMS-008 NC-5). Closed on 2026-12-15 (TDD-001 1.35.3): Atlas 1.4.0 carries neither brotli v1.2.0 nor compress v1.18.7, so both Atlas rules went; GO-2026-6888 closed 25 days after its time ended, because the failed scans of 2026-11-19 onwards went unread (#98). | STD-GLB-009 §Container Images rules 4, 5, 8 and 10 |
| 70 | ⏳ busybox in the database image | Recorded 2026-12-15 (TDD-001 1.35.3). The PostgreSQL rebuilds of 2026-12-10 and 2026-12-16 carry busybox 1.37.0-r31 (CVE-2026-140044, High). The migrate stage requires 1.37.0-r32; the database image waits under `affected` rules for the next upstream rebuild, review **2027-01-08**, time ends 2027-02-09. If no rebuild carries the fix by the review, the stack builds its own image from the pin with the upgrade line. | STD-GLB-009 §Container Images rules 5, 8 and 10 |
| 71 | ✅ Go 1.26.12 and the PostgreSQL rebuild of 2026-12-16 | Done 2026-12-16 (TDD-001 1.35.4). GO-2026-7051 and GO-2026-7052 in the service, and krb5-libs 1.22.3-r0 (three High) in the PostgreSQL base, found by the scans of 2026-12-16. Each closes on the development server when it runs these images. |
| 72 | ⏳ Atlas built with go1.26.12 | Recorded 2026-12-16 (TDD-001 1.35.4). Atlas 1.4.5 is built with go1.26.11 and x/net v0.63.0 (GO-2026-7051, GO-2026-7052, GO-2026-7037, High). `affected` until the next Atlas release, review **2026-12-23**, time ends 2027-02-14. |

## Waiting on nothing

No item above waits on the Keycloak proof-of-concept. The three questions that touch
this domain — projected context representation, session removal granularity, context
switch mechanism — are answered in `identity-kernel` and consumed by `identity-control`.
They change how Membership reaches Keycloak, not what Membership is.

## API specification (ADR-GLB-010 §5.1)

✅ `api/openapi.yaml` is this service's published HTTP contract, an OpenAPI 3.1 document kept by hand
beside `internal/httpapi/routes.go` (2026-10-20). ADR-GLB-010 §5.1, accepted 2026-10-20, asks that
"Each served API SHALL publish its specification (OpenAPI for HTTP) as a versioned artifact".

- **Published as a versioned artifact in this repository.** A consumer pins it by commit. It is not
  served by the deployable: nothing reads it at run time, and serving it would add an unauthenticated
  route.
- **`info.version`** follows ADR-GLB-006: major for a change that breaks a client, minor for an
  addition, patch for a correction of the text. It is bumped in the commit that changes the routes.
- **Each operation names its mux pattern** in `x-mux-pattern`, exactly as routes.go writes it, and
  its caller in `x-route-class`: probe, anonymous, tenant, provider, eligible, consumer-or-provider,
  self, provider-or-reporter:provisioning, reporter:obligation and reporter:invitation-resolve (1.2.0).
- **Checked in CI, twice.** `internal/httpapi/openapi_test.go` fails when routes.go registers a route
  no operation names, or an operation names a route routes.go does not register or a path that route
  does not serve. The verify job's step "the API specification lints" runs Redocly CLI 2.55.0, pinned
  by digest, with every rule of its recommended set an error (`api/redocly.yaml`).
- **Checked in CI: the schemas against the handlers (item 62, 2026-10-22).**
  `internal/httpapi/contract_test.go` sends every exchange of the route tests to
  `github.com/pb33f/libopenapi-validator` v0.16.1 (MIT; libopenapi v0.41.3), which validates an
  `http.Response` and an `http.Request` against an OpenAPI 3.1 document. `get`, `getWith`, `post` and
  the other route helpers call it. The same file is in identity-control, but for the database condition
  on the coverage check.
  - *What fails.* A response whose body does not satisfy the schema its status names; a status the
    operation does not declare; a request a handler accepted that does not satisfy the operation's
    parameters or body. An undeclared `500` is checked as a Problem and passes, because the
    specification does not list unexpected failures.
  - *The success bodies.* The route tests stop a request before the database. The success exchanges
    are `contract_live_test.go` and its `contract_live_*_test.go` files: the handlers on the services
    `cmd/organization-control` wires, each pool on its production login role, against the integration
    database (`TEST_DATABASE_URL`). Each resource is driven through its lifecycle by the API itself.
  - *Coverage.* After a whole run of the package (not with `-run` or `-short`, and not without the
    integration database), every operation has had a success and a problem checked. A route with no
    test fails the run, naming it. CI sets `REQUIRE_INTEGRATION`, so there the check always applies.
  - *Why this approach.* OpenAPI 3.1.0 §4.4: "Models are defined using the Schema Object, which is a
    superset of JSON Schema Specification Draft 2020-12." JSON Schema 2020-12 core §7.6: "JSON Schema
    can be used to assert constraints on a JSON document, which either passes or fails the assertions."
    The validator is that assertion applied to a real response. Its README: "http.Response - Validates
    the response against the OpenAPI specification" and "Document validation is explicitly covered for
    OpenAPI 3.0, 3.1, and 3.2." OpenAPI 3.1.0 §Responses Object: "The documentation is not necessarily
    expected to cover all possible HTTP response codes because they may not be known in advance.
    However, documentation is expected to cover a successful operation response and any known errors."
    That is why an undeclared `500` is read as a Problem and any other undeclared status fails. RFC 9110
    §15.6.1: "The 500 (Internal Server Error) status code indicates that the server encountered an
    unexpected condition that prevented it from fulfilling the request." A recorder, unlike a server,
    sets no `Content-Type`; `net/http`'s `ResponseWriter.Write`: "If the Header does not contain a
    Content-Type line, Write adds a Content-Type set to the result of passing the initial 512 bytes of
    written data to DetectContentType", so the test does the same.
  - *The library.* Chosen over kin-openapi because it validates OpenAPI 3.1 documents natively, with
    the JSON Schema 2020-12 vocabulary. Both are maintained (releases of 2026-10-11 and 2026-10-15).
    `govulncheck -test ./...` reports nothing in a required module. It is a test-only dependency, so
    the deployable's binary does not link it; the radar lists technologies, not Go libraries
    (`01-enterprise/tech-radar.yaml`), and STD-GLB-009 restricts none.
  - *The library's path matcher.* Its radix-tree router cannot tell `{id}:suspend` from `{id}:restore`
    where a document has such paths, so the test resolves the path with the library's
    regular-expression matcher and passes the path item to the validator.

- **The BFF's client is organization-experience's.** ADR-GLB-010 §5.1 has a hand-written client
  contract-tested in CI against this document. ✅ organization-experience #22 (2026-10-20) builds it:
  `contracts/organization-control/openapi.yaml`, pinned at `6a36b8d`, checked by
  `pnpm check:api-contract` (backlog item 57).

## Not this service

Recorded so scope creep is visible rather than convenient:

- Authentication, credentials, sessions, tokens, federation — the identity kernel.
- Applying context into Keycloak and removing Keycloak sessions — `identity-control`.
- Product permissions, entitlements, business roles — their owning domains.
- Physical Tenant provisioning — external, coordinated through desired state. Designed as
  Provisioning Control (`SAD-021`, `PAD-PLT-017`, proposed 2026-11-04), a separate service that
  holds the cloud credentials this one never holds (`ADR-PRV-004`).

This service holds no Keycloak credential. That is what makes the ADR-ORG-001 §5.4
prohibition structural rather than procedural, and it is asserted by test.

## Provisioning Control · what this service adds for it

`SAD-004` 2.8.0 §7.5 and `SAD-021` §7.1 and §13 (scnehaux-architecture, proposed 2026-11-04). Nothing
here starts until the owner ratifies that design. Every existing provisioning route keeps its meaning.
The development server keeps `scripts/dev-provisioning.ps1` and `scripts/dev-deprovisioning.ps1` until
Phase 1 is merged and the owner redeploys.

**Phase 1: the pooled path, with no person reporting `realized`.**

| # | Item | Notes |
| :-- | :-- | :-- |
| P1 | ⏳ `GET /v1/provisioning/requests?state=&operation=&after=&limit=` for the `provisioning` reporter | Items carry `provisioning_request_id`, `correlation_id`, `tenant_id`, `operation`, `desired_profile`, `state`, `requested_at`; a deprovisioning also `offboarding_id` and `legal_hold`. The reporter's reach grows from three routes to four (`ADR-ORG-001 §5.11`) |
| P2 | ⏳ Command event `com.scnehaux.organization.tenant.provisioning.requested` | Identifiers only, written in the transaction of every `tenant.provisioning_request` row: intake, retry, release, resend. Not offered to projection consumers; the three provisioning transitions stay silent as Tenant events |
| P3 | ⏳ A provisioning target, a delivery kind of its own | Subscribes to P2's type alone; no projection, no snapshot, no authority debt; delivered by the per-consumer dispatch of `ADR-GLB-018 §5.4` |
| P4 | ⏳ `TDD-organization-control-003` updated in the same pull request as P1 to P3 | Also corrects its reference for the four isolation profiles: EAD-005 §5.3 does not define them; `PAD-PLT-017 §3.4` does |
| P5 | ⏳ The stand-ins leave the deploy steps | Once Provisioning Control's stack-level proof passes: `deploy-dev` and `docs/runbooks/provisioning.md` stop running `dev-provisioning.ps1` and `dev-deprovisioning.ps1`; they stay at most as CI fixtures for this service's own route tests; `ISMS-007 §Scripts` changes in the same change set |

**Phase 2: dedicated profiles, before the first non-pooled Tenant.**

| # | Item | Notes |
| :-- | :-- | :-- |
| P6 | ⏳ `POST /v1/provisioning/progress {correlation_id, stage, expected_by}` | The sweep ages a request against `expected_by` when set, capped at 8 days |
| P7 | ⏳ `requested_by` on each item of P1's read | For the approval check of `ADR-PRV-002 §5.3` |
| P8 | ⏳ `provider:provisioning` as a registered provider scope, projected to Provisioning Control | As `provider:identity-control` is; needs the same activation surface, which no console has today |
| P9 | ⏳ In production, a person's `POST /v1/provisioning/realized` accepted only under an emergency grant | Break-glass, the owner's decision of 2026-11-04 (`SAD-021 §5.5`): a provider under an activated eligible grant is refused; under an emergency grant the reason names the incident and the health checks run, the access is recorded with the authority `emergency`, and every use alerts the Information Security Officer for review within 1 working day. `failed` stays open to a provider; `docs/runbooks/provisioning.md` C changes in the same pull request |

## Gates

**Design gate. Met.** All five designs at `1.0.0` or later, no design contradicting another or the
implementation, and `approved_version_not_stable` now refuses a regression in CI.

**Production gate.** The design gate, plus: restore evidence for the Organization
Database including outbox and projection cursor state, cross-tenant denial proven as
the runtime role, measured accept-to-publication delay inside budget for priority
events (measured on every `deploy-dev` run from 2026-10-07; the first run read a maximum of 833 ms
from acceptance to identity-control's applied receipt, against 10 s; backlog item 18), `SUPERSEDED`
resolution built (backlog item 1, done), and runbooks written for revocation not enforced within
budget, projection drift repair, provider-access review, stuck offboarding, and dead-letter
resolution (written 2026-10-07, `docs/runbooks/`, backlog item 39). The provider-access review reads
`audit.privileged_access` through the API and records each review from 2026-10-08 (backlog item 40).

Restore evidence for the Organization Database (2026-10-08, TDD-organization-control-001 1.20.0
§Restore Evidence, STD-GLB-002 §Restore Evidence): `deploy-dev`'s last step,
`scripts/dev-restore-drill.sh`, runs on every change and daily. It begins an offboarding, backs the
wired stack up with `deploy/dev/backup.sh`, deletes its volume, and restores with
`deploy/dev/restore.sh` (roles, then `pg_restore --create --exit-on-error`). It requires the schema
with owners, grants and RLS policies, the migration version, every table's rows and checksum, every
sequence and the roles to equal the source's. The outbox, its per-consumer delivery, the delivery
receipts, the subscriptions and the consumer registry with its marks must be non-empty. The restarted
service must answer the provider grants, Organizations and offboardings identically, and the recovery
must finish inside the 15-minute RTO. The drill also proves `backup.sh`'s retention by count
(2026-10-20, TDD-organization-control-001 1.28.0 §Restore Evidence steps 3a and 4a, `STD-GLB-009` rule
9): in a directory seeded with 16 older complete sets, a lone file and a `.partial`, a backup keeps
exactly the newest 14 complete sets, the one it wrote among them, and leaves the other two alone; a
backup run while the database is down fails and deletes nothing. The record is the job's
`restore-evidence` artifact. First run, deploy-dev run 37826477189: 32 tables and 428 rows equal,
among them 52 outbox events, 46 deliveries and 44 receipts; the restore took 3.4 s, and the
recovery to the verified read 37.5 s, against 900 s. Two gaps stay recorded, not claimed:

- **RPO.** A daily `pg_dump` loses up to 24 hours, against PAD-PLT-002's 1 minute, which needs WAL
  archiving with point-in-time recovery on the production platform.
- **A restore to an older point** is reconciled for Memberships and contained by a pause of Tenant
  administration (backlog item 41, `docs/runbooks/organization-database-restore.md`). From 2026-10-20
  Tenant security versions and provider grant versions are bumped by 10^9 before the service serves
  (`ADR-ORG-003 §5.5`, `organization-migrate -stage=restore-bump`, run by `deploy/dev/restore.sh`), and
  the drill proves the bump; the Membership advance is still proven by integration tests, not by the
  drill, which restores to the instant of its own backup.
- **The provisioning system is still external** (2026-10-19, backlog item 45). No system that builds
  a Tenant's isolation boundary and reports `realized` or `failed` exists yet; on the development
  server an operator stands in for it with `scripts/dev-provisioning.ps1`, which production never
  runs. Production needs that system and its owner. How it authenticates is decided (2026-10-20,
  `ADR-ORG-001 §5.11`): as a reporter workload registered for `provisioning`, with its own key, admitted
  on the report routes alone (`TDD-organization-control-001` §Reporters); the development stand-ins
  already report that way. This repository does not build the system: physical Tenant provisioning is
  out of scope (§Not this service).
- **The invitation link is not delivered to the invited address** (2026-10-19, backlog item 47).
  `ADR-ORG-007 §5.5` has the Notification Platform deliver the link when an invitation is issued, so
  the administrator never handles the token, and makes that delivery a production gate. No
  Notification Platform exists yet, so this service requests no delivery: the token is returned once
  to the administrator, and on the development server organization-experience shows the link once
  for the administrator to send. Production needs the Notification Platform (`PAD-PLT-005`) and the
  issue command requesting the delivery.
- **The domains that own offboarding obligations are external too** (2026-10-19, backlog item 46).
  Product, HCM, billing and audit resolve their obligations through `POST /v1/obligations/{id}/resolve`
  naming themselves, and the provisioning system reports deprovisioning through `POST
  /v1/offboardings/{id}/deprovisioning`. Decided 2026-10-20 (`ADR-ORG-001 §5.11`): each domain is a
  reporter workload registered for `obligation:<domain>`, bound to that domain by its record, and the
  only caller of `/resolve`; no provider resolves an obligation. Production needs each domain's
  workload and owner; on the development server `scripts/dev-obligation.ps1` and
  `scripts/dev-deprovisioning.ps1` report as development reporters.

### Information security gates (ISMS-005, 2026-11-01)

The approved risk treatment plan
([ISMS-005](https://github.com/anshacerbia2/scnehaux-architecture/blob/main/07-isms/ISMS-005-risk-treatment-and-soa.md#treatment-plan))
makes these production gate items for this repository. Each risk (R) is rated in
[ISMS-004](https://github.com/anshacerbia2/scnehaux-architecture/blob/main/07-isms/ISMS-004-risk-register.md#the-register);
each action (T) has its owner role and target date there. When an action completes, this list and
the SoA in ISMS-005 change together.

- ⏳ **The alert rules are evaluated and delivered to a person** (T10, R16; before production).
  `observability/alerts/` is tested in CI, but nothing evaluates it on the development server.
  Development: a scheduled check of `maintenance`'s exit code by 31 December 2026.
- ⏳ **The Organization Database archives continuously, with copies off the host** (T11, R4; before
  production), which also closes the RPO gap recorded above.
- ⏳ **The privileged-access record reaches Audit & Evidence** (T13, R5; before production).
- ⏳ **A path to erase a person's data, and a record of processing** (T39; before production).
- ⏳ **A failed backup is reported** (T9, R18; by 30 November 2026).
- ⏳ **Production secrets come from a managed store, never from `.env`** (T23, R7; before
  production).
- ✅ **A failed scheduled run alerts the Information Security Officer** (T4, R21; brought forward by
  ISMS-008 NC-4, built 2026-11-11, assigned to the owner 2026-11-12).
  `.github/workflows/scheduled-failure-alert.yml` runs when a scheduled run of `ci`, `deploy-dev` or
  `image-scan` completes. A failure opens one issue per workflow, labelled `scheduled-failure` and
  assigned to the repository owner's account, so GitHub notifies it whatever its watch settings; a
  further failure comments on it, and the next scheduled run that passes closes it. In effect from
  its merge, because `workflow_run` reads the default branch.
- ✅ **Secret scanning in CI** (T5, R7; due 15 December 2026, done 16 December 2026, one day late), as STD-IAM-001 §5 lists.
  `.github/workflows/secret-scan.yml` runs `scripts/secret-scan.sh` on every push and pull request: gitleaks 8.30.1,
  pinned by the SHA-256 its release publishes, scans the whole history with findings redacted in the public log.
  `.gitleaks.toml` extends the default rules and allows only findings that are not secrets, each by path and, where it
  can, by rule and match, with the reason. The first scan found no secret. GitHub's secret scanning and push protection
  are on as well (enabled 16 December 2026), with no open alert.
- ⏳ **The shared workflows are called at a pinned commit** (T6, R14; by 31 December 2026). Today
  `linter.yml` and `deploy-dev-skeleton.yml` are called from scnehaux-architecture's `main` branch,
  so a change there changes what this repository's CI runs.
- ⏳ **A second person's approval on `main`** (T19, R19 and R23; before production). A ruleset
  requires one approval once a second maintainer exists; until then each merge is a recorded risk.
- ⏳ **Tenant outcomes come from the provisioning system, not a person** (T46, R25; before
  production). Items P1 to P5 above.
- ⏳ **In production a person reports `realized` only under an emergency grant; dedicated plans are
  approved by the Platform Engineering lead, never the requester** (T47, R25 and R26; before the first
  non-pooled Tenant). Items P6 to P9.
- ⏳ **Deprovisioning holds and the legal-hold check are tested end to end** (T48, R27; before the
  first non-pooled Tenant). This service's part: `legal_hold` on P1's read.

## Repository governance

**2026-10-20: `ee98ec4` reached `main` without a pull request, and stays in history.** STD-GLB-009
1.10.0 §Security & Access Governance asks a commit that reached a default branch otherwise to be
"recorded and dispositioned, never rewritten", in its repository's ROADMAP. This is that record.

- **What it changed.** `ee98ec4`, committed 2026-10-07 16:08 UTC, "systemproof: pin
  foundation-reference at the proof that names the version", changed one line of
  `systemproof/foundation-reference.rev`, from `3d20d84` to `20fdd6a`. It is on `main`'s
  first-parent history, between the merges of #56 and #57, not inside a pull request's merge.
- **What superseded it.** Pull request #60 replaced that line the same day: its commit `179316d`
  (19:38 UTC) changed `20fdd6a` to `4a93d9d`, and the pull request merged at 19:48 UTC. `e559ac3`
  replaced it again on 2026-10-15 (`de3619a`), and item 59 on 2026-10-20 (`5653681`). None of its
  content is on `main`: `20fdd6a` appears in no file there.
- **When the ruleset took effect.** Ruleset 24664127, "main via PR only", was created at 16:32 UTC
  that day, 24 minutes after the commit. It targets the default branch with `deletion`,
  `non_fast_forward` and `pull_request`, and has no bypass actors (GitHub API, read 2026-10-20).
- **Why it is neither rewritten nor reverted.** History is not rewritten: "Rebasing (or any other
  form of rewriting) a branch that others have based work on is a bad idea: anyone downstream of it is
  forced to manually fix their history". A revert is used only when the content is still there to
  undo, because "git revert is used to record some new commits to reverse the effect of some earlier
  commits", and here nothing of it is left. The record is what NIST CM-3 asks: "Document
  configuration change decisions associated with the system", including "unscheduled or unauthorized
  changes" (all three as STD-GLB-009 quotes them).

## Debt, named rather than implied

One item. Until 2026-10-20 there were two; the first was never debt, and is folded into the one
below.

### RLS outside HCL (Pro only)

Recorded first as "`atlas migrate lint` is Atlas Pro only since v0.38", retitled 2026-10-20.

**The lint half was never debt, and is not a waiver.** `ADR-GLB-004` §5.1 (amended 2026-08-18 and
2026-10-20) states the destructive gate as a property, met by `atlas migrate validate`, a
destructive-statement gate and the synchronisation check: "A pipeline that implements items 1 and 2
meets this gate. It is not a waiver, and a ROADMAP does not describe it as one." CI runs all three.
The destructive-statement gate is squawk v2.70.0, pinned by version and checksum, over every
migration after `20261019120000_remove_identity_verified` (`.squawk.toml`). squawk parses each
statement, so a word in a comment is not flagged, and a reviewed approval is a rule-scoped
`-- squawk-ignore <rule>` comment on the line before the statement. The reviewed text match stays
over the migrations up to that cutover, whose `atlas:destructive-approved` lines cannot be edited
without breaking `atlas.sum`, and keeps `TRUNCATE` after it, which squawk does not flag. CI pins the
Atlas CLI to v1.3.4, the migrate image's release (§5.4). Both rules are now `ADR-GLB-004` §5.1 item 2's
own (amended 2026-10-20, scnehaux-architecture #109): squawk bans only `TRUNCATE … CASCADE`, so the
text match for `TRUNCATE` stays beside it, and every new migration opens with
`SET LOCAL lock_timeout = '5s'` and `SET LOCAL statement_timeout = '60s'`, which squawk's
`require-timeout-settings` enforces. Both were already so here (`ci.yml`, `.squawk.toml`, and
`20261020171845_add_reporter_and_reconciliation_interval.sql`); this records the source.

**What stays Pro-only is the title.** Atlas models RLS policies in HCL only for Atlas Pro users:
"Policies are available only to Atlas Pro users. To use this feature, run: atlas login" (`ADR-GLB-002`
§6, amended 2026-10-20). This repository declares RLS policies, so they live outside HCL, in
`internal/controldb/rls.sql`, which `organization-migrate -stage=post` applies after
`atlas migrate apply`. The free CLI shows the same: v1.3.2's `schema inspect` emits no trace of
`ENABLE`/`FORCE ROW LEVEL SECURITY` or `CREATE POLICY`.

**What this does not cost.** A runtime role cannot remove a policy: neither holds DDL and neither
owns a table. Drift heals on deploy, because `rls.sql` recreates every policy on every run and
discovers its table set from the catalog — so a new table is protected without anyone extending a
list, which a declarative set would require.

**What it costs.** No diff. A policy change cannot be reviewed as a schema change, and drift
cannot be detected without applying anything.

**What it does not cost, contrary to the first version of this note.** Production safety. The
gap that mattered was never reconciliation — it was that nothing checked production between
deploys, and a declarative tool would not have closed that either, because reconciliation happens
at deploy time. `posture.AssertIsolation` (moved from `internal/controldb` on 2026-10-07) closes it:
`-stage=post` calls it as a post-condition, and `cmd/organization-control` calls it at startup and
behind `GET /readyz` (TDD-organization-control-001 1.19.0 §Verifying the Posture at Runtime). Six
weakenings are tested and each is detected, and every one of them leaves the schema matching its
declared state — which is why a schema tool would not have caught them.

### Resolving it

Buying Atlas Pro stays `ADR-GLB-004`'s preferred upgrade ("not rejected, deferred", its
Alternative C). It moves the policies into `schema.hcl`, and supplies `atlas migrate lint` (§5.1
item 4), whose configuration `atlas.hcl` keeps. Short of it, the alternative is writing a policy
differ, which is not work this repository should own. Until then the policies are applied by an
idempotent stage and checked at runtime, without a diff, and that is the honest description.
