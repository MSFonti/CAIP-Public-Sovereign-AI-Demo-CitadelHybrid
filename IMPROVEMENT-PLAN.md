# Improvement Plan

Result of a repository review (infra, policies, scripts, docs). Priorities: **P0** = blocks a clean first run,
**P1** = quality/robustness, **P2** = production readiness.

## Review findings

| # | Finding | Impact |
|---|---|---|
| 1 | `onprem/.env.example` and `requests/.env.example` are referenced (README, `docker-compose.yml`, `scripts/get-gateway-token.sh`) but **do not exist**. | `get-gateway-token.sh` fails on a fresh checkout; REST Client setup cannot be followed. |
| 2 | No `.gitignore`, although README states `onprem/.env`, `.citadel.env`, `requests/.env` are ignored. | Risk of committing the gateway token and subscription keys. |
| 3 | No CI: no Bicep build/lint, XML validation, `shellcheck`, PSScriptAnalyzer, link check. | Errors surface only during a 30–40 min deployment. |
| 4 | No automated test of the routing policy (class → route, PII override, 403 in cloud, 503 without fallback). | Policy changes rely on manual demo runs. |
| 5 | Rolling tags (`gateway:v2`, `ollama:latest`). | Non-reproducible demos. |
| 6 | Evidence relies on Application Insights (not an audit system, lossy offline). | Insufficient for regulatory evidence. |
| 7 | Dated claims (model versions, retirement dates, Ignite announcements) without review date/owner. | Docs go stale silently. |
| 8 | Regex-only PII detection (AHV, Swiss IBAN). | False negatives (names, diagnoses, phone numbers). |
| 9 | Duplicate Bash/PowerShell scripts. | Drift between variants. |
| 10 | Scripts, `requests/demo.http` and policy messages are German (docs now English). | Intentional for the audience, but undocumented as convention (now noted in README). |

## Phase 1 – Fix the first run (P0) – partly done
Done: env examples, `.gitignore`, PowerShell-only staged deployment (stages 0–3), HTML checklist (`projects/`). Parse-checked only; still open: items 3 and 4 (clean-subscription run, pinned tags).
1. Add `onprem/.env.example` and `requests/.env.example` (variables taken from `docker-compose.yml` / `demo.http`).
2. Add `.gitignore` for `.citadel.env`, `onprem/.env`, `requests/.env`.
3. Run the full path on a clean subscription (deploy → compose up → demo 1–8 → `cleanup --purge`); record real durations.
4. Pin gateway and Ollama image tags to tested versions.

## Phase 2 – Quality gates (P1)
1. GitHub Actions: `az bicep build/lint`, `shellcheck`, PSScriptAnalyzer, XML well-formedness, markdown links, gitleaks.
2. Assertion-based policy tests for the eight demo cases (manual/scheduled run via OIDC).
3. Extract label normalisation and PII regex into policy fragments.
4. Parity check (or single source) for Bash/PowerShell scripts.
5. `CONTRIBUTING.md` (docs English, demo content German) and PR template.

## Phase 3 – Documentation (P1)
1. "Last verified" date and owner for *Models and regions* and *Known limits*; quarterly review reminder.
2. Optional `CITADEL_LANG` switch for script output (default `de`).
3. Short architecture decision log (API Management, fail static, 403 as second line of defence).

## Phase 4 – Security hardening (P2)
1. Enable `validate-azure-ad-token`; bind labels to Entra identity.
2. Workload Identity for backends in the Kubernetes variant; key auth demo-only.
3. Optional private endpoints / VNet / CMK parameter set.
4. Automated gateway-token rotation (Key Vault + pipeline).
5. Azure AI Language PII container; extended regex fallback with test vectors.

## Phase 5 – Production-grade evidence and platform (P2)
1. Durable audit path: `log-to-eventhub` → Event Hubs → Sentinel/immutable storage.
2. Local decision buffering during link outages.
3. Helm/Azure Local reference deployment (≥ 3 replicas, probes, persistent config backup).
4. Content Safety for C0–C2, local guardrails for C3.
5. Aggregated token budgets across gateways.
6. Dashboards and alerts (C3 reaching a cloud backend, 5xx, gateway disconnect).

## Suggested order
Phase 1 → Phase 2 (items 1–2) → Phase 3 → Phase 4 → Phase 5. Phases 1–3 make a reliable demo kit; 4–5 make it a pilot reference.
