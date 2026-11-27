# The Jira side: one Automation rule, "Send web request"

This is the only thing that has to be built **in Jira**. It is not created in
the demo account — `curl` / `scripts/fire-webhook.sh` stands in for it — but it
is a faithful transcription of what the rule needs to contain.

Jira → Project settings → **Automation** → Create rule.

**Trigger:** *Issue transitioned* → To status **Selected for Development**.
(Or *Field value changed* on `Fix versions` if you want a re-deploy to fire on a
version change rather than a transition.)

**Condition** (worth adding, so a ticket with no release can't fire a deploy):
*Issue fields condition* → `Fix versions` → **is not empty**.

**Action:** *Send web request*.

---

## The rule

Jira addresses the per-release trigger **directly**: the release version is
interpolated into the URL, so the smart value picks the trigger, and the trigger
picks the input set.

| Field | Value |
|---|---|
| Web request URL | see below |
| Method | `POST` |
| Headers | `Content-Type: application/json` — **no auth header needed on this account** (see README gotcha 1; worth revisiting before production, since the URL alone can start a deploy) |
| Body | Custom data, below |
| Wait for response | off — Harness returns as soon as the event is accepted, so the response tells you nothing about the deploy |

URL:

```
https://app.harness.io/gateway/pipeline/api/webhook/custom/v2
  ?accountIdentifier=AM8HCbDiTXGQNrTIhNl7qQ
  &orgIdentifier=default
  &projectIdentifier=Sruthi
  &pipelineIdentifier=jira_routed_deploy_demo
  &triggerIdentifier=release_{{issue.fixVersions.first().name.replace(".","_")}}_deploy
```

The whole routing convention is that one smart value: `4.1.3` →
`release_4_1_3_deploy` → input set `release_4_1_3`.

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
every expression the triggers use (`issue.key`, `issue.fields.status.name`,
`issue.fields.environment`, `issue.fields.fixVersions[0].name`) resolves against
the native payload.

**Check the `.replace()` renders** before trusting it — Jira smart-value string
functions are fussy about escaping, and a half-rendered trigger name produces a
failure that looks like a missing trigger. Use the rule's **Audit log** to read
the URL Jira actually sent.

---

## The alternative, if Jira can't do string surgery on a URL

Point the rule at **one fixed URL** on a small forwarding pipeline that reads
`fixVersions[0].name`, derives `release_<version>_deploy` with `tr '.' '_'`, and
re-POSTs the payload at that trigger. Jira then never encodes a Harness naming
convention, and an uncut release can fail with a sentence a release engineer can
act on (*"release 4.1.9 has not been cut in Harness yet"*) rather than a bare
trigger-not-found.

That dispatcher was built and verified, but it is a **separate pipeline** and so
is not part of this repo. Nothing else in the design changes — the per-release
triggers and input sets are identical either way — and it costs one extra
execution per deploy.
