# Native coach prompt cache and context limits

OpenAI coaching uses this request order:

1. Stable coaching instructions and the configured instruction addendum.
2. Build-matched definitions for owned cards and relics, character, mode, and ascension. Deck and relic identifiers are sorted before rendering. This is user-role reference data, not developer instructions.
3. Recent conversation.
4. The current save snapshot, potion definitions, visible/named choices, relevant saved lessons, current question, and optional current screenshot.

For `gpt-6.2-astra` and `gpt-6.2-sol`, explicit cache boundaries follow the first two sections. The request uses `prompt_cache_options: {mode: explicit, ttl: 30m}` and the stable routing key `the-vault-coach-v2`. The changing tail has no cache breakpoint, avoiding writes for screenshots and decision state that will not be resent unchanged. Legacy models keep their existing request fields.

An HP, gold, potion, screenshot, question, or chat-history change does not alter those first two sections. New cards, upgrades, relics, game builds, instruction addenda, and model changes may invalidate reusable prefixes. Cache reuse never freezes the save or screenshot. Switching between structured specialist instructions and ordinary chat can also change the instruction prefix.

## Limits and observations

An unchanged prefix is not a guaranteed cache hit. OpenAI also requires sufficient prefix length and an available matching entry. Small starter decks may fall below the 1,024-token cache minimum. Do not add filler, retain stale game state, or send keepalive requests just to produce hits. The 30-minute setting requests a minimum lifetime, not a deletion deadline.

The latest chat request in Beta shows the provider-reported cached-input fraction. It is the share of input tokens reused, not the percentage of requests that hit cache. Total input, cache reads, cache writes, output, and reasoning remain visible. Missing telemetry stays unavailable rather than being shown as zero. Output and reasoning costs are unaffected by prompt caching.

## Context bounds

Every request captures prior dialogue before adding the current question or an empty streaming reply. Both provider paths consume that immutable snapshot, including structured calls. They no longer remove the last history row by position.

Full-text validation happens before adding a user turn to the transcript. Local failures are excluded from subsequent provider history. A cleared conversation or positively identified run change invalidates in-flight work, including replies that arrive later. A missing or unreadable save is treated as unknown rather than proof that the run ended. Reusing a seed does not erase its stored transcript.

Only the latest 12 nonempty conversational messages, within 24 KiB of UTF-8 text, are sent. Complete messages are kept or omitted; Unicode text is not cut in the middle. Old history is dropped first. A notice in the request and Beta explains omission. The current question and fresh game state remain intact.

Coaching requests with more than 128 KiB of total text are rejected locally with an explanation. This is a byte guard, not an exact token count. The app sends at most one current screenshot, already resized to a maximum dimension of 1,280 pixels. It does not accumulate screenshots or the full game catalog in history. The output allowance remains 8,192 tokens including reasoning for the two supported reasoning models.

These limits apply to coaching. Research remains a separate bounded-question, maximum-three-tool-call operation with no conversation history; its retrieved web content is managed by the provider.

## Verification

Core tests assert stable reference rendering across inventory reorder, potion changes, and changing visible choices; changed upgrades invalidate the reference. Request tests compare prefix content across different battle states and images, inspect cache settings and boundaries, and reject oversized input. History tests exercise Unicode, message limits, and immutable capture. Provider usage is the evidence for actual cache reads; test fixtures alone cannot establish real cache hit rates or advice quality.

API contract checked December 6, 2026: [Chat Completions request parameters](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create) and [prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching).
