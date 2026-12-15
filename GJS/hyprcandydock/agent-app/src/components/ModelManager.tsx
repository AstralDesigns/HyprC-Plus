import { useCallback, useEffect, useMemo, useRef, useState, type FC } from 'react';
import {
  AlertTriangle, Check, Cpu,
  Eye, EyeOff, ExternalLink, Key, Loader,
  RefreshCw, X, Search, Sliders, Settings,
} from 'lucide-react';
import { useStore, setStore, getTrialRemainingMs, hasAgentsAccess } from '../store';
import { bridge } from '../bridge';
import { AISettingsPanel } from './AISettingsPanel';
import { OllamaModelView } from './OllamaModelView';

// ── LICENSE GATE ──────────────────────────────────────────────────────────────
// The Agents tab's Cloud (OpenRouter) backend — and the agentic chat panel when
// it is pointed at a cloud provider — is gated behind a Gumroad "HyprCandy
// Workspace" membership license, verified live via the local Python runtime
// (/api/license/verify). Local Ollama agents run straight from the machine and
// are NOT gated, so neither is the gate applied to OllamaModelView. Inline code
// completions (Completions tab) are never gated.

// ── HIDE_PROVIDERS: Add provider IDs here to hide them from the UI ────────────
// e.g. ["openrouter", "groq"]
// §8.1 streamlining: the Agents tab shows only OpenRouter for now. Groq +
// Cerebras are hidden (NOT deleted) because OpenRouter is currently the only
// provider whose free-tier keys reliably serve requests; both stay fully wired
// in the backend (BYOK_PROVIDERS / byok_client) and re-appear by removing their
// id from this list. Their pills are filtered by getVisibleProviders().
export const HIDE_PROVIDERS: string[] = ['aimlapi', 'google', 'anthropic', 'openai', 'xai', 'groq', 'cerebras'];

// ── System Color Tokens (Matugen + Wallust) ───────────────────────────────────
// The user explicitly requested:
// - Buttons, active tabs, Candy Agent header icon: matugen primary bg + on-secondary fg
// - Active states, text, borders, provider indicators: matugen primary (no neon blue)
// - iOS toggle knob: wallust color5 when deactivated, matugen primary when activated
const PRIMARY = 'var(--matugen-primary, #a0c9dc)';
const ON_PRIMARY = 'var(--matugen-on-secondary, #1d343c)';
const INVERSE_PRI = 'var(--matugen-inverse-primary, #a0c9dc)';
const COLOR5_AMBER = 'var(--wallust-color5, #BA8C40)';
const ERROR_COLOR = 'var(--matugen-error, #ffb4ab)';

const GUMROAD_CHECKOUT_URL = 'https://mirukai.gumroad.com/l/HyprCandy-Workspace';

// Providers offered for inline completions (never gated). Only OpenRouter's
// free-tier models reliably return a completion — Cerebras and Groq free keys
// 404 on their coder models or return empty text — so both are Agents-only now.
const COMPLETIONS_PROVIDER_IDS = ['openrouter'];
const COMPLETIONS_RATES: Record<string, string> = {
  cerebras: 'Fastest free tier - ~1M tokens/day, generous RPM, no card required. Best default for live ghost text.',
  openrouter: 'Free router - 50 req/day on the free tier (1,000/day after a one-time $10 credit). Broad model choice.',
  groq: 'Free tier - ~30 RPM and ~1k-14k req/day by model, with a lower token/min cap. Very fast coder models.',
};

// OpenRouter exposes no "completion-capable" flag (verified: every model only
// lists supported_parameters, and empty-returning chat models advertise the
// same params as coder ones), so we can't hard-filter without hiding working
// models. Instead we rank the already-live auto-listed catalog: verified-good
// ids first, then any coder-named model, then everything else (still visible +
// searchable, so new coder models auto-promote).
const COMPLETION_VERIFIED = ['deepseek/deepseek-v3.2', 'qwen/qwen3-coder-next'];
const COMPLETION_CODEY = /(coder|code|starcoder|codellama|codestral|octocoder|wizardcoder|redmond|granite|devstral|deepseek|qwen|phi|gemma|llama|mistral)/i;

// ── Official Provider SVG Icons ───────────────────────────────────────────────
export const AIMLAPIIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={Math.round((size * 32) / 36)} viewBox="0 0 36 32" fill="none" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <linearGradient id="aimlapi-gradient" x1="0" y1="0" x2="36" y2="32" gradientUnits="userSpaceOnUse">
        <stop offset="0%" stopColor="#00AAF0" />
        <stop offset="50%" stopColor="#9B00E8" />
        <stop offset="100%" stopColor="#F900DA" />
      </linearGradient>
    </defs>
    <path
      d="M35.0532 14.3536C35.7205 15.5094 35.7205 16.9334 35.0532 18.0893L28.1327 30.0759C27.4654 31.2318 26.2321 31.9438 24.8975 31.9438L11.0565 31.9438C9.72183 31.9438 8.48856 31.2318 7.82124 30.0759L0.900737 18.0893C0.233413 16.9334 0.233417 15.5094 0.900741 14.3536L7.82124 2.36688C8.48856 1.21105 9.72183 0.499022 11.0565 0.499022L24.8975 0.499023C26.2321 0.499023 27.4654 1.21105 28.1327 2.36688L35.0532 14.3536Z"
      fill="url(#aimlapi-gradient)"
    />
    <path
      fillRule="evenodd"
      clipRule="evenodd"
      d="M10.3818 21.4998C10.1215 21.4998 9.85957 21.4168 9.63832 21.2476C9.10474 20.836 9.00388 20.0698 9.41546 19.5362L14.2844 13.2081C14.4829 12.9494 14.7773 12.7818 15.0994 12.7412C15.428 12.6989 15.7501 12.79 16.0055 12.9933L20.5931 16.5966L24.6063 11.4186C25.0195 10.8834 25.7841 10.7842 26.3177 11.2006C26.8513 11.6138 26.9489 12.38 26.5357 12.912L21.7692 19.0612C21.5707 19.3182 21.2779 19.4858 20.9558 19.5248C20.6305 19.5688 20.3084 19.4744 20.0513 19.2743L15.4671 15.6726L11.3497 21.0231C11.1089 21.3354 10.7478 21.4998 10.3818 21.4998Z"
      fill="white"
    />
  </svg>
);

export const OpenRouterIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="#6366F1" xmlns="http://www.w3.org/2000/svg">
    <path d="M16.778 1.844v1.919q-.569-.026-1.138-.032-.708-.008-1.415.037c-1.93.126-4.023.728-6.149 2.237-2.911 2.066-2.731 1.95-4.14 2.75-.396.223-1.342.574-2.185.798-.841.225-1.753.333-1.751.333v4.229s.768.108 1.61.333c.842.224 1.789.575 2.185.799 1.41.798 1.228.683 4.14 2.75 2.126 1.509 4.22 2.11 6.148 2.236.88.058 1.716.041 2.555.005v1.918l7.222-4.168-7.222-4.17v2.176c-.86.038-1.611.065-2.278.021-1.364-.09-2.417-.357-3.979-1.465-2.244-1.593-2.866-2.027-3.68-2.508.889-.518 1.449-.906 3.822-2.59 1.56-1.109 2.614-1.377 3.978-1.466.667-.044 1.418-.017 2.278.02v2.176L24 6.014Z" />
  </svg>
);

export const GroqIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 34 36 54" fill="#F55036" xmlns="http://www.w3.org/2000/svg">
    <path d="M17.77,34.048C7.971,34.048,0,42.019,0,51.817s7.971,17.77,17.77,17.77h5.844v-6.664H17.77 c-6.124,0-11.106-4.982-11.106-11.106s4.982-11.106,11.106-11.106s11.132,4.982,11.132,11.106l0,0v16.365l0,0 c0,6.084-4.954,11.039-11.023,11.103c-2.904-0.024-5.681-1.191-7.729-3.25l-4.712,4.712c3.266,3.283,7.691,5.151,12.321,5.201 v0.003c0.04,0,0.08,0,0.119,0h0.125v-0.003c9.659-0.131,17.48-8.005,17.525-17.686l0.006-16.881 C35.302,41.785,27.422,34.048,17.77,34.048z" />
  </svg>
);

// Cerebras wafer mark — a rounded-square die with a grid of cores.
export const CerebrasIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg">
    <rect x="2.5" y="2.5" width="19" height="19" rx="4.5" stroke="#2AA9E0" strokeWidth="1.6" />
    <g fill="#2AA9E0">
      <circle cx="8" cy="8" r="1.35" />
      <circle cx="12" cy="8" r="1.35" />
      <circle cx="16" cy="8" r="1.35" />
      <circle cx="8" cy="12" r="1.35" />
      <circle cx="12" cy="12" r="1.35" />
      <circle cx="16" cy="12" r="1.35" />
      <circle cx="8" cy="16" r="1.35" />
      <circle cx="12" cy="16" r="1.35" />
      <circle cx="16" cy="16" r="1.35" />
    </g>
  </svg>
);

export const GoogleGeminiIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg">
    <path
      d="M12 0C12 6.627 6.627 12 0 12C6.627 12 12 17.373 12 24C12 17.373 17.373 12 24 12C17.373 12 12 6.627 12 0Z"
      fill="url(#mm-gemini-gradient)"
    />
    <defs>
      <linearGradient id="mm-gemini-gradient" x1="0" y1="12" x2="24" y2="12" gradientUnits="userSpaceOnUse">
        <stop stopColor="#4285F4" />
        <stop offset="0.5" stopColor="#9B72CB" />
        <stop offset="1" stopColor="#D96570" />
      </linearGradient>
    </defs>
  </svg>
);

export const AnthropicIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="#D97757" xmlns="http://www.w3.org/2000/svg">
    <path d="M17.3041 3.541h-3.6718l6.696 16.918H24Zm-10.6082 0L0 20.459h3.7442l1.3693-3.5527h7.0052l1.3693 3.5528h3.7442L10.5363 3.5409Zm-.3712 10.2232 2.2914-5.9456 2.2914 5.9456Z" />
  </svg>
);

export const OpenAIIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="#10A37F" xmlns="http://www.w3.org/2000/svg">
    <path d="M22.282 9.821a5.985 5.985 0 0 0-.516-4.91 6.046 6.046 0 0 0-6.51-2.9A6.065 6.065 0 0 0 4.981 4.18a5.985 5.985 0 0 0-3.998 2.9 6.046 6.046 0 0 0 .743 7.097 5.98 5.98 0 0 0 .51 4.911 6.051 6.051 0 0 0 6.515 2.9A5.985 5.985 0 0 0 13.26 24a6.056 6.056 0 0 0 5.771-4.206 5.99 5.99 0 0 0 3.997-2.9 6.056 6.056 0 0 0-.746-7.073zM13.26 22.43a4.476 4.476 0 0 1-2.876-1.04l.141-.081 4.779-2.758a.795.795 0 0 0 .392-.681v-6.737l2.02 1.168a.071.071 0 0 1 .038.052v5.583a4.504 4.504 0 0 1-4.494 4.494zM3.6 18.304a4.47 4.47 0 0 1-.535-3.014l.142.085 4.783 2.759a.771.771 0 0 0 .78 0l5.843-3.369v2.332a.08.08 0 0 1-.033.062L9.74 19.95a4.5 4.5 0 0 1-6.14-1.646zM2.34 8.937a4.485 4.485 0 0 1 2.366-1.973V12.6a.766.766 0 0 0 .388.677l5.815 3.355-2.02 1.168a.076.076 0 0 1-.071 0l-4.83-2.786A4.504 4.504 0 0 1 2.34 8.937zm16.597 3.855l-5.833-3.387L15.119 8.24a.076.076 0 0 1 .071 0l4.83 2.791a4.494 4.494 0 0 1-.674 8.105v-5.659a.79.79 0 0 0-.409-.685zm2.013-3.023l-.14-.085-4.773-2.782a.776.776 0 0 0-.785 0L9.409 10.27V7.934a.08.08 0 0 1 .033-.061l4.833-2.79a4.5 4.5 0 0 1 6.68 4.677v.004zm-11.458-3.08a4.48 4.48 0 0 1 2.87-1.04 4.504 4.504 0 0 1 4.5 4.5v2.24l-2.02-1.168a.076.076 0 0 0-.071 0L6.05 9.77a4.47 4.47 0 0 1 1.433-3.091z" />
  </svg>
);

export const XAIIcon: FC<{ size?: number }> = ({ size = 16 }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="#1DA1F2" xmlns="http://www.w3.org/2000/svg">
    <path d="M6.469 8.776L16.512 23h-4.464L2.005 8.776H6.47zm-.004 7.9l2.233 3.164L6.467 23H2l4.465-6.324zM22 2.582V23h-3.659V7.764L22 2.582zM22 1l-9.952 14.095-2.233-3.163L17.533 1H22z" />
  </svg>
);

export interface ProviderModel {
  id: string;
  name: string;
  desc?: string;
  ctx?: string;
  context?: string;
  has_tools?: boolean;
  is_free?: boolean;
  price_tag?: string;
}

export interface BYOKProviderDef {
  id: string;
  name: string;
  IconComponent: FC<{ size?: number }>;
  keyHint: string;
  apiKeyUrl: string;
  keyLabel: string;
  hasSearch?: boolean;
  defaultModel: string;
  models: ProviderModel[];
}

// ── BYOK provider definitions ─────────────────────────────────────────────────
// Order: AI/ML API, OpenRouter, Groq, Google, Anthropic, OpenAI, Grok
export const BYOK_PROVIDERS: BYOKProviderDef[] = [
  {
    id: 'aimlapi',
    name: 'AI/ML API',
    IconComponent: AIMLAPIIcon,
    keyHint: 'aiml-...',
    apiKeyUrl: 'https://aimlapi.com/app/keys',
    keyLabel: 'AI/ML API key',
    hasSearch: true,
    defaultModel: 'anthropic/claude-3-7-sonnet',
    models: [
      { id: 'anthropic/claude-3-7-sonnet', name: 'Claude 3.7 Sonnet', ctx: '200k tokens', desc: 'Anthropic hybrid reasoning & frontier agentic coding model.' },
      { id: 'anthropic/claude-3-5-sonnet', name: 'Claude 3.5 Sonnet', ctx: '200k tokens', desc: 'Industry standard benchmark for agentic coding and complex tool use.' },
      { id: 'openai/gpt-4o', name: 'GPT-4o', ctx: '128k tokens', desc: 'OpenAI flagship omni-model. Versatile intelligence & multimodal.' },
      { id: 'openai/o3-mini', name: 'o3-mini', ctx: '200k tokens', desc: 'High-speed STEM, coding and math reasoning model from OpenAI.' },
      { id: 'deepseek/deepseek-r1', name: 'DeepSeek R1', ctx: '128k tokens', desc: 'Leading open reasoning model for code, architecture & mathematics.' },
      { id: 'meta-llama/llama-3.3-70b-instruct', name: 'Llama 3.3 70B', ctx: '128k tokens', desc: 'Meta open-weights flagship. High-speed versatile instructions.' },
      { id: 'google/gemini-3.8-flash', name: 'Gemini 3.8 Flash', ctx: '1M tokens', desc: 'Google best Flash model — long-horizon coding & agents, 65K output.' },
      { id: 'google/gemini-2.5-flash', name: 'Gemini 2.5 Flash', ctx: '1M tokens', desc: 'Google ultra-fast multimodal model with 1M token context.' },
      { id: 'qwen/qwen-2.5-coder-32b-instruct', name: 'Qwen 2.5 Coder 32B', ctx: '128k tokens', desc: 'Specialized open weights coding model from Alibaba Cloud.' },
      { id: 'mistralai/mistral-large-2407', name: 'Mistral Large 2', ctx: '128k tokens', desc: 'Mistral flagship model with deep multilingual & reasoning capabilities.' },
    ],
  },
  {
    id: 'openrouter',
    name: 'OpenRouter',
    IconComponent: OpenRouterIcon,
    keyHint: 'sk-or-v1-...',
    apiKeyUrl: 'https://openrouter.ai/keys',
    keyLabel: 'OpenRouter API key',
    hasSearch: true,
    defaultModel: 'openrouter/free',
    models: [
      { id: 'openrouter/free', name: 'OpenRouter Free (Auto)', ctx: '128k tokens', desc: 'Auto-cycles best available free models. NVIDIA Nemotron, Gemma 4, and other current free-tier models.', is_free: true, price_tag: 'Free' },
      { id: 'anthropic/claude-fable-5-1', name: 'Claude Fable 5.1', ctx: '1M tokens', desc: 'Anthropic flagship (Sep 2026). Best-in-class reasoning & long-horizon agentic work.' },
      { id: 'anthropic/claude-sonnet-5', name: 'Claude Sonnet 5', ctx: '1M tokens', desc: 'Best balance of speed & intelligence for production agentic coding.' },
      { id: 'openai/gpt-6-astra', name: 'GPT-6 Astra', ctx: '128k tokens', desc: 'OpenAI flagship (Sep 2026). Frontier reasoning, computer use & advanced agents.' },
      { id: 'openai/gpt-5.6-sol', name: 'GPT-5.6 Sol', ctx: '128k tokens', desc: 'High-capability flagship for complex professional work & reasoning.' },
      { id: 'google/gemini-3.8-flash', name: 'Gemini 3.8 Flash', ctx: '1M tokens', desc: 'Google best Flash model — long-horizon coding & agents, 65K output.' },
      { id: 'x-ai/grok-4.6', name: 'Grok 4.6', ctx: '500k tokens', desc: 'xAI flagship (Aug 2026). Real-time knowledge, 500K context, advanced reasoning.' },
      { id: 'deepseek/deepseek-r1', name: 'DeepSeek R1', ctx: '128k tokens', desc: 'Top open reasoning model for complex code & math.' },
      { id: 'meta-llama/llama-3.3-70b-instruct', name: 'Llama 3.3 70B', ctx: '128k tokens', desc: 'Meta open-weights flagship. High-speed versatile model.' },
    ],
  },
  {
    id: 'groq',
    name: 'Groq',
    IconComponent: GroqIcon,
    keyHint: 'gsk_...',
    apiKeyUrl: 'https://console.groq.com/keys',
    keyLabel: 'Groq Cloud API key',
    hasSearch: true,
    defaultModel: 'llama-3.3-70b-versatile',
    models: [
      { id: 'openai/gpt-oss-120b', name: 'GPT-OSS 120B', ctx: '128k tokens', desc: 'OpenAI open-weights flagship on Groq LPU. Complex reasoning & agentic tasks. Recommended.' },
      { id: 'openai/gpt-oss-20b', name: 'GPT-OSS 20B', ctx: '128k tokens', desc: 'Compact open-weights model. Fast inference, cost-efficient agentic workflows.' },
      { id: 'llama-3.3-70b-versatile', name: 'Llama 3.3 70B', ctx: '128k tokens', desc: 'Ultra-fast LPU inference (~300 t/s). Meta open-weights flagship.' },
      { id: 'llama-3.1-8b-instant', name: 'Llama 3.1 8B Instant', ctx: '128k tokens', desc: 'Blazing speed (~800 t/s). Best for low-latency quick answers.' },
      { id: 'qwen/qwen3-32b', name: 'Qwen3 32B', ctx: '128k tokens', desc: 'Alibaba open-weights high-speed coding & reasoning model on Groq.' },
      { id: 'groq/compound', name: 'Groq Compound', ctx: '128k tokens', desc: 'Groq compound model with integrated tool use & web search.' },
      { id: 'groq/compound-mini', name: 'Groq Compound Mini', ctx: '128k tokens', desc: 'Fast, cost-efficient Groq compound model for everyday tasks.' },
    ],
  },
  {
    id: 'cerebras',
    name: 'Cerebras',
    IconComponent: CerebrasIcon,
    keyHint: 'csk-...',
    apiKeyUrl: 'https://cloud.cerebras.ai',
    keyLabel: 'Cerebras API key',
    hasSearch: true,
    defaultModel: 'qwen-2.5-coder-32b',
    models: [
      { id: 'qwen-2.5-coder-32b', name: 'Qwen 2.5 Coder 32B', ctx: '128k tokens', desc: 'Cerebras fast-coder model tuned for inline code completion. Recommended.' },
      { id: 'llama3.1-8b-instant', name: 'Llama 3.1 8B Instant', ctx: '128k tokens', desc: 'Lowest-latency Cerebras model. Best for snappy ghost-text on a weak CPU.' },
      { id: 'llama-3.3-70b-versatile', name: 'Llama 3.3 70B', ctx: '128k tokens', desc: 'Higher-quality Cerebras completion model when you can spend a little more per call.' },
      { id: 'gpt-oss-20b', name: 'GPT-OSS 20B', ctx: '128k tokens', desc: 'OpenAI open-weights model served on Cerebras wafer-scale inference.' },
    ],
  },
  {
    id: 'google',
    name: 'Google Gemini',
    IconComponent: GoogleGeminiIcon,
    keyHint: 'AIzaSy...',
    apiKeyUrl: 'https://aistudio.google.com/apikey',
    keyLabel: 'Google AI Studio API key',
    defaultModel: 'gemini-3.8-flash',
    models: [
      { id: 'gemini-3.8-flash', name: 'Gemini 3.8 Flash', ctx: '1M tokens', desc: 'Best Flash — long-horizon coding & agents, 65K output. Recommended.' },
      { id: 'gemini-3.6-flash', name: 'Gemini 3.6 Flash', ctx: '1M tokens', desc: 'Previous Flash generation — fast & capable.' },
      { id: 'gemini-3.1-pro-preview', name: 'Gemini 3.1 Pro', ctx: '1M tokens', desc: 'Most intelligent Gemini model. Paid tier only.' },
      { id: 'gemini-3.1-flash-lite', name: 'Gemini 3.1 Flash-Lite', ctx: '1M tokens', desc: 'Ultra-fast lightweight model. Free tier friendly.' },
    ],
  },
  {
    id: 'anthropic',
    name: 'Anthropic',
    IconComponent: AnthropicIcon,
    keyHint: 'sk-ant-api03-...',
    apiKeyUrl: 'https://console.anthropic.com/settings/keys',
    keyLabel: 'Anthropic API key',
    defaultModel: 'claude-sonnet-5',
    models: [
      { id: 'claude-fable-5-1', name: 'Claude Fable 5.1', ctx: '1M tokens', desc: 'Anthropic flagship (Sep 2026). Best demanding reasoning & long-horizon agentic work.' },
      { id: 'claude-opus-5', name: 'Claude Opus 5', ctx: '1M tokens', desc: 'Frontier agentic coding & enterprise-grade complex reasoning.' },
      { id: 'claude-sonnet-5', name: 'Claude Sonnet 5', ctx: '1M tokens', desc: 'Recommended default. Best balance of speed & intelligence for production. Recommended.' },
      { id: 'claude-haiku-4-5-20251001', name: 'Claude Haiku 4.5', ctx: '200k tokens', desc: 'Ultra-fast & cost-effective. Best for high-volume latency-sensitive tasks.' },
    ],
  },
  {
    id: 'openai',
    name: 'OpenAI',
    IconComponent: OpenAIIcon,
    keyHint: 'sk-proj-...',
    apiKeyUrl: 'https://platform.openai.com/api-keys',
    keyLabel: 'OpenAI API key',
    defaultModel: 'gpt-5.6-sol',
    models: [
      { id: 'gpt-6-astra', name: 'GPT-6 Astra', ctx: '128k tokens', desc: 'OpenAI flagship (Sep 2026). Frontier reasoning, computer use & advanced agentic tasks.' },
      { id: 'gpt-5.6-sol', name: 'GPT-5.6 Sol', ctx: '128k tokens', desc: 'High-capability flagship for complex professional work. Also accessible as gpt-5.6.' },
      { id: 'gpt-5.6-terra', name: 'GPT-5.6 Terra', ctx: '128k tokens', desc: 'Balanced model for general production use. Performance vs. cost sweet spot.' },
      { id: 'gpt-5.6-luna', name: 'GPT-5.6 Luna', ctx: '128k tokens', desc: 'Cost-efficient model for high-volume workloads. Recommended for cost-sensitive tasks.' },
      { id: 'o4-mini', name: 'o4-mini', ctx: '200k tokens', desc: 'Optimized reasoning model for fast math, coding & STEM.' },
      { id: 'o3', name: 'o3', ctx: '200k tokens', desc: 'Advanced reasoning for complex analytical & scientific tasks.' },
    ],
  },
  {
    id: 'xai',
    name: 'xAI (Grok)',
    IconComponent: XAIIcon,
    keyHint: 'xai-...',
    apiKeyUrl: 'https://console.x.ai/',
    keyLabel: 'xAI API key',
    defaultModel: 'grok-4.6',
    models: [
      { id: 'grok-4.6', name: 'Grok 4.6', ctx: '500k tokens', desc: 'xAI flagship (Aug 2026). Real-time knowledge, 500K context, advanced reasoning & tool use.' },
      { id: 'grok-4.6-latest', name: 'Grok 4.6 Latest', ctx: '500k tokens', desc: 'Auto-updated alias to the very latest Grok 4.6 build. Best for cutting-edge tasks.' },
      { id: 'grok-3', name: 'Grok 3', ctx: '131k tokens', desc: 'Previous generation flagship. Stable, reliable general-purpose intelligence.' },
    ],
  },
];

export const VISIBLE_PROVIDERS = BYOK_PROVIDERS.filter(
  p => !HIDE_PROVIDERS.map(h => h.trim().toLowerCase()).includes(p.id.toLowerCase())
);

export const getVisibleProviders = () => VISIBLE_PROVIDERS;

// ═══════════════════════════════════════════════════════════════════════════════
// SHARED PRIMITIVES
// ═══════════════════════════════════════════════════════════════════════════════

/**
 * Material-You / System-token styled iOS pill toggle switch.
 * Track: matugen inverse-primary background
 * Knob circle: wallust color5 when deactivated, matugen primary when activated
 */
export const IosToggle: FC<{
  checked: boolean;
  onChange: (checked: boolean) => void;
  disabled?: boolean;
  label?: string;
  size?: 'sm' | 'md';
}> = ({
  checked,
  onChange,
  disabled = false,
  label,
  size = 'md',
}) => {
    const isSm = size === 'sm';
    const width = isSm ? 32 : 38;
    const height = isSm ? 18 : 22;
    const knobSize = isSm ? 14 : 18;
    const knobTravel = isSm ? 14 : 16;

    // Exact user requirements:
    // - Background: matugen inverse-primary
    // - Knob circle: wallust color5 when deactivated, matugen primary when activated
    const knobColor = checked ? PRIMARY : COLOR5_AMBER;
    const trackBg = checked
      ? INVERSE_PRI
      : `color-mix(in srgb, ${INVERSE_PRI} 32%, transparent)`;

    return (
      <div
        onClick={e => {
          e.stopPropagation();
          if (!disabled) onChange(!checked);
        }}
        role="switch"
        aria-checked={checked}
        style={{
          display: 'inline-flex',
          alignItems: 'center',
          gap: '8px',
          cursor: disabled ? 'not-allowed' : 'pointer',
          opacity: disabled ? 0.55 : 1,
          userSelect: 'none',
        }}
      >
        <div
          style={{
            width: `${width}px`,
            height: `${height}px`,
            borderRadius: `${height / 2}px`,
            background: trackBg,
            border: `1px solid ${checked ? PRIMARY : `color-mix(in srgb, ${INVERSE_PRI} 45%, transparent)`}`,
            position: 'relative',
            transition: 'all 0.22s cubic-bezier(0.4, 0, 0.2, 1)',
            flexShrink: 0,
          }}
        >
          <div
            style={{
              position: 'absolute',
              top: '1px',
              left: checked ? `${knobTravel + 1}px` : '1px',
              width: `${knobSize}px`,
              height: `${knobSize}px`,
              borderRadius: '50%',
              background: knobColor,
              boxShadow: '0 1px 4px rgba(0,0,0,0.4)',
              transition: 'left 0.22s cubic-bezier(0.4, 0, 0.2, 1), background 0.2s ease',
            }}
          />
        </div>
        {label && (
          <span
            style={{
              fontSize: isSm ? '11px' : '11.5px',
              fontWeight: 700,
              color: checked ? PRIMARY : COLOR5_AMBER,
              letterSpacing: '0.02em',
            }}
          >
            {label}
          </span>
        )}
      </div>
    );
  };



// ═══════════════════════════════════════════════════════════════════════════════
// CLOUD TAB — Pure BYOK with Material-You Rounded Pills & Robust Show/Hide
// ═══════════════════════════════════════════════════════════════════════════════
const CloudTab: FC = () => {
  const [store] = useStore();

  // License gate state
  const [licenseInput, setLicenseInput] = useState('');
  const [validatingLicense, setValidating] = useState(false);
  const [licenseError, setLicenseError] = useState('');
  const [showLicense, setShowLicense] = useState(false);

  const visibleProviders = VISIBLE_PROVIDERS;

  // Selected provider in the scrollable tab bar — resumes whichever provider
  // was actually last active (if keys are stored); otherwise defaults to
  // OpenRouter ('openrouter') when no provider's keys are stored yet, without
  // activating any provider or model. (§8.1: OpenRouter is the new no-key default.)
  const [selectedProviderId, setSelectedProviderId] = useState<string>(() => {
    const hasAnyStoredKey = Object.values(store.byokKeys || {}).some(
      k => !!k && typeof k === 'string' && k.trim().length > 0
    );
    if (hasAnyStoredKey && store.byokProvider && visibleProviders.some(p => p.id === store.byokProvider)) {
      return store.byokProvider;
    }
    const openrouter = visibleProviders.find(p => p.id === 'openrouter');
    return openrouter?.id || visibleProviders[0]?.id || 'openrouter';
  });

  // Per-provider key input and control state
  const [keyInputs, setKeyInputs] = useState<Record<string, string>>({});
  const [showKey, setShowKey] = useState<Record<string, boolean>>({});
  const [saving, setSaving] = useState<Record<string, boolean>>({});
  const [providerErrors, setProvErrors] = useState<Record<string, string>>({});

  // ── Dynamic models per provider ─────────────────────────────────────────────
  const [fetchedModels, setFetchedModels] = useState<Record<string, Array<{ id: string; name: string; desc: string; context?: string; ctx?: string; has_tools?: boolean; is_free?: boolean; price_tag?: string }>>>({});
  const [loadingModels, setLoadingModels] = useState<Record<string, boolean>>({});
  const [searchQuery, setSearchQuery] = useState<Record<string, string>>({});
  const [modelsLive, setModelsLive] = useState<Record<string, boolean>>({});
  const cardRefs = useRef<Record<string, HTMLButtonElement | null>>({});
  const providerTabsRef = useRef<HTMLDivElement>(null);

  // React's onWheel listener is passive by default, so preventDefault() in a
  // normal JSX onWheel handler is silently ignored and the page still
  // scrolls vertically underneath. A real fix needs a native, explicitly
  // non-passive listener attached directly to the element.
  useEffect(() => {
    const el = providerTabsRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      e.stopPropagation();
      el.scrollLeft += e.deltaX !== 0 ? e.deltaX : e.deltaY;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, []);

  const fetchModelsForProvider = useCallback(async (providerId: string, force = false) => {
    if (!force && fetchedModels[providerId] && fetchedModels[providerId].length > 0) return;
    setLoadingModels(p => ({ ...p, [providerId]: true }));
    try {
      const res = await bridge.runtimeRequest(`/api/byok/models/${providerId}`, {}, 'GET');
      if (res?.models && Array.isArray(res.models) && res.models.length > 0) {
        setFetchedModels(p => ({ ...p, [providerId]: res.models }));
        setModelsLive(p => ({ ...p, [providerId]: !!res.live }));
      }
    } catch (e) {
      console.warn('[ModelManager] Failed to fetch dynamic models for', providerId, e);
    } finally {
      setLoadingModels(p => ({ ...p, [providerId]: false }));
    }
  }, [fetchedModels]);

  // Fetch models whenever selectedProviderId changes
  useEffect(() => {
    fetchModelsForProvider(selectedProviderId);
  }, [selectedProviderId, fetchModelsForProvider]);

  // ── Restore saved keys from GNOME Secrets & local runtime on mount ──────────
  useEffect(() => {
    let isMounted = true;
    (async () => {
      const foundKeys: Record<string, string> = {};
      for (const provider of BYOK_PROVIDERS) {
        let secret: string | null = store.byokKeys[provider.id] || null;
        if (!secret) {
          secret = await bridge.lookupSecret(provider.id);
        }
        if (!secret) {
          try {
            const res = await bridge.runtimeRequest(`/api/byok/key/${provider.id}`, {}, 'GET');
            if (res?.key) secret = res.key;
          } catch { /* best effort */ }
        }
        if (secret) {
          foundKeys[provider.id] = secret;
          try {
            await bridge.runtimeRequest('/api/byok/set', {
              provider: provider.id,
              api_key: secret,
              set_active: store.byokProvider === provider.id,
            });
          } catch { /* best effort */ }
        }
      }
      if (isMounted && Object.keys(foundKeys).length > 0) {
        setStore(prev => ({
          byokKeys: { ...prev.byokKeys, ...foundKeys }
        }));
        if (store.byokProvider && foundKeys[store.byokProvider]) {
          setSelectedProviderId(store.byokProvider);
        }
      }
    })();
    return () => { isMounted = false; };
  }, []);

  // ── When selecting a provider, ensure its key is loaded ─────────────────────
  useEffect(() => {
    if (!store.byokKeys[selectedProviderId]) {
      (async () => {
        let key = await bridge.lookupSecret(selectedProviderId);
        if (!key) {
          try {
            const res = await bridge.runtimeRequest(`/api/byok/key/${selectedProviderId}`, {}, 'GET');
            if (res?.key) key = res.key;
          } catch { }
        }
        if (key) {
          setStore(prev => ({
            byokKeys: { ...prev.byokKeys, [selectedProviderId]: key }
          }));
        }
      })();
    }
  }, [selectedProviderId]);

  // ── Gumroad Agents license validation (verified by the local runtime) ───────
  const handleValidateLicense = async () => {
    const key = licenseInput.trim();
    if (!key) return;
    setValidating(true); setLicenseError('');
    try {
      const res = await bridge.runtimeRequest('/api/license/verify', { license_key: key });
      if (!res?.ok) {
        setLicenseError(res?.reason || 'License key invalid or expired');
        return;
      }
      // Recurring subscription: a key can validate (success) while the plan is
      // cancelled (active:false). Refuse to unlock on a confirmed-inactive key.
      if (res.active === false) {
        setLicenseError('Subscription is inactive — renew on Gumroad to regain access.');
        return;
      }
      setStore({ byokLicenseKey: key, licenseLastActiveAt: Date.now() });
      setLicenseInput('');
    } catch (e: any) {
      setLicenseError(e?.message || 'Validation failed — check internet connection');
    } finally {
      setValidating(false);
    }
  };

  // ── Provider key saving (synced to GNOME Secrets + Python runtime) ───────────
  const handleSetProviderKey = async (providerId: string, autoActivate = true) => {
    const inputVal = keyInputs[providerId];
    const key = (inputVal !== undefined ? inputVal : store.byokKeys[providerId])?.trim();
    if (!key) return;
    setSaving(p => ({ ...p, [providerId]: true }));
    setProvErrors(p => ({ ...p, [providerId]: '' }));
    try {
      // 1. Store securely in GNOME Secrets via GJS libsecret
      await bridge.storeSecret(providerId, key);

      // 2. Sync to Python runtime server
      await bridge.runtimeRequest('/api/byok/set', {
        provider: providerId,
        api_key: key,
        set_active: autoActivate,
      });

      const providerDef = BYOK_PROVIDERS.find(p => p.id === providerId);
      const providerModels = fetchedModels[providerId] || providerDef?.models || [];
      const currentModelMatches = providerModels.some(m => m.id === store.byokModel);
      const chosenModel = (store.byokProvider === providerId && store.byokModel)
        || (currentModelMatches ? store.byokModel : null)
        || (providerDef as any)?.defaultModel
        || providerModels[0]?.id
        || '';

      // If auto-activating, clear any model-ready status marker first
      if (autoActivate) {
        bridge.notifyModelStatus(false);
      }

      setStore({
        byokProvider: autoActivate ? providerId : store.byokProvider,
        byokKeys: { ...store.byokKeys, [providerId]: key },
        byokModel: chosenModel,
        inferenceMode: autoActivate ? 'byok' : store.inferenceMode,
        modelStatus: autoActivate ? 'ready' : store.modelStatus,
        activeModel: chosenModel,
      });
      // Clear manual edit state so the input cleanly reflects saved key
      setKeyInputs(p => {
        const next = { ...p };
        delete next[providerId];
        return next;
      });
      // Re-fetch dynamic models with new key
      fetchModelsForProvider(providerId, true);
    } catch (e: any) {
      setProvErrors(p => ({ ...p, [providerId]: e?.message || 'Failed to save key' }));
    } finally {
      setSaving(p => ({ ...p, [providerId]: false }));
    }
  };

  // ── Revoke provider key (clears GNOME Secrets + Python runtime) ──────────────
  const handleRevokeProvider = async (providerId: string) => {
    try {
      await bridge.clearSecret(providerId);
      await bridge.runtimeRequest(`/api/byok/revoke/${providerId}`, {}, 'DELETE');
      const newKeys = { ...store.byokKeys };
      delete newKeys[providerId];
      const isCurrentActive = store.byokProvider === providerId;
      setStore({
        byokProvider: isCurrentActive ? null : store.byokProvider,
        byokKeys: newKeys,
        byokModel: isCurrentActive ? '' : store.byokModel,
        inferenceMode: isCurrentActive ? 'byok' : store.inferenceMode,
        modelStatus: isCurrentActive ? 'idle' : store.modelStatus,
      });
      setKeyInputs(p => {
        const next = { ...p };
        delete next[providerId];
        return next;
      });
    } catch (e: any) {
      setProvErrors(p => ({ ...p, [providerId]: e?.message || 'Revoke failed' }));
    }
  };

  // ── Toggle show/hide API key with active fetch fallback ─────────────────────
  const handleToggleShowKey = async (providerId: string) => {
    const nextState = !showKey[providerId];
    if (nextState && !store.byokKeys[providerId]) {
      let secret = await bridge.lookupSecret(providerId);
      if (!secret) {
        try {
          const res = await bridge.runtimeRequest(`/api/byok/key/${providerId}`, {}, 'GET');
          if (res?.key) secret = res.key;
        } catch { }
      }
      if (secret) {
        setStore(prev => ({
          byokKeys: { ...prev.byokKeys, [providerId]: secret }
        }));
      }
    }
    setShowKey(p => ({ ...p, [providerId]: nextState }));
  };

  // ── iOS pill toggle handler for activating/deactivating a provider ──────────
  const handleToggleProvider = async (providerId: string, shouldActivate: boolean, overrideModel?: string) => {
    setProvErrors(p => ({ ...p, [providerId]: '' }));
    if (shouldActivate) {
      const key = (keyInputs[providerId] !== undefined ? keyInputs[providerId] : store.byokKeys[providerId])?.trim();
      if (!key) {
        setProvErrors(p => ({ ...p, [providerId]: 'Please save an API key for this provider before activating.' }));
        return;
      }
      try {
        // Clear any model-ready status marker before switching to this provider
        bridge.notifyModelStatus(false);

        // Activate provider in backend
        await bridge.runtimeRequest(`/api/byok/activate/${providerId}`);

        const providerDef = BYOK_PROVIDERS.find(p => p.id === providerId);
        const providerModelsList = fetchedModels[providerId] || [...(providerDef?.models || [])] || [];
        const currentModelMatches = providerModelsList.some(m => m.id === store.byokModel);
        const selectedModel = overrideModel
          || (store.byokProvider === providerId && store.byokModel)
          || (currentModelMatches ? store.byokModel : null)
          || (providerDef as any)?.defaultModel
          || providerModelsList[0]?.id
          || '';

        setStore({
          inferenceMode: 'byok',
          byokProvider: providerId,
          byokModel: selectedModel,
          activeModel: selectedModel,
          modelStatus: 'ready',
        });
      } catch (e: any) {
        setProvErrors(p => ({ ...p, [providerId]: e?.message || 'Activation failed' }));
      }
    } else {
      // Deactivate this provider, keep keys in GNOME Secrets
      try {
        await bridge.runtimeRequest('/api/byok/deactivate');
      } catch { }
      setStore({
        byokProvider: null,
        modelStatus: 'idle',
      });
    }
  };

  // ── Select and activate model from provider list ────────────────────────────
  const handleSelectModel = async (modelId: string) => {
    const isCurrentActive = store.inferenceMode === 'byok' && store.byokProvider === currentProvider.id;
    const isCurrentConfigured = !!store.byokKeys[currentProvider.id];
    const hasTypedKey = !!keyInputs[currentProvider.id]?.trim();

    if (!isCurrentActive) {
      if (isCurrentConfigured || hasTypedKey || currentProvider.id === 'openrouter') {
        await handleToggleProvider(currentProvider.id, true, modelId);
      } else {
        setStore({
          inferenceMode: 'byok',
          byokProvider: currentProvider.id,
          byokModel: modelId,
          activeModel: modelId,
          modelStatus: 'ready',
        });
      }
    } else {
      setStore({ byokModel: modelId, activeModel: modelId });
      try {
        await bridge.runtimeRequest(`/api/byok/activate/${currentProvider.id}`);
      } catch { /* noop */ }
    }
  };

  // Auto-scroll to the first matching model card while searching. Declared
  // BEFORE the license gate's early return so the hook count is identical in
  // the locked and unlocked renders — a conditional hook below caused React
  // #310 ("rendered more hooks than during the previous render") whenever the
  // Gumroad license was activated or revoked.
  const lastScrolledQueryRef = useRef<Record<string, string>>({});
  useEffect(() => {
    if (!hasAgentsAccess(store)) return;
    const q = (searchQuery[selectedProviderId] || '').trim().toLowerCase();
    if (!q || q === (lastScrolledQueryRef.current[selectedProviderId] || '')) return;
    lastScrolledQueryRef.current[selectedProviderId] = q;
    const provider = visibleProviders.find(p => p.id === selectedProviderId) || visibleProviders[0] || BYOK_PROVIDERS[0];
    const raw = fetchedModels[provider.id] || (provider.models as any) || [];
    const first = (raw as Array<{ id: string; name: string; desc?: string }>).find(m =>
      m.id.toLowerCase().includes(q) || m.name.toLowerCase().includes(q) || (m.desc && m.desc.toLowerCase().includes(q)));
    const el = first ? cardRefs.current[first.id] : null;
    if (el) el.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  }, [store.byokLicenseKey, store.trialStartedAt, selectedProviderId, searchQuery[selectedProviderId]]);

  const trialRemainingMs = getTrialRemainingMs(store);
  const trialDays = Math.floor(trialRemainingMs / (24 * 60 * 60 * 1000));
  const trialHours = Math.floor((trialRemainingMs % (24 * 60 * 60 * 1000)) / (60 * 60 * 1000));
  const unlocked = hasAgentsAccess(store);

  // ── Agents gate — trial expired & no Gumroad license ──────────────────────
  if (!unlocked) {
    return (
      <div style={{ display: 'flex', flexDirection: 'column', gap: '16px' }}>
        <div style={{
          padding: '16px',
          background: `color-mix(in srgb, ${PRIMARY} 8%, transparent)`,
          border: '1px solid var(--border-glass)',
          borderRadius: 'var(--radius-md)',
          backdropFilter: 'blur(8px)',
        }}>
          <div style={{ fontWeight: 700, fontSize: '13px', color: 'var(--text-primary)', marginBottom: '6px' }}>
            Agents membership
          </div>
          <div style={{ fontSize: '11.5px', color: 'var(--text-secondary)', lineHeight: 1.6 }}>
            Your 2-week free trial has ended. The agentic chat panel (local <strong>Ollama</strong> and <strong>OpenRouter</strong> BYOK) needs the HyprCandy Workspace membership. Model calls go <strong>straight from your machine</strong> — we never host or mark up your tokens.
          </div>
          <div style={{ marginTop: '10px', fontSize: '11px', color: 'var(--text-muted)', lineHeight: 1.6 }}>
            Inline code completions remain free on the <strong>Completions</strong> tab — no license required.
          </div>
          <div style={{ marginTop: '12px', display: 'flex', gap: '8px', alignItems: 'center' }}>
            <span style={{ fontSize: '20px', fontWeight: 800, color: 'var(--text-primary)' }}>$2</span>
            <span style={{ fontSize: '11px', color: 'var(--text-muted)' }}>/month · UI-only · cancel anytime</span>
          </div>
        </div>

        {/* License key input */}
        <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '8px' }}>
            <label style={{ fontSize: '11.5px', fontWeight: 600, color: 'var(--text-secondary)', display: 'flex', alignItems: 'center', gap: '5px' }}>
              <Key size={12} /> Gumroad license key
            </label>
            <button onClick={() => bridge.openExternalUrl(GUMROAD_CHECKOUT_URL)}
              style={{ display: 'inline-flex', alignItems: 'center', gap: '4px', padding: 0, background: 'none', border: 'none', color: PRIMARY, fontSize: '11px', fontWeight: 700, cursor: 'pointer', whiteSpace: 'nowrap' }}>
              Get trial key <ExternalLink size={11} color={PRIMARY} />
            </button>
          </div>
          <div style={{ display: 'flex', gap: '8px' }}>
            <div style={{ position: 'relative', flex: 1, minWidth: 0 }}>
              <input type={showLicense ? 'text' : 'password'} value={licenseInput} onChange={e => setLicenseInput(e.target.value)}
                placeholder="Paste key from your Gumroad confirmation email…"
                onKeyDown={e => e.key === 'Enter' && handleValidateLicense()}
                style={{ width: '100%', boxSizing: 'border-box', padding: '8px 32px 8px 12px', background: 'var(--bg-input)', border: '1px solid var(--border-subtle)', borderRadius: 'var(--radius-sm)', color: 'var(--text-primary)', fontSize: '12px', fontFamily: 'var(--font-mono)', outline: 'none' }} />
              {licenseInput && (
                <button type="button" onClick={() => setShowLicense(v => !v)} data-tip={showLicense ? 'Hide key' : 'Show key'} aria-label="Toggle key visibility"
                  style={{ position: 'absolute', right: '8px', top: '50%', transform: 'translateY(-50%)', display: 'inline-flex', alignItems: 'center', padding: 0, background: 'none', border: 'none', color: 'var(--text-muted)', cursor: 'pointer' }}>
                  {showLicense ? <EyeOff size={13} /> : <Eye size={13} />}
                </button>
              )}
            </div>
            <button onClick={handleValidateLicense} disabled={!licenseInput.trim() || validatingLicense}
              style={{ padding: '8px 14px', background: PRIMARY, border: 'none', borderRadius: 'var(--radius-sm)', color: ON_PRIMARY, fontSize: '12px', fontWeight: 700, cursor: 'pointer', opacity: (!licenseInput.trim() || validatingLicense) ? 0.5 : 1, whiteSpace: 'nowrap' }}>
              {validatingLicense ? 'Checking…' : 'Activate'}
            </button>
          </div>
          {licenseError && (
            <div style={{ fontSize: '11px', color: ERROR_COLOR, display: 'flex', alignItems: 'center', gap: '5px' }}>
              <AlertTriangle size={11} /> {licenseError}
            </div>
          )}
        </div>
      </div>
    );
  }

  // ── Unlocked Agents view — Rounded Pill Provider Tab-Bar + Selected Provider Pane ──
  const currentProvider = visibleProviders.find(p => p.id === selectedProviderId) || visibleProviders[0] || BYOK_PROVIDERS[0];
  const isCurrentActive = store.inferenceMode === 'byok' && store.byokProvider === currentProvider.id;
  const isCurrentConfigured = !!store.byokKeys[currentProvider.id];

  const availableModels = (() => {
    const raw = fetchedModels[currentProvider.id] || currentProvider.models || [];
    const base = [...raw];
    // Pin the currently active model to the top of the list
    const activeModelId = isCurrentActive ? store.byokModel : (store.byokProvider === currentProvider.id ? store.byokModel : null);
    if (activeModelId) {
      let activeIdx = base.findIndex(m => m.id === activeModelId);
      if (activeIdx === -1) {
        activeIdx = base.findIndex(m => m.id.endsWith('/' + activeModelId) || activeModelId.endsWith('/' + m.id));
      }
      if (activeIdx > 0) {
        const [pinned] = base.splice(activeIdx, 1);
        base.unshift(pinned);
      } else if (activeIdx === -1) {
        // Model from live fetch not in base list — synthesize a minimal card
        base.unshift({ id: activeModelId, name: activeModelId.split('/').pop() || activeModelId, desc: 'Currently active model', context: '' });
      }
    }
    return base;
  })();
  const isModelsLive = !!modelsLive[currentProvider.id];
  const currentQuery = (searchQuery[currentProvider.id] || '').trim().toLowerCase();

  const filteredModels = currentQuery
    ? availableModels.filter(m =>
      m.id.toLowerCase().includes(currentQuery) ||
      m.name.toLowerCase().includes(currentQuery) ||
      (m.desc && m.desc.toLowerCase().includes(currentQuery)) ||
      (currentQuery === 'free' && ((m as any).is_free || (m as any).price_tag === 'Free' || m.id.endsWith(':free') || m.id === 'openrouter/free'))
    )
    : availableModels;

  // Robust show/hide logic: reflects saved key or typed key
  const savedKey = store.byokKeys[currentProvider.id] || '';
  const hasTyped = keyInputs[currentProvider.id] !== undefined;
  const rawKeyValue = hasTyped ? keyInputs[currentProvider.id] : savedKey;
  const isKeyRevealed = !!showKey[currentProvider.id];

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: '14px' }}>
      {/* Licensed or 2-week trial strip */}
      <div style={{
        display: 'flex', alignItems: 'center', justifyContent: 'space-between', padding: '8px 12px',
        background: `color-mix(in srgb, ${PRIMARY} 12%, transparent)`,
        border: `1px solid color-mix(in srgb, ${PRIMARY} 35%, transparent)`,
        borderRadius: 'var(--radius-sm)',
      }}>
        {store.byokLicenseKey ? (
          <>
            <div style={{ display: 'flex', alignItems: 'center', gap: '7px' }}>
              <Check size={13} color={PRIMARY} />
              <span style={{ fontSize: '11.5px', fontWeight: 600, color: PRIMARY }}>Agents unlocked</span>
              <span style={{ fontSize: '10px', color: 'var(--text-muted)', fontFamily: 'var(--font-mono)' }}>{store.byokLicenseKey?.slice(0, 8)}…</span>
            </div>
            <button
              onClick={() => setStore({ byokLicenseKey: '', byokLicenseInstanceId: '', byokProvider: null, byokKeys: {}, byokModel: '', inferenceMode: 'byok' })}
              style={{ background: 'transparent', border: 'none', color: 'var(--text-muted)', cursor: 'pointer', fontSize: '10px', display: 'flex', alignItems: 'center', gap: '3px' }}
            >
              <X size={11} /> Revoke license
            </button>
          </>
        ) : (
          <>
            <div style={{ display: 'flex', alignItems: 'center', gap: '7px' }}>
              <Check size={13} color={PRIMARY} />
              <span style={{ fontSize: '11.5px', fontWeight: 600, color: PRIMARY }}>
                2-week trial: {trialDays}d {trialHours}h left
              </span>
              <span style={{ fontSize: '10px', color: 'var(--text-muted)' }}>· $2/mo after</span>
            </div>
            <button
              onClick={() => bridge.openExternalUrl(GUMROAD_CHECKOUT_URL)}
              style={{ background: 'transparent', border: 'none', color: PRIMARY, cursor: 'pointer', fontSize: '10.5px', fontWeight: 600, display: 'flex', alignItems: 'center', gap: '4px' }}
            >
              Subscribe <ExternalLink size={10} />
            </button>
          </>
        )}
      </div>

      {/* ── Scrollable Material-You Rounded Pill Tab-Bar ───────────────────── */}
      {/* Hidden when only one provider is visible — the selection is redundant. */}
      {visibleProviders.length > 1 && (
      <div>
        <div style={{ fontSize: '10.5px', fontWeight: 600, color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '.05em', marginBottom: '8px' }}>
          Select Cloud Provider
        </div>
        <div
          ref={providerTabsRef}
          style={{
            display: 'flex',
            gap: '5px',
            overflowX: 'auto',
            paddingBottom: '4px',
            scrollbarWidth: 'none',
          }}>
          {visibleProviders.map(provider => {
            const isTabSelected = selectedProviderId === provider.id;
            const isProvActive = store.inferenceMode === 'byok' && store.byokProvider === provider.id;
            const hasKeySaved = !!store.byokKeys[provider.id];
            const IconComp = provider.IconComponent;

            return (
              <button
                key={provider.id}
                onClick={() => setSelectedProviderId(provider.id)}
                style={{
                  padding: '6px 14px',
                  borderRadius: 'var(--radius-full, 9999px)',
                  border: isTabSelected
                    ? `1px solid ${PRIMARY}`
                    : '1px solid var(--border-subtle)',
                  background: isTabSelected
                    ? PRIMARY
                    : 'color-mix(in srgb, var(--matugen-surface-variant, #40484c) 20%, transparent)',
                  color: isTabSelected ? ON_PRIMARY : 'var(--text-secondary)',
                  fontWeight: isTabSelected ? 700 : 500,
                  fontSize: '11.5px',
                  cursor: 'pointer',
                  display: 'flex',
                  alignItems: 'center',
                  gap: '7px',
                  whiteSpace: 'nowrap',
                  transition: 'all .18s cubic-bezier(0.16, 1, 0.3, 1)',
                  flexShrink: 0,
                  boxShadow: isTabSelected ? '0 1px 4px rgba(0,0,0,0.35)' : 'none',
                }}
              >
                <IconComp size={15} />
                <span>{provider.name}</span>
                {isProvActive ? (
                  <span style={{
                    width: '6px',
                    height: '6px',
                    borderRadius: '50%',
                    background: isTabSelected ? ON_PRIMARY : PRIMARY,
                    boxShadow: isTabSelected ? `0 0 6px ${ON_PRIMARY}` : `0 0 6px ${PRIMARY}`,
                    display: 'inline-block',
                    marginLeft: '2px',
                  }} />
                ) : hasKeySaved ? (
                  <span style={{
                    fontSize: '8px',
                    color: isTabSelected ? ON_PRIMARY : COLOR5_AMBER,
                    opacity: 0.9,
                    marginLeft: '1px',
                  }}>
                    ●
                  </span>
                ) : null}
              </button>
            );
          })}
        </div>
      </div>
      )}

      {/* ── Active Provider Dedicated Pane ─────────────────────────────────── */}
      <div style={{
        borderRadius: 'var(--radius-md)',
        border: `1px solid ${isCurrentActive ? `color-mix(in srgb, ${PRIMARY} 45%, transparent)` : 'var(--border-subtle)'}`,
        background: isCurrentActive
          ? `color-mix(in srgb, var(--matugen-surface, #0c1014) 28%, transparent)`
          : 'color-mix(in srgb, var(--matugen-surface, #0c1014) 22%, transparent)',
        padding: '14px',
        display: 'flex',
        flexDirection: 'column',
        gap: '12px',
        transition: 'all .2s ease',
      }}>
        {/* Provider Pane Header with iOS Pill Toggle */}
        <div style={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          borderBottom: '1px solid var(--border-subtle)',
          paddingBottom: '12px',
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <div style={{
              width: 34, height: 34, borderRadius: 'var(--radius-sm)',
              background: `color-mix(in srgb, ${PRIMARY} 15%, transparent)`,
              border: `1px solid color-mix(in srgb, ${PRIMARY} 30%, transparent)`,
              display: 'flex', alignItems: 'center', justifyContent: 'center',
              flexShrink: 0,
            }}>
              <currentProvider.IconComponent size={19} />
            </div>
            <div>
              <div style={{ display: 'flex', alignItems: 'center', gap: '7px' }}>
                <span style={{ fontSize: '13px', fontWeight: 700, color: 'var(--text-primary)' }}>
                  {currentProvider.name}
                </span>
                {isCurrentActive && (
                  <span style={{
                    fontSize: '9px', padding: '1px 7px', borderRadius: 'var(--radius-full)',
                    background: `color-mix(in srgb, ${PRIMARY} 20%, transparent)`,
                    border: `1px solid color-mix(in srgb, ${PRIMARY} 40%, transparent)`,
                    color: PRIMARY, fontWeight: 700,
                  }}>
                    Active Provider
                  </span>
                )}
              </div>
              <div style={{ fontSize: '10.5px', color: 'var(--text-muted)', marginTop: '1px' }}>
                {isCurrentActive
                  ? `Active · streaming with ${store.byokModel || 'default model'}`
                  : isCurrentConfigured
                    ? 'Key saved in GNOME Secrets — toggle to activate'
                    : 'API key required to activate'}
              </div>
            </div>
          </div>

          {/* Provider Activation iOS Pill Toggle */}
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <IosToggle
              checked={isCurrentActive}
              onChange={val => handleToggleProvider(currentProvider.id, val)}
              /* A key is only needed to switch a provider ON. Turning one OFF
                 must never be gated: state restored from an older blob can name
                 a provider whose key was later removed (or never existed), and a
                 disabled "Active" toggle then reads as permanently locked on. */
              disabled={!isCurrentActive && !isCurrentConfigured && !keyInputs[currentProvider.id]?.trim()}
              label={isCurrentActive ? 'Active' : 'Inactive'}
            />
          </div>
        </div>

        {/* API Key management section */}
        <div>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '5px' }}>
            <label style={{ fontSize: '11px', fontWeight: 600, color: 'var(--text-secondary)', display: 'flex', alignItems: 'center', gap: '5px' }}>
              <Key size={10} /> {currentProvider.keyLabel}
            </label>
            <a
              href={currentProvider.apiKeyUrl}
              onClick={e => { e.preventDefault(); bridge.openExternalUrl(currentProvider.apiKeyUrl); }}
              style={{ fontSize: '10.5px', color: PRIMARY, display: 'flex', alignItems: 'center', gap: '3px', textDecoration: 'none' }}
            >
              Get key <ExternalLink size={10} />
            </a>
          </div>

          <div style={{ display: 'flex', gap: '6px' }}>
            <div style={{ flex: 1, position: 'relative' }}>
              <input
                type={isKeyRevealed ? 'text' : 'password'}
                value={rawKeyValue}
                onChange={e => setKeyInputs(p => ({ ...p, [currentProvider.id]: e.target.value }))}
                placeholder={currentProvider.keyHint}
                onKeyDown={e => e.key === 'Enter' && handleSetProviderKey(currentProvider.id, true)}
                style={{
                  width: '100%', padding: '7px 32px 7px 10px', boxSizing: 'border-box',
                  background: 'var(--bg-input)', border: '1px solid var(--border-subtle)',
                  borderRadius: 'var(--radius-sm)', color: 'var(--text-primary)',
                  fontSize: '11.5px', fontFamily: 'var(--font-mono)', outline: 'none',
                }}
              />
              <button
                type="button"
                onClick={() => handleToggleShowKey(currentProvider.id)}
                title={isKeyRevealed ? 'Hide API key' : 'Show API key'}
                style={{
                  position: 'absolute', right: '8px', top: '50%', transform: 'translateY(-50%)',
                  background: 'transparent', border: 'none',
                  color: isKeyRevealed ? PRIMARY : 'var(--text-muted)',
                  cursor: 'pointer', display: 'flex', padding: '2px',
                }}
              >
                {isKeyRevealed ? <EyeOff size={13} /> : <Eye size={13} />}
              </button>
            </div>

            <button
              onClick={() => handleSetProviderKey(currentProvider.id, true)}
              disabled={
                saving[currentProvider.id] ||
                (isCurrentConfigured && !hasTyped) ||
                (hasTyped && !keyInputs[currentProvider.id]?.trim())
              }
              style={{
                padding: '7px 14px', background: PRIMARY, border: 'none', borderRadius: 'var(--radius-sm)',
                color: ON_PRIMARY, fontSize: '11px', fontWeight: 700, cursor: 'pointer',
                opacity: (saving[currentProvider.id] || (isCurrentConfigured && !hasTyped) || (hasTyped && !keyInputs[currentProvider.id]?.trim())) ? 0.5 : 1,
                whiteSpace: 'nowrap', display: 'flex', alignItems: 'center', gap: '5px',
              }}
            >
              {saving[currentProvider.id] && <Loader size={10} style={{ animation: 'spin 1s linear infinite' }} />}
              {isCurrentConfigured ? 'Update Key' : 'Save & Activate'}
            </button>

            {isCurrentConfigured && (
              <button
                onClick={() => handleRevokeProvider(currentProvider.id)}
                title="Revoke key from GNOME Secrets and disk"
                style={{
                  display: 'flex', alignItems: 'center', gap: '4px', padding: '7px 10px',
                  background: `color-mix(in srgb, ${ERROR_COLOR} 12%, transparent)`,
                  border: `1px solid color-mix(in srgb, ${ERROR_COLOR} 30%, transparent)`,
                  borderRadius: 'var(--radius-sm)', color: ERROR_COLOR, fontSize: '11px', cursor: 'pointer',
                }}
              >
                <X size={11} /> Revoke
              </button>
            )}
          </div>

          {providerErrors[currentProvider.id] && (
            <div style={{ marginTop: '4px', fontSize: '11px', color: ERROR_COLOR, display: 'flex', alignItems: 'center', gap: '4px' }}>
              <AlertTriangle size={11} /> {providerErrors[currentProvider.id]}
            </div>
          )}
        </div>

        {/* Model Search input field between API key field and first listed model card */}
        <div style={{ display: 'flex', flexDirection: 'column', gap: '6px' }}>
          <div style={{ position: 'relative', display: 'flex', alignItems: 'center' }}>
            <Search
              size={13}
              color="var(--text-muted)"
              style={{ position: 'absolute', left: '10px', pointerEvents: 'none', flexShrink: 0 }}
            />
            <input
              type="text"
              value={searchQuery[currentProvider.id] || ''}
              onChange={e => setSearchQuery(p => ({ ...p, [currentProvider.id]: e.target.value }))}
              onKeyDown={e => {
                if (e.key === 'Enter') {
                  if (filteredModels.length > 0) {
                    handleSelectModel(filteredModels[0].id);
                  }
                }
              }}
              placeholder={`Search ${currentProvider.name} models (e.g. claude, gpt, flash, llama)...`}
              style={{
                width: '100%',
                padding: '7px 30px 7px 30px',
                boxSizing: 'border-box',
                background: 'var(--bg-input)',
                border: '1px solid var(--border-subtle)',
                borderRadius: 'var(--radius-sm)',
                color: 'var(--text-primary)',
                fontSize: '11.5px',
                outline: 'none',
                transition: 'border-color .15s ease',
              }}
            />
            {searchQuery[currentProvider.id] && (
              <button
                type="button"
                onClick={() => setSearchQuery(p => ({ ...p, [currentProvider.id]: '' }))}
                title="Clear search"
                style={{
                  position: 'absolute', right: '8px',
                  background: 'transparent', border: 'none',
                  color: 'var(--text-muted)', cursor: 'pointer',
                  display: 'flex', padding: '2px',
                }}
              >
                <X size={12} />
              </button>
            )}
          </div>
        </div>

        {/* Scrollable Models section */}
        <div>
          <div style={{
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            marginBottom: '6px',
          }}>
            <div style={{
              fontSize: '11px',
              fontWeight: 600,
              color: 'var(--text-muted)',
              textTransform: 'uppercase',
              letterSpacing: '.05em',
              display: 'flex',
              alignItems: 'center',
              gap: '6px',
            }}>
              <span>Models ({filteredModels.length}{filteredModels.length !== availableModels.length ? ` of ${availableModels.length}` : ''})</span>
              {isModelsLive && (
                <span style={{
                  fontSize: '9px',
                  padding: '1px 5px',
                  borderRadius: 'var(--radius-full)',
                  background: `color-mix(in srgb, ${PRIMARY} 16%, transparent)`,
                  color: PRIMARY,
                  fontWeight: 600,
                  textTransform: 'none',
                  letterSpacing: 'normal',
                }}>
                  Live API
                </span>
              )}
            </div>

            <button
              onClick={() => fetchModelsForProvider(currentProvider.id, true)}
              disabled={loadingModels[currentProvider.id]}
              title="Refresh models from provider"
              style={{
                background: 'transparent',
                border: 'none',
                color: loadingModels[currentProvider.id] ? PRIMARY : 'var(--text-muted)',
                cursor: 'pointer',
                display: 'flex',
                alignItems: 'center',
                gap: '4px',
                fontSize: '10.5px',
                padding: '2px 4px',
              }}
            >
              <RefreshCw
                size={11}
                style={{ animation: loadingModels[currentProvider.id] ? 'spin 1s linear infinite' : 'none' }}
              />
              <span>{loadingModels[currentProvider.id] ? 'Fetching…' : 'Refresh'}</span>
            </button>
          </div>

          <div style={{
            display: 'flex',
            flexDirection: 'column',
            gap: '4px',
            maxHeight: '220px',
            overflowY: 'auto',
            paddingRight: '2px',
          }}>
            {filteredModels.length === 0 ? (
              <div style={{
                padding: '18px 12px',
                textAlign: 'center',
                color: 'var(--text-muted)',
                fontSize: '11px',
                background: 'color-mix(in srgb, var(--matugen-surface, #0c1014) 15%, transparent)',
                borderRadius: 'var(--radius-sm)',
                border: '1px dashed var(--border-subtle)',
              }}>
                <div>No models match "{searchQuery[currentProvider.id]}"</div>
                <button
                  onClick={() => setSearchQuery(p => ({ ...p, [currentProvider.id]: '' }))}
                  style={{
                    marginTop: '6px',
                    background: 'transparent',
                    border: 'none',
                    color: PRIMARY,
                    fontSize: '11px',
                    fontWeight: 600,
                    cursor: 'pointer',
                  }}
                >
                  Clear search
                </button>
              </div>
            ) : (
              filteredModels.map((model, idx) => {
                const isExact = store.byokModel === model.id;
                const isPrefixed = !isExact && (
                  store.byokModel === `${currentProvider.id}/${model.id}` ||
                  model.id === `${currentProvider.id}/${store.byokModel}`
                );
                const selected = isCurrentActive && (isExact || isPrefixed);
                const isFirstMatch = !!currentQuery && idx === 0;
                const ctxText = (model as any).ctx || (model as any).context || '';

                return (
                  <button
                    key={model.id}
                    ref={el => { cardRefs.current[model.id] = el; }}
                    onClick={() => handleSelectModel(model.id)}
                    style={{
                      display: 'flex', alignItems: 'center', gap: '10px', padding: '8px 10px',
                      background: selected
                        ? `color-mix(in srgb, ${PRIMARY} 14%, transparent)`
                        : isFirstMatch
                          ? `color-mix(in srgb, ${PRIMARY} 8%, transparent)`
                          : 'color-mix(in srgb, var(--matugen-surface, #0c1014) 20%, transparent)',
                      border: `1px solid ${selected ? PRIMARY : isFirstMatch ? `color-mix(in srgb, ${PRIMARY} 55%, transparent)` : 'var(--border-subtle)'}`,
                      borderRadius: 'var(--radius-sm)', cursor: 'pointer', textAlign: 'left',
                      transition: 'all .12s ease',
                      outline: isFirstMatch && !selected ? `1px dashed color-mix(in srgb, ${PRIMARY} 60%, transparent)` : 'none',
                    }}
                  >
                    <div style={{
                      width: 18, height: 18, borderRadius: '50%',
                      background: selected ? PRIMARY : 'color-mix(in srgb, var(--matugen-surface-variant, #40484c) 25%, transparent)',
                      display: 'flex', alignItems: 'center', justifyContent: 'center', flexShrink: 0,
                    }}>
                      {selected ? <Check size={10} color={ON_PRIMARY} /> : <span style={{ width: 5, height: 5, borderRadius: '50%', background: 'var(--text-muted)', display: 'block' }} />}
                    </div>
                    <div style={{ flex: 1, minWidth: 0 }}>
                      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '6px' }}>
                        <div style={{ display: 'flex', alignItems: 'center', gap: '6px', minWidth: 0, flexWrap: 'wrap' }}>
                          <span style={{ fontSize: '11.5px', fontWeight: 600, color: 'var(--text-primary)' }}>{model.name}</span>
                          {selected && (
                            <span style={{
                              fontSize: '9px',
                              padding: '1px 6px',
                              borderRadius: 'var(--radius-full)',
                              background: `color-mix(in srgb, ${PRIMARY} 20%, transparent)`,
                              border: `1px solid color-mix(in srgb, ${PRIMARY} 45%, transparent)`,
                              color: PRIMARY,
                              fontWeight: 700,
                              lineHeight: '12px',
                            }}>
                              Active
                            </span>
                          )}
                          {((model as any).is_free || (model as any).price_tag === 'Free' || model.id.endsWith(':free') || model.id === 'openrouter/free') ? (
                            <span style={{
                              fontSize: '9px',
                              padding: '1px 6px',
                              borderRadius: 'var(--radius-full)',
                              background: 'color-mix(in srgb, var(--accent-green, #4ade80) 18%, transparent)',
                              border: '1px solid color-mix(in srgb, var(--accent-green, #4ade80) 45%, transparent)',
                              color: 'var(--accent-green, #4ade80)',
                              fontWeight: 700,
                              lineHeight: '12px',
                            }}>
                              Free
                            </span>
                          ) : (model as any).price_tag ? (
                            <span style={{
                              fontSize: '9px',
                              padding: '1px 5px',
                              borderRadius: 'var(--radius-full)',
                              background: 'color-mix(in srgb, var(--text-muted) 12%, transparent)',
                              border: '1px solid color-mix(in srgb, var(--text-muted) 28%, transparent)',
                              color: 'var(--text-muted)',
                              fontWeight: 600,
                              lineHeight: '12px',
                            }}>
                              {(model as any).price_tag}
                            </span>
                          ) : null}
                        </div>
                        {ctxText && (
                          <span style={{ fontSize: '10px', color: PRIMARY, flexShrink: 0 }}>{ctxText}</span>
                        )}
                      </div>
                      <div style={{ fontSize: '10px', color: 'var(--text-muted)', marginTop: '1px' }}>
                        {model.desc}
                      </div>
                    </div>
                  </button>
                );
              })
            )}
          </div>
        </div>
      </div>
    </div>
  );
};

// ═══════════════════════════════════════════════════════════════════════════════
// COMPLETIONS TAB — Inline ghost-text providers (never Gumroad-gated)
// ═══════════════════════════════════════════════════════════════════════════════
type CompletionModel = { id: string; name: string; desc: string; context?: string; ctx?: string; is_free?: boolean; price_tag?: string };

const CompletionsTab: FC = () => {
  const [store] = useStore();
  const providers = BYOK_PROVIDERS.filter(p => COMPLETIONS_PROVIDER_IDS.includes(p.id));

  const [selectedId, setSelectedId] = useState<string>(() =>
    COMPLETIONS_PROVIDER_IDS.includes(store.completionsProvider || '')
      ? (store.completionsProvider as string)
      : 'cerebras'
  );
  const [keyInputs, setKeyInputs] = useState<Record<string, string>>({});
  const [showKey, setShowKey] = useState<Record<string, boolean>>({});
  const [saving, setSaving] = useState<Record<string, boolean>>({});
  const [provErrors, setProvErrors] = useState<Record<string, string>>({});
  const [fetchedModels, setFetchedModels] = useState<Record<string, CompletionModel[]>>({});
  const [loadingModels, setLoadingModels] = useState<Record<string, boolean>>({});
  const [searchQuery, setSearchQuery] = useState<Record<string, string>>({});
  const [modelsLive, setModelsLive] = useState<Record<string, boolean>>({});

  const provider = providers.find(p => p.id === selectedId) || providers[0];
  const isUsingThis = store.completionsProvider === provider.id;

  const fetchModels = useCallback(async (pid: string, force = false) => {
    if (!force && fetchedModels[pid] && fetchedModels[pid].length > 0) return;
    setLoadingModels(p => ({ ...p, [pid]: true }));
    try {
      const res = await bridge.runtimeRequest(`/api/byok/models/${pid}`, {}, 'GET');
      if (res?.models && Array.isArray(res.models) && res.models.length > 0) {
        setFetchedModels(p => ({ ...p, [pid]: res.models }));
        setModelsLive(p => ({ ...p, [pid]: !!res.live }));
      }
    } catch (e) {
      console.warn('[CompletionsTab] model fetch failed for', pid, e);
    } finally {
      setLoadingModels(p => ({ ...p, [pid]: false }));
    }
  }, [fetchedModels]);

  useEffect(() => { fetchModels(selectedId); }, [selectedId, fetchModels]);

  // Restore saved keys for the completion providers on mount.
  useEffect(() => {
    let mounted = true;
    (async () => {
      const found: Record<string, string> = {};
      for (const p of providers) {
        if (store.byokKeys[p.id]) continue;
        let secret = await bridge.lookupSecret(p.id);
        if (!secret) {
          try { const r = await bridge.runtimeRequest(`/api/byok/key/${p.id}`, {}, 'GET'); if (r?.key) secret = r.key; } catch { }
        }
        if (secret) found[p.id] = secret;
      }
      if (mounted && Object.keys(found).length > 0) {
        setStore(prev => ({ byokKeys: { ...prev.byokKeys, ...found } }));
      }
    })();
    return () => { mounted = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const ensureKeyLoaded = async (pid: string): Promise<string | null> => {
    if (store.byokKeys[pid]) return store.byokKeys[pid];
    let secret = await bridge.lookupSecret(pid);
    if (!secret) { try { const r = await bridge.runtimeRequest(`/api/byok/key/${pid}`, {}, 'GET'); if (r?.key) secret = r.key; } catch { } }
    if (secret) setStore(prev => ({ byokKeys: { ...prev.byokKeys, [pid]: secret! } }));
    return secret;
  };

  const saveKey = async (pid: string) => {
    const typed = keyInputs[pid];
    const key = (typed !== undefined ? typed : store.byokKeys[pid])?.trim();
    if (!key) return;
    setSaving(p => ({ ...p, [pid]: true }));
    setProvErrors(p => ({ ...p, [pid]: '' }));
    try {
      await bridge.storeSecret(pid, key);
      // set_active:false — a completions key must not hijack the agents provider.
      await bridge.runtimeRequest('/api/byok/set', { provider: pid, api_key: key, set_active: false });
      const pdef = BYOK_PROVIDERS.find(p => p.id === pid);
      setStore(prev => ({
        byokKeys: { ...prev.byokKeys, [pid]: key },
        completionsProvider: pid,
        completionsModel: prev.completionsProvider === pid && prev.completionsModel
          ? prev.completionsModel
          : ((pdef as any)?.defaultModel || ''),
      }));
      setKeyInputs(p => { const n = { ...p }; delete n[pid]; return n; });
      fetchModels(pid, true);
    } catch (e: any) {
      setProvErrors(p => ({ ...p, [pid]: e?.message || 'Failed to save key' }));
    } finally {
      setSaving(p => ({ ...p, [pid]: false }));
    }
  };

  const revokeKey = async (pid: string) => {
    try {
      await bridge.clearSecret(pid);
      await bridge.runtimeRequest(`/api/byok/revoke/${pid}`, {}, 'DELETE');
      const nextKeys = { ...store.byokKeys }; delete nextKeys[pid];
      setStore(prev => ({
        byokKeys: nextKeys,
        completionsProvider: prev.completionsProvider === pid ? null : prev.completionsProvider,
        inlineCompletionsEnabled: prev.completionsProvider === pid ? false : prev.inlineCompletionsEnabled,
      }));
      setKeyInputs(p => { const n = { ...p }; delete n[pid]; return n; });
    } catch (e: any) {
      setProvErrors(p => ({ ...p, [pid]: e?.message || 'Revoke failed' }));
    }
  };

  const useForCompletions = (pid: string) => {
    const pdef = BYOK_PROVIDERS.find(p => p.id === pid);
    setStore(prev => ({
      completionsProvider: pid,
      completionsModel: prev.completionsProvider === pid && prev.completionsModel
        ? prev.completionsModel
        : ((pdef as any)?.defaultModel || ''),
    }));
  };

  const selectModel = (pid: string, modelId: string) => {
    setStore({ completionsProvider: pid, completionsModel: modelId });
  };

  const toggleShowKey = async (pid: string) => {
    const next = !showKey[pid];
    if (next) await ensureKeyLoaded(pid);
    setShowKey(p => ({ ...p, [pid]: next }));
  };

  // Model list (pin active to top) + search filter.
  const availableModels = (() => {
    const raw: CompletionModel[] = fetchedModels[provider.id] || (provider.models as any) || [];
    const base = [...raw];
    // Surface likely completion-capable models to the top (OpenRouter only;
    // other providers already show a small curated list). See COMPLETION_VERIFIED.
    if (provider.id === 'openrouter') {
      const rank = (m: CompletionModel) => {
        const id = (m.id || '').toLowerCase();
        if (COMPLETION_VERIFIED.some(v => id === v || id.endsWith('/' + v) || v.endsWith('/' + id))) return 0;
        return (COMPLETION_CODEY.test(id) || COMPLETION_CODEY.test(m.name || '')) ? 1 : 2;
      };
      base.sort((a, b) => rank(a) - rank(b));
    }
    if (isUsingThis && store.completionsModel) {
      let idx = base.findIndex(m => m.id === store.completionsModel);
      if (idx === -1) idx = base.findIndex(m => m.id.endsWith('/' + store.completionsModel) || store.completionsModel.endsWith('/' + m.id));
      if (idx > 0) { const [pin] = base.splice(idx, 1); base.unshift(pin); }
      else if (idx === -1) base.unshift({ id: store.completionsModel, name: store.completionsModel.split('/').pop() || store.completionsModel, desc: 'Current completion model', context: '' });
    }
    return base;
  })();
  const q = (searchQuery[provider.id] || '').trim().toLowerCase();
  const filteredModels = q
    ? availableModels.filter(m =>
        m.id.toLowerCase().includes(q) ||
        m.name.toLowerCase().includes(q) ||
        (m.desc && m.desc.toLowerCase().includes(q)) ||
        (q === 'free' && ((m as any).is_free || (m as any).price_tag === 'Free' || m.id.endsWith(':free') || m.id === 'openrouter/free'))
      )
    : availableModels;

  const savedKey = store.byokKeys[provider.id] || '';
  const hasTyped = keyInputs[provider.id] !== undefined;
  const rawKeyValue = hasTyped ? keyInputs[provider.id] : savedKey;
  const revealed = !!showKey[provider.id];
  const canEnableInline = !!store.completionsProvider && !!store.byokKeys[store.completionsProvider];

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: '14px' }}>
      {/* Inline completions & Next-edit jump hints (Mirrored unified card pattern) */}
      <div style={{
        padding: '12px 14px', borderRadius: 'var(--radius-sm, 8px)',
        border: '1px solid var(--border-subtle)',
        background: 'color-mix(in srgb, var(--matugen-surface-container, #16252c) 60%, transparent)',
        display: 'flex', flexDirection: 'column', gap: '10px',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div>
            <div style={{ fontSize: '12px', fontWeight: 600, color: 'var(--text-primary)' }}>Inline Completions (Ghost text)</div>
            <div style={{ fontSize: '10.5px', color: 'var(--text-muted)' }}>
              {canEnableInline
                ? 'Ghost-text suggestions in the code/markdown editor from OpenRouter.'
                : 'Save an OpenRouter API key below to enable.'}
            </div>
          </div>
          <button
            type="button"
            disabled={!canEnableInline}
            onClick={() => setStore({
              inlineCompletionsEnabled: !store.inlineCompletionsEnabled,
              completionsProvider: !store.inlineCompletionsEnabled ? provider.id : store.completionsProvider,
            })}
            style={{
              background: store.inlineCompletionsEnabled && store.completionsProvider === provider.id ? PRIMARY : 'rgba(255,255,255,0.08)',
              color: store.inlineCompletionsEnabled && store.completionsProvider === provider.id ? ON_PRIMARY : 'var(--text-muted)',
              border: 'none', borderRadius: '9999px', padding: '4px 14px', fontSize: '11px', fontWeight: 700,
              cursor: canEnableInline ? 'pointer' : 'not-allowed', transition: 'all 0.15s ease',
              opacity: canEnableInline ? 1 : 0.5,
            }}
          >
            {store.inlineCompletionsEnabled && store.completionsProvider === provider.id ? 'Active' : 'Off'}
          </button>
        </div>

        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div>
            <div style={{ fontSize: '12px', fontWeight: 600, color: 'var(--text-primary)' }}>Next-edit jump hints</div>
            <div style={{ fontSize: '10.5px', color: 'var(--text-muted)' }}>
              {canEnableInline && store.inlineCompletionsEnabled
                ? 'After a pause, the model suggests a line to jump to (Tab), then shows the edit there.'
                : 'Enable inline completions with a saved key first.'}
            </div>
          </div>
          <button
            type="button"
            disabled={!(canEnableInline && store.inlineCompletionsEnabled)}
            onClick={() => setStore({ jumpSuggestionsEnabled: !store.jumpSuggestionsEnabled })}
            style={{
              background: store.jumpSuggestionsEnabled ? PRIMARY : 'rgba(255,255,255,0.08)',
              color: store.jumpSuggestionsEnabled ? ON_PRIMARY : 'var(--text-muted)',
              border: 'none', borderRadius: '9999px', padding: '4px 14px', fontSize: '11px', fontWeight: 700,
              cursor: (canEnableInline && store.inlineCompletionsEnabled) ? 'pointer' : 'not-allowed', transition: 'all 0.15s ease',
              opacity: (canEnableInline && store.inlineCompletionsEnabled) ? 1 : 0.5,
            }}
          >
            {store.jumpSuggestionsEnabled ? 'Active' : 'Off'}
          </button>
        </div>
      </div>

      {/* Provider pills — hidden when only one completion provider is visible. */}
      {providers.length > 1 && (
      <div>
        <div style={{ fontSize: '10.5px', fontWeight: 600, color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '.05em', marginBottom: '8px' }}>
          Completion provider
        </div>
        <div style={{ display: 'flex', gap: '5px', overflowX: 'auto', paddingBottom: '4px', scrollbarWidth: 'none' }}>
          {providers.map(p => {
            const sel = selectedId === p.id;
            const inUse = store.completionsProvider === p.id;
            const hasKey = !!store.byokKeys[p.id];
            const Icon = p.IconComponent;
            return (
              <button key={p.id} onClick={() => setSelectedId(p.id)} style={{
                padding: '6px 14px', borderRadius: 'var(--radius-full, 9999px)',
                border: sel ? `1px solid ${PRIMARY}` : '1px solid var(--border-subtle)',
                background: sel ? PRIMARY : 'color-mix(in srgb, var(--matugen-surface-variant, #40484c) 20%, transparent)',
                color: sel ? ON_PRIMARY : 'var(--text-secondary)', fontWeight: sel ? 700 : 500,
                fontSize: '11.5px', cursor: 'pointer', display: 'flex', alignItems: 'center', gap: '7px',
                whiteSpace: 'nowrap', flexShrink: 0,
              }}>
                <Icon size={15} />
                <span>{p.name}</span>
                {inUse && <span style={{ width: 6, height: 6, borderRadius: '50%', background: sel ? ON_PRIMARY : PRIMARY, display: 'inline-block' }} />}
                {!inUse && hasKey && <span style={{ fontSize: '8px', color: sel ? ON_PRIMARY : COLOR5_AMBER }}>●</span>}
              </button>
            );
          })}
        </div>
      </div>
      )}

      {/* Provider pane */}
      <div style={{
        borderRadius: 'var(--radius-md)',
        border: `1px solid ${isUsingThis ? `color-mix(in srgb, ${PRIMARY} 45%, transparent)` : 'var(--border-subtle)'}`,
        background: 'color-mix(in srgb, var(--matugen-surface, #0c1014) 22%, transparent)',
        padding: '14px', display: 'flex', flexDirection: 'column', gap: '12px',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
          <div style={{ width: 34, height: 34, borderRadius: 'var(--radius-sm)', background: `color-mix(in srgb, ${PRIMARY} 15%, transparent)`, border: `1px solid color-mix(in srgb, ${PRIMARY} 30%, transparent)`, display: 'flex', alignItems: 'center', justifyContent: 'center', flexShrink: 0 }}>
            <provider.IconComponent size={19} />
          </div>
          <div style={{ minWidth: 0 }}>
            <div style={{ fontSize: '13px', fontWeight: 700, color: 'var(--text-primary)' }}>{provider.name}</div>
            <div style={{ fontSize: '10.5px', color: 'var(--text-muted)', marginTop: '1px' }}>{COMPLETIONS_RATES[provider.id]}</div>
          </div>
        </div>

        {/* API key row */}
        <div>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '5px' }}>
            <label style={{ fontSize: '11px', fontWeight: 600, color: 'var(--text-secondary)', display: 'flex', alignItems: 'center', gap: '5px' }}>
              <Key size={10} /> {provider.keyLabel}
            </label>
            <a href={provider.apiKeyUrl} onClick={e => { e.preventDefault(); bridge.openExternalUrl(provider.apiKeyUrl); }}
              style={{ fontSize: '10.5px', color: PRIMARY, display: 'flex', alignItems: 'center', gap: '3px', textDecoration: 'none' }}>
              Get key <ExternalLink size={10} />
            </a>
          </div>
          <div style={{ display: 'flex', gap: '6px' }}>
            <div style={{ flex: 1, position: 'relative' }}>
              <input type={revealed ? 'text' : 'password'} value={rawKeyValue}
                onChange={e => setKeyInputs(p => ({ ...p, [provider.id]: e.target.value }))}
                placeholder={provider.keyHint}
                onKeyDown={e => e.key === 'Enter' && saveKey(provider.id)}
                style={{ width: '100%', padding: '7px 32px 7px 10px', boxSizing: 'border-box', background: 'var(--bg-input)', border: '1px solid var(--border-subtle)', borderRadius: 'var(--radius-sm)', color: 'var(--text-primary)', fontSize: '11.5px', fontFamily: 'var(--font-mono)', outline: 'none' }} />
              <button type="button" onClick={() => toggleShowKey(provider.id)} data-tip={revealed ? 'Hide API key' : 'Show API key'}
                style={{ position: 'absolute', right: '8px', top: '50%', transform: 'translateY(-50%)', background: 'transparent', border: 'none', color: revealed ? PRIMARY : 'var(--text-muted)', cursor: 'pointer', display: 'flex', padding: '2px' }}>
                {revealed ? <EyeOff size={13} /> : <Eye size={13} />}
              </button>
            </div>
            <button onClick={() => saveKey(provider.id)}
              disabled={saving[provider.id] || (savedKey && !hasTyped) || (hasTyped && !keyInputs[provider.id]?.trim())}
              style={{ padding: '7px 14px', background: PRIMARY, border: 'none', borderRadius: 'var(--radius-sm)', color: ON_PRIMARY, fontSize: '11px', fontWeight: 700, cursor: 'pointer', opacity: (saving[provider.id] || (savedKey && !hasTyped) || (hasTyped && !keyInputs[provider.id]?.trim())) ? 0.5 : 1, whiteSpace: 'nowrap', display: 'flex', alignItems: 'center', gap: '5px' }}>
              {saving[provider.id] && <Loader size={10} style={{ animation: 'spin 1s linear infinite' }} />}
              {savedKey ? 'Update Key' : 'Save key'}
            </button>
            {savedKey && (
              <button onClick={() => revokeKey(provider.id)} data-tip="Revoke key from GNOME Secrets and disk"
                style={{ display: 'flex', alignItems: 'center', gap: '4px', padding: '7px 10px', background: `color-mix(in srgb, ${ERROR_COLOR} 12%, transparent)`, border: `1px solid color-mix(in srgb, ${ERROR_COLOR} 30%, transparent)`, borderRadius: 'var(--radius-sm)', color: ERROR_COLOR, fontSize: '11px', cursor: 'pointer' }}>
                <X size={11} /> Revoke
              </button>
            )}
          </div>
          {provErrors[provider.id] && (
            <div style={{ marginTop: '4px', fontSize: '11px', color: ERROR_COLOR, display: 'flex', alignItems: 'center', gap: '4px' }}>
              <AlertTriangle size={11} /> {provErrors[provider.id]}
            </div>
          )}
        </div>

        {/* Use-as-completion-provider toggle */}
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '10px' }}>
          <span style={{ fontSize: '11.5px', color: 'var(--text-secondary)' }}>
            {isUsingThis ? `Ghost text uses ${provider.name}` : 'Use this provider for completions'}
          </span>
          {/* Same rule as the Agents tab: the key gate only applies to turning a
              provider on, so an active one can always be switched back off. */}
          <IosToggle checked={isUsingThis} disabled={!isUsingThis && !savedKey && !keyInputs[provider.id]?.trim()}
            onChange={v => { if (v) useForCompletions(provider.id); else setStore({ completionsProvider: null, inlineCompletionsEnabled: false }); }}
            label={isUsingThis ? 'Active' : 'Inactive'} />
        </div>

        {/* Model search + list */}
        <div style={{ position: 'relative', display: 'flex', alignItems: 'center' }}>
          <Search size={13} color="var(--text-muted)" style={{ position: 'absolute', left: '10px', pointerEvents: 'none', flexShrink: 0 }} />
          <input type="text" value={searchQuery[provider.id] || ''}
            onChange={e => setSearchQuery(p => ({ ...p, [provider.id]: e.target.value }))}
            placeholder={`Search ${provider.name} models (e.g. coder, llama, qwen)...`}
            style={{ width: '100%', padding: '7px 30px 7px 30px', boxSizing: 'border-box', background: 'var(--bg-input)', border: '1px solid var(--border-subtle)', borderRadius: 'var(--radius-sm)', color: 'var(--text-primary)', fontSize: '11.5px', outline: 'none' }} />
          {searchQuery[provider.id] && (
            <button
              type="button"
              onClick={() => setSearchQuery(p => ({ ...p, [provider.id]: '' }))}
              title="Clear search"
              style={{
                position: 'absolute', right: '8px',
                background: 'transparent', border: 'none',
                color: 'var(--text-muted)', cursor: 'pointer',
                display: 'flex', padding: '2px',
              }}
            >
              <X size={12} />
            </button>
          )}
        </div>

        <div>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '6px' }}>
            <div style={{ fontSize: '11px', fontWeight: 600, color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '.05em', display: 'flex', alignItems: 'center', gap: '6px' }}>
              <span>Models ({filteredModels.length})</span>
              {modelsLive[provider.id] && <span style={{ fontSize: '9px', padding: '1px 5px', borderRadius: 'var(--radius-full)', background: `color-mix(in srgb, ${PRIMARY} 16%, transparent)`, color: PRIMARY, fontWeight: 600, textTransform: 'none', letterSpacing: 'normal' }}>Live API</span>}
            </div>
            <button onClick={() => fetchModels(provider.id, true)} disabled={loadingModels[provider.id]}
              data-tip="Refresh models from provider"
              style={{ background: 'transparent', border: 'none', color: loadingModels[provider.id] ? PRIMARY : 'var(--text-muted)', cursor: 'pointer', display: 'flex', alignItems: 'center', gap: '4px', fontSize: '10.5px', padding: '2px 4px' }}>
              <RefreshCw size={11} style={{ animation: loadingModels[provider.id] ? 'spin 1s linear infinite' : 'none' }} />
              <span>{loadingModels[provider.id] ? 'Fetching…' : 'Refresh'}</span>
            </button>
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', gap: '4px', maxHeight: '200px', overflowY: 'auto', paddingRight: '2px' }}>
            {filteredModels.length === 0 ? (
              <div style={{ padding: '16px 12px', textAlign: 'center', color: 'var(--text-muted)', fontSize: '11px', background: 'color-mix(in srgb, var(--matugen-surface, #0c1014) 15%, transparent)', borderRadius: 'var(--radius-sm)', border: '1px dashed var(--border-subtle)' }}>
                {loadingModels[provider.id] ? 'Loading models…' : 'Save a key to list models, or clear the search.'}
              </div>
            ) : filteredModels.map(model => {
              const selected = isUsingThis && (store.completionsModel === model.id || model.id.endsWith('/' + store.completionsModel) || store.completionsModel.endsWith('/' + model.id));
              const ctxText = (model as any).ctx || (model as any).context || '';
              return (
                <button key={model.id} onClick={() => selectModel(provider.id, model.id)} style={{
                  display: 'flex', alignItems: 'center', gap: '10px', padding: '8px 10px',
                  background: selected ? `color-mix(in srgb, ${PRIMARY} 14%, transparent)` : 'color-mix(in srgb, var(--matugen-surface, #0c1014) 20%, transparent)',
                  border: `1px solid ${selected ? PRIMARY : 'var(--border-subtle)'}`, borderRadius: 'var(--radius-sm)', cursor: 'pointer', textAlign: 'left', transition: 'all .12s ease',
                }}>
                  <div style={{ width: 18, height: 18, borderRadius: '50%', background: selected ? PRIMARY : 'color-mix(in srgb, var(--matugen-surface-variant, #40484c) 25%, transparent)', display: 'flex', alignItems: 'center', justifyContent: 'center', flexShrink: 0 }}>
                    {selected ? <Check size={10} color={ON_PRIMARY} /> : <span style={{ width: 5, height: 5, borderRadius: '50%', background: 'var(--text-muted)', display: 'block' }} />}
                  </div>
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '6px' }}>
                      <div style={{ display: 'flex', alignItems: 'center', gap: '6px', minWidth: 0, flexWrap: 'wrap' }}>
                        <span style={{ fontSize: '11.5px', fontWeight: 600, color: 'var(--text-primary)' }}>{model.name}</span>
                        {((model as any).is_free || (model as any).price_tag === 'Free' || model.id.endsWith(':free') || model.id === 'openrouter/free') ? (
                          <span style={{
                            fontSize: '9px',
                            padding: '1px 6px',
                            borderRadius: 'var(--radius-full)',
                            background: 'color-mix(in srgb, var(--accent-green, #4ade80) 18%, transparent)',
                            border: '1px solid color-mix(in srgb, var(--accent-green, #4ade80) 45%, transparent)',
                            color: 'var(--accent-green, #4ade80)',
                            fontWeight: 700,
                            lineHeight: '12px',
                          }}>
                            Free
                          </span>
                        ) : (model as any).price_tag ? (
                          <span style={{
                            fontSize: '9px',
                            padding: '1px 5px',
                            borderRadius: 'var(--radius-full)',
                            background: 'color-mix(in srgb, var(--text-muted) 12%, transparent)',
                            border: '1px solid color-mix(in srgb, var(--text-muted) 28%, transparent)',
                            color: 'var(--text-muted)',
                            fontWeight: 600,
                            lineHeight: '12px',
                          }}>
                            {(model as any).price_tag}
                          </span>
                        ) : null}
                      </div>
                      {ctxText && <span style={{ fontSize: '10px', color: PRIMARY, flexShrink: 0 }}>{ctxText}</span>}
                    </div>
                    <div style={{ fontSize: '10px', color: 'var(--text-muted)', marginTop: '1px' }}>{model.desc}</div>
                  </div>
                </button>
              );
            })}
          </div>
        </div>

        <div style={{ fontSize: '10px', color: 'var(--text-muted)', lineHeight: 1.5 }}>
          Free tiers are rate-limited — upgrade any time in your {provider.name} dashboard for higher limits.
        </div>
      </div>
    </div>
  );
};

// ═══════════════════════════════════════════════════════════════════════════════
// MAIN MODEL MANAGER MODAL — Completions (ungated) / Agents (Gumroad-gated)
// ═══════════════════════════════════════════════════════════════════════════════
export const ModelManager: FC = () => {
  const [store] = useStore();
  const [showSettings, setShowSettings] = useState(false);
  const [settingsTab, setSettingsTab] = useState<'ollama' | 'openrouter' | 'workspace'>('openrouter');

  // Sub-tab is store-controlled so other surfaces (the chat gate) can open the
  // popup directly on the Agents tab. Defaults to Completions; transient (not
  // persisted), so a fresh launch always starts on the ungated Completions pane.
  const subTab = store.modelManagerTab ?? 'completions';
  const setSubTab = (id: 'completions' | 'agents') => setStore({ modelManagerTab: id });

  const handleClose = () => {
    if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
      document.activeElement.blur();
    }
    setStore(prev => ({ modelManagerOpen: false, editorFocusToken: prev.editorFocusToken + 1 }));
  };

  if (!store.modelManagerOpen) return null;

  const statusSubtitle =
    store.activeBackendCategory === 'local'
      ? `Local · Ollama (${store.byokProvider === 'ollama' && store.byokModel ? store.byokModel : 'active'})`
      : store.inferenceMode === 'byok' && store.byokProvider
        ? `BYOK · ${BYOK_PROVIDERS.find(p => p.id === store.byokProvider)?.name ?? store.byokProvider} active`
        : store.inferenceMode === 'cloud'
          ? `Cloud Gateway · ${store.activeModel || 'active'}`
          : 'Configure your inference backend';

  return (
    <div
      onClick={handleClose}
      style={{
        position: 'absolute', inset: 0, background: 'rgba(0,0,0,.65)',
        display: 'flex', alignItems: 'center', justifyContent: 'center', zIndex: 100,
      }}
    >
      <div
        className="animate-fade-in"
        onClick={e => e.stopPropagation()}
        style={{
          width: '580px', maxHeight: '88vh', background: 'var(--matugen-on-secondary, #1d343c)',
          border: '1px solid var(--border-glass)', borderRadius: 'var(--radius-lg)',
          boxShadow: '0 20px 60px rgba(0,0,0,.7)', display: 'flex', flexDirection: 'column',
          overflow: 'hidden', backdropFilter: 'blur(20px)',
        }}
      >
        {/* Header */}
        <div style={{ padding: '14px 20px 12px', borderBottom: '1px solid var(--border-subtle)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <div style={{ width: 34, height: 34, borderRadius: 'var(--radius-sm)', background: PRIMARY, color: ON_PRIMARY, display: 'flex', alignItems: 'center', justifyContent: 'center' }}>
              <Cpu size={17} color={ON_PRIMARY} />
            </div>
            <div>
              <div style={{ fontWeight: 700, fontSize: '14px', color: 'var(--text-primary)' }}>Candy Agent</div>
              <div style={{ fontSize: '11px', color: 'var(--text-muted)' }}>{statusSubtitle}</div>
            </div>

            {/* The 'Completions/Agents' pill buttons moved right after 'Candy Agent' header text */}
            <div style={{
              display: 'inline-flex', gap: '2px', padding: '3px', borderRadius: '9999px',
              background: 'rgba(0,0,0,0.22)', border: '1px solid var(--border-subtle)',
              marginLeft: '8px',
            }}>
              {([['completions', 'Completions'], ['agents', 'Agents']] as const).map(([id, label]) => {
                const active = subTab === id && !showSettings;
                return (
                  <button
                    key={id}
                    type="button"
                    onClick={() => { setShowSettings(false); setSubTab(id); }}
                    style={{
                      padding: '4px 12px', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                      background: active ? PRIMARY : 'transparent',
                      color: active ? ON_PRIMARY : PRIMARY,
                      fontSize: '11px', fontWeight: 700, letterSpacing: '.01em',
                      transition: 'all .18s cubic-bezier(0.16, 1, 0.3, 1)',
                    }}
                  >
                    {label}
                  </button>
                );
              })}
            </div>
          </div>

          {/* Right header controls: Settings glyph toggle */}
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <button
              type="button"
              onClick={() => setShowSettings(!showSettings)}
              style={{
                background: showSettings ? PRIMARY : 'rgba(255,255,255,0.06)',
                color: showSettings ? ON_PRIMARY : 'var(--text-secondary)',
                border: '1px solid var(--border-subtle)',
                borderRadius: '6px',
                width: '30px',
                height: '30px',
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'center',
                cursor: 'pointer',
                transition: 'all 0.15s ease',
              }}
              title={showSettings ? 'Back to Model Selection' : 'Configure AI Parameters (Reasoning, Temperature, Sliders)'}
            >
              <Sliders size={15} />
            </button>
          </div>
        </div>

        {/* Sub-header navigation row */}
        <div style={{ padding: '12px 20px 0' }}>
          {showSettings ? (
            /* Settings Subtabs (Local / Cloud) */
            <div style={{
              display: 'flex', gap: '4px', padding: '4px', borderRadius: '9999px',
              background: 'rgba(0,0,0,0.22)', border: '1px solid var(--border-subtle)',
            }}>
              <button
                type="button"
                onClick={() => setSettingsTab('ollama')}
                style={{
                  flex: 1, padding: '7px 0', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                  background: settingsTab === 'ollama' ? PRIMARY : 'transparent',
                  color: settingsTab === 'ollama' ? ON_PRIMARY : PRIMARY,
                  fontSize: '12px', fontWeight: 700,
                  transition: 'all .18s ease',
                }}
              >
                Local Settings (Ollama)
              </button>
              <button
                type="button"
                onClick={() => setSettingsTab('openrouter')}
                style={{
                  flex: 1, padding: '7px 0', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                  background: settingsTab === 'openrouter' ? PRIMARY : 'transparent',
                  color: settingsTab === 'openrouter' ? ON_PRIMARY : PRIMARY,
                  fontSize: '12px', fontWeight: 700,
                  transition: 'all .18s ease',
                }}
              >
                Cloud Settings (OpenRouter)
              </button>
              <button
                type="button"
                onClick={() => setSettingsTab('workspace')}
                style={{
                  flex: 1, padding: '7px 0', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                  background: settingsTab === 'workspace' ? PRIMARY : 'transparent',
                  color: settingsTab === 'workspace' ? ON_PRIMARY : PRIMARY,
                  fontSize: '12px', fontWeight: 700,
                  transition: 'all .18s ease',
                }}
              >
                Workspace
              </button>
            </div>
          ) : (
            /* Main Local / Cloud Toggle */
            <div style={{
              display: 'flex', gap: '4px', padding: '4px', borderRadius: '9999px',
              background: 'rgba(0,0,0,0.22)', border: '1px solid var(--border-subtle)',
            }}>
              <button
                type="button"
                onClick={() => setStore({ activeBackendCategory: 'local' })}
                style={{
                  flex: 1, padding: '7px 0', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                  background: store.activeBackendCategory === 'local' ? PRIMARY : 'transparent',
                  color: store.activeBackendCategory === 'local' ? ON_PRIMARY : PRIMARY,
                  fontSize: '12px', fontWeight: 700, letterSpacing: '.01em',
                  transition: 'all .18s cubic-bezier(0.16, 1, 0.3, 1)',
                }}
              >
                Local (Ollama)
              </button>
              <button
                type="button"
                onClick={() => setStore({ activeBackendCategory: 'cloud' })}
                style={{
                  flex: 1, padding: '7px 0', borderRadius: '9999px', border: 'none', cursor: 'pointer',
                  background: store.activeBackendCategory === 'cloud' ? PRIMARY : 'transparent',
                  color: store.activeBackendCategory === 'cloud' ? ON_PRIMARY : PRIMARY,
                  fontSize: '12px', fontWeight: 700, letterSpacing: '.01em',
                  transition: 'all .18s cubic-bezier(0.16, 1, 0.3, 1)',
                }}
              >
                Cloud (OpenRouter)
              </button>
            </div>
          )}
        </div>

        {/* Content body */}
        <div style={{ flex: 1, overflowY: 'auto', padding: '16px 20px' }}>
          {showSettings ? (
            <AISettingsPanel tab={settingsTab} />
          ) : store.activeBackendCategory === 'local' ? (
            <OllamaModelView mode={subTab} />
          ) : (
            subTab === 'completions' ? <CompletionsTab /> : <CloudTab />
          )}
        </div>
      </div>
    </div>
  );
};
