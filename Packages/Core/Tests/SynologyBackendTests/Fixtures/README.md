# DSM fixtures

These responses are **synthetic**, written from public knowledge of the DSM Web API
(Synology's official API guides for Auth/File Station, the DSM web UI, and the
open-source `synology-api` library).

Exception: `dsm_notify.json` is a response captured from a real DSM 7 (2026-11), anonymized
(host, addresses, task, user and container names replaced). Its last item is synthetic and only
exercises the fallback for unknown event tags.

`security_status.json` follows the shape of the DSM 6 test data in py-synologydsm-api (used by Home
Assistant), with made-up results. `security_status_running.json` and `security_rules.json` are guesses: no
example answer for a running scan or for `rule_get` is published.

`ups.json`, `certificates.json`, `auto_block.json`, `scheduled_tasks.json`, `task_runs.json`, `images.json`,
`networks.json` and `container_details.json` follow answers recorded by open-source clients, with made-up values.
The UPS status "onbatt" is a guess.

Before release, replace each file with an anonymized response captured from a real
DSM 7.2+ (browser dev tools → Network → `entry.cgi`). Remove serial numbers, MAC
addresses, IPs, host names, user names and paths.
