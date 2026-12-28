"""
byok_client.py — Bring Your Own Key (BYOK) cloud provider client

Supports: OpenRouter, Groq, Google Gemini, Anthropic, OpenAI, xAI (Grok)
All providers yield the same event dict format as stream_cloud in cloud_client.py:
  {"type": "token",      "content": str}
  {"type": "reasoning",  "content": str}   # chain-of-thought where the model provides it
  {"type": "tool_calls", "calls": [{"id": str, "name": str, "arguments": str}]}
  {"type": "done"}
  {"type": "error",      "message": str}
"""

from __future__ import annotations

import json
from typing import Any, AsyncIterator

import httpx

# ── Provider configs ──────────────────────────────────────────────────────────
# Order: OpenRouter, Groq, Google, Anthropic, OpenAI, Grok
PROVIDERS = {
    "aimlapi": {
        "name": "AI/ML API",
        "key_hint": "aiml-...",
        "api_key_url": "https://aimlapi.com/app/keys",
        "models": [
            {"id": "anthropic/claude-opus-4-5",                "name": "Claude Opus 4.5",          "desc": "Anthropic frontier model. Best demanding reasoning & long-horizon agentic work.",         "context": "1M tokens"},
            {"id": "anthropic/claude-sonnet-4-5",              "name": "Claude Sonnet 4.5",         "desc": "Recommended default. Best balance of speed & intelligence for production coding.",        "context": "1M tokens"},
            {"id": "openai/gpt-4o-2025-11",                    "name": "GPT-4o (Nov 2025)",         "desc": "OpenAI flagship omni-model. Versatile intelligence, reasoning & multimodal.",            "context": "128k tokens"},
            {"id": "openai/o3-mini",                           "name": "o3-mini",                   "desc": "High-speed STEM, coding and math reasoning model from OpenAI.",                         "context": "200k tokens"},
            {"id": "openai/o1",                                "name": "o1",                        "desc": "OpenAI advanced reasoning model for complex analytical & scientific tasks.",             "context": "200k tokens"},
            {"id": "google/gemini-3.8-flash",                  "name": "Gemini 3.8 Flash",          "desc": "Google best Flash model — long-horizon coding & agents, 65K output.",                     "context": "1M tokens"},
            {"id": "google/gemini-2.5-pro",                    "name": "Gemini 2.5 Pro",            "desc": "Most capable Gemini model. Deep reasoning & agentic coding.",                           "context": "1M tokens"},
            {"id": "deepseek/deepseek-r1",                     "name": "DeepSeek R1",               "desc": "Leading open reasoning model for code, architecture & mathematics.",                    "context": "128k tokens"},
            {"id": "meta-llama/llama-4-maverick",              "name": "Llama 4 Maverick",          "desc": "Meta open-weights multimodal flagship. High-speed versatile instructions.",             "context": "1M tokens"},
            {"id": "mistralai/mistral-large-2411",             "name": "Mistral Large 2411",        "desc": "Mistral flagship with deep multilingual, reasoning & coding capabilities.",             "context": "128k tokens"},
        ],
    },
    "openrouter": {
        "name": "OpenRouter",
        "key_hint": "sk-or-v1-...",
        "api_key_url": "https://openrouter.ai/keys",
        "models": [
            {"id": "openrouter/free",                       "name": "OpenRouter Free (Auto)",  "desc": "Auto-cycles best available free models. NVIDIA Nemotron, Gemma 4, and other free-tier models.", "context": "128k tokens", "is_free": True, "price_tag": "Free"},
            {"id": "anthropic/claude-fable-5-1",            "name": "Claude Fable 5.1",         "desc": "Anthropic flagship (Sep 2026). Best-in-class reasoning & long-horizon agentic work.",           "context": "1M tokens"},
            {"id": "anthropic/claude-sonnet-5",             "name": "Claude Sonnet 5",          "desc": "Best balance of speed & intelligence for production agentic coding.",                           "context": "1M tokens"},
            {"id": "openai/gpt-6-astra",                    "name": "GPT-6 Astra",              "desc": "OpenAI flagship (Sep 2026). Frontier reasoning, computer use & advanced agents.",                "context": "128k tokens"},
            {"id": "openai/gpt-5.6-sol",                    "name": "GPT-5.6 Sol",              "desc": "High-capability flagship for complex professional work & reasoning.",                            "context": "128k tokens"},
            {"id": "google/gemini-3.8-flash",               "name": "Gemini 3.8 Flash",         "desc": "Google best Flash model — long-horizon coding & agents, 65K output.",                          "context": "1M tokens"},
            {"id": "x-ai/grok-4.6",                         "name": "Grok 4.6",                 "desc": "xAI flagship (Aug 2026). Real-time knowledge, 500K context, advanced reasoning.",               "context": "500k tokens"},
            {"id": "deepseek/deepseek-r1",                  "name": "DeepSeek R1",              "desc": "Top open reasoning model for complex code & math.",                                             "context": "128k tokens"},
            {"id": "meta-llama/llama-3.3-70b-instruct",     "name": "Llama 3.3 70B",            "desc": "Meta open-weights flagship. High-speed versatile model.",                                      "context": "128k tokens"},
        ],
    },
    "ollama": {
        "name": "Ollama (Local)",
        "key_hint": "No key required (Local server)",
        "api_key_url": "https://ollama.com",
        "models": [
            {"id": "qwen2.5-coder:7b", "name": "Qwen 2.5 Coder 7B", "desc": "Leading local open coder model. Fast, reliable code generation & tool use.", "context": "32k tokens"},
            {"id": "llama3.2:3b", "name": "Llama 3.2 3B", "desc": "Lightweight, high-speed local instruction model by Meta.", "context": "128k tokens"},
            {"id": "deepseek-r1:8b", "name": "DeepSeek R1 8B", "desc": "Distilled open reasoning model for code, math & analysis.", "context": "128k tokens"},
            {"id": "codellama:7b", "name": "CodeLlama 7B", "desc": "Specialized coding LLM by Meta.", "context": "16k tokens"},
            {"id": "mistral:7b", "name": "Mistral 7B", "desc": "Fast, high-quality general instruction model.", "context": "32k tokens"},
        ],
    },
    "groq": {
        "name": "Groq",
        "key_hint": "gsk_...",
        "api_key_url": "https://console.groq.com/keys",
        "models": [
            {"id": "openai/gpt-oss-120b",              "name": "GPT-OSS 120B",            "desc": "OpenAI open-weights flagship on Groq LPU. Complex reasoning & agentic tasks. Recommended.",     "context": "128k tokens"},
            {"id": "openai/gpt-oss-20b",               "name": "GPT-OSS 20B",             "desc": "Compact open-weights model. Fast inference, cost-efficient agentic workflows.",                   "context": "128k tokens"},
            {"id": "llama-3.3-70b-versatile",          "name": "Llama 3.3 70B",           "desc": "Ultra-fast LPU inference (~300 t/s). Meta open-weights flagship.",                               "context": "128k tokens"},
            {"id": "llama-3.1-8b-instant",             "name": "Llama 3.1 8B Instant",    "desc": "Blazing speed (~800 t/s). Best for low-latency quick answers.",                                   "context": "128k tokens"},
            {"id": "qwen/qwen3-32b",                   "name": "Qwen3 32B",               "desc": "Alibaba open-weights high-speed coding & reasoning model on Groq.",                              "context": "128k tokens"},
            {"id": "groq/compound",                    "name": "Groq Compound",           "desc": "Groq compound model with integrated tool use & web search.",                                     "context": "128k tokens"},
            {"id": "groq/compound-mini",               "name": "Groq Compound Mini",      "desc": "Fast, cost-efficient Groq compound model for everyday tasks.",                                   "context": "128k tokens"},
        ],
    },
    "cerebras": {
        "name": "Cerebras",
        "key_hint": "csk-...",
        "api_key_url": "https://cloud.cerebras.ai",
        "models": [
            {"id": "qwen-2.5-coder-32b",          "name": "Qwen 2.5 Coder 32B",   "desc": "Cerebras fast-coder model tuned for inline code completion. Recommended.",                       "context": "128k tokens"},
            {"id": "llama3.1-8b-instant",         "name": "Llama 3.1 8B Instant",  "desc": "Lowest-latency Cerebras model. Best for snappy ghost-text on a weak CPU.",                       "context": "128k tokens"},
            {"id": "llama-3.3-70b-versatile",     "name": "Llama 3.3 70B",         "desc": "Higher-quality Cerebras completion model when you can spend a little more per call.",             "context": "128k tokens"},
            {"id": "gpt-oss-20b",                 "name": "GPT-OSS 20B",           "desc": "OpenAI open-weights model served on Cerebras wafer-scale inference.",                             "context": "128k tokens"},
        ],
    },
    "google": {
        "name": "Google Gemini",
        "key_hint": "AIza...",
        "api_key_url": "https://aistudio.google.com/apikey",
        "models": [
            {"id": "gemini-3.8-flash",                  "name": "Gemini 3.8 Flash",        "desc": "Best Flash — long-horizon coding & agents, 65K output. Recommended.",                  "context": "1M tokens"},
            {"id": "gemini-3.6-flash",                  "name": "Gemini 3.6 Flash",        "desc": "Previous Flash generation — fast & capable.",                                          "context": "1M tokens"},
            {"id": "gemini-3.1-pro-preview",            "name": "Gemini 3.1 Pro",          "desc": "Most intelligent Gemini model. Paid tier only.",                                       "context": "1M tokens"},
            {"id": "gemini-3.1-flash-lite",             "name": "Gemini 3.1 Flash-Lite",   "desc": "Ultra-fast lightweight model. Free tier friendly.",                                   "context": "1M tokens"},
        ],
    },
    "anthropic": {
        "name": "Anthropic",
        "key_hint": "sk-ant-...",
        "api_key_url": "https://console.anthropic.com/settings/keys",
        "models": [
            {"id": "claude-fable-5-1",                  "name": "Claude Fable 5.1",        "desc": "Anthropic flagship (Sep 2026). Best demanding reasoning & long-horizon agentic work.",         "context": "1M tokens"},
            {"id": "claude-opus-5",                     "name": "Claude Opus 5",           "desc": "Frontier agentic coding & enterprise-grade complex reasoning.",                              "context": "1M tokens"},
            {"id": "claude-sonnet-5",                   "name": "Claude Sonnet 5",         "desc": "Recommended default. Best balance of speed & intelligence for production. Recommended.",     "context": "1M tokens"},
            {"id": "claude-haiku-4-5-20251001",              "name": "Claude Haiku 4.5",        "desc": "Ultra-fast & cost-effective. Best for high-volume latency-sensitive tasks.",                 "context": "200k tokens"},
        ],
    },
    "openai": {
        "name": "OpenAI",
        "key_hint": "sk-...",
        "api_key_url": "https://platform.openai.com/api-keys",
        "models": [
            {"id": "gpt-6-astra",                       "name": "GPT-6 Astra",             "desc": "OpenAI flagship (Sep 2026). Frontier reasoning, computer use & advanced agentic tasks.",      "context": "128k tokens"},
            {"id": "gpt-5.6-sol",                       "name": "GPT-5.6 Sol",             "desc": "High-capability flagship for complex professional work. Also accessible as gpt-5.6.",        "context": "128k tokens"},
            {"id": "gpt-5.6-terra",                     "name": "GPT-5.6 Terra",           "desc": "Balanced model for general production use. Performance vs. cost sweet spot.",                "context": "128k tokens"},
            {"id": "gpt-5.6-luna",                      "name": "GPT-5.6 Luna",            "desc": "Cost-efficient model for high-volume workloads. Recommended for cost-sensitive tasks.",     "context": "128k tokens"},
            {"id": "o4-mini",                           "name": "o4-mini",                 "desc": "Optimized reasoning model for fast math, coding & STEM.",                                    "context": "200k tokens"},
            {"id": "o3",                                "name": "o3",                      "desc": "Advanced reasoning for complex analytical & scientific tasks.",                              "context": "200k tokens"},
        ],
    },
    "xai": {
        "name": "xAI (Grok)",
        "key_hint": "xai-...",
        "api_key_url": "https://console.x.ai/",
        "models": [
            {"id": "grok-4.6",                          "name": "Grok 4.6",                "desc": "xAI flagship (Aug 2026). Real-time knowledge, 500K context, advanced reasoning & tool use.",   "context": "500k tokens"},
            {"id": "grok-4.6-latest",                   "name": "Grok 4.6 Latest",         "desc": "Auto-updated alias to the very latest Grok 4.6 build. Best for cutting-edge tasks.",           "context": "500k tokens"},
            {"id": "grok-3",                            "name": "Grok 3",                  "desc": "Previous generation flagship. Stable, reliable general-purpose intelligence.",                 "context": "131k tokens"},
        ],
    },
}


def get_provider_models(provider: str) -> list[dict]:
    return PROVIDERS.get(provider, {}).get("models", [])


async def fetch_remote_models(provider: str, api_key: str | None = None) -> list[dict]:
    """Dynamically fetch provider's agentic models list via their respective endpoint.
    Filters and prioritizes models supporting function calling/instruct/chat.
    Gracefully falls back to curated static models if network fails or key is missing.
    """
    fallback = get_provider_models(provider)
    clean_key = (api_key or "").strip()

    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            if provider == "aimlapi":
                headers = {}
                if clean_key:
                    headers["Authorization"] = f"Bearer {clean_key}"
                resp = await client.get("https://api.aimlapi.com/v1/models", headers=headers)
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mtype = m.get("type", "")
                        if mtype and "chat" not in mtype:
                            continue
                        mid = m.get("id", "")
                        if any(x in mid.lower() for x in ("audio", "realtime", "tts", "whisper", "embed", "guard", "moderation")):
                            continue
                        info = m.get("info") or {}
                        mname = info.get("name") or mid
                        dev = info.get("developer")
                        mdesc = f"{dev} model on AI/ML API." if dev else "AI/ML API chat model."
                        ctx_len = info.get("contextLength") or 128000
                        ctx_str = f"{ctx_len // 1000}k tokens" if ctx_len >= 1000 else f"{ctx_len} tokens"
                        models.append({
                            "id": mid,
                            "name": mname,
                            "desc": mdesc,
                            "context": ctx_str,
                            "has_tools": True,
                        })
                    priority_prefixes = ("anthropic/", "openai/", "deepseek/", "meta-llama/", "google/", "qwen/", "mistralai/")
                    def aiml_sort(x):
                        is_prio = any(x["id"].startswith(p) for p in priority_prefixes)
                        return (0 if is_prio else 1, x["name"].lower())
                    models.sort(key=aiml_sort)
                    if models:
                        return models

            elif provider == "openrouter":
                headers = {}
                if clean_key:
                    headers["Authorization"] = f"Bearer {clean_key}"
                resp = await client.get("https://openrouter.ai/api/v1/models", headers=headers)
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mid = m.get("id", "")
                        mname = m.get("name") or mid
                        mdesc = m.get("description") or "OpenRouter model"
                        if len(mdesc) > 130:
                            mdesc = mdesc[:127] + "..."
                        ctx_len = m.get("context_length") or 128000
                        ctx_str = f"{ctx_len // 1000}k tokens" if ctx_len >= 1000 else f"{ctx_len} tokens"
                        params = m.get("supported_parameters") or []
                        has_tools = "tools" in params or "tool_choice" in params
                        pricing = m.get("pricing") or {}
                        try:
                            prompt_p = float(pricing.get("prompt") or 0)
                            compl_p = float(pricing.get("completion") or 0)
                        except (TypeError, ValueError):
                            prompt_p, compl_p = 0.0, 0.0

                        is_free = (prompt_p == 0.0 and compl_p == 0.0) or mid.endswith(":free") or "/free" in mid.lower()
                        if is_free:
                            price_tag = "Free"
                        else:
                            p_1m = prompt_p * 1_000_000
                            c_1m = compl_p * 1_000_000
                            if p_1m < 0.01 and c_1m < 0.01:
                                price_tag = "<$0.01/M"
                            elif abs(p_1m - c_1m) < 0.001:
                                price_tag = f"${p_1m:.2f}/M"
                            else:
                                price_tag = f"${p_1m:.2f}/${c_1m:.2f}/M"

                        models.append({
                            "id": mid,
                            "name": mname,
                            "desc": mdesc,
                            "context": ctx_str,
                            "has_tools": has_tools,
                            "is_free": is_free,
                            "price_tag": price_tag,
                        })
                    priority_prefixes = ("anthropic/", "openai/", "google/", "meta-llama/", "deepseek/", "x-ai/", "qwen/", "mistralai/")
                    def model_sort_key(item):
                        is_prio = any(item["id"].startswith(p) for p in priority_prefixes)
                        return (0 if (item["has_tools"] and is_prio) else 1 if item["has_tools"] else 2 if is_prio else 3, item["name"].lower())
                    models.sort(key=model_sort_key)
                    if models:
                        return models

            elif provider == "groq":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    "https://api.groq.com/openai/v1/models",
                    headers={"Authorization": f"Bearer {clean_key}"}
                )
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mid = m.get("id", "")
                        if any(x in mid.lower() for x in ("whisper", "guard", "safeguard")):
                            continue
                        if not m.get("active", True):
                            continue
                        ctx_len = m.get("context_window") or 131072
                        ctx_str = f"{ctx_len // 1000}k tokens"
                        name = mid.replace("-", " ").title()
                        desc = "Groq LPU ultra-fast inference (~300-800 t/s). Active model."
                        models.append({
                            "id": mid,
                            "name": name,
                            "desc": desc,
                            "context": ctx_str,
                        })
                    if models:
                        models.sort(key=lambda x: (0 if "llama-3.3" in x["id"] or "gpt-oss" in x["id"] or "qwen" in x["id"] else 1, x["name"]))
                        return models

            elif provider == "cerebras":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    "https://api.cerebras.ai/v1/models",
                    headers={"Authorization": f"Bearer {clean_key}"}
                )
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mid = m.get("id", "")
                        if not mid or any(x in mid.lower() for x in ("embed", "whisper", "moderation")):
                            continue
                        name = mid.replace("-", " ").title()
                        ctx_len = m.get("context_window") or m.get("max_model_len") or 128000
                        ctx_str = f"{ctx_len // 1000}k tokens"
                        desc = "Cerebras wafer-scale ultra-fast inference (~1,000+ t/s)."
                        models.append({"id": mid, "name": name, "desc": desc, "context": ctx_str})
                    if models:
                        models.sort(key=lambda x: (0 if "coder" in x["id"] or "llama3.1-8b" in x["id"] or "gpt-oss" in x["id"] else 1, x["name"]))
                        return models

            elif provider == "google":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    f"https://generativelanguage.googleapis.com/v1beta/models?key={clean_key}"
                )
                if resp.status_code == 200:
                    data = resp.json().get("models", [])
                    models = []
                    for m in data:
                        methods = m.get("supportedGenerationMethods", [])
                        if "generateContent" not in methods:
                            continue
                        raw_id = m.get("name", "")
                        mid = raw_id.removeprefix("models/")
                        if "embedding" in mid.lower() or "aqa" in mid.lower():
                            continue
                        display_name = m.get("displayName") or mid
                        desc = m.get("description") or "Google Gemini generative model."
                        if len(desc) > 130:
                            desc = desc[:127] + "..."
                        ctx_len = m.get("inputTokenLimit") or 1048576
                        ctx_str = f"{ctx_len // 1000}k tokens" if ctx_len >= 1000 else f"{ctx_len} tokens"
                        models.append({
                            "id": mid,
                            "name": display_name,
                            "desc": desc,
                            "context": ctx_str,
                        })
                    if models:
                        models.sort(key=lambda x: (0 if "flash" in x["id"] or "pro" in x["id"] else 1, x["name"]))
                        return models

            elif provider == "anthropic":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    "https://api.anthropic.com/v1/models",
                    headers={
                        "x-api-key": clean_key,
                        "anthropic-version": "2023-06-01",
                    }
                )
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mid = m.get("id", "")
                        name = m.get("display_name") or mid
                        desc = "Anthropic Claude frontier reasoning & agentic model."
                        ctx_str = "200k+ tokens"
                        models.append({
                            "id": mid,
                            "name": name,
                            "desc": desc,
                            "context": ctx_str,
                        })
                    if models:
                        models.sort(key=lambda x: (0 if "sonnet" in x["id"] else 1 if "opus" in x["id"] else 2, x["name"]))
                        return models

            elif provider == "openai":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    "https://api.openai.com/v1/models",
                    headers={"Authorization": f"Bearer {clean_key}"}
                )
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    excluded_keywords = ("whisper", "tts", "dall-e", "embedding", "babbage", "davinci", "curie", "ada", "realtime", "audio", "moderation")
                    for m in data:
                        mid = m.get("id", "")
                        mid_lower = mid.lower()
                        if any(kw in mid_lower for kw in excluded_keywords):
                            continue
                        if not (mid_lower.startswith("gpt-") or mid_lower.startswith("o1") or mid_lower.startswith("o3") or mid_lower.startswith("o4") or "chat" in mid_lower):
                            continue
                        models.append({
                            "id": mid,
                            "name": mid,
                            "desc": "OpenAI frontier reasoning & tool-calling model.",
                            "context": "128k-200k tokens",
                        })
                    if models:
                        models.sort(key=lambda x: (0 if x["id"].startswith("gpt-4o") or x["id"].startswith("o3") or x["id"].startswith("gpt-5") else 1, x["name"]))
                        return models

            elif provider == "xai":
                if not clean_key:
                    return fallback
                resp = await client.get(
                    "https://api.x.ai/v1/models",
                    headers={"Authorization": f"Bearer {clean_key}"}
                )
                if resp.status_code == 200:
                    data = resp.json().get("data", [])
                    models = []
                    for m in data:
                        mid = m.get("id", "")
                        if not mid.lower().startswith("grok"):
                            continue
                        name = mid.replace("-", " ").title()
                        desc = "xAI Grok advanced reasoning & real-time knowledge."
                        ctx_str = "131k-500k tokens"
                        models.append({
                            "id": mid,
                            "name": name,
                            "desc": desc,
                            "context": ctx_str,
                        })
                    if models:
                        models.sort(key=lambda x: (0 if "latest" in x["id"] else 1, x["name"]))
                        return models
    except Exception as exc:
        print(f"[byok_client] Error fetching remote models for {provider}: {exc}")

    return fallback


# ── Google Gemini streaming (native API, Tinker-style function calling) ────────
async def _stream_google(
    messages: list[dict],
    model: str,
    api_key: str,
    tools_schema: list[dict],
) -> AsyncIterator[dict]:
    """Stream from Google Generative Language API using native function calling."""
    base_url = "https://generativelanguage.googleapis.com/v1beta"

    # Convert OpenAI-style messages → Gemini contents format
    system_text = ""
    contents = []

    # Map tool_call_id -> fn_name across the conversation
    tool_id_to_name: dict[str, str] = {}
    for m in messages:
        if m.get("role") == "assistant" and m.get("tool_calls"):
            for tc in m["tool_calls"]:
                tid = tc.get("id")
                tfn = tc.get("function", {}).get("name")
                if tid and tfn:
                    tool_id_to_name[tid] = tfn

    for m in messages:
        role = m.get("role", "user")
        content = m.get("content") or ""
        if role == "system":
            system_text = content
            continue
        elif role == "user":
            g_role = "user"
        elif role == "assistant":
            g_role = "model"
        elif role == "tool":
            # Tool response — functionResponse must match function declaration name
            tool_call_id = m.get("tool_call_id", "")
            fn_name = m.get("name") or tool_id_to_name.get(tool_call_id, "")
            if not fn_name and tool_call_id.startswith("google_"):
                # Recover name from google_<name>_<idx>
                parts_id = tool_call_id.split("_")
                if len(parts_id) >= 3:
                    fn_name = "_".join(parts_id[1:-1])
            fn_name = fn_name or tool_call_id or "tool"

            # Parse response if JSON string so Gemini receives structured data
            resp_data = {"result": content}
            if isinstance(content, str):
                try:
                    parsed = json.loads(content)
                    if isinstance(parsed, dict):
                        resp_data = parsed
                except Exception:
                    pass

            part = {"functionResponse": {
                "name": fn_name,
                "response": resp_data,
            }}

            # Gemini requires strictly alternating roles: merge adjacent user turns
            if contents and contents[-1]["role"] == "user":
                contents[-1]["parts"].append(part)
            else:
                contents.append({
                    "role": "user",
                    "parts": [part],
                })
            continue
        else:
            continue

        # Handle assistant messages with tool_calls
        if role == "assistant" and m.get("tool_calls"):
            parts = []
            if content:
                parts.append({"text": content})
            for tc in m["tool_calls"]:
                fn = tc.get("function", {})
                args = fn.get("arguments", "{}")
                try:
                    args_dict = json.loads(args) if isinstance(args, str) else args
                except Exception:
                    args_dict = {}
                parts.append({"functionCall": {
                    "name": fn.get("name", ""),
                    "args": args_dict,
                }})
            if contents and contents[-1]["role"] == "model":
                contents[-1]["parts"].extend(parts)
            else:
                contents.append({"role": "model", "parts": parts})
            continue

        if content:
            part = {"text": content}
            if contents and contents[-1]["role"] == g_role:
                contents[-1]["parts"].append(part)
            else:
                contents.append({"role": g_role, "parts": [part]})

    # Build function declarations from tools schema (Tinker-style)
    function_declarations = []
    for tool in tools_schema:
        fn = tool.get("function", {})
        if fn.get("name"):
            decl = {
                "name": fn["name"],
                "description": fn.get("description", ""),
            }
            params = fn.get("parameters")
            if params:
                decl["parameters"] = params
            function_declarations.append(decl)

    # Gemini 3 models support up to 65K output tokens and benefit from
    # a thinking budget for complex agentic tasks (matches tinker-install.sh).
    is_gemini3 = model.startswith("gemini-3")
    max_tokens = 65536 if is_gemini3 else 8192

    payload: dict = {
        "contents": contents,
        "generationConfig": {
            "temperature": 0.2,
            "maxOutputTokens": max_tokens,
            **({"thinkingConfig": {"thinkingBudget": 8192}} if is_gemini3 else {}),
        },
    }

    if system_text:
        payload["systemInstruction"] = {"parts": [{"text": system_text}]}

    if function_declarations:
        payload["tools"] = [{"functionDeclarations": function_declarations}]
        payload["toolConfig"] = {
            "functionCallingConfig": {"mode": "AUTO"},
        }

    clean_model = model.removeprefix("models/")
    url = f"{base_url}/models/{clean_model}:streamGenerateContent?alt=sse&key={api_key}"

    tool_call_buffer: dict[str, dict] = {}

    try:
        async with httpx.AsyncClient(timeout=180.0) as client:
            async with client.stream("POST", url, json=payload,
                                     headers={"Content-Type": "application/json"}) as resp:
                if resp.status_code == 400:
                    body = await resp.aread()
                    yield {"type": "error", "message": f"Google API 400: {body[:300].decode()}"}
                    return
                if resp.status_code == 401 or resp.status_code == 403:
                    yield {"type": "error", "message": "Google API: Invalid or unauthorized API key. Check your Gemini key."}
                    return
                if resp.status_code == 429:
                    yield {"type": "error", "message": "Google API: Rate limit exceeded. Please wait and retry."}
                    return
                if not resp.is_success:
                    body = await resp.aread()
                    yield {"type": "error", "message": f"Google API {resp.status_code}: {body[:200].decode()}"}
                    return

                buffer = ""
                async for raw_chunk in resp.aiter_bytes(1024):
                    buffer += raw_chunk.decode(errors="replace")
                    while "\n" in buffer:
                        line, buffer = buffer.split("\n", 1)
                        line = line.strip()
                        if not line or not line.startswith("data:"):
                            continue
                        data = line[5:].strip()
                        if data == "[DONE]":
                            break
                        try:
                            chunk = json.loads(data)
                        except json.JSONDecodeError:
                            continue

                        for candidate in chunk.get("candidates", []):
                            content_block = candidate.get("content", {})
                            for part in content_block.get("parts", []):
                                if "text" in part:
                                    # Gemini flags reasoning parts with `thought: true`.
                                    if part.get("thought"):
                                        yield {"type": "reasoning", "content": part["text"]}
                                    else:
                                        yield {"type": "token", "content": part["text"]}
                                elif "functionCall" in part:
                                    fc = part["functionCall"]
                                    call_id = f"google_{fc.get('name', 'fn')}_{len(tool_call_buffer)}"
                                    tool_call_buffer[call_id] = {
                                        "id": call_id,
                                        "name": fc.get("name", ""),
                                        "arguments": json.dumps(fc.get("args", {})),
                                    }

    except httpx.ConnectError:
        yield {"type": "error", "message": "Cannot reach Google API. Check internet connection."}
        return
    except Exception as exc:
        yield {"type": "error", "message": f"Google stream error: {exc}"}
        return

    if tool_call_buffer:
        yield {"type": "tool_calls", "calls": list(tool_call_buffer.values())}

    yield {"type": "done"}


# ── OpenAI-compatible streaming (OpenAI, xAI, OpenRouter, Groq, Cerebras, AIMLAPI) ─
async def _stream_openai_compat(
    messages: list[dict],
    model: str,
    api_key: str,
    base_url: str,
    tools_schema: list[dict],
    extra_headers: dict | None = None,
    temperature: float = 0.2,
    max_tokens: int | None = 16384,
    reasoning_tokens: int | None = None,
    reasoning_effort: str = "high",
    top_p: float = 1.0,
    ollama_options: dict | None = None,
) -> AsyncIterator[dict]:
    """Stream from OpenAI-compatible API."""
    # Sanitize messages to strictly comply with the OpenAI Chat Completion schema.
    # Discards provider-specific internal tags (e.g. 'name' on tool messages)
    # that cause 400 errors on strict Pydantic parsers like Groq and Cerebras.
    clean_messages: list[dict] = []
    for m in messages:
        role = m.get("role", "user")
        if role == "tool":
            clean_messages.append({
                "role": "tool",
                "tool_call_id": m.get("tool_call_id", ""),
                "content": str(m.get("content") or ""),
            })
        elif role == "assistant":
            msg: dict[str, Any] = {"role": "assistant", "content": m.get("content")}
            if m.get("tool_calls"):
                msg["tool_calls"] = m["tool_calls"]
            clean_messages.append(msg)
        elif role == "system":
            clean_messages.append({"role": "system", "content": str(m.get("content") or "")})
        else:  # user
            clean_messages.append({"role": "user", "content": str(m.get("content") or "")})

    payload: dict[str, Any] = {
        "model": model,
        "messages": clean_messages,
        "stream": True,
        "temperature": temperature,
        "top_p": top_p,
    }
    if max_tokens is not None and max_tokens > 0:
        payload["max_tokens"] = max_tokens

    # OpenRouter native deep reasoning / extended thinking.
    # OpenRouter rejects requests that include both reasoning.effort and
    # reasoning.max_tokens (HTTP 400): send max_tokens when an explicit token
    # budget (> 0) is chosen, otherwise fall back to effort.
    if "openrouter" in base_url.lower():
        payload["include_reasoning"] = True
        reas_dict: dict[str, Any] = {"exclude": False}
        if reasoning_tokens is not None and reasoning_tokens > 0:
            reas_dict["max_tokens"] = reasoning_tokens
        else:
            reas_dict["effort"] = reasoning_effort or "high"
        payload["reasoning"] = reas_dict

    # Local Ollama runtime options
    if "11434" in base_url or "ollama" in base_url.lower():
        if ollama_options:
            payload["options"] = ollama_options

    if tools_schema:
        payload["tools"] = tools_schema
        payload["tool_choice"] = "auto"

    tool_call_buffer: dict[str, dict] = {}

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    if extra_headers:
        headers.update(extra_headers)

    try:
        async with httpx.AsyncClient(timeout=180.0) as client:
            async with client.stream(
                "POST",
                f"{base_url}/chat/completions",
                json=payload,
                headers=headers,
            ) as resp:
                if resp.status_code == 401:
                    yield {"type": "error", "message": "Invalid API key."}
                    return
                if resp.status_code == 429:
                    yield {"type": "error", "message": "Rate limit exceeded. Please wait and retry."}
                    return
                if not resp.is_success:
                    body = await resp.aread()
                    yield {"type": "error", "message": f"API error {resp.status_code}: {body[:200].decode()}"}
                    return

                buffer = ""
                async for raw_chunk in resp.aiter_bytes(1024):
                    buffer += raw_chunk.decode(errors="replace")
                    while "\n" in buffer:
                        line, buffer = buffer.split("\n", 1)
                        line = line.strip()
                        if not line or not line.startswith("data:"):
                            continue
                        data = line[5:].strip()
                        if data == "[DONE]":
                            break
                        try:
                            chunk = json.loads(data)
                        except json.JSONDecodeError:
                            continue

                        choice = (chunk.get("choices") or [{}])[0]
                        delta = choice.get("delta", {})
                        if delta.get("content"):
                            yield {"type": "token", "content": delta["content"]}
                        # Reasoning / chain-of-thought deltas. Provider key varies:
                        # OpenRouter uses `reasoning`, DeepSeek-R1 & Groq gpt-oss use
                        # `reasoning_content`, OpenAI o-series `reasoning_summary_text`.
                        reasoning = (delta.get("reasoning")
                                     or delta.get("reasoning_content")
                                     or delta.get("reasoning_summary_text")
                                     or delta.get("thought"))
                        if reasoning:
                            yield {"type": "reasoning", "content": reasoning}
                        for tc_delta in delta.get("tool_calls") or []:
                            idx = str(tc_delta.get("index", 0))
                            if idx not in tool_call_buffer:
                                tool_call_buffer[idx] = {"id": "", "name": "", "arguments": ""}
                            buf = tool_call_buffer[idx]
                            buf["id"] = buf["id"] or tc_delta.get("id", f"call_{idx}")
                            fn = tc_delta.get("function", {})
                            buf["name"] += fn.get("name", "")
                            buf["arguments"] += fn.get("arguments", "")
                        if choice.get("finish_reason"):
                            break

    except httpx.ConnectError:
        yield {"type": "error", "message": "Cannot reach API endpoint. Check internet."}
        return
    except Exception as exc:
        yield {"type": "error", "message": f"Stream error: {exc}"}
        return

    if tool_call_buffer:
        yield {"type": "tool_calls", "calls": list(tool_call_buffer.values())}
    yield {"type": "done"}


# ── Anthropic streaming ────────────────────────────────────────────────────────
async def _stream_anthropic(
    messages: list[dict],
    model: str,
    api_key: str,
    tools_schema: list[dict],
) -> AsyncIterator[dict]:
    """Stream from Anthropic Messages API."""
    # Extract system message and format messages for Anthropic Messages API
    system_text = ""
    filtered: list[dict] = []
    for m in messages:
        role = m.get("role", "user")
        content = m.get("content") or ""
        if role == "system":
            system_text = str(content)
            continue
        elif role == "tool":
            tid = m.get("tool_call_id") or ""
            part = {"type": "tool_result", "tool_use_id": tid, "content": str(content)}
            if filtered and filtered[-1]["role"] == "user" and isinstance(filtered[-1]["content"], list):
                filtered[-1]["content"].append(part)
            else:
                filtered.append({"role": "user", "content": [part]})
        elif role == "assistant" and m.get("tool_calls"):
            parts: list[dict] = []
            if content:
                parts.append({"type": "text", "text": str(content)})
            for tc in m["tool_calls"]:
                fn = tc.get("function", {})
                args = fn.get("arguments", "{}")
                try:
                    args_dict = json.loads(args) if isinstance(args, str) else args
                except Exception:
                    args_dict = {}
                parts.append({
                    "type": "tool_use",
                    "id": tc.get("id", f"call_{len(parts)}"),
                    "name": fn.get("name", ""),
                    "input": args_dict,
                })
            filtered.append({"role": "assistant", "content": parts})
        elif role == "assistant":
            filtered.append({"role": "assistant", "content": str(content)})
        else:  # user
            if filtered and filtered[-1]["role"] == "user" and isinstance(filtered[-1]["content"], list):
                filtered[-1]["content"].append({"type": "text", "text": str(content)})
            else:
                filtered.append({"role": "user", "content": str(content)})

    # Convert tool schemas to Anthropic format
    anthropic_tools = []
    for tool in tools_schema:
        fn = tool.get("function", {})
        if fn.get("name"):
            anthropic_tools.append({
                "name": fn["name"],
                "description": fn.get("description", ""),
                "input_schema": fn.get("parameters", {"type": "object", "properties": {}}),
            })

    payload: dict = {
        "model": model,
        "messages": filtered,
        "max_tokens": 8192,
        "stream": True,
        # Extended thinking → emits thinking_delta events we surface as real
        # reasoning. budget_tokens must be >=1024 and < max_tokens, and
        # temperature must stay at its default (1) when thinking is on.
        "thinking": {"type": "enabled", "budget_tokens": 2048},
    }
    if system_text:
        payload["system"] = system_text
    if anthropic_tools:
        payload["tools"] = anthropic_tools

    tool_call_buffer: dict[str, dict] = {}

    try:
        async with httpx.AsyncClient(timeout=180.0) as client:
            async with client.stream(
                "POST",
                "https://api.anthropic.com/v1/messages",
                json=payload,
                headers={
                    "x-api-key": api_key,
                    "anthropic-version": "2023-06-01",
                    "content-type": "application/json",
                },
            ) as resp:
                if resp.status_code == 401:
                    yield {"type": "error", "message": "Invalid Anthropic API key."}
                    return
                if resp.status_code == 429:
                    yield {"type": "error", "message": "Anthropic rate limit exceeded."}
                    return
                if not resp.is_success:
                    body = await resp.aread()
                    yield {"type": "error", "message": f"Anthropic API {resp.status_code}: {body[:200].decode()}"}
                    return

                buffer = ""
                current_tool_id = None
                async for raw_chunk in resp.aiter_bytes(1024):
                    buffer += raw_chunk.decode(errors="replace")
                    while "\n" in buffer:
                        line, buffer = buffer.split("\n", 1)
                        line = line.strip()
                        if not line or not line.startswith("data:"):
                            continue
                        data = line[5:].strip()
                        try:
                            event = json.loads(data)
                        except json.JSONDecodeError:
                            continue

                        etype = event.get("type", "")
                        if etype == "content_block_start":
                            block = event.get("content_block", {})
                            if block.get("type") == "tool_use":
                                current_tool_id = block.get("id", f"ant_{len(tool_call_buffer)}")
                                tool_call_buffer[current_tool_id] = {
                                    "id": current_tool_id,
                                    "name": block.get("name", ""),
                                    "arguments": "",
                                }
                        elif etype == "content_block_delta":
                            delta = event.get("delta", {})
                            if delta.get("type") == "text_delta":
                                yield {"type": "token", "content": delta.get("text", "")}
                            elif delta.get("type") == "thinking_delta":
                                yield {"type": "reasoning", "content": delta.get("thinking", "")}
                            elif delta.get("type") == "input_json_delta" and current_tool_id:
                                tool_call_buffer[current_tool_id]["arguments"] += delta.get("partial_json", "")
                        elif etype == "message_stop":
                            break

    except httpx.ConnectError:
        yield {"type": "error", "message": "Cannot reach Anthropic API. Check internet."}
        return
    except Exception as exc:
        yield {"type": "error", "message": f"Anthropic stream error: {exc}"}
        return

    if tool_call_buffer:
        yield {"type": "tool_calls", "calls": list(tool_call_buffer.values())}
    yield {"type": "done"}


# ── Public entry point ────────────────────────────────────────────────────────
async def stream_byok(
    messages: list[dict],
    provider: str,
    model: str,
    api_key: str,
    tools_schema: list[dict] | None = None,
    ai_settings: dict | None = None,
) -> AsyncIterator[dict]:
    """Route to the correct BYOK provider backend."""
    ts = tools_schema or []

    if provider == "aimlapi":
        target_model = model.strip() if model and model.strip() else "anthropic/claude-3-7-sonnet"
        async for event in _stream_openai_compat(
            messages, target_model, api_key, "https://api.aimlapi.com/v1", ts
        ):
            yield event

    elif provider == "openrouter":
        # Default to 'openrouter/free' if no specific model was selected
        target_model = model.strip() if model and model.strip() else "openrouter/free"
        extra = {
            "HTTP-Referer": "https://hyprcandy.app",
            "X-Title": "HyprCandy Workspace",
        }
        or_cfg = (ai_settings or {}).get("openrouter", {})
        temp = or_cfg.get("temperature", 0.2)
        max_tok = or_cfg.get("max_tokens", 16384)
        reas_tok = or_cfg.get("reasoning_tokens", None)
        effort = or_cfg.get("reasoning_effort", "high")
        top_p = or_cfg.get("top_p", 1.0)
        async for event in _stream_openai_compat(
            messages,
            target_model,
            api_key,
            "https://openrouter.ai/api/v1",
            ts,
            extra_headers=extra,
            temperature=temp,
            max_tokens=max_tok if max_tok and max_tok > 0 else None,
            reasoning_tokens=reas_tok if reas_tok and reas_tok > 0 else None,
            reasoning_effort=effort,
            top_p=top_p,
        ):
            yield event

    elif provider == "ollama":
        target_model = model.strip() if model and model.strip() else "qwen2.5-coder:7b"
        ol_cfg = (ai_settings or {}).get("ollama", {})
        host = ol_cfg.get("host", "http://localhost:11434")
        base_url = f"{host.rstrip('/')}/v1" if not host.endswith("/v1") else host
        ol_opts = {
            "num_ctx": ol_cfg.get("num_ctx", 32768),
            "temperature": ol_cfg.get("temperature", 0.2),
            "top_p": ol_cfg.get("top_p", 0.9),
        }
        max_tok = ol_cfg.get("max_tokens", 8192)
        async for event in _stream_openai_compat(
            messages,
            target_model,
            "ollama",
            base_url,
            ts,
            temperature=ol_cfg.get("temperature", 0.2),
            max_tokens=max_tok if max_tok and max_tok > 0 else None,
            top_p=ol_cfg.get("top_p", 0.9),
            ollama_options=ol_opts,
        ):
            yield event

    elif provider == "groq":
        target_model = model.strip() if model and model.strip() else "openai/gpt-oss-120b"
        async for event in _stream_openai_compat(
            messages, target_model, api_key, "https://api.groq.com/openai/v1", ts
        ):
            yield event

    elif provider == "cerebras":
        target_model = model.strip() if model and model.strip() else "qwen-2.5-coder-32b"
        async for event in _stream_openai_compat(
            messages, target_model, api_key, "https://api.cerebras.ai/v1", ts
        ):
            yield event

    elif provider == "google":
        async for event in _stream_google(messages, model, api_key, ts):
            yield event

    elif provider == "openai":
        async for event in _stream_openai_compat(
            messages, model, api_key, "https://api.openai.com/v1", ts
        ):
            yield event

    elif provider == "xai":
        async for event in _stream_openai_compat(
            messages, model, api_key, "https://api.x.ai/v1", ts
        ):
            yield event

    elif provider == "anthropic":
        async for event in _stream_anthropic(messages, model, api_key, ts):
            yield event

    else:
        yield {"type": "error", "message": f"Unknown BYOK provider: {provider}"}


# ── Inline completion (non-streaming, single ghost-text suggestion) ────────────
# OpenAI-compatible base URLs for the providers exposed in the Completions tab.
_COMPLETION_BASE_URLS = {
    "cerebras": "https://api.cerebras.ai/v1",
    "groq": "https://api.groq.com/openai/v1",
    "openrouter": "https://openrouter.ai/api/v1",
    "ollama": "http://localhost:11434/v1",
}

_COMPLETION_DEFAULT_MODELS = {
    "cerebras": "qwen-2.5-coder-32b",
    "groq": "llama-3.1-8b-instant",
    # openrouter/free is a random router that returns empty for FIM prompts; pin a
    # verified coder model so inline ghost text actually produces a continuation.
    "openrouter": "deepseek/deepseek-v3.2",
    "ollama": "qwen2.5-coder:7b",
}


async def complete_byok(
    provider: str,
    model: str,
    api_key: str,
    prompt: str,
    max_tokens: int = 64,
    stop: list[str] | None = None,
    system: str = "You are a code completion engine. Output ONLY the code that should be inserted at the cursor. No explanations, no markdown fences, no restating the surrounding code.",
) -> str:
    """Single non-streaming completion for Monaco ghost text.

    Sends the FIM prompt as a lone user turn to an OpenAI-compatible
    chat/completions endpoint and returns the raw inserted text (possibly '').
    Raises on transport/auth errors so the caller can swallow them silently.
    """
    base_url = _COMPLETION_BASE_URLS.get(provider)
    if not base_url:
        raise ValueError(f"Provider '{provider}' does not support inline completions")
    clean_key = (api_key or "").strip()
    if not clean_key and provider != "ollama":
        raise ValueError("Missing API key for inline completions")
    if provider == "ollama":
        clean_key = clean_key or "ollama"
        host = "http://localhost:11434"
        try:
            from runtime_server import _ai_settings
            host = _ai_settings.get("ollama", {}).get("host") or host
        except Exception:
            pass
        base_url = f"{host.rstrip('/')}/v1"

    target_model = (model or "").strip() or _COMPLETION_DEFAULT_MODELS.get(provider, "")

    payload: dict = {
        "model": target_model,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": prompt},
        ],
        "stream": False,
        "temperature": 0.0,
        "max_tokens": max(1, min(int(max_tokens or 64), 256)),
        "n": 1,
    }
    if stop:
        payload["stop"] = stop[:8]

    headers = {
        "Authorization": f"Bearer {clean_key}",
        "Content-Type": "application/json",
    }
    if provider == "openrouter":
        headers["HTTP-Referer"] = "https://hyprcandy.app"
        headers["X-Title"] = "HyprCandy Workspace"

    async with httpx.AsyncClient(timeout=12.0) as client:
        resp = await client.post(f"{base_url}/chat/completions", json=payload, headers=headers)
        if resp.status_code != 200 and provider == "ollama":
            # Fallback to Ollama native /api/generate endpoint
            try:
                native_url = base_url.replace("/v1", "/api/generate")
                native_resp = await client.post(native_url, json={
                    "model": target_model,
                    "prompt": prompt,
                    "stream": False,
                    "raw": True,
                    "options": {"num_predict": max_tokens, "temperature": 0.0}
                })
                if native_resp.status_code == 200:
                    text = native_resp.json().get("response", "")
                    return _clean_completion(text)
            except Exception:
                pass
        if resp.status_code != 200:
            body = resp.text[:200]
            raise RuntimeError(f"{provider} completion {resp.status_code}: {body}")
        data = resp.json()

    try:
        text = data["choices"][0]["message"]["content"] or ""
    except (KeyError, IndexError, TypeError):
        text = ""
    return _clean_completion(text)


def _clean_completion(text: str) -> str:
    """Normalise a raw completion into insertable ghost text.

    Chat/coder models often wrap the continuation in a markdown code fence
    (```lang ... ```) even when told not to; Monaco would render that fence as
    literal ghost text. Strip a leading fence line and a trailing fence line,
    then trim surrounding blank lines. Returns '' when nothing usable remains.
    """
    t = (text or "").strip("\n")
    if not t:
        return ""
    lines = t.splitlines()
    if lines and lines[0].lstrip().startswith("```"):
        lines = lines[1:]
    if lines and lines[-1].strip().startswith("```"):
        lines = lines[:-1]
    t = "\n".join(lines).strip("\n")
    if t.lstrip().startswith("```"):
        return ""
    return t
