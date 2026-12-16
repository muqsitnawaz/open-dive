# How other agents do computer use

Draft research, 2026-12-15. Not a benchmark claim. Numbers are cited per section.
Open-dive context: Inkling grounding Exp2 error 4 to 6 units, 3.4 to 7.4s via OpenRouter.
Skydive claims 300 clicks per minute Fastest. Clones publish 17 to 52 actions per minute upper bound.

## 1. Agent-S, UI-TARS, OSWorld SOTA

Architecture: screenshot, frontier planner picks semantic action, separate grounder returns one point, execute, new screenshot, replan flat every step. Coding agent bypasses GUI with Python or Bash when better.
Models: Agent-S3 planner GPT-5 or Claude Opus 4.5, grounder UI-TARS-1.5-7B. UI-TARS is one native VLM, screenshots only, thought then action.
Timing: Agent-S3 single rollout about 35 planner calls, 891s per task, about 2.4 calls per minute, about $0.72 per task GPT-5. Behavior Best-of-N: 10 rollouts, 5 GPT-5 plus 5 Opus 4.5, behavior narratives from before/after screenshots, GPT-5 judge picks one, 72.6% OSWorld vs 62.6% single GPT-5, 69.9% bBoN GPT-5 only. Cost roughly $7 to $8.50 plus Opus.
Proven: ablations, removing hierarchy 48.8% to 57.9%, plus coding agent to 62.6%, calls and time halved. Verified board row 72.58% at N=10, 100 steps.
Claimed: UI-TARS scores vendor reported, full 1.5 42.5% OSWorld 61.6% ScreenSpot-Pro, open 7B 27.5% and 49.6%. Human baseline comparison is best-of-10 vs single humans.
Lesson to steal: behavior-fact verifier. Every action carries target, action, expected effect. After settle, crop around point, cheap model answers did effect happen, append one-line fact, stop and re-ground on no. Fact log becomes eval data.
Sources: https://arxiv.org/html/2510.02250v2 https://github.com/simular-ai/agent-s https://github.com/bytedance/UI-TARS https://os-world.github.io

## 2. AX-first: Vercel agent-desktop, screen-relay, computer-cli

Architecture: external agent, no model inside. Snapshot AX tree JSON with refs, pick ref, tool re-identifies live element, semantic press or set-value, snapshot again to verify. computer-cli same on Mac, allowlist, signed helper, coordinate HID fallback. screen-relay is H.264 transport plus input only, no AX, no model.
Models: none inside, Claude Code or Codex etc outside.
Timing: third party Windows Calculator agent-desktop snapshot 197 to 200ms, click 229 to 230ms, snapshot plus click about 0.43s tool only, 11 clicks reusing refs 2.55s about 259 clicks per minute tool only, no model. Screenshot 286 to 386ms. Snapshot tokens about 2600 vs screenshot about 897 for small window, AX wins certainty not tokens. computer-cli OSWorld VNC subset 88% vs 84% Cua, 26% fewer tokens, 20% fewer model calls, 52.8s per run, not Mac AX proof.
Proven: refs fail closed STALE_REF or AMBIGUOUS_TARGET, delivered_unverified vs effect, headless means no pointer or focus steal, still real desktop.
Claimed: skeleton token savings 78 to 96% builder reported, screen-relay 120 fps transport claim, no latency measured.
Limits: canvas, WebGL, games, custom UI, web content thin trees, unlabeled icons, virtualized lists, permissions, locked screen.
Lesson to steal: snapshot-qualified fail-closed refs under video. Click names ref when ref exists, re-identify before acting, no input on zero or multiple matches, coordinate fallback labeled with frame timestamp.
Sources: https://github.com/vercel-labs/agent-desktop https://github.com/vercel-labs/screen-relay https://npm.io/package/@phnx-labs/computer-cli

## 3. Gemini Live and GPT Realtime

Architecture: continuous audio tokens, slow still images, tool results with fresh image. Client captures fast, diffs, downscales, samples to provider limit. Model interleaves audio, image, output, tool calls in one context. Client validates and executes, returns fresh frame.
Models: Gemini Live gemini-4-live, Gemini 3.8 Live via OpenRouter, GPT Realtime gpt-realtime-2.1 with no video input, images as discrete items.
Timing: Gemini Live video cap 1 fps, 768x768 recommended, audio 16kHz in 24kHz out, about 25 tokens per second audio, 258 per second video, 128k context, uncompressed audio plus video about 2 minutes, connection about 10 minutes, need compression plus resumption. Opensky Gemini Live end of speech to first validated action median 1.31s Google, 1.16s OpenRouter, small n, excludes click. Freefall Live about 1 fps, change gate 96x60 diff, 2s heartbeat. GPT Realtime session 60 minutes, image items must be deleted or truncated, Freefall design changed crops plus 2 image cap, not yet run live.
Proven: provider caps documented, Opensky measurements with method.
Claimed: Skydive continuous video, 300 clicks per minute equals 200ms cadence, cannot be 1 fps perception bound, effective 3 to 5 fps is hypothesis, no public API or paper.
Lesson to steal: fresh frame bound to tool result plus stale invalidation counter. User input bumps counter, old results dropped, log frame age at action.
Sources: https://ai.google.dev/gemini-api/docs/live https://developers.openai.com/api/docs/guides/realtime-conversations https://github.com/saadkamal/opensky https://github.com/walidboulanouar/freefall

## 4. Local and small grounding models

Architecture: AX first, else screenshot plus target description, short JSON point or not_found, crop around point half width half height, upscale, ask again, map back, snap to AX, click, verify.
Models table: Inkling 2 Mini 26.4B total 3.4B active, Apache 2.0, about 20GB NVFP4 MXFP8, ScreenSpot-Pro 76.5% maker reported, 87.7% with Python assist, Mac 32GB plus or one DGX Spark, Ollama. Deixis-4B Q4_K_M 2.74GB, DeixisBench click 62.0% on 280 subset, ScreenSpot-Pro subset 64.8% plain below base 69.8%, refusal strong. Qwen3-VL-4B ScreenSpot-Pro 59.5% in one comparison, 30B-A3B about 53.7%, 32B about 57.9%, protocol variance large. UI-TARS-1.5-7B ScreenSpot-Pro 49.6%, OSWorld 27.5%. ShowUI-2B ScreenSpot 75.1% old, ScreenSpot-Pro third party about 7.7%, fallback only.
Timing: grounding output short, prefill dominates. Local one pass about 0.6 to 2.5s small or MoE, two pass zoom about 1.2 to 4.5s. Inkling Mini reports 73.8 tok/s M5 Max mlx-serve, 60.5 tok/s DGX Spark vLLM, vendor peaks higher. M5 Max 128GB bandwidth 614 GB/s vs DGX Spark 273 GB/s, Mac wins single stream latency, DGX wins CUDA vLLM NVFP4 and parallel agents.
Proven: sizes, licenses, Deixis quant loss small Q4, UI-TARS open vs full distinction, zoom gains across papers.
Claimed: Inkling 76.5% and 87.7% maker reported, no independent replication found. Qwen rankings protocol sensitive.
Lesson to steal: mandatory zoomed second look for small targets. Large target plus AX snap clicks immediately, small or icon always crop pass, disagreement triggers tighter crop or verifier, log first point crop point final point latency.
Sources: https://ollama.com/library/inkling-2-mini:26b-a5b-nvfp4 https://huggingface.co/eschatialabs/Deixis-4B https://github.com/bytedance/UI-TARS https://arxiv.org/html/2411.17465v1

## 5. Voice and interruption

Architecture: Skydive audio tokens into GPT-6.1 Terra with live video, model native interruption, Stop or Esc twice, mouse pause may resume. Freefall push-to-talk Control Space, partial transcripts, fast decision model checks addressed, complete, done, risky, stale, planner streams command lines, each line executes through safety gate, Live mode realtime model about 1 fps. localdive always listening Moonshine local, stop word cancels, other speech correction replaces task with context, VAD threshold raised during TTS, transcript overlap echo filter, no real AEC, headphones better. Opensky Gemini Live continuous, local Whisper 20ms blocks, 13 quiet blocks equals 260ms endpoint, speculative transcription during pause discarded if speech resumes, generation counter invalidates late results.
Models and STT: Skydive no separate STT public, Freefall gpt-4o-mini-transcribe default plus whisper.cpp Parakeet Canary local, localdive Moonshine sherpa-onnx Kokoro Piper TTS, Opensky local Whisper Gemini Live GPT Realtime.
Timing: Opensky local scroll median 266ms last voiced block to pixels, 260ms deliberate pause, Gemini Live 1.16 to 1.31s to first validated action. Freefall instant commands about 1ms local dispatch claim, decision comparison single run. localdive and Skydive no barge-in latency published.
Proven: Opensky endpoint and generation counter, Freefall modes and safety gate documented, localdive echo heuristic documented.
Claimed: Skydive speed multipliers, acting before finish reliability, Live preview reliability, false start rates on trailing negation.
Lesson to steal: speculative generation-stamped pipeline. Stamp partials, planner, commands with generation, start low risk planning during endpoint pause, any stop correction mouse Esc bumps generation, check generation before execute, flush TTS and queue, hold send delete pay credentials for final transcript plus confirmation.
Sources: https://github.com/walidboulanouar/freefall https://github.com/EschatiaLabs/localdive https://github.com/saadkamal/opensky https://deploymentsafety.openai.com/gpt-6-1-terra

## Synthesis for open-dive

Fastest honest loop is not video alone. It is AX refs for native controls, Inkling Cerebras or local Mini for vision grounding, crop second look for small targets, fresh frame in tool result, generation counter for interruption, behavior fact verifier after each action, local grammar for instant commands, and published latency plus accuracy plus cost per task. That stack attacks stale clicks, wrong clicks, and late clicks, which are the three failure modes every system above reports.
