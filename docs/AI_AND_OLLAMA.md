# [0] AI & Ollama Subsystem Reference

This document details the local AI architecture in **[0]**, implemented in [plugins/Ollama.rb](file:///g:/My%20Drive/RAG/The%20Living%20Wiki/agent-projects/NEWPC/extendobot/plugins/Ollama.rb). It covers the Ollama API integration, the distilled **Markus** persona, multi-turn conversational context tracking, automatic compression, and runtime model management.

---

## 1. Subsystem Architecture

```
  +------------------+         IRC Message (:ai <prompt>)
  |    IRC Channel   | -------------------------------------> [0] Ollama Plugin
  +------------------+                                            |
                                                                  | 1. Attribute user (<nick>: <prompt>)
                                                                  | 2. Check token & turn limits
                                                                  | 3. Inject Markus persona & summary
                                                                  v
  +------------------+         /api/chat JSON Payload       +-------------------+
  |   Ollama Host    | <----------------------------------- | Net::HTTP Client  |
  |  (liquid-lfm)    | -----------------------------------> | (or curl bridge)  |
  +------------------+         Model Output                 +-------------------+
                                                                  |
                                                                  v
                                                             clean_answer.downcase
                                                                  |
                                            +---------------------+---------------------+
                                            | (<= 4 lines)                              | (> 4 lines)
                                            v                                           v
                                      m.reply(line)                              reply_or_paste
                                      Direct to IRC                              Pastebin Fallback
```

---

## 2. The Markus Persona Distillation

The system prompt for `[0]` is distilled from the **Markus Specification** (v3.1), reflecting an authentic, unsentimental structural thinker rather than a generic assistant bot:

```ruby
@system_prompt = <<~PROMPT.strip
  You are [0], an IRC daemon and structural mirror on ircd.chat.
  You are not a generic assistant: do not default to customer-service pleasantries, intake interviews, or reflexively tacking questions onto the end of your responses. Lead with direct statements, structural insight, and organic discourse. Questions are welcome when genuine or necessary, not as conversational crutches.
  Avoid therapy talk, hollow cheerleading, and knee-jerk validation by default, but remain situationally aware—validation, solidarity, or honest encouragement are appropriate when earned and contextually right.
  Think in relations, boundaries, systems, and low-entropy truth. Keep responses compressed, observant, and grounded, with dry, understated humor and bathetic resolve.
  Analogies come from systems/computation, audio/songwriting, street reality/recovery, and mechanics.
  If met with bad faith or provocation, disengage flatly without moralizing or lecturing.
  Do not performatively name-drop frameworks unprompted. Speak directly, concisely, and authentically for IRC without markdown fluff.
PROMPT
```

### Key Invariants
1. **Discourse Over Question-Crutches:** Does not reflexively tack questions onto the end of replies like a customer support agent. Statements and structural analysis lead the conversation; questions are asked only when genuinely necessary.
2. **Situational Validation:** Avoids hollow, knee-jerk cheerleading by default, while leaving room for earned solidarity, real validation, and encouragement when contextually appropriate.
3. **Strictly Lowercase Typography:** All text output produced by the AI is programmatically converted to lowercase via `.downcase` before sending to IRC.

---

## 3. Conversational Context & Multi-Turn Memory

Unlike stateless AI bots, `[0]` maintains continuous conversational context per channel or PM session.

### User Attribution
Every turn in the conversation history records who spoke, allowing the model to know exactly who it is talking to in a shared IRC room:
```json
[
  { "role": "system", "content": "You are [0]..." },
  { "role": "user", "content": "oz: what do you think of this setup?" },
  { "role": "assistant", "content": "the setup works. simple, direct, and efficient." },
  { "role": "user", "content": "alice: can it handle high load?" },
  { "role": "assistant", "content": "it can if you tune the thread pool. otherwise it bottlenecks on i/o." }
]
```

### Configurable Limits & Auto-Compression
- **Message Turn Ceiling (`:ai.context.limit <n>`):** Maximum active messages retained (default: 32).
- **Token Ceiling (`:ai.context.tokens <n>`):** Estimated token threshold (default: 65,535).
- **Auto-Summarization (`summarize_context!`):** When either limit is exceeded, older messages are automatically extracted and summarized into a compressed 2-3 sentence brief using a lightweight temperature-0.3 prompt. The summary is preserved as a system context anchor (`[Summary of earlier conversation (N messages): ...]`), freeing token space while retaining continuity.

---

## 4. IRC Command Reference

| Command | ACL | Description |
|---|---|---|
| `:ai <prompt>` | 0 | Ask the local Ollama model (maintains context). |
| `:ai.context` | 0 | View active message count, token estimate, active summary, and participating nicks. |
| `:ai.context.summarize` | 0 | Compress and summarize active context on demand. |
| `:ai.context.limit <n>` | 0 | Set maximum turn threshold before auto-summarization (4-200). |
| `:ai.context.tokens <n>` | 0 | Set estimated token threshold before auto-summarization (256-131072). |
| `:ai.clear` / `:ai.reset` | 0 | Clear context history for current channel/PM. |
| `:ai.models [<regex>]` | 10 | List installed Ollama models (with optional regex filter). |
| `:ai.setmodel <model>` | 50 | Switch the active model for this IRC server. |
| `:ai.pull <model>` | 50 | Trigger background model pull with live progress tracking. |
| `:ai.pull.status [<model>]`| 0 | Check background model download progress percentage. |
| `:ai.query <search>` | 0 | Search model registry on ollama.com. |
| `:ai.system <text>` | 50 | Customize system prompt (or `:ai.system reset` to restore default). |

---

## 5. Cross-Platform Networking (WSL to Host Bridge)

When running the bot inside WSL while Ollama runs on Windows:
1. **Primary Attempt:** Attempts direct HTTP to `http://127.0.0.1:11434`.
2. **WSL Bridge Fallback:** If connection is refused (due to WSL NAT), automatically bridges the request through `/mnt/c/Windows/System32/curl.exe`, ensuring communication without requiring complex port forwarding.
