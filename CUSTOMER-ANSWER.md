# Jira-driven deploys: what works, what doesn't, what we'd build

Customer-facing answer to the three stated blockers. Everything below was tested
end to end in a Harness project, not reasoned about from docs.

---

## Short version

1. **The blocker you hit is a UI restriction, not a platform one.** A trigger
   *can* reference a selected Input Set **and** inject dynamic values from the
   webhook payload at the same time. The pipeline Studio won't let you save that
   combination; the YAML/API accepts it and the platform honours both.
2. **Tag-based Input Set matching at trigger time does not exist**, and
   `inputSetRefs` is never expression-evaluated — so a trigger cannot *choose*
   its own Input Set. This is the one genuine gap. The fix is to move the routing
   decision one level up, which costs you nothing in practice.
3. **The per-service version problem is solved by keeping the per-service map in
   the Input Set** — it is the artifact your release process already produces —
   and refusing to deploy a set that isn't aligned on one version.

Net result: **one** Jira Automation rule, **zero** per-deploy clicks, and the
only remaining manual artifact is created once per *release*, not once per
*deploy*.

---

## Claim 1 — "a trigger can't use an Input Set and inject runtime variables"

**False.** This works today:

```yaml
inputSetRefs:
  - release_4_1_3                 # the static, selected Input Set
inputYaml: |                       # AND dynamic injection, same trigger
  pipeline:
    variables:
      - name: jiraTicketKey
        value: <+trigger.payload.issue.key>
      - name: targetEnv
        value: <+trigger.payload.issue.fields.environment>
```

Two things worth knowing about how it behaves:

- **The merge is by variable name, not whole-object replacement.** In our test
  the pipeline had four runtime inputs; the Input Set supplied all four, the
  `inputYaml` overrode two, and the other two still came from the Input Set.
  Verified by asserting inside the pipeline that the Input Set's placeholder
  values had been replaced for exactly the two injected variables and no others.
- **`inputYaml` wins over the Input Set** where both set the same variable.

**Important operational caveat:** because the UI refuses this combination, if you
later open such a trigger in the UI and save it, the UI will drop one of the two.
Manage these triggers as YAML/API only, and say so in a comment in the trigger
itself. This is the single biggest practical risk in the design.

---

## Claim 2 — tag-based Input Set selection from the payload

This is where the real limitation is, and it's worth being precise about it,
because the documentation is misleading here.

**`inputSetRefs` entries are never evaluated as expressions.** They are compared
as literal identifiers. We tested two forms:

- a derived expression built from the payload version, and
- **the form the Harness documentation itself publishes**,
  `<+<+trigger.payload.input_set_refs>.split(",")>`

Both failed identically. The failure mode is the nasty part:

> The webhook returns **HTTP 200 `{"status":"SUCCESS"}`** and **no pipeline
> execution is ever created.** The error (`INVALID_RUNTIME_INPUT_YAML`, echoing
> the expression back as a literal identifier) is only visible in the trigger's
> activity history.

So if you have tried this and seen "successful" webhooks with no deployments,
that is the explanation. We have raised the docs/behaviour discrepancy
internally.

Input Set **tags** do exist, but there is no trigger-side tag selector — tags are
metadata for humans and for API queries, not a routing mechanism.

### The fix: route one level up

Since the trigger can't choose its Input Set, let the **address** choose it. One
convention does all the work:

```
Jira fix version 4.1.3
        │
        ├─> Input Set   release_4_1_3     (per-service version map)
        └─> Trigger     release_4_1_3_deploy
```

`4.1.3` → `release_4_1_3` is a single `.` → `_` substitution. Two ways to apply
it — both tested, pick on taste:

**Shape A — Jira addresses the trigger directly.** The Automation rule
interpolates the version into the webhook URL:

```
...&triggerIdentifier=release_{{issue.fixVersions.first().name.replace(".","_")}}_deploy
```

Fewest moving parts: no extra pipeline, one execution per deploy. Downside: Jira
now encodes a Harness naming convention, and an unreleased version produces a
bare HTTP failure in Jira's audit log.

**Shape B — one stable URL, a small dispatcher pipeline fans out.** Jira always
calls the same URL. A one-step pipeline reads `fixVersions[0].name`, derives the
trigger name, and forwards the payload.

This is the one we'd recommend, for one reason: **the error message**. An
unreleased version fails with

```
release 4.1.9 has not been cut in Harness yet (no input set + trigger pair)
```

naming the missing entity, instead of a 404. The person reading that is a release
engineer, not a Harness admin. It also means the Jira rule is written once and
never touched again, and the routing convention lives in Harness next to the
Input Sets it refers to.

Either way, **put a payload condition on the version in each per-release
trigger** (`fixVersions[0].name Equals 4.1.3`). Routing then becomes
self-verifying: a payload for the wrong release sent to the wrong URL is
*rejected* rather than deployed as the wrong version. Cheap, and it converts a
silent mis-route into a visible refusal.

### If a trigger per release is unacceptable

There is one alternative that gets you genuine tag matching with a single
permanent trigger: stop using Input Sets as *inputs* and read them as *data*. A
first pipeline step queries
`GET /pipeline/api/inputSets?pipelineIdentifier=...`, filters on
`tags.release == <payload version>`, and exports the values for later stages.

Trade-offs, honestly: you need an API token as a pipeline secret, and you lose
native Input Set validation and the "which Input Set ran this?" provenance that
shows up on the execution. We designed this but did not build it — we'd only
reach for it if per-release triggers turn out to be a real operational burden.

---

## Claim 3 — one Jira version vs. 26 per-service versions

Jira only ever knows one number (the system-level fix/affects version). The
per-service truth belongs in the Input Set:

```yaml
releaseVersion:  "4.1.3"
serviceVersions: "everest_a=4.1.3,everest_b=4.1.3"   # one pair per service
```

This is not extra work invented by the design — it is the mapping your release
process already has to produce in order to cut a release at all. Putting it in
the Input Set makes it reviewable, versionable and addressable.

Then add a gate as the first real step: **every service in the declared set must
sit on the release version, or the run stops.**

```
OK        everest_a -> 4.1.3
OK        everest_b -> 4.1.3
Release gate PASSED: whole set aligned on 4.1.3.
```

and for a set that isn't aligned:

```
OK        everest_a -> 4.1.7
MISMATCH  everest_b -> 4.1.6 (release is 4.1.7)
Release gate FAILED: the set is not aligned on 4.1.7.
```

Two details that matter in practice:

- **Resolve the version exactly once** and export it (`RESOLVED_VERSION`) for
  every later stage to read. Nothing downstream should re-derive it from the
  payload — that's how a run ends up deploying two different versions.
- **Fan out with native multi-service deployment**, with the service list coming
  from the Input Set, so the pipeline itself never names a service. Adding the
  27th service is then one line in one Input Set and nothing else.

### Environment

The optional "fetch the environment with a Jira step at the start" flow is **not
needed**. Jira's built-in `environment` field is already in the webhook payload:

```yaml
- name: targetEnv
  value: <+trigger.payload.issue.fields.environment>
```

Keep environment *out* of the Input Set identity. Folding it in would mean
`release_4_1_3_dev` / `_test` / `_prod` — three times the Input Sets for no gain,
since the service-version map is identical across environments. Only add a
pipeline-side Jira lookup if the environment genuinely isn't on the ticket and
has to be inferred from something else.

---

## What we'd build

**In Jira — once, ever:** one Automation rule. Trigger: issue transitioned to
your deploy-ready status. Condition: `Fix versions` is not empty. Action: Send
web request → the single Harness webhook URL, with the issue key, summary,
status, environment and fix version in the body. (Jira's native
`jira:issue_updated` webhook payload is already the right shape, if you'd rather
use a webhook than an Automation rule.)

**In Harness — once, ever:** the deploy pipeline, plus the dispatcher if you take
Shape B. Neither contains a version, a service name or a ticket key.

**In Harness — once per release, created by whatever cuts the release:** one
Input Set (the per-service version map) and one trigger (boilerplate; only the
version strings differ). Both are a single API call, so the automation that
already knows the per-service versions should create them.

**Per deploy: nothing.** Someone moves a Jira ticket. That's the trigger.

That is the actual answer to the manual-overhead complaint: the hand-made Input
Set doesn't disappear, but it stops being per-deploy and becomes per-release —
and it earns its place, because it carries the one piece of information Jira
structurally cannot hold.

---

## Honest limitations

- **`inputSetRefs` not being expression-evaluated is a real gap**, including in
  the documented form. The routing-one-level-up pattern is a workaround, not a
  feature. Raised internally.
- **These triggers must not be re-saved from the UI** — it drops either
  `inputSetRefs` or `inputYaml`. Manage as YAML/API.
- **An HTTP 200 from a custom webhook does not mean a pipeline ran.** Verify with
  `GET /pipeline/api/webhook/triggerExecutionDetailsV2/{eventCorrelationId}` and
  expect `TARGET_EXECUTION_REQUESTED` plus a non-null `pipelineExecutionId`. Wire
  your alerting to that, not to the webhook response.
- **Custom webhook URLs may need no auth header** depending on account
  configuration — in our test account the URL alone was enough to start a
  pipeline. Check yours before this is production-facing.
- **Writing the decision back to the Jira ticket** (cross-check the ticket text
  against the resolved version, then comment the routing decision onto the
  ticket) is a natural closing step and is straightforward with the Jira
  connector — but we could not exercise it in our test account, so we're not
  claiming it as verified. One note from the attempt that will save you time:
  **Jira Cloud answers 404, not 401**, for an unauthenticated read of a private
  issue, so an expired connector credential surfaces in Harness as
  `Invalid issue key` and looks exactly like a missing ticket. Test a connector
  with a read-only step against an issue you can see in the browser before
  debugging anything else.
- A gate on "the declared set is closed at one version" is not a dependency
  graph. If you need "service A at 4.1.3 requires service B at ≥ 4.1.2", that's a
  different and larger piece of work.
