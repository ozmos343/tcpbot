# [0] AI & Cloud Inference Subsystem Reference

This document details the AI inference architecture in **[0]**, implemented in [plugins/Ollama.rb](file:///g:/My%20Drive/RAG/The%20Living%20Wiki/agent-projects/NEWPC/extendobot/plugins/Ollama.rb) and [classes/CloudInference.rb](file:///g:/My%20Drive/RAG/The%20Living%20Wiki/agent-projects/NEWPC/extendobot/classes/CloudInference.rb). It covers the multi-provider cloud and local inference engine, API key management, the distilled **Markus** persona, multi-turn conversational context tracking, automatic compression, and runtime model hotswapping.

---

## 1. Subsystem Architecture

```
  +------------------+         IRC Message (:ai <prompt> or :ai! <prompt>)
  |    IRC Channel   | -------------------------------------> [0] Ollama Plugin
  +------------------+                                            |
                                                                  | 1. Attribute user (<nick>: <prompt>)
                                                                  | 2. Check token & turn limits
                                                                  | 3. Inject Markus persona & summary
                                                                  v
                                                        +-------------------+
                                                        |  CloudInference   |
                                                        |    Dispatcher     |
                                                        +-------------------+
                                                          |        |        |
                         +--------------------------------+        |        +--------------------------------+
                         |                                         |                                         |
                         v                                         v                                         v
              +--------------------+                     +--------------------+                    +--------------------+
              |   Local Ollama     |                     |    OpenRouter      |                    |     GroqCloud      |
              | (127.0.0.1:11434)  |                     |  (Free / Paid)     |                    | (Llama 3.3 70B)    |
              +--------------------+                     +--------------------+                    +--------------------+
                         |                                         |                                         |
                         +-----------------------------------------+-----------------------------------------+
                                                                   |
                                                                   v Model Output
                                                         clean_answer.downcase
                                                                   |
                                             +---------------------+---------------------+
                                             | (<= 4 lines)                              | (> 4 lines)
                                             v                                           v
                                       m.reply(line)                              reply_or_paste
                                       Direct to IRC                              Pastebin Fallback
```

---

## 2. Supported Inference Providers

`[0]` connects seamlessly to both local Ollama and major cloud providers via standard OpenAI-compatible endpoints:

| Provider | ID | Default Model | Free Tier / Key Signup | Description |
|---|---|---|---|---|
| **Ollama** | `ollama` | `liquid-lfm` | Local daemon | Zero-cost private local inference |
| **OpenRouter** | `openrouter` | `meta-llama/llama-3.3-70b-instruct:free` | [OpenRouter Free Router](https://openrouter.ai/openrouter/free) | Aggregated free & paid frontier models |
| **Google AI Studio** | `gemini` | `gemini-2.0-flash` | [Google AI Studio API Keys](https://aistudio.google.com/apikey) | Gemini 2.0 Flash / Pro |
| **GroqCloud** | `groq` | `llama-3.3-70b-versatile` | [GroqCloud Console](https://console.groq.com/keys) | LPUs delivering ultra-fast token output |
| **Cerebras** | `cerebras` | `llama3.1-70b` | [Cerebras Inference](https://inference-docs.cerebras.ai/quickstart) | Wafer-scale engine with high speed |
| **Mistral AI** | `mistral` | `mistral-small-latest` | [Mistral Studio](https://docs.mistral.ai) | Mistral Small, Codestral, Open-Mistral |
| **NVIDIA NIM** | `nvidia` | `meta/llama-3.1-70b-instruct` | [NVIDIA NIM](https://build.nvidia.com/settings/api-keys) | NVIDIA-optimized microservices |
| **Cohere** | `cohere` | `command-r-08-2024` | [Cohere Portal](https://docs.cohere.com) | Command R enterprise reasoning models |
| **Cloudflare** | `cloudflare` | `@cf/meta/llama-3.3-70b-instruct-fp8-fast` | [Cloudflare Workers AI](https://developers.cloudflare.com/workers-ai/) | 10k free daily neurons |

---

## 3. API Key & Credential Storage

API keys can be supplied via environment variables (`.env` file) or persisted dynamically in the SQLite database:

### Method A: `.env` File (Recommended)
Copy [.env.example](file:///g:/My%20Drive/RAG/The%20Living%20Wiki/agent-projects/NEWPC/extendobot/.env.example) to `.env` in the bot directory:
```bash
cp .env.example .env
```
Fill in your API keys:
```env
OPENROUTER_API_KEY=sk-or-v1-...
GROQ_API_KEY=gsk_...
GEMINI_API_KEY=AIzaSy...
```
Reload keys live without restarting the bot:
```irc
:ai.key env
```

### Method B: Live IRC Key Configuration
Admins (ACL >= 50) can configure or revoke keys directly via IRC.
> [!TIP]
> Always send API keys to the bot via private message (`/msg [0] :ai.key set <provider> <key>`) to prevent broadcasting secrets in public channels.
```irc
/msg [0] :ai.key set openrouter sk-or-v1-abcdef123456...
/msg [0] :ai.key delete openrouter
```

### Checking Key Status
View masked key status (e.g. `sk-or...7890`) for all providers (ACL >= 10):
```irc
:ai.keys
```

---

## 4. Runtime Hotswapping & Power Boost

### Switching Providers & Models
- Switch active provider:
  ```irc
  :ai.provider openrouter
  :ai.provider groq
  :ai.provider ollama
  ```
- Switch model (with optional provider prefix):
  ```irc
  :ai.setmodel groq:llama-3.3-70b-versatile
  :ai.setmodel openrouter:deepseek/deepseek-r1:free
  :ai.setmodel gemini:gemini-2.0-flash
  :ai.setmodel liquid-lfm
  ```
- Inspect available models:
  ```irc
  :ai.models             # lists models for active provider
  :ai.models groq        # lists recommended models for groq
  :ai.models ollama      # lists locally downloaded ollama models
  ```

### Power-Boost Mode (`:ai!` or `:ai.boost`)
When you need high-power reasoning or frontier model capacity for a specific turn without permanently switching your default local model:
```irc
:ai! write an optimized multi-threaded TCP proxy in Ruby
:ai.boost explain this complex physics paradox
```
- Automatically routes the prompt through the configured power-boost model (or the fastest ready 70B+ cloud provider).
- Configurable boost target:
  ```irc
  :ai.boost.set groq:llama-3.3-70b-versatile
  ```

### Automatic Failover
If the active cloud provider suffers a timeout, authentication failure, or HTTP 429 rate limit, the bot automatically fails over to local Ollama and replies with a failover indicator.

---

## 5. The Markus Persona Distillation

The system prompt for `[0]` is distilled from the **Markus Specification** (v3.1), reflecting an authentic, unsentimental structural thinker:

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

---

## 6. Full IRC Command Reference

| Command | ACL | Description |
|---|---|---|
| `:ai <prompt>` | 0 | Ask the active AI provider/model (maintains context). |
| `:ai! <prompt>` / `:ai.boost` | 0 | Hotswap into high-power cloud inference for this turn. |
| `:ai.boost.set <prov:model>` | 50 | Configure preferred power-boost provider and model. |
| `:ai.provider [<name>]` | 0 / 50 | View or switch active provider (`ollama`, `openrouter`, `groq`, etc.). |
| `:ai.providers` | 0 | List all supported providers, ready state, and documentation. |
| `:ai.models [<prov>]` | 10 | List models for provider or query local Ollama tags. |
| `:ai.setmodel [<prov>:]<mod>` | 50 | Switch active model (and optional provider). |
| `:ai.keys` / `:ai.key list` | 10 | View masked key status across all providers. |
| `:ai.key set <prov> <key>` | 50 | Save API key in SQLite database. |
| `:ai.key delete <prov>` | 50 | Remove API key from SQLite database. |
| `:ai.key cf <account_id>` | 50 | Configure Cloudflare Account ID. |
| `:ai.key env` | 50 | Reload keys from `.env` file on disk. |
| `:ai.context` | 0 | View active message count, token estimate, and participants. |
| `:ai.context.summarize` | 0 | Compress and summarize active context on demand. |
| `:ai.context.limit <n>` | 0 | Set maximum turn threshold before auto-summarization (4-200). |
| `:ai.context.tokens <n>` | 0 | Set estimated token threshold before auto-summarization. |
| `:ai.clear` / `:ai.reset` | 0 | Clear context history for current channel/PM. |
| `:ai.pull <model>` | 50 | Trigger background local Ollama model download. |
| `:ai.pull.status [<model>]` | 0 | Check background model download progress percentage. |
| `:ai.query <search>` | 0 | Search model registry on ollama.com. |
| `:ai.system <text>` | 50 | Customize system prompt (or `:ai.system reset`). |
