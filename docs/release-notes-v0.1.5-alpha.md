# Operation Deep Scan · v0.1.5-alpha

## Implemented

- Per-remote last healthy time, last successful access probe, last successful mount, consecutive failed checks, and an explanation tied to the observed failure. Legacy snapshots load without a migration. Historical dates accrue as checks run.
- Mission Insights with inventory counts, fastest and slowest successful access probes, mean latency, recent unresolved events, the latest recovery state, and a recommended action. Missing timings stay unavailable. Stale snapshots are labeled.
- Explicit storage-limit, network, and successful-operation log categories. Historical log resolution requires a relevant later observation. Ambiguous mount log filenames are skipped without blocking the health snapshot.
- Remote details offer relevant actions for OAuth, missing mounts, connectivity, configuration, and storage. Restarting mounts from details confirms the scope before invoking the existing recovery endpoint.
- The insights section uses the existing theme colors, semantic headings and description lists, responsive columns, and native button focus.

## Audit findings

| Area | Finding and disposition |
| --- | --- |
| Health and discovery | Previous observations lacked health milestones and failure streaks. Added backward-compatible fields and an ordinal lookup reused for log attribution. |
| Logs | Overall status was used to resolve warnings across unrelated categories. Mount and access evidence now resolve their own categories. Quota warnings remain visible until there is an explicit quota-resolution policy. |
| Dashboard and accessibility | Recovery guidance required reading the troubleshooting drawer and finding separate global controls. Actions now appear alongside evidence, and the insights grid adapts to narrow windows. |
| Local API and recovery | Existing loopback, input validation, scoped OAuth reconnect, and operator-triggered restart flows are reused. |
| Desktop, preferences, and updates | Existing desktop shell, system appearance, and pre-release opt-in are retained. |
| Setup and packaging | Existing install/update paths and saved-mapping option are retained. The installer embeds the allowlisted Mission Control ZIP. |
| Reliability and performance | A shared log filename previously blocked health publication. Its evidence is now skipped. Resolution uses one indexed remote lookup per event. No latency benchmark was run. |

Known limits. Recovery history is limited to the latest persisted action. Scheduled history, durable event retention, and per-remote mount restarting remain future work.

## Roadmap

- **v0.1.6-alpha** · Local incident history with bounded retention and successful-observation timelines.
- **v0.1.7-alpha** · Search and filter logs, export redacted evidence, and add scoped mount recovery.
- **v0.1.8-beta** · Expand installer, accessibility, upgrade, and startup test coverage on Windows.
- **v0.1.9-beta** · Add storage trends, availability from completed probes, and verified recovery rates.
- **v0.2.0-beta** · Stabilize the API and event schema, document operations, and validate release signing and upgrade recovery.
