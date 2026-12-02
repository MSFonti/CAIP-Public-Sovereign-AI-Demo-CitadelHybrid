# Demo Script – Hybrid AI Citadel

(German original: "Demo-Drehbuch"; the spoken lines are translated – deliver them in German for a German-speaking audience.)

**Occasion:** Swiss Healthcare Circle, 2 December 2026 – talk "Sovereign AI in a Regulated Environment"
**Audience:** Hospitals, health insurers, pharma logistics (German-speaking)
**Key message:** One controlled entry point decides on site where data may go – and proves every decision.

> Synthetic data only. All persons, case numbers and AHV numbers (e.g. `756.0000.0000.00`) are fictitious.
> In the demo the hospital data centre is simulated (Docker or VM), not Azure Local.
> **Check the locations before you speak.** The spoken lines below assume the default regions (C2 in Switzerland
> North). The demo script and the frontend print the locations that were actually deployed (`CITADEL_ZONE_C2`,
> `CITADEL_ZONE_C0` in `.citadel.env`). If these differ (for example `westeurope, EU data zone`), say that instead of
> "Switzerland North" and do not claim Swiss data residency for C2.

---

## Mapping of demo steps to slide topics

| Slide topic | Demo steps | Message |
|---|---|---|
| **One controlled entry point** | 0 (starting point), 5 (C3 rejected in the cloud), 6 (token budget), 7 (offline test) | One endpoint, one rule set, effective even when the link fails. |
| **Everyday routing: four requests** | 1, 2, 3, 4 | The data class determines the target; unknown or PII stays local. |
| **Evidence instead of promises** | 8 (KQL) | Every decision is a record – auditable for revision and regulators. |

---

## Preparation

**Two days before**
- Deploy per README (`./scripts/deploy.ps1`); API Management takes 30–40 minutes or more.
- `cd onprem && docker compose up -d`, wait for the model download (`docker compose logs -f model-pull`).
- Run the whole demo once: `./scripts/demo.ps1` – all steps with "[OK]".
- Generate a gateway token with enough lifetime (`./scripts/get-gateway-token.ps1 -Days 7`).

**One day before**
- **Record the 90-second video** (screen recording of steps 1–5 and 8, large font, dark terminal).
- Screenshots as fallback: output of steps 1–8 and the KQL result.
- Save KQL query 2 from `kql/nachweis.kql` as a saved query in the portal.

**60 minutes before**
- `az login`, correct subscription; `docker compose ps` (all containers "running").
- In the portal: *API Management → Gateways → spital-rz-gateway* connected.
- Warm up: `./scripts/demo.ps1 -Step 1 -NoPause` (loads the local model into memory).
- Notifications off, large terminal font, portal (Log Analytics) and terminal windows side by side.

**5 minutes before**
- Terminal in the kit folder, command for the first step prepared.
- KQL result of the dress rehearsal open in the portal (in case live ingestion is too slow).

---

## Version A – 90 seconds in a 20-minute talk

**Recommendation:** pre-recorded video (avoids live risk during the talk), live only with a stable network.
Command for the recording: `./scripts/demo.ps1 -Step 1,2,3,4,5 -NoPause`, then `-Step 8`.

| Time | Slide topic | Visual | Spoken text |
|---|---|---|---|
| 0:00–0:15 | One controlled entry point | Terminal: `docker compose ps` (gateway, local model, clinic app) | "All applications in the hospital know only one AI endpoint: the gateway in your own data centre. This is where the decision is made – before data leaves the building." |
| 0:15–0:55 | Everyday routing: four requests | Steps 1–4, highlight the "Route" line: `local`, `azure-ch-north`, `azure-eu-datazone`, `local (pii-detected)` | "Discharge report: C3, stays local. Cost-coverage request: confidential, Azure Switzerland North. Prevention brochure: public, EU Data Zone. And the e-mail without a label? The gateway finds an AHV number – so C3, local." |
| 0:55–1:10 | One controlled entry point | Step 5: HTTP **403** "C3 must not reach the cloud" | "And anyone who tries via the cloud is rejected." |
| 1:10–1:30 | Evidence instead of promises | KQL table: class, reason, route, gateway | "Every decision is a record – that is the evidence for revision and regulators." |

**Fallback:** Screenshots of the four routing results on a slide; sentence: "The video shows the same four
requests as the slide – routing by data class, unknown stays local."

---

## Version B – Workshop (7–10 minutes)

Run commands one at a time to leave room for questions: `./scripts/demo.ps1 -Step <n>`.

### Step 0 – Starting point (approx. 30 s) · *One controlled entry point*
- **Show:** `cd onprem && docker compose ps`; in the portal the gateway `spital-rz-gateway` (status, location "Spital-Rechenzentrum (simuliert)").
- **Say:** "On the left the hospital with gateway and local model, on the right Azure Switzerland North as the control centre. Only configuration and telemetry flow between the two – outbound over 443."
- **Expected:** Containers `apim-gateway`, `local-llm`, `klinik-app` running; gateway connected.
- **Fallback:** Show the architecture slide; provide the status later.

### Step 1 – Summarise discharge report, label C3 (approx. 60 s) · *Everyday routing*
- **Show:** `./scripts/demo.ps1 -Step 1` – lines "Effective class", "Route", "Model".
- **Say:** "Patient data is C3. The request goes to the local model – it does not leave the hospital."
- **Expected:** HTTP 200, class C3 (reason `label`), route `local`, model `phi4-mini`.
- **Fallback:** Local model slow → "the model runs here on a laptop CPU" and show a screenshot; warm up beforehand.

### Step 2 – Reply to a cost-coverage request, label C2 (approx. 45 s) · *Everyday routing*
- **Show:** `-Step 2` – route `azure-ch-north`.
- **Say:** "Confidential, but not professional secrecy: processing in Azure Switzerland North, regional deployment. In production via private connectivity and with your own keys."
- **Expected:** HTTP 200, class C2, route `azure-ch-north`, model = deployment in Switzerland North.
- **Fallback:** 429/5xx from the model (quota) → show the headers: the routing decision is visible regardless.

### Step 3 – Prevention brochure DE → FR/IT, label C0 (approx. 45 s) · *Everyday routing*
- **Show:** `-Step 3` – route `azure-eu-datazone`, French and Italian translation.
- **Say:** "Public content may go to the EU Data Zone – there the choice is wider and the price lower."
- **Expected:** HTTP 200, class C0, route `azure-eu-datazone`.
- **Fallback:** as in step 2.

### Step 4 – E-mail without label containing an AHV number (approx. 60 s) · *Everyday routing*
- **Show:** `-Step 4` – "Declared class: (no label)", "Reason: pii-detected, PII: AHV".
- **Say:** "No label – still no risk: the gateway checks for itself, finds an AHV number and treats the request as C3. Unknown means local."
- **Expected:** HTTP 200, class C3, route `local`, `x-citadel-pii: AHV`.
- **Fallback:** Show request 4b from `requests/demo.http` (label C0 but IBAN in the text) – PII overrides the label.

### Step 5 – C3 to the cloud gateway (approx. 45 s) · *One controlled entry point*
- **Show:** `-Step 5` – HTTP **403**, message "C3 must not reach the cloud".
- **Say:** "The same policy also runs in the cloud. There, C3 is taboo. Honestly: the request did reach the cloud gateway – the first line is that hospital apps only know the local endpoint."
- **Expected:** HTTP 403, route `refused`.
- **Fallback:** Screenshot; optionally counter-check 5b (C2 to the cloud = allowed) from `requests/demo.http`.

### Step 6 – Token budget exceeded (approx. 45 s) · *One controlled entry point*
- **Show:** `-Step 6` – "remaining" counter, then HTTP **429** with `Retry-After`.
- **Say:** "Every caller has an access contract with a token budget. Once it is used up, that's it – for agents too."
- **Expected:** 429 after one to three requests.
- **Fallback:** No 429 → "the budget is per minute; with short answers it lasts longer" and show the policy file `policies/product-access-contract.xml`.

### Step 7 – Offline test (approx. 90 s) · *One controlled entry point*
- **Show:** `-Step 7` (Docker Desktop: `docker network disconnect`; VM: iptables rule via SSH; alternative: Wi-Fi off).
  Optionally with `-RestartTest`: restart the gateway without Azure, starting from the configuration backup.
- **Say:** "Now the line to Azure goes down. The gateway keeps working with the last configuration – 'fail static'. C3 keeps running locally, C2 and C0 fail cleanly and are not redirected."
- **Expected:** C3 → 200 `local`; C2 → 503; C0 → 503 (`CitadelBackendUnavailable`). Automatic reconnection afterwards.
- **Fallback:** Disconnect does not work → switch off Wi-Fi and send steps 1 and 2 from `requests/demo.http`; afterwards `docker compose restart apim-gateway`.

### Step 8 – Evidence (approx. 60–90 s) · *Evidence instead of promises*
- **Show:** `-Step 8` (table in the terminal) or in the portal `kql/nachweis.kql`, queries 2 ("per class and route") and 3 ("C3 ever in the cloud?" → 0 rows).
- **Say:** "Every decision is logged – who, which class, why, where to. Without prompt content. That is evidence instead of promises."
- **Expected:** Rows with `routed`, `refused`, `pii-detected`, route `local`/`azure-ch-north`/`azure-eu-datazone`.
- **Fallback:** Ingestion delay → show the dress-rehearsal result; note: telemetry from the offline period is deliberately missing – production needs a durable evidence path.

**Time budget:** Steps 0–8 together 7–10 minutes (without questions). If short on time, skip step 6.

---

## Contingency plan

| Problem | Action |
|---|---|
| No internet at the venue | Play the video. Honest punchline: the local gateway still serves C3 – exactly what step 7 shows. |
| Gateway not connected / 401 on configuration | Regenerate the token: `./scripts/get-gateway-token.ps1`, then `docker compose up -d --force-recreate apim-gateway`. |
| Local model too slow | Warm up beforehand; keep `max_tokens` small; show a screenshot. |
| Cloud model returns 429/5xx | Show the routing headers (the decision was made); retry later. |
| KQL empty | Show the saved dress-rehearsal result; ingestion takes a few minutes. |
| Terminal output unreadable | Use `requests/demo.http` in VS Code (response headers visible). |

---

## Sentences for an honest framing

- "This is a reference pattern built from generally available components, not a single product – the classification is your policy as code."
- "Today the hospital data centre is a laptop. In production the gateway runs on Azure Local and the model on Foundry Local."
- "In the demo the label arrives via a header. In production the application reads the Purview label and is identified via Entra ID."
- "The rejection in the cloud is the second line of defence – the first is the local entry point."
- "Content Safety containers for on-prem are preview and will be retired at the end of April 2027; C3 needs local guardrails."
- "The standalone Azure AI Gateway is not yet available in Swiss regions – hence API Management in Switzerland North."
