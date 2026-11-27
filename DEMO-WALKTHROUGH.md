# Demo walkthrough — Jira-payload-routed input sets

Project **Sruthi**, account `AM8HCbDiTXGQNrTIhNl7qQ`, org `default`.
Runs in **~3 minutes**. Nothing deploys, nothing is written to git, and (today)
nothing is written to Jira — every step is read-only, so it is safe to re-run
live as often as you like.

Design rationale and the empirical findings are in `README.md`. This file is
only what to say and what to type.

---

## 0. Pre-flight (do this before you share your screen)

| Check | How | Expected |
|---|---|---|
| A delegate is connected | Harness → Account Settings → Delegates | at least one of `harness-ise-primary`, `ise-lab`, `senthilk8scluster23sep2146pmacctlevel` connected |
| The three input sets exist | pipeline `jira_routed_deploy_demo` → Input Sets | `release_4_1_3`, `release_4_1_6`, `release_4_1_7` |
| The four triggers are enabled | same pipeline → Triggers, and `release_dispatch` → Triggers | `release_4_1_3_deploy`, `release_4_1_6_deploy`, `release_4_1_7_deploy`, `jira_release_approved` |
| Jira stage is off | pipeline variables | `enableJira` = `false` (see §5) |

Stage 1's shell steps run **on a delegate**. If no delegate is connected the
run sits in `Queued` and the demo stalls — this is the only external
dependency, so check it.

Optional, only if you intend to turn the Jira stage on: run pipeline
`jira_connector_probe` with defaults. It must come back **Success in seconds**.
Today it does not — see §5.

---

## 1. The setup (30 seconds, say it, don't click it)

Three claims in the problem statement:

1. Every deploy needs a hand-made Jira ticket **and** a hand-made input set,
   then someone clicks Run.
2. A trigger supposedly cannot reference a selected input set **and** inject
   dynamic values from the webhook payload at the same time.
3. Jira tracks one system-level version (`.6`); the 26 microservices each have
   their own.

Claim 2 is the interesting one, because **it is false** — it is a UI
restriction, not a platform one. That is what the next two minutes prove.

Open `jira_routed_deploy_demo` → **Triggers** → `release_4_1_3_deploy` → YAML:

```yaml
inputSetRefs:
  - release_4_1_3          # the static, selected input set
inputYaml: |                # AND dynamic injection, same trigger
  pipeline:
    variables:
      - name: jiraTicketKey
        value: <+trigger.payload.issue.key>
      - name: targetEnv
        value: <+trigger.payload.issue.fields.environment>
```

Say: *the UI will not let you save these two together. The API will, and the
platform honours both.*

---

## 2. Act 1 — one webhook, routed and injected (the money shot)

This is the Jira-shaped payload. In production Jira Automation sends it; here
`curl` stands in for Jira.

```bash
cd ~/Documents/cegeka/webhook-inputset

cat payloads/jira-4.1.3-prod-CS-26.json

curl -s -X POST \
 'https://app.harness.io/gateway/pipeline/api/webhook/custom/v2?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ&orgIdentifier=default&projectIdentifier=Sruthi&pipelineIdentifier=release_dispatch&triggerIdentifier=jira_release_approved' \
 -H 'content-type: application/json' \
 --data @payloads/jira-4.1.3-prod-CS-26.json
```

Point out the payload carries **no input set name and no Harness identifiers** —
just a ticket key, a fix version, and an environment. Exactly what Jira has.

Response is `{"status":"SUCCESS", ... "eventCorrelationId": ...}`. Then open
**Executions**. Two appear:

- `Release Dispatch` — reads `fixVersions[0].name` = `4.1.3`, turns it into
  `release_4_1_3_deploy`, forwards the payload.
- `Jira Routed Deploy Demo` — **triggered by `release_4_1_3_deploy`**, with
  `inputSetIdentifiers: ["release_4_1_3"]`.

Open the child run → stage **Resolve Routing** → step **show routing**. What
you will see (the verbatim equivalent for the 4.1.6 route is quoted in
`README.md` Finding 1):

```
================ ROUTING RESULT ================
triggered by      : WEBHOOK_CUSTOM

--- from the TRIGGER payload (per-event) ---
jiraTicketKey     : CS-26
targetEnv         : prod

--- from the MATCHED INPUT SET (per-release) ---
releaseVersion    : 4.1.3
serviceVersions   : everest_a=4.1.3,everest_b=4.1.3
================================================

PASS: ticket key injected from payload -> CS-26
PASS: input set matched, release version -> 4.1.3
PASS: environment resolved from payload -> prod
```

**The whole argument is in that one screen**: the top block came from the
webhook, the bottom block came from the input set, in a single execution. The
three PASS lines are assertions — if either mechanism had not fired, the
placeholder would still be there and the step would have failed.

Then step **versions aligned** — this one verbatim from run
`Wl9ZODsZR56m2zbXhgpjzw`, timestamps stripped:

```
OK        everest_a -> 4.1.3
OK        everest_b -> 4.1.3
Release gate PASSED: whole set aligned on 4.1.3.
Script Output:
RESOLVED_ENV=prod
RESOLVED_TICKET=CS-26
RESOLVED_VERSION=4.1.3
```

Canonical green run: **`Wl9ZODsZR56m2zbXhgpjzw`** (run seq 5, 10s,
`trigger_type: WEBHOOK_CUSTOM`, `triggered_by: release_4_1_3_deploy`).

Note `Jira Feedback` shows **Skipped** — §5 explains why, in one sentence, when
someone asks.

---

## 3. Act 2 — claim 3, the per-service version mismatch (30 seconds)

Jira says "4.1.7". The services are not all on 4.1.7. Fire it:

```bash
curl -s -X POST \
 'https://app.harness.io/gateway/pipeline/api/webhook/custom/v2?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ&orgIdentifier=default&projectIdentifier=Sruthi&pipelineIdentifier=release_dispatch&triggerIdentifier=jira_release_approved' \
 -H 'content-type: application/json' \
 --data @payloads/jira-4.1.7-dev.json
```

`versions_aligned` fails:

```
OK        everest_a -> 4.1.7
MISMATCH  everest_b -> 4.1.6 (release is 4.1.7)
Release gate FAILED: the set is not aligned on 4.1.7.
```

Say: *Jira only ever knew one number. The per-service truth lives in the input
set, which is the artifact the release engineer already maintains — and the
pipeline refuses to deploy a set that is not closed at one version.* The stage's
failure strategy is `Abort`, so nothing downstream starts.

---

## 4. Act 3 — the uncut release (20 seconds, optional)

```bash
curl -s -X POST \
 'https://app.harness.io/gateway/pipeline/api/webhook/custom/v2?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ&orgIdentifier=default&projectIdentifier=Sruthi&pipelineIdentifier=release_dispatch&triggerIdentifier=jira_release_approved' \
 -H 'content-type: application/json' \
 --data @payloads/jira-4.1.9-uncut.json
```

4.1.9 has no input set and no trigger. The dispatcher fails with a sentence a
release engineer can act on:

```
release 4.1.9 has not been cut in Harness yet (no input set + trigger pair)
```

Not a 404, not a silent no-op. Cutting a release = create one input set + one
trigger; that is the only per-release manual work left, and it is done once per
release instead of once per deploy.

---

## 5. The Jira stage, and why it is off

Stage 2 `Jira Feedback` exists and is worth reading on screen — `JiraApproval`
cross-checking the ticket summary against the resolved version, then
`JiraUpdate` commenting the routing decision back onto the ticket the payload
named. **It is the reason the ticket key has to be injected at all**: a static
input set could never address the right ticket.

It is gated off by pipeline variable `enableJira` (`"false"`), because **no Jira
connector on this account can read an issue**:

- `account.CCM_Jira` tests green, reaches `https://harness.atlassian.net`, and
  then cannot read `CS-8` — a ticket visible in the Jira UI
  (`jira_connector_probe` run `ZAdsUnvXSr-QI0l1Fqt2Kg`, Failed in 10s:
  *"Invalid issue key: CS-8. This could also be caused by expired or invalid
  Jira connector credentials"*). Jira Cloud answers **404, not 401**, for an
  unauthenticated read of a private issue, so a dead credential is
  indistinguishable from a missing ticket.
- `JiraCreate` likewise fails `Invalid project: X` for **every** project key
  (`CCM`, `CS`) — runs `yzQ8byxiR3CLi2Z4kcnCpA`, `3pT8iBTlRRq0v_kP755UJA`.
- The only other Jira connector on the account, `asdf`, points at
  `https://test.com`.

**To switch it on** (nothing else changes):

1. In the Harness UI, create a Jira connector in project `Sruthi` — your own
   Atlassian account email + an API token from
   id.atlassian.com → Security → API tokens, stored as a Harness secret.
   Create it in the UI so the token never passes through a terminal or a chat.
2. Run `jira_connector_probe` with `jiraConnector` = the new connector,
   `issueKey` = any ticket you can see. Must be **Success in seconds**.
3. Set `jiraConnector` = the new connector and `enableJira` = `true` on
   `jira_routed_deploy_demo`, and make sure the ticket in the payload has the
   release version **in its summary** (the Jexl criteria reads
   `<+issue.Summary>`, not labels).

If asked why the cross-check is a `JiraApproval` rather than a shell `curl`:
the connector credential is rejected by Atlassian REST basic auth, so the
connector is the only path that works — and `JiraApproval` + Jexl gets the
assertion for free. Consequence: it **polls**, so a wrong summary fails at the
5m timeout rather than instantly.

---

## 6. Close — what you'd actually build (30 seconds)

- **One** Jira Automation rule, "Send web request", on transition to
  *Selected for Development* → the single `jira_release_approved` URL. Zero
  per-deploy clicks. The rule is transcribed field-by-field, both routing
  shapes, in `snippets/jira-automation-send-web-request.md`.
- **Per release** (not per deploy): one input set + one trigger, created at
  release-cut time. This is the only manual artifact, and it is the one that
  holds the per-service version map Jira cannot express.
- The payload-driven environment needs **no** Jira lookup step —
  `<+trigger.payload.issue.fields.environment>` is already in the hook.
- Scaling to 26 services changes nothing structural: one more `svc=version`
  pair per input set.

**The one real platform gap**: `inputSetRefs` is never expression-evaluated, so
a trigger cannot *choose* its input set — including in the form the Harness docs
publish (`<+<+trigger.payload.input_set_refs>.split(",")>`). That is why routing
lives one level up, in the URL. See `README.md` Finding 2 and
`triggers/probes-disabled.yaml` for the controls that establish it.

---

## Failure table — if it goes wrong on screen

| Symptom | Cause | Do this |
|---|---|---|
| Webhook returns 200 but **no execution appears** | `INVALID_RUNTIME_INPUT_YAML` — a trigger's `inputYaml` references a pipeline variable that no longer exists | `GET /pipeline/api/webhook/triggerExecutionDetailsV2/{eventCorrelationId}`; expect `TARGET_EXECUTION_REQUESTED` and a non-null `pipelineExecutionId` |
| Execution stuck in `Queued` | no delegate connected | check Delegates; stage 1 is `onDelegate: true` |
| `show_routing` prints `PLACEHOLDER_TICKET` | the `inputYaml` injection did not apply | the step fails on purpose — check the trigger still has both `inputSetRefs` and `inputYaml` (the UI silently drops one if you re-save there) |
| Dispatcher succeeds, child never runs | the child trigger's `payloadConditions` rejected the payload (wrong version or status) | intended safety behaviour; check `fixVersions[0].name` and `status.name` in the payload |
| `Jira Feedback` fails instead of skipping | `enableJira` got set to `true` without a working connector | set it back to `false`, or finish §5 |
| Someone asks about `X-Api-Key` | custom webhooks on **this** account need no API key | don't improvise; it just works here |

Do **not** re-save any trigger from the UI during the demo — the UI will drop
either `inputSetRefs` or `inputYaml`, which is the whole point of the demo.
