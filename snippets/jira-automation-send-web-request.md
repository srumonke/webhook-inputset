# The Jira side: one Automation rule, "Send web request"

This is the only thing that has to be built **in Jira**. It is not created in
the demo account — the demo uses `curl` to stand in for it — but it is a
faithful transcription of what the rule needs to contain.

Jira → Project settings → **Automation** → Create rule.

**Trigger:** *Issue transitioned* → To status **Selected for Development**.
(Or *Field value changed* on `Fix versions` if you want a re-deploy to fire on a
version change rather than a transition.)

**Condition** (worth adding, so a ticket with no release can't fire a deploy):
*Issue fields condition* → `Fix versions` → **is not empty**.

**Action:** *Send web request*.

---

## Shape 2 — one stable URL, Harness does the routing (what is built)

The URL never changes, so the rule is written once and never touched again.
Every release's routing lives in Harness, where the input sets already are.

| Field | Value |
|---|---|
| Web request URL | `https://app.harness.io/gateway/pipeline/api/webhook/custom/v2?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ&orgIdentifier=default&projectIdentifier=Sruthi&pipelineIdentifier=release_dispatch&triggerIdentifier=jira_release_approved` |
| Method | `POST` |
| Headers | `Content-Type: application/json` — **no auth header needed on this account** (see README gotcha 1; worth revisiting before production, since the URL alone can start a deploy) |
| Body | Custom data, below |
| Wait for response | off — Harness returns before the deploy finishes, so the response tells you nothing useful |

Custom data:

```json
{
  "webhookEvent": "jira:issue_updated",
  "issue": {
    "key": "{{issue.key}}",
    "fields": {
      "summary": "{{issue.summary}}",
      "status": { "name": "{{issue.status.name}}" },
      "environment": "{{issue.environment}}",
      "fixVersions": [ { "name": "{{issue.fixVersions.first().name}}" } ]
    }
  }
}
```

Jira's own `jira:issue_updated` webhook payload is already this shape, so if you
wire a real Jira **webhook** instead of an Automation rule, send it unmodified —
every expression the triggers use (`issue.key`,
`issue.fields.status.name`, `issue.fields.environment`,
`issue.fields.fixVersions[0].name`) resolves against the native payload.

---

## Shape 1 — Jira addresses the per-release trigger directly (no dispatcher)

Drops the `release_dispatch` pipeline entirely: the smart value is interpolated
into the **URL**, so Jira names the trigger. Fewer moving parts and one fewer
execution per deploy; the cost is that an uncut release fails as a Harness
trigger-not-found instead of the dispatcher's explanatory message, and Jira now
encodes a Harness naming convention.

Same rule, only the URL differs:

```
https://app.harness.io/gateway/pipeline/api/webhook/custom/v2
  ?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ
  &orgIdentifier=default
  &projectIdentifier=Sruthi
  &pipelineIdentifier=jira_routed_deploy_demo
  &triggerIdentifier=release_{{issue.fixVersions.first().name.replace(".","_")}}_deploy
```

The whole convention is that one smart value: `4.1.3` → `release_4_1_3_deploy`.
Harness-side it is the same `tr '.' '_'` the dispatcher does in shell.

**Check the `.replace()` renders** before trusting it — Jira smart-value string
functions are fussy about escaping, and a half-rendered trigger name produces a
404 that looks like a missing trigger. Use the rule's **Audit log** to read the
URL Jira actually sent.

---

## Which to use

Shape 2 (dispatcher) is the one built and verified here, for one reason: the
error message. An uncut release produces

```
release 4.1.9 has not been cut in Harness yet (no input set + trigger pair)
```

instead of a bare HTTP failure — and the person reading it is a release
engineer, not a Harness admin. If you would rather not run a pipeline whose only
job is forwarding, Shape 1 is a legitimate choice; nothing else in the design
changes, and the per-release triggers are identical either way.
