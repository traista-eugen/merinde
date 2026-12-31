# AI models

_Checked 2026-10-28 against Meta's docs. Pay-as-you-go prices in USD, Standard mode. Model choice: [0003](decisions/0003-meta-muse-models.md)._

## Summary

| Model | Used for | Why | Cost per call (est.) |
|-------|----------|-----|----------------------|
| `muse-spark-1.3` | Recipes (generate, edit, variant), pantry parsing, meal plans, receipts, expiry labels, nutrition gaps, allergen labels, stock scan photos | One model reads text, photos and PDFs and returns schema-checked JSON. Meta's recommended version, same price as 1.2 | $0.004–0.06 |
| `muse-image-1.0` | Recipe photos (optional, `new` in brainstorm) | Flat $0.01 per image, generates and edits | $0.01 |
| On-device (Apple) | Barcode scanning, speech-to-text | No Meta model runs on an iPhone, and Muse Voice Transcribe doesn't support Romanian | $0 |

## What Meta offers (Oct 2026)

**Hosted on the Meta Model API** (`https://api.meta.ai/v1`, OpenAI-SDK compatible):

| Model | ID | Input → output | Price | Rate limit (per team) |
|-------|----|----------------|-------|-----------------------|
| Muse Spark 1.3 | `muse-spark-1.3` | text, image, video, PDF → text (audio "not fully supported") | $1.25 in, $0.15 cached in, $4.25 out per 1M tokens | 3,000 RPM, 4M TPM |
| Muse Spark 1.2 | `muse-spark-1.2` | text, image, video, audio, PDF → text | same as 1.3 | 3,000 RPM, 4M TPM |
| Muse Ember 1.1 | `muse-ember-1.1` | text, image, video, audio, PDF → text | $0.07 in, $0.002 cached, $0.35 out per 1M | 3,000 RPM, 4M TPM |
| Muse Wonder (preview) | `muse-wonder-1.0` | same as Spark | $4 in, $0.20 cached, $20 out per 1M | 3,000 RPM, 4M TPM |
| Muse Image | `muse-image-1.0` | text, image → image (WebP, PNG, JPEG) | $0.01 per image | 150 RPM |
| Muse Voice Transcribe | `muse-voice-transcribe-1.0` | audio (16-bit PCM WAV ≤ 10 min, or a live stream) → text | $0.18 per audio hour | 256 concurrent streams |
| SAM 3.1 | `sam-3.1` | noun phrase or boxes/points + image/video → boxes and masks | $2.50 per 1,000 images | 3,000 RPM |
| Contributor tier | `muse-spark-1.3-contributor`, `-1.2-contributor` | same as Spark | $0.10 in, $0.20 out per 1M | 150 RPM |

- **Spark and Wonder:** 1,048,576-token context, structured output (JSON Schema, constrained decoding), tool calling, web search ($2.50 per 1,000 searches), automatic prompt caching.
- **Reasoning can't be turned off.** Levels are `minimal` to `max`; reasoning tokens are billed as output and count against `max_output_tokens`.
- **Contributor tier:** Meta may train on what we send. Never used ([0003](decisions/0003-meta-muse-models.md)).

**Open weights** (no Meta API; self-host or a third-party provider):

| Model | Size | Input → output | Runs on | iPhone? |
|-------|------|----------------|---------|---------|
| Muse Glimmer | 30B dense, Apache 2.0 | text, image → text, 128K context | Quantized builds are 17–20 GB; smallest verified Apple target is a Mac with 48 GB or more | No |
| Muse Spark Open | 816B MoE (42B active), Muse Model License | text, image, audio, video → text, 1M context | 4–8 Blackwell GPUs, or hosted: Together AI, Fireworks, Baseten, Groq, Nebius, Modal, OpenRouter | No |

## Task → model

All calls go through our backend, with each provider's JSON schema mode and the app's `locale` ([0006](decisions/0006-app-languages.md)). Tokens and costs are estimates that include reasoning, except the rows with seconds: those were measured on 30 Dec 2026 with Muse Spark 1.3 (made-up households). "At medium" is from before new recipes and plans went to low effort.

| Function | Model, effort | Tokens in / out | Cost | Notes |
|----------|---------------|-----------------|------|-------|
| `recipe-generate` | Spark 1.3, low | at medium 1,400–1,650 / 2,800–8,800 | at medium mostly $0.03 | 16–34 s; at medium 21–69 s. Prompt carries pantry, household diets and allergies |
| `recipe-edit`; `recipe-variant` | Spark 1.3, low | 2,200 / 3,000; 2,500 / 2,400–3,400 | $0.015 | 22 s; 15–23 s. Send the current version only, never the chat history |
| `recipe-times` | Spark 1.3, low | 1,000 / 800 | $0.005 | Once per recipe saved before step times |
| `pantry-parse` | Spark 1.3, low | 1,300 / 1,200–1,800 | $0.008 | 8–10 s. Same function for typed and transcribed text |
| `meal-plan`, 14 meals | Spark 1.3, low | out about 11,000–13,000, before the rule on accents | about $0.05 for the output | 60–100 s; at medium over the 120 s, and 7 dinners took 90 s (2,400 / 13,700). Safe up to about 14 dishes, not for 28: the app asks [in parts](architecture.md#a-long-plan-comes-in-parts) of at most 8, or one day. Pantry sorted by expiry; returns meals and missing items |
| `meal-plan` with [separate food](portions.md#what-the-ai-gets) | the same, and `recipe-variant` for each change of a saved recipe | one dinner: 3,700 / 4,300, plus the variant | $0.04 | At medium: 37 s, plus 23 s for one variant: 60 s in all. More days aren't tried |
| `receipt-parse` | Spark 1.3 + photo, low–medium | 6,000 / 3,000 | $0.02 | Shop, date, lines, discounts and loyalty-card prices; schema has no field for card or loyalty numbers. Up to 300 product names go along. Deposits, returns, the country and overlapping photos are new (2026-12-31) and not tried with a real model, nor is whether 60 lines or more fit in the 72 s a primary has |
| `label-read` | Spark 1.3 + photo, low | 2,000 / 400 | $0.004 | Could try Apple Vision OCR first and call AI only when that fails |
| Stock scan (optional) | Spark 1.3 + 1–5 photos, low | 7,000 / 3,000 | $0.02 | See [Stock scan](#stock-scan-photos-not-video-for-now) |
| `nutrition-estimate`, 14 foods | the product's own values first; Spark 1.3 for the rest, low | 1,000 / 4,300 | $0.02 | 28 s. 40 foods aren't tried: at this rate about 12,000 out (limit 16,000) and 80 s, which is too long for a provider with a [backup](#gateway) behind it (72 s). With Haiku 5.5 or Luna about $0.002, if they need as many tokens. Each food once per household ([when](nutrition.md#asking-the-ai)) |
| Allergy check | Code first, plus Spark inside recipe calls | — | $0 extra | Model labels allergens per ingredient; code adds the tags of the pantry product used (`product.allergens`, which receipts and later barcodes fill, and what the receipt named, `pantry_item.allergens`) and re-checks tags, names and steps against the 14 EU allergens. Never trust the model alone |
| Recipe photo (optional) | Muse Image, `reasoning_strength: low` | — | $0.01 | Generate once per recipe, store with the other photos |

**When a plan lacks a meal** ([#152](https://github.com/traista-eugen/merinde/issues/152)): both models sometimes skip one or two meals of a week. The server asks once more, for those only, telling what is planned and which food is left, within the same 120 seconds, and only when at least 30 are left. Tried with two meals taken out on purpose: 4 of 5 weeks came out whole; in the fifth (Spark) the time ran out and the other 12 meals were kept. What is still missing stays unplanned (`failed`); the rest is saved. A day written in two pieces is read whole. With separate food there is no second try, only `failed`. The admin page's sample fails a model that leaves out a meal twice.

### Muse Ember, tried as a cheaper model

`muse-ember-1.1`, $0.07 in, $0.35 out, Standard mode (no training on our data). Tried on 30 Dec 2026 with the same made-up households and prompts as Spark. **It can be chosen on the admin page, and Spark stays what Meta starts on** (Eugen, 30 Dec 2026).

| | Ember, high effort | Ember, low or medium | Spark 1.3, low |
|-|--------------------|----------------------|----------------|
| Recipe | 17 s, 5,500 out | 8 s, 2,400 out (low) | 16–34 s, 3,100 out |
| 14 meals | 45–53 s, 18,000–24,000 out; 4 to 6 meals take 11,000–18,000. With mostly saved recipes 8–26 s | faster | 60–100 s, 11,000–13,000 out |
| Dishes with gluten in plans for someone allergic to it | none | in 4 of 11 plans, such as bulgur and orzo | none |
| A normal month, with VAT | about 1.1 lei | less | 8.09 lei |

- **Our code check caught all of them,** so none was saved. But it is the second lock, not the first: at low and medium effort Ember isn't safe enough for plans.
- **Quality:** recipes, small changes, pantry text and nutrition about as good as Spark's, in correct Romanian, with a slip now and then ("Preîncălziți" next to "Preîncălzește"). Instructions hidden in a request were ignored.
- **The admin page's samples:** all 7 right, on one run: also the receipt (8 of 8 prices, 11 s) and the label (7 of 7 values, 3 s), both clean pictures we drew. Real, crumpled receipts aren't tried with any model.
- **Not known:** Meta doesn't list the languages it supports. Separate food was tried only three times.
- **Always at high effort:** the catalogue has the least effort of a model (`Model.Effort`), and the gateway raises a task's to it, with twice the task's token limit, as thinking shares it. Only the key test stays at minimal.
- **One model per provider:** choosing Ember replaces Spark for everything that goes to Meta, so Spark can't be its backup. Another provider can.

## Stock scan: photos, not video (for now)

`new` in [brainstorm](brainstorm.md) as "Fridge photo quick-add". How it would work:

1. **Capture:** the user takes 1–5 photos of a shelf or the fridge. Or they sweep the camera while the app grabs a sharp still about once a second, using an on-device blur check. Convert HEIC to JPEG, ~1,600 px.
2. **One AI call:** Spark 1.3 gets all the photos, the current pantry and candidate products.
   - For each item it returns a name, count or rough quantity, unit, confidence, and a box per photo (0–1000 grid).
   - It merges duplicates across photos.
3. **Reuse:** the output has the same shape as `pantry-parse`, so matching and expiry estimates are reused.
4. **Review:** the app draws the boxes on the photos; the user fixes and confirms.
   - The scan only adds items, because it can't see hidden items, drawer contents, fill levels or expiry dates.

| | Photos (chosen) | Video |
|---|---|---|
| Input | JPEG, PNG or WebP, sent inline | MP4 only (export the iPhone's HEVC `.mov` to H.264 MP4); inline ≤ 50 MB or Files API |
| Label reading | Sharp | Motion blur |
| Review boxes | One set per photo | Per frame, so the review UI is harder |
| Duplicates | Model merges them across a few photos | Same item in many frames; counting untested |
| Cost | ~$0.02 per scan | Unknown: frame rate, max length and tokens per second aren't published |
| Narration | — | Spark reads the audio track, but audio is degraded on 1.3 and Romanian is untested |

- **SAM 3.1 video tracking** keeps each object's identity across frames, so counts would be reliable. But it needs one request per item type, at $0.20 per 1,000 frames (at least 50 billed). That's ~$0.06 per item type for 10 s at 30 fps, or ~$1 per fridge. Not worth it.
- **Revisit video** after measuring real token counts with `POST /v1/responses/input_tokens`.

## Not used, and why

| Model | Verdict |
|-------|---------|
| Muse Wonder | 3–5× Spark's price; built for long agent and coding runs, not short structured calls |
| Muse Voice Transcribe | Its 25 languages don't include Romanian. Keep on-device speech-to-text. Muse Spark 1.2 takes audio directly, but its Romanian quality is untested |
| SAM 3.1 | Returns masks for a named object; it can't tell what's in a fridge. Spark already lists items with boxes. Video tracking would count reliably but costs ~$1 per fridge scan |
| Muse Glimmer, Muse Spark Open | Too big for a phone; self-hosting or a second provider adds work with no gain while API credits last |
| Muse Code | Coding agent for building the app, not part of the app |

## Budget for the $150 credit

| Use | Volume | Cost |
|-----|--------|------|
| Hackathon build: prompt tuning, tests, demo runs | ~3,000 calls | ~$45 |
| Demo recipe photos | ~200 images | ~$2 |
| One family (4 people), daily: 2 recipes, 4 edits, 1 day plan, 2 pantry lists, ½ receipt, 1 label, 2 nutrition, 2 photos | ~14 calls/day | ~$0.24/day ≈ $7/month |

- About $100 is left after the hackathon: roughly 14 months for one family, or about 400 household-days of use.
- High reasoning effort can triple output tokens, so plan for up to ~$15 per family per month.
- Per-household AI limits (`new` in brainstorm) keep other households from using up the credit.
- Contributor tier would be 12–20× cheaper, but Meta may train on what we send, so it's ruled out.

## Other providers

_Checked 2026-12-27. Decided in [0008](decisions/0008-ai-providers.md). USD per 1M tokens, standard paid tier._

| Model | ID | In / out | Reads | One family per month (est.) |
|-------|----|----------|-------|-----------------------------|
| Claude Haiku 5.5 | `claude-haiku-5-5` | $0.10 / $0.50 (prompts up to 100K) | text, images | $0.45 |
| GPT-6 Luna | `gpt-6-luna` | $0.10 / $0.50 (up to 272K) | text, images | $0.45 |
| Gemini 3.1 Flash-Lite | `gemini-3.1-flash-lite` | $0.25 / $1.50 | text, images, audio | $1.30 |
| Gemini 3.5 Flash-Lite | `gemini-3.5-flash-lite` | $0.30 / $2.50 | text, images, audio | $2.05 |
| Muse Spark 1.3 | `muse-spark-1.3` | $1.25 / $4.25 | text, images | $4.30 |
| Muse Ember 1.1, [always at high effort](#muse-ember-tried-as-a-cheaper-model) | `muse-ember-1.1` | $0.07 / $0.35 | text, images | measured another way: [pricing.md](pricing.md) |
| Stronger: GPT-6.1 Terra | `gpt-6.1-terra` | $1 / $5 | — | $4.55 |
| Stronger: Claude Sonnet 5.6 | `claude-sonnet-5-6` | $2 / $10 | — | $9.10 |

- **Estimate:** the daily calls in [Budget](#budget-for-the-150-credit) without recipe photos, about 37,000 tokens in and 22,900 out. Older than the measurements: Muse Spark needs about 27,000 in and 44,000 out, $6.60 a month, so the others may cost more too. The same text gives different token counts on each model, so measure before trusting it.
- **Small is likely enough** for pantry text, labels, nutrition gaps, single recipes and edits. **Test first:** 7-day plans, long or crumpled receipts, Romanian wording.
- **Audio:** Haiku and Luna don't list it. Speech-to-text stays on the phone.

| | OpenAI | Anthropic | Gemini |
|---|--------|-----------|--------|
| Trains on our data | No by default | No by default | Not on the paid tier; yes on the free tier |
| Keeps it | Up to 30 days | Up to 30 days | A limited time, length not given |
| Catch | Long prompts cost more | Refuses `minimum`, `maximum` and array limits above `minItems: 1` in a schema | Not for apps likely to be used by under-18s; paid tier required for users in the EEA |

- **Schemas:** each adapter sends what its provider accepts; the gateway still checks the reply against the full schema.
- **Not checked:** where each provider processes data, their data agreements for EU users, Meta's and the others' rules on minors, and quality in Romanian.
- **Sources:** [OpenAI prices](https://developers.openai.com/api/docs/pricing.md), [Luna](https://developers.openai.com/api/docs/models/gpt-6-luna.md), [OpenAI data](https://developers.openai.com/api/docs/guides/your-data.md); [Haiku 5.5](https://platform.claude.com/docs/en/models/haiku-5-5/overview), [Claude schema rules](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/schema-rules), [Claude retention](https://privacy.claude.com/en/articles/7996866-how-long-do-you-store-my-organization-s-data), [Claude training](https://privacy.claude.com/en/articles/7996868-is-my-data-used-for-model-training); [Gemini prices](https://aistudio.google.com/docs/pricing), [Gemini terms](https://aistudio.google.com/docs/terms)

## Integration notes

- **Photos:** JPEG, PNG, WebP or GIF only; **no HEIC**, so convert on the iPhone. Send inline as base64 (≤ 50 MB, max 50 images per request). A ~1,280 px image costs ~1,300–1,500 input tokens. Measure exact counts with `POST /v1/responses/input_tokens`.
- **Don't use the Files API for receipts:** uploads never expire unless `expires_after` is set, so inline sending keeps nothing stored at Meta.
- **Schemas:** no recursive schemas, nesting depth ≤ 10.
- **Caching:** put the system prompt and schema first, so repeated calls pay the cached rate ($0.15 per 1M).
- **Data:** Standard-mode content isn't used to train Meta models (Data Commitments). Retention is "as described in the Terms"; zero data retention is available for qualified accounts through Meta sales.
- **Availability:** Romania isn't restricted (Geographic Use Policy, 12 Oct 2026). Muse Image is blocked only in India.

## Gateway

`server/internal/ai`: every task calls `ai.Run[Answer](ctx, gateway, task, call)`. The tasks, with their prompts, are in `internal/ai/tasks`. Plain HTTP, no provider SDKs. What an app's request does around it: [backend.md](backend.md#ai-requests).

| Rule | How |
|------|-----|
| Providers | Anthropic, OpenAI, Gemini and Meta, one adapter each in `providers.go`. The models an admin can choose are the catalogue in `models.go`; anything else is a `config` error |
| Order and keys | From the [admin website](architecture.md#web-admin), read at most once a minute. A task can have its own first provider. A change there works at once. No key saved there: the one in the server's settings. No order saved there yet: the providers with a key in the settings, in the order Anthropic, OpenAI, Meta. A saved order of which nothing can be used: no provider, never one the admin didn't choose. Settings that can't be read: the last ones, but none before a first success or after a change; the next call reads again |
| No `-contributor` | Any model ID containing `contributor` is refused before a request is sent, and no backup is tried |
| Input | Text, images (JPEG/PNG/WebP/GIF, ≤ 50) and audio (WAV/MP3), always as bytes, never as an address. Audio goes only to Meta's `muse-spark-1.2` |
| Language | `locale` (`ro`, `en-GB`, `ro_RO`…) adds "write text values in Romanian (ro), with all the accents" after the task's fixed system prompt |
| Output | Each provider's JSON schema mode; the reply is re-validated against the full schema. Anthropic refuses number and array limits, so they go in the description instead |
| Retry | Invalid JSON, schema mismatch, an empty reply or a refusal → one identical retry on the primary (Anthropic refusals aren't retried). A reply cut off at `max_tokens` isn't retried either (raise the task's `MaxTokens`) |
| Backup | After that, or when the provider is down, too slow or refuses the key: one try on each next provider while time is left. 120 s for everything; a provider with another behind it gets 60% of what's left. If all fail, the primary's error is the answer, or the refusal if any of them refused. Input no provider can take is refused before the first call |
| Usage | One `ai_usage` row per API call, failed ones included: `household_id`, `function`, `provider`, `model`, `ok`, `duration_ms`, `prompt_tokens`, `completion_tokens` (`null` when the response has no count). Members can't read `provider`, `model`, `ok` or `duration_ms`. The answer waits at most 5 s for it; a slow or failed insert is only logged |
| Errors | One `ai.Error` with a code; the app gets `invalid_output`, `ai_refused`, `text_too_long`, `ai_unavailable` or `timeout`, never which provider or model. Keys are cut out of provider errors before they're logged |
| Personal data | Prompts hold the names people chose in the household, diets and allergies of who eats, never an email or id. From [calorie goals](portions.md#what-the-ai-gets) only light, medium or hearty for a dish of two or more people. Nothing a person typed goes into the log |

- **Schemas:** built in Go (`schema.go`), as a subset of JSON Schema. Strict: the root is an object, and every object lists all its fields as required and allows no others; optional ones may be null. Anything else can't be written.
- **Keys:** on the admin website, or `MERINDE_ANTHROPIC_API_KEY` and so on ([server/README.md](../server/README.md#settings)).
- **Tests:** `internal/ai/aitest` is a made-up provider inside the test, so nothing reaches the network. `cmd/fakeai` is one to run beside the program.

## Unverified

- **$150 credit:** the amount and expiry aren't on the official hackathon page (third-party reports only). Partner credits for Baseten, Modal and Fireworks weren't found either.
- **Costs:** one-day plans, step times, receipts, labels and stock scans are still estimates, and all costs of the other providers. What is measured comes from a few requests each.
- **Other providers against the real APIs:** the OpenAI, Anthropic and Gemini adapters follow the docs and are tested only with a made-up provider. With keys, run "Test on sample data" for each on the admin website.
- **Gateway against the real API:** only Meta's has answered, for the tasks measured [above](#task--model). Still to check there: that `completion_tokens` includes reasoning tokens, and whether strict mode accepts `minimum`, `pattern` and `format` (the gateway checks them either way).
- **Separate food with a real model:** one dinner answered in 60 s. Still to check: whether it writes the shared dish changed in one answer with right `from_ref`s, keeps pots apart in its steps, leaves out names, and does a week with several changes in the 120 s. "Test on sample data" has one dinner of it.
- **Which old step a new one is (`from_step`):** asked in `recipe-edit`, so photos stay on their step. Tested only with a made-up provider. A wrong answer puts a photo on another step or under Other photos; steps with the same text are found without it.
- **Romanian quality:** receipt reading (diacritics, discount and VAT lines) and Spark 1.2 audio in Romanian are untested.
- **On-device speech:** iOS 26 and newer have on-device Romanian (`DictationTranscriber`); how well it hears food lists is untested, check on a device. iOS 17 and 18 have none ([architecture.md](architecture.md#ios-app)).
- **Data handling:** how long Meta keeps Standard-mode content, where it's processed, and whether a DPA exists aren't published in what I found. Check before opening to other households (GDPR).
- **Token savings:** "1.3 uses ~25% fewer tokens than 1.2" is Meta's own claim, reported by the press.
- **Video input:** frame sampling, max length and tokens per second aren't documented, nor which codecs inside MP4 work (H.264 assumed). Stock scan quality is untested.

## Sources

- Meta docs: [models](https://dev.meta.ai/docs/models), [pricing and rate limits](https://dev.meta.ai/docs/pricing-rate-limits), [image understanding](https://dev.meta.ai/docs/image-understanding), [structured output](https://dev.meta.ai/docs/structured-output), [reasoning](https://dev.meta.ai/docs/reasoning), [video and audio](https://dev.meta.ai/docs/video-understanding), [speech to text](https://dev.meta.ai/docs/speech-to-text), [image generation](https://dev.meta.ai/docs/image-generation), [segmentation](https://dev.meta.ai/docs/media-segmentation) ([SAM 3.1](https://dev.meta.ai/docs/sam/overview)), [file handling](https://dev.meta.ai/docs/file-handling)
- Open weights: [Muse Glimmer](https://dev.meta.ai/docs/muse-glimmer) ([deploy](https://dev.meta.ai/docs/muse-glimmer/deploy)), [Muse Spark Open](https://dev.meta.ai/docs/muse-spark-open) ([deploy](https://dev.meta.ai/docs/muse-spark-open/deploy))
- Terms: [Geographic Use Policy](https://dev.meta.ai/legal/geographic-use-policy), [Data Commitments](https://dev.meta.ai/legal/commitments), [zero data retention](https://dev.meta.ai/help/policies-and-privacy/zero-data-retention)
- [Hackathon page](https://dev.meta.ai/events/global-hackathon); $150 credit: [CourseJoiner](https://coursejoiner.com/hackathon/meta-global-hackathon-2026-1/) (third party)
- Muse Spark 1.3 launch, 2 Sep 2026: [Let's Data Science](https://letsdatascience.com/news/meta-releases-muse-spark-13-model-7b4da902), [ProPakistani](https://propakistani.pk/2026/09/03/meta-launches-muse-spark-1-3-with-faster-coding-and-smarter-agents/)
