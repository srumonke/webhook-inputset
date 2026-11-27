# Jira-driven deploys in Harness: dynamic input-set routing + payload injection

One Jira webhook picks **which Input Set** a Harness pipeline loads (by release
version) and injects **per-event values** from the same payload (ticket key,
target environment) on top of it — without anyone selecting an input set by hand.

This repo is the authored source for pipeline
[`jira_routed_deploy_demo`](https://app.harness.io/ng/account/AM8HCbDiTXGQNrTIhNl7qQ/all/orgs/default/projects/Sruthi/pipelines/jira_routed_deploy_demo/pipeline-studio/?storeType=INLINE)
and only that pipeline: its input sets, its triggers (including three disabled
probes that *are* the experiment), Jira-shaped test payloads, and the Jira
Automation rule that would send them in production.

Harness project **Sruthi**, account `AM8HCbDiTXGQNrTIhNl7qQ`, org `default`.
Built and verified **2026-11-19/20**. Everything here ran for real; execution
IDs are quoted throughout.

**Nothing deploys.** The pipeline prints, asserts, and gates — no GitOps, no PR,
no cluster. It is safe to re-run live as often as you like.

---

## Contents

| Path | What it is |
|---|---|
| `pipelines/jira_routed_deploy_demo.yaml` | **The pipeline.** 4 runtime inputs, no hardcoded version / service / ticket. Stage 1 routing + release gate; stage 2 Jira write-back (gated off). |
| `input-sets/release_4_1_3.yaml` | Aligned set, the one to demo with. Tagged `release: 4.1.3`. |
| `input-sets/release_4_1_6.yaml` | Aligned set. Tagged `release: 4.1.6`. |
| `input-sets/release_4_1_7.yaml` | **Deliberately misaligned** (`everest_b=4.1.6`) so the release gate blocks. |
| `triggers/release_4_1_{3,6,7}_deploy.yaml` | Per-release triggers, one per input set. Static `inputSetRefs` **plus** `inputYaml` injection — the combination the UI refuses to save. |
| `triggers/probes-disabled.yaml` | The three probes behind Findings 1 and 2. Kept disabled as controls. |
| `payloads/*.json` | Jira-shaped webhook payloads: happy path, misaligned release, uncut release. |
| `scripts/fire-webhook.sh` | Fires a payload and then **verifies an execution was actually created**. |
| `snippets/jira-automation-send-web-request.md` | The Jira side, field by field. |
| `DEMO-WALKTHROUGH.md` | Presenter runbook: 3 acts, ~3 minutes, pre-flight and failure table. |

## Quick start

```bash
# happy path: 4.1.3 payload at the 4.1.3 trigger -> input set release_4_1_3
./scripts/fire-webhook.sh payloads/jira-4.1.3-prod-CS-26.json

# the sad path: Jira says 4.1.7, the services are not all on 4.1.7
TRIGGER=release_4_1_7_deploy ./scripts/fire-webhook.sh payloads/jira-4.1.7-dev.json

# a release that was never cut in Harness: no trigger, no input set
TRIGGER=release_4_1_9_deploy ./scripts/fire-webhook.sh payloads/jira-4.1.9-uncut.json
```

Each trigger pins its release in `payloadConditions`, so the payload and the
`TRIGGER` have to agree — firing the 4.1.7 payload at the 4.1.3 URL is refused.
That is deliberate; see [Self-verifying routing](#self-verifying-routing).

Two pre-flight checks, both of which have bitten before:

1. **A delegate must be connected.** Stage 1's shell steps are `onDelegate: true`;
   with no delegate the run sits in `Queued` and nothing happens.
2. **Check the triggers are `enabled`.** They have been found switched off
   between sessions. As of 2026-11-27, `release_4_1_3_deploy` is **enabled**;
   `release_4_1_6_deploy` and `release_4_1_7_deploy` are **disabled** and need
   enabling before the commands above that use them. The three probes are
   disabled on purpose — leave them.

> **Note on the webhook URLs in this repo.** Custom webhook triggers on this
> account accept an unauthenticated POST — the URL alone starts a run. Since this
> pipeline only prints and asserts, publishing them costs nothing here, but do
> not copy this pattern onto a trigger that deploys.

## Recreating the entities

Author the **triggers** in the trigger's **YAML editor** or over the API, never
the visual editor — re-saving a trigger from the visual editor silently drops
either `inputSetRefs` or `inputYaml`, which is the entire mechanism. Pipelines
and input sets paste into their YAML editors without any such caveat.

Harness strips YAML comments on save, so the files here carry the reasoning and
the live entity is the stripped equivalent. The files are the source of truth;
diff against live before assuming they match.

---

## The question we were asked

Three things were believed to be blocked:

1. **Manual overhead** — a deploy needs a Jira ticket *and* a hand-made input set,
   then a hand-pulled trigger.
2. **Platform limitation** — "a trigger cannot reference a static input set *and*
   inject dynamic runtime variables from the webhook payload."
3. **Version mismatch** — Jira tracks one system-level version (`4.1.6`); the 26
   microservices each have their own. One Jira event has to fan out to the right
   per-service versions, per environment.

## The answers, in one table

| Claim | Verdict | Evidence |
|---|---|---|
| A trigger can't use an input set AND inject payload values | **FALSE.** It can. This is a **UI-only** limitation — the YAML/API accepts both. | exec `v3AazBi4TUqmcKpPBwC92w` |
| Harness can match an input set by **tag** at trigger time | **No such feature.** Input sets have tags, but no trigger-side tag selector. | n/a |
| `inputSetRefs` can be an **expression** derived from the payload | **FALSE — not evaluated.** Compared as a literal identifier. | Probe A, below |
| …even in the form **the docs give** (`<+<+trigger.payload.input_set_refs>.split(",")>`) | **Also FALSE** on a Custom webhook trigger. | Probe B, below |
| A Jira event can still route itself to the right per-release input set | **TRUE** — route one level up, in the URL, not in `inputSetRefs`. | canonical run `Wl9ZODsZR56m2zbXhgpjzw` |
| Harness steps can write the decision back onto the Jira ticket | **Shape is built, but UNPROVEN.** Gated off: no Jira connector on this account can read or write an issue. | Finding 5 |

### Finding 1 — the headline: the stated blocker does not exist

A trigger **can** reference an input set and inject payload values simultaneously.
Use `inputSetRefs` **and** `inputYaml` together:

```yaml
inputSetRefs:
  - release_4_1_6                       # per-release service versions
inputYaml: |                            # per-event values from the payload
  pipeline:
    identifier: jira_routed_deploy_demo
    variables:
      - name: jiraTicketKey
        type: String
        value: <+trigger.payload.issue.key>
      - name: targetEnv
        type: String
        value: <+trigger.payload.issue.fields.environment>
```

The UI makes these look mutually exclusive. They are not — **the restriction is in the
form, not the engine.** Author the trigger in the YAML editor or over the API.

Two sub-findings that matter more than they look:

- **The merge is by variable NAME, not whole-array.** `inputYaml` listing only
  `jiraTicketKey` and `targetEnv` left `releaseVersion` and `serviceVersions` intact
  from the input set. The docs warn that overriding an array means supplying the
  **entire** array; that warning does **not** apply to `pipeline.variables`.
  Verified in the log below — three values, two sources, one execution.
- **`inputYaml` wins.** Where both define a variable, the trigger's value is used.
  So an input set can carry a deliberately-invalid placeholder that the trigger must
  overwrite — which is exactly how the demo *proves* the injection happened rather
  than assuming it.

Verbatim, execution `v3AazBi4TUqmcKpPBwC92w`:

```
--- from the TRIGGER payload (per-event) ---
jiraTicketKey     : CS-26
targetEnv         : prod
--- from the MATCHED INPUT SET (per-release) ---
releaseVersion    : 4.1.6
serviceVersions   : everest_a=4.1.6,everest_b=4.1.6
PASS: ticket key injected from payload -> CS-26
PASS: input set matched, release version -> 4.1.6
PASS: environment resolved from payload -> prod
```

### Finding 2 — dynamic `inputSetRefs` genuinely does not work

Both probes were fired at a real Custom webhook with a real payload. Both were
**accepted** (`status: SUCCESS`) and then **created no execution at all** —
`INVALID_RUNTIME_INPUT_YAML`. Harness echoed the expression back as if it were an
identifier:

**Probe A** — derived by string surgery:
```yaml
inputSetRefs:
  - <+"release_" + <+trigger.payload.issue.fields.fixVersions[0].name>.replace(".","_")>
```
```
The following input set identifiers do not exist for pipeline
'jira_routed_deploy_demo': <+"release_" + <+trigger.payload...>.replace(".","_")>
```

**Probe B** — the form **the Harness docs publish** for this exact use case:
```yaml
inputSetRefs:
  - <+<+trigger.payload.input_set_refs>.split(",")>
```
Same failure, *even though the payload did contain an `input_set_refs` key*.

> The docs both advertise this feature and, a few lines later, state
> *"Limitation: You cannot pass the stages or inputRefs as an expression in the
> trigger payload."* The second statement is the true one, at least for Custom
> webhook triggers. **Do not design around the advertised behaviour.**

Both probes are kept in the project, **disabled**, as negative controls
(`triggers/probes-disabled.yaml`).

**Beware the failure mode:** the webhook returns HTTP 200 `{"status":"SUCCESS"}`
and nothing runs. "SUCCESS" means *the event was accepted*, not *a pipeline
started*. Always confirm via
`GET /pipeline/api/webhook/triggerExecutionDetailsV2/{eventCorrelationId}` and look
for `status: TARGET_EXECUTION_REQUESTED` plus a non-null `pipelineExecutionId` —
`scripts/fire-webhook.sh` does this for you.

### Finding 3 — so route one level up

Since the *ref* cannot be computed, compute the *address* instead. Jira
Automation interpolates the release version into the webhook URL, so the **URL**
picks the trigger and the trigger picks the input set:

```
...&triggerIdentifier=release_{{issue.fixVersions.first().name.replace(".","_")}}_deploy
```

```
Jira  ──URL carries the version──▶  release_4_1_3_deploy
                                      │ inputSetRefs: release_4_1_3   (per-release)
                                      │ inputYaml:    ticket + env    (per-event)
                                      ▼
                             jira_routed_deploy_demo
```

One trigger + one input set per release, created as a pair at release-cut.
Nothing extra runs at dispatch time, so there is nothing extra to fail. The
whole convention is that one smart value: `4.1.3` → `release_4_1_3_deploy`.

**If your Jira automation can't do string surgery on a URL**, the alternative is
one fixed URL on a small forwarding pipeline that derives the trigger name in
shell and re-POSTs the event — Jira then never encodes a Harness naming
convention, at the cost of one extra execution per deploy. That dispatcher was
built and verified (runs 4-8 below went through it), but it is a **separate
pipeline** and so is not part of this repo; see
`snippets/jira-automation-send-web-request.md`. The per-release triggers and
input sets are identical either way.

### Finding 4 — environment needs no Jira lookup step

The brief floated adding a Jira step at the start of the pipeline to fetch the
environment. **Not needed.** Jira's built-in `environment` field is already in the
webhook payload, so `inputYaml` injects it directly:
`value: <+trigger.payload.issue.fields.environment>`.

That also keeps the env **out** of the input-set identity. Folding env into the
input set would mean `release_4_1_6_dev` / `_test` / `_prod` — 3× the input sets for
no gain, since the service-version map is the same for all three.

Keep the pipeline-side Jira lookup only if the environment is **not** on the ticket
and has to be inferred from something else.

### Finding 5 — no Jira connector on this account can read an issue

The flow was meant to close the loop with real Jira steps: `JiraApproval`
cross-checking the ticket summary against the resolved version, then `JiraUpdate`
commenting the routing decision back onto the ticket the payload named. That is
stage 2, `jira_feedback`. **It is written, saved, and gated off**, because the
credential does not work.

Evidence, in order of how conclusive it is:

| Probe | Result |
|---|---|
| A read-only `JiraApproval` probe on **CS-8** — a ticket visible in the Jira UI, criteria that can never be false | `ZAdsUnvXSr-QI0l1Fqt2Kg` **Failed in 10s**: `Invalid issue key: CS-8. This could also be caused by expired or invalid Jira connector credentials`. Log confirms it reached `https://harness.atlassian.net` and a delegate took the task. |
| `JiraCreate` into project **CCM** | `yzQ8byxiR3CLi2Z4kcnCpA` **Aborted**: `Invalid project: CCM` |
| `JiraCreate` into project **CS** | `3pT8iBTlRRq0v_kP755UJA` **Aborted**: `Invalid project: CS` |
| `ticket_cross_check` against CS-26 in the real flow | **Aborted**: `Invalid issue key: CS-26 ...` |

It rejects **every** project key and **every** issue key, including ones that
demonstrably exist. That is a credential fault, not a key fault. It also matches
the finding recorded separately for the `everest_hotfix_deploy` work: this
connector's token is answered **401 by `/rest/api/2/myself`** even though the
connector tests green in the UI.

**Why the error is misleading, and worth remembering:** Jira Cloud answers
**404, not 401**, for an unauthenticated read of a private issue. So a dead
credential is indistinguishable from a missing ticket — Harness surfaces both as
`Invalid issue key`. The only two Jira connectors on the account are
`account.CCM_Jira` (this one) and `account.asdf`, which points at
`https://test.com`.

Consequence for the demo: pipeline variable **`enableJira`** defaults to `"false"`
and stage 2 carries `when.condition: <+pipeline.variables.enableJira> == "true"`.
The stage renders **Skipped** — grey, honest, and not a red run. Turning it on is
three steps and no YAML edits; they are written out in `DEMO-WALKTHROUGH.md` §5.
The gate is deliberately on a *variable*, not a comment-out, so the shape stays
readable on screen and switches on the moment a working connector exists.

Before flipping it, prove the credential in isolation: a throwaway
`JiraApproval` against a ticket you can see in the browser, with criteria that
can never be false. Success in seconds means the connector can read issues;
`Invalid issue key` means it cannot, and nothing downstream will work.

Nothing in stage 1 touches Jira, so the routing and injection findings above do
not depend on any of this.

---

## The pipeline

Two stages, `allowStageExecutions: true`.

**Stage 1 `resolve_routing`** (Custom, read-only, failure strategy `Abort`):

- `show_routing` — prints the two sources side by side and **asserts** both
  fired. A surviving `PLACEHOLDER_TICKET` means the trigger's `inputYaml` did not
  apply, and the step fails loudly rather than deploying something wrong.
- `versions_aligned` — the release gate (below). Exports `RESOLVED_VERSION`,
  `RESOLVED_TICKET`, `RESOLVED_ENV` as step outputs, so real deploy stages read
  them instead of re-deriving them.

**Stage 2 `jira_feedback`** (Custom, gated off by `enableJira`): `JiraApproval`
cross-check then `JiraUpdate` comment-back, using the **injected** ticket key.
This is the downstream consumer that makes injection necessary at all — a static
input set could never address the right ticket.

### The version-alignment gate

`serviceVersions` is the mapping Jira cannot express: `everest_a=4.1.6,everest_b=4.1.6`.
Step `versions_aligned` fails the run unless **every** service sits on the release
version. `release_4_1_7` is misaligned on purpose, so the same pipeline demonstrates
both outcomes with no editing. Verbatim, `pZF21fedST2ZD-ieOGxPOQ`:

```
OK        everest_a -> 4.1.7
MISMATCH  everest_b -> 4.1.6 (release is 4.1.7)
Release gate FAILED: set not aligned on 4.1.7.
```

### Self-verifying routing

**The per-release triggers carry payload conditions on the version**, so routing is
self-verifying: a 4.1.7 payload POSTed to the 4.1.6 URL is *rejected*, not
mis-deployed. Worth keeping even though the URL already encodes the release — it
turns a silent mis-route into a visible refusal.

---

## Verified runs

Executions marked *(via dispatcher)* were fired at the one-fixed-URL forwarding
pipeline described in Finding 3, which is not part of this repo; the execution of
`jira_routed_deploy_demo` itself is identical either way, since in both shapes it
is the per-release trigger that starts it.

| # | Payload | Path | Result |
|---|---|---|---|
| 1 | 4.1.6 / prod | `probe_c_static_ref` direct | **Success** `v3AazBi4TUqmcKpPBwC92w` — Finding 1 |
| 2 | 4.1.6 / prod | derived-ref probe | **No execution**, `INVALID_RUNTIME_INPUT_YAML` — Finding 2 |
| 3 | 4.1.6 / prod | documented payload-ref probe | **No execution**, `INVALID_RUNTIME_INPUT_YAML` — Finding 2 |
| 4 | 4.1.6 / prod | → 4.1.6 trigger *(via dispatcher)* | `3s0iMV-0Rv66teHz0UD1rQ` **Success** → deploy `LjRu_0jTQf2haHaHEI5lvQ` **Success** |
| 5 | 4.1.7 / dev | → 4.1.7 trigger *(via dispatcher)* | `O0XgyFnyRQ2livjA6XbDBA` **Success** → deploy `pZF21fedST2ZD-ieOGxPOQ` **gate blocked** |
| 6 | 4.1.9 / prod | release not cut *(via dispatcher)* | `vC9zM5WMQBOW64XKb5oxyQ` **failed clean**: `No enabled custom trigger found ... release_4_1_9_deploy` |
| 7 | 4.1.3 / prod, CS-26 | → 4.1.3 trigger *(via dispatcher)* | `kODfnt3sRDOWVWNk6mszgQ` → deploy **`Wl9ZODsZR56m2zbXhgpjzw`** **Success**, 10s, `triggered_by: release_4_1_3_deploy`, Jira stage `Skipped` |
| 8 | 4.1.3 / prod, CS-26 | → 4.1.3 trigger *(via dispatcher)* | **2026-11-20 re-run.** `l3MQbZ8VRt-usbBm-MI9RA` (seq 6) → deploy **`He6_FVNOQiu_4vETLTKIEQ`** (seq 6) **Success**, 12s. Identical output to run 7. |

Run 6 is the one to show a sceptic: an unknown release fails **loudly**, naming
the missing entity, rather than deploying something wrong.

**Run 7 is the canonical demo run** — the whole flow green through entities created
minutes earlier, with the Jira stage gated off (Finding 5). Verbatim `versions_aligned`:

```
OK        everest_a -> 4.1.3
OK        everest_b -> 4.1.3
Release gate PASSED: whole set aligned on 4.1.3.
Script Output:
RESOLVED_ENV=prod
RESOLVED_TICKET=CS-26
RESOLVED_VERSION=4.1.3
```

**All six triggers were found `enabled: false` on 2026-11-20** (both the demo ones
and the three probes — cause unknown; they were enabled when run 7 was recorded).
`release_4_1_3_deploy` was re-enabled over the API and **kept `inputSetRefs` +
`inputYaml` together** through the round-trip — a second, incidental confirmation
of Finding 1 and of the "don't re-save from the UI" rule.
**Check `enabled` before any demo.**

---

## Gotchas worth carrying forward

1. **Custom webhook triggers in this account need NO auth header.** Every `curl`
   here omitted `X-Api-Key` and returned 200. Convenient for a demo; worth a look
   before production, since the URL alone can start a deploy.
2. **HTTP 200 + `"status":"SUCCESS"` does not mean a pipeline ran.** See Finding 2.
3. **Harness rewrites trigger descriptions** into escaped single-line YAML on save.
   Harmless, but a round-tripped trigger will not match your file byte-for-byte.
   Comments are stripped from pipelines and input sets too.
4. **Array indexing works in payload conditions and `inputYaml`** —
   `<+trigger.payload.issue.fields.fixVersions[0].name>` resolves correctly in both.
   It is only `inputSetRefs` that refuses to evaluate anything.
5. **Step names cannot contain parentheses.**
6. **A forwarding pipeline reports success once the event is accepted**, not once
   the deploy finishes — so if you add the dispatcher shape, do not wire alerting
   to its status. The real outcome is the child execution.
7. **`<+account.identifier>` / `<+org.identifier>` / `<+project.identifier>`** all
   resolve inside a ShellScript step, so a forwarding step needs no hardcoded IDs.
8. **`Invalid issue key` / `Invalid project` from a Jira step usually means the
   CREDENTIAL, not the key.** Jira Cloud answers 404 (not 401) for an
   unauthenticated read of a private issue, and a Jira connector can test green
   in the UI while its token is rejected by Atlassian REST. Settle it with a
   read-only `JiraApproval` against a ticket you can see in the browser before
   debugging anything else. Finding 5.
9. **A pipeline variable is a better off-switch than a comment-out.** Stage 2 is
   gated by `enableJira` + `when.condition`, so the YAML stays complete and
   readable on screen, and the stage renders `Skipped` rather than failing the
   run. Note the `when` block sits on the **stage**, as a sibling of `spec:`.
10. **A YAML `description:` whose value starts with `"` breaks the pipeline save**
    — `expected <block end>, but found '<scalar>'`. Either fold it with `>-` or
    reword so the first character is not a quote.
11. **Run inputs are silently ignored for a fixed (non-`<+input>`) pipeline
    variable.** Check `_inputResolution.matched` if an override seems to vanish.

## Scaling to 26 services and many releases

- Per release you create **two** entities: an input set and a trigger. Both are one
  API call, and they should be created by whatever cuts the release — the same
  automation that knows the per-service versions. The trigger is pure boilerplate —
  only the version strings differ between one release's trigger and the next.
- Per service you add **one entry** to `serviceVersions` in each release's input set.
  The pipeline never changes.
- If creating a trigger per release is unacceptable, the remaining option is to stop
  using input sets as *inputs* and read them as *data*: one permanent trigger, and a
  first step that looks the input set up by tag over the API
  (`GET /pipeline/api/inputSets?pipelineIdentifier=...`, filter on
  `tags.release`) and exports the values. That is genuine tag matching and needs no
  per-release trigger — at the cost of a PAT secret in the pipeline and losing
  native input-set validation. **Not built here**; the project has a `harness_pat`
  secret if you want to.

## Not covered

- No real Jira instance is wired in — payloads in `payloads/` are hand-made but
  Jira-shaped (`issue.key`, `issue.fields.status.name`, `issue.fields.environment`,
  `issue.fields.fixVersions[0].name`). The Jira Automation rule itself is written up
  in `snippets/jira-automation-send-web-request.md` but has not been created in
  Jira. `CS-26` is a real ticket key, but nothing in a run actually reads it from
  Jira while `enableJira` is `"false"`.
- **The Jira write-back has never executed successfully** (Finding 5). Stage 2 is
  saved and shaped correctly but unproven end to end; the only Jira-side evidence
  collected is that the connector credential cannot read or write anything. It
  needs a working connector before it can be claimed as working.
- `fixVersions` is read; if the customer means Jira's *Affects Version*, the path is
  `issue.fields.versions[0].name`. One-word change in two places per trigger.
- Nothing deploys. The target pipeline prints and asserts only — no GitOps, no PR,
  no cluster, no Jira write-back. Wiring the real deploy stages is the next step.
- The tag-lookup variant (last bullet above) is designed but **unbuilt and
  unverified**.
