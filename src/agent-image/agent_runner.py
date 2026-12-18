#!/usr/bin/env python3
"""
HyperClaw Autonomous Agent — JARVIS Mode v2
Multi-provider, auto-detecting, runs-anywhere autonomous agent.

Provider priority (auto-configured):
  1. Ollama (local, auto-selects model based on RAM)
  2. User-configured free APIs (Groq, Gemini, OpenRouter, etc.)
  3. Zero-config free APIs (OVHcloud — no key needed)
  4. User-configured paid APIs (OpenAI, Anthropic)
  5. Rule engine fallback (no LLM, handles basic tasks)

Supported free providers (no credit card required):
  Groq, Google Gemini, OpenRouter, Cohere, Cerebras, SambaNova, CLōD, OVHcloud

Runs on: Linux, macOS, Windows, Android (Termux) — any device with Python 3.8+
Zero external dependencies — pure Python stdlib.
"""
import os
import sys
import io
import re
import json
import time
import sqlite3
import signal
import platform
import subprocess
import traceback
import contextlib
import urllib.request
from datetime import datetime

# ═══ CONFIG ══════════════════════════════════════════════════════════════════

AGENT_ID   = os.environ.get("AGENT_ID",       "agent-unknown")
DB_PATH    = os.environ.get("HC_DB_PATH",      "/data/queue.db")
TEAM_FILE  = os.environ.get("TEAMS_JSON",      "/config/teams.json")
OLLAMA_URL = os.environ.get("OLLAMA_BASE_URL", "http://172.17.0.1:11434")
OLLAMA_MDL = os.environ.get("OLLAMA_MODEL",    "")  # auto-detect if empty
MAX_STEPS  = int(os.environ.get("MAX_REACT_STEPS", "10"))
WORKSPACE  = os.environ.get("WORKSPACE",       "/workspace/agent")

running = True

def signal_handler(sig, frame):
    global running
    print(f"[{AGENT_ID}] Signal {sig} — shutting down...", flush=True)
    running = False

signal.signal(signal.SIGTERM, signal_handler)
signal.signal(signal.SIGINT,  signal_handler)


# ═══ SYSTEM DETECTION ════════════════════════════════════════════════════════

def detect_system():
    ram = _get_ram_gb()
    info = {
        "os":         platform.system().lower(),
        "arch":       platform.machine(),
        "cpu_cores":  os.cpu_count() or 1,
        "ram_gb":     ram,
        "has_gpu":    _has_gpu(),
        "has_docker": _cmd_exists("docker"),
        "has_ollama": _check_ollama(),
        "is_mobile":  bool(os.environ.get("TERMUX_VERSION") or os.environ.get("ANDROID_ROOT")),
    }
    return info

def _get_ram_gb():
    # Linux / Android (Termux)
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    return round(int(line.split()[1]) / 1048576, 1)
    except (FileNotFoundError, PermissionError):
        pass
    # macOS
    try:
        r = subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True, timeout=5)
        if r.returncode == 0:
            return round(int(r.stdout.strip()) / (1024**3), 1)
    except Exception:
        pass
    # Windows
    try:
        r = subprocess.run(
            ["powershell", "-Command", "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"],
            capture_output=True, text=True, timeout=10,
        )
        if r.returncode == 0 and r.stdout.strip().isdigit():
            return round(int(r.stdout.strip()) / (1024**3), 1)
    except Exception:
        pass
    return 1.0

def _has_gpu():
    try:
        r = subprocess.run(["nvidia-smi"], capture_output=True, timeout=5)
        return r.returncode == 0
    except Exception:
        return False

def _cmd_exists(cmd):
    try:
        r = subprocess.run(["which", cmd], capture_output=True, timeout=5)
        if r.returncode == 0:
            return True
    except Exception:
        pass
    try:
        r = subprocess.run(["where", cmd], capture_output=True, timeout=5)
        return r.returncode == 0
    except Exception:
        return False

def _check_ollama():
    url = os.environ.get("OLLAMA_BASE_URL", "http://172.17.0.1:11434")
    for base in [url, "http://localhost:11434", "http://127.0.0.1:11434"]:
        try:
            req = urllib.request.Request(f"{base}/api/tags")
            with urllib.request.urlopen(req, timeout=3):
                return True
        except Exception:
            continue
    return False

def _pick_ollama_model(ram_gb, has_gpu):
    if has_gpu or ram_gb >= 16:
        return "qwen3:8b"
    if ram_gb >= 8:
        return "qwen3:4b"
    if ram_gb >= 4:
        return "qwen3:1.7b"
    if ram_gb >= 2:
        return "qwen3:0.6b"
    return None


# ═══ LLM PROVIDERS ═══════════════════════════════════════════════════════════

class OllamaProvider:
    def __init__(self, base_url, model):
        self.name = f"Ollama ({model})"
        self.base_url = base_url.rstrip("/")
        self.model = model

    def generate(self, prompt, system=None):
        body = {
            "model": self.model, "prompt": prompt, "stream": False,
            "options": {"temperature": 0.4, "num_predict": 1024},
        }
        if system:
            body["system"] = system
        req = urllib.request.Request(
            f"{self.base_url}/api/generate",
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=600) as resp:
            return json.loads(resp.read()).get("response", "")

    def test(self):
        try:
            r = self.generate("Reply: OK")
            return bool(r and "OK" in r)
        except Exception:
            return False


class OpenAICompatProvider:
    """Works with any OpenAI-compatible API: Groq, Gemini, OpenRouter, Cohere, Cerebras, etc."""

    def __init__(self, name, base_url, api_key, model):
        self.name = name
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.model = model

    def generate(self, prompt, system=None):
        messages = []
        if system:
            messages.append({"role": "system", "content": system})
        messages.append({"role": "user", "content": prompt})

        body = json.dumps({
            "model": self.model,
            "messages": messages,
            "temperature": 0.4,
            "max_tokens": 1024,
        }).encode()

        headers = {"Content-Type": "application/json"}
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"

        req = urllib.request.Request(
            f"{self.base_url}/chat/completions", data=body, headers=headers,
        )
        with urllib.request.urlopen(req, timeout=120) as resp:
            data = json.loads(resp.read())
            return data["choices"][0]["message"]["content"]

    def test(self):
        try:
            r = self.generate("Reply with exactly: OK")
            return bool(r and len(r) < 100)
        except Exception:
            return False


class AnthropicProvider:
    def __init__(self, api_key, model="claude-sonnet-4-20250514"):
        self.name = f"Anthropic ({model})"
        self.api_key = api_key
        self.model = model

    def generate(self, prompt, system=None):
        body = {
            "model": self.model,
            "max_tokens": 1024,
            "messages": [{"role": "user", "content": prompt}],
        }
        if system:
            body["system"] = system

        req = urllib.request.Request(
            "https://api.anthropic.com/v1/messages",
            data=json.dumps(body).encode(),
            headers={
                "Content-Type": "application/json",
                "x-api-key": self.api_key,
                "anthropic-version": "2023-06-01",
            },
        )
        with urllib.request.urlopen(req, timeout=120) as resp:
            data = json.loads(resp.read())
            return data["content"][0]["text"]

    def test(self):
        try:
            r = self.generate("Reply: OK")
            return bool(r)
        except Exception:
            return False


class ProviderChain:
    """Tries providers in order until one works. Remembers the last working one."""

    def __init__(self, providers):
        self.providers = providers
        self.active = None

    def generate(self, prompt, system=None):
        # Try the last working provider first
        if self.active:
            try:
                result = self.active.generate(prompt, system)
                if result:
                    return result
            except Exception:
                self.active = None

        # Try all providers in priority order
        for provider in self.providers:
            try:
                result = provider.generate(prompt, system)
                if result:
                    self.active = provider
                    print(f"[{AGENT_ID}] Using provider: {provider.name}", flush=True)
                    return result
            except Exception:
                continue

        return None

    def is_available(self):
        if self.active:
            return True
        for p in self.providers:
            if p.test():
                self.active = p
                return True
        return False

    def active_name(self):
        return self.active.name if self.active else "none"

    def provider_names(self):
        return [p.name for p in self.providers]

    def recheck(self):
        self.active = None
        return self.is_available()


# ═══ AUTO-CONFIGURATION ══════════════════════════════════════════════════════

# Free providers: (env_var, display_name, base_url, default_model)
FREE_PROVIDERS = [
    ("GROQ_API_KEY",       "Groq",       "https://api.groq.com/openai/v1",                          "llama-3.3-70b-versatile"),
    ("GEMINI_API_KEY",     "Gemini",      "https://generativelanguage.googleapis.com/v1beta/openai",  "gemini-2.0-flash"),
    ("OPENROUTER_API_KEY", "OpenRouter",  "https://openrouter.ai/api/v1",                            "meta-llama/llama-3.1-8b-instruct:free"),
    ("COHERE_API_KEY",     "Cohere",      "https://api.cohere.ai/compatibility/v1",                   "command-a"),
    ("CEREBRAS_API_KEY",   "Cerebras",    "https://api.cerebras.ai/v1",                               "llama-3.3-70b"),
    ("SAMBANOVA_API_KEY",  "SambaNova",   "https://api.sambanova.ai/v1",                              "Meta-Llama-3.1-8B-Instruct"),
    ("CLOD_API_KEY",       "CLōD",        "https://api.clod.io/v1",                                   "gemma-4-31b-it"),
]

# Zero-config providers (no API key needed at all)
ZERO_CONFIG_PROVIDERS = [
    ("OVHcloud", "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1", "Qwen/Qwen3.5-32B-A3B"),
]


def auto_configure(sys_info):
    providers = []

    # 1. Local Ollama (if available and system can handle it)
    if sys_info["has_ollama"]:
        model = OLLAMA_MDL or _pick_ollama_model(sys_info["ram_gb"], sys_info["has_gpu"])
        if model:
            ollama_base = OLLAMA_URL
            for url in [OLLAMA_URL, "http://localhost:11434", "http://127.0.0.1:11434"]:
                try:
                    req = urllib.request.Request(f"{url}/api/tags")
                    with urllib.request.urlopen(req, timeout=3):
                        ollama_base = url
                        break
                except Exception:
                    continue
            providers.append(OllamaProvider(ollama_base, model))

    # 2. Free-tier providers (user has set free API keys)
    for env_key, name, base_url, model in FREE_PROVIDERS:
        key = os.environ.get(env_key, "")
        if key:
            providers.append(OpenAICompatProvider(name, base_url, key, model))

    # 3. Zero-config free providers (no key needed — always in the chain)
    for name, base_url, model in ZERO_CONFIG_PROVIDERS:
        providers.append(OpenAICompatProvider(name, base_url, None, model))

    # 4. Paid providers (user has set paid API keys)
    oai_key = os.environ.get("OPENAI_API_KEY", "")
    if oai_key:
        providers.append(OpenAICompatProvider(
            "OpenAI", "https://api.openai.com/v1", oai_key, "gpt-4o-mini"))

    anthropic_key = os.environ.get("ANTHROPIC_API_KEY", "")
    if anthropic_key:
        providers.append(AnthropicProvider(anthropic_key))

    return ProviderChain(providers)


# ═══ DATABASE ════════════════════════════════════════════════════════════════

def get_db():
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    return conn

def load_agent_config():
    if not os.path.exists(TEAM_FILE):
        return {}
    with open(TEAM_FILE) as f:
        data = json.load(f)
    for team in data.get("teams", []):
        for agent in team.get("agents", []):
            if agent["id"] == AGENT_ID:
                return agent
    return {}


# ═══ PERSISTENT MEMORY ═══════════════════════════════════════════════════════

class Memory:
    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        self.conn.execute("""
            CREATE TABLE IF NOT EXISTS agent_memory (
                agent_id TEXT NOT NULL, key TEXT NOT NULL,
                value TEXT NOT NULL, ts TEXT DEFAULT (datetime('now')),
                PRIMARY KEY (agent_id, key))""")
        self.conn.commit()

    def remember(self, key, value):
        self.conn.execute(
            "INSERT OR REPLACE INTO agent_memory(agent_id,key,value) VALUES(?,?,?)",
            (self.agent_id, key, value))
        self.conn.commit()
        return f"Stored: {key}"

    def recall(self, key):
        row = self.conn.execute(
            "SELECT value FROM agent_memory WHERE agent_id=? AND key=?",
            (self.agent_id, key)).fetchone()
        return row["value"] if row else None

    def recall_all(self):
        rows = self.conn.execute(
            "SELECT key,value FROM agent_memory WHERE agent_id=? ORDER BY ts DESC LIMIT 20",
            (self.agent_id,)).fetchall()
        return {r["key"]: r["value"] for r in rows}

    def forget(self, key):
        self.conn.execute(
            "DELETE FROM agent_memory WHERE agent_id=? AND key=?",
            (self.agent_id, key))
        self.conn.commit()
        return f"Forgot: {key}"


# ═══ TOOLS ═══════════════════════════════════════════════════════════════════

class ToolRegistry:
    def __init__(self):
        self._tools = {}

    def register(self, name, description, fn):
        self._tools[name] = {"desc": description, "fn": fn}

    def execute(self, name, input_str):
        tool = self._tools.get(name)
        if not tool:
            return f"Unknown tool: {name}. Available: {', '.join(self._tools)}"
        try:
            return str(tool["fn"](input_str))[:4000]
        except Exception as e:
            return f"Tool error ({name}): {e}"

    def describe(self):
        return "\n".join(f"  {n}: {t['desc']}" for n, t in self._tools.items())

    def names(self):
        return list(self._tools.keys())


def build_tools(conn, memory):
    tools = ToolRegistry()

    def tool_shell(cmd):
        cwd = WORKSPACE if os.path.isdir(WORKSPACE) else "."
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=30, cwd=cwd)
        out = (r.stdout + r.stderr).strip()
        return f"[exit {r.returncode}]\n{out}" if out else f"[exit {r.returncode}] (no output)"

    def tool_read(path):
        with open(path.strip()) as f:
            return f.read()[:5000]

    def tool_write(s):
        path, _, content = s.partition("|")
        if not content:
            return "Format: filepath|content"
        os.makedirs(os.path.dirname(path.strip()) or ".", exist_ok=True)
        with open(path.strip(), "w") as f:
            f.write(content)
        return f"Wrote {len(content)} bytes to {path.strip()}"

    def tool_python(code):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            exec(code, {"__builtins__": __builtins__}, {})
        out = buf.getvalue()
        return out[:3000] if out else "(executed, no output)"

    def tool_http(url):
        req = urllib.request.Request(url.strip(), headers={"User-Agent": "HyperClaw/2.0"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.read().decode("utf-8", errors="replace")[:5000]

    def tool_remember(s):
        k, _, v = s.partition("|")
        return "Format: key|value" if not v else memory.remember(k.strip(), v.strip())

    def tool_recall(key):
        val = memory.recall(key.strip())
        return val if val else f"No memory for '{key.strip()}'"

    def tool_recall_all(_):
        m = memory.recall_all()
        return "\n".join(f"  {k}: {v}" for k, v in m.items()) if m else "(empty memory)"

    def tool_delegate(s):
        parts = s.split("|", 2)
        if len(parts) < 3:
            return "Format: agent_id|task_type|payload"
        to_a, tt, pl = (p.strip() for p in parts)
        conn.execute(
            "INSERT INTO message_queue(from_agent,to_agent,task_type,payload) VALUES(?,?,?,?)",
            (AGENT_ID, to_a, tt, pl))
        conn.commit()
        return f"Delegated {tt} to {to_a}"

    def tool_agents(_):
        rows = conn.execute("SELECT id,name,status,last_seen FROM agents ORDER BY id").fetchall()
        return "\n".join(
            f"  {r['id']}: {r['name']} [{r['status']}] (seen: {r['last_seen'] or 'never'})" for r in rows)

    def tool_queue(_):
        rows = conn.execute(
            "SELECT id,from_agent,to_agent,task_type,status FROM message_queue ORDER BY id DESC LIMIT 10"
        ).fetchall()
        return "\n".join(
            f"  #{r['id']} {r['from_agent']}>{r['to_agent']} [{r['task_type']}] {r['status']}"
            for r in rows) if rows else "(queue empty)"

    tools.register("shell",       "Run a shell command. Input: the command.", tool_shell)
    tools.register("read_file",   "Read a file. Input: file path.", tool_read)
    tools.register("write_file",  "Write a file. Input: filepath|content", tool_write)
    tools.register("python",      "Execute Python code. Input: python code.", tool_python)
    tools.register("http_get",    "HTTP GET a URL. Input: the URL.", tool_http)
    tools.register("remember",    "Save to persistent memory. Input: key|value", tool_remember)
    tools.register("recall",      "Recall memory by key. Input: the key.", tool_recall)
    tools.register("recall_all",  "List all memories. Input: ignored.", tool_recall_all)
    tools.register("delegate",    "Send task to another agent. Input: agent_id|task_type|payload", tool_delegate)
    tools.register("list_agents", "Show all agents. Input: ignored.", tool_agents)
    tools.register("list_queue",  "Show recent queue. Input: ignored.", tool_queue)
    tools.register("finish",      "Return final answer. Input: the answer.", lambda x: x)
    return tools


# ═══ RULE ENGINE (Offline Fallback) ══════════════════════════════════════════

CODE_TEMPLATES = {
    "hello world": 'print("Hello, World!")',
    "fibonacci": "def fib(n):\n    a,b=0,1\n    for _ in range(n): yield a; a,b=b,a+b\nfor x in fib(10): print(x)",
    "factorial": "def fact(n): return 1 if n<=1 else n*fact(n-1)\nfor i in range(10): print(f'{i}!={fact(i)}')",
    "sort": "d=[38,27,43,3,9,82,10]\nprint('Before:',d)\nd.sort()\nprint('After:',d)",
    "reverse": 'print("HyperClaw"[::-1])',
    "prime": "def ip(n):\n  if n<2: return False\n  for i in range(2,int(n**.5)+1):\n    if n%i==0: return False\n  return True\nprint([n for n in range(100) if ip(n)])",
    "http server": "from http.server import HTTPServer,SimpleHTTPRequestHandler\nHTTPServer(('0.0.0.0',8080),SimpleHTTPRequestHandler).serve_forever()",
    "read csv": "import csv\nwith open('data.csv') as f:\n  for row in csv.DictReader(f): print(row)",
    "json parse": "import json\ndata=json.loads('{\"name\":\"HyperClaw\",\"version\":\"2.0\"}')\nprint(json.dumps(data,indent=2))",
}


class RuleEngine:
    def can_handle(self, tt, payload):
        if tt in ("echo", "shell", "read_file", "write_file", "http", "delegate"):
            return True
        if tt == "code":
            return any(k in payload.lower() for k in CODE_TEMPLATES)
        return False

    def handle(self, tt, payload, tools):
        if tt == "echo":
            return f"ECHO: {payload}"
        if tt == "shell":
            return tools.execute("shell", payload)
        if tt == "read_file":
            return tools.execute("read_file", payload)
        if tt == "write_file":
            return tools.execute("write_file", payload)
        if tt == "http":
            return tools.execute("http_get", payload)
        if tt == "delegate":
            return tools.execute("delegate", payload)
        if tt == "code":
            for pattern, template in CODE_TEMPLATES.items():
                if pattern in payload.lower():
                    return f"# Rule engine (no LLM)\n# Task: {payload}\n\n{template}"
        return None


# ═══ AUTONOMOUS AGENT ════════════════════════════════════════════════════════

class AutonomousAgent:
    def __init__(self, agent_id, conn, config):
        self.agent_id = agent_id
        self.conn = conn
        self.config = config
        self.memory = Memory(conn, agent_id)
        self.tools = build_tools(conn, self.memory)
        self.rules = RuleEngine()
        self.chain = None
        self.role = config.get("role", "general")

    def boot(self, sys_info):
        print(f"[{self.agent_id}] Role: {self.role}", flush=True)
        print(f"[{self.agent_id}] System: {sys_info['os']} {sys_info['arch']} | "
              f"RAM: {sys_info['ram_gb']}GB | CPU: {sys_info['cpu_cores']} cores | "
              f"GPU: {'yes' if sys_info['has_gpu'] else 'no'} | "
              f"Mobile: {'yes' if sys_info['is_mobile'] else 'no'}", flush=True)

        self.chain = auto_configure(sys_info)
        has_llm = self.chain.is_available()

        mode = "AUTONOMOUS" if has_llm else "OFFLINE (rule engine only)"
        active = self.chain.active_name() if has_llm else "none"
        fallbacks = " → ".join(self.chain.provider_names())

        print(f"[{self.agent_id}] Mode: {mode}", flush=True)
        print(f"[{self.agent_id}] Active provider: {active}", flush=True)
        print(f"[{self.agent_id}] Fallback chain: {fallbacks}", flush=True)

        self.memory.remember("_boot_time", datetime.now().isoformat())
        self.memory.remember("_mode", mode)
        self.memory.remember("_provider", active)

    def process(self, task_type, payload):
        if self.rules.can_handle(task_type, payload):
            result = self.rules.handle(task_type, payload, self.tools)
            if result is not None:
                return result

        if self.chain and self.chain.is_available():
            return self._react(task_type, payload)

        return self._offline_fallback(task_type, payload)

    def _react(self, task_type, payload):
        tools_desc = self.tools.describe()
        memories = self.memory.recall_all()
        mem_lines = "\n".join(f"  {k}: {v}" for k, v in memories.items() if not k.startswith("_"))

        system = f"""You are {self.agent_id}, an autonomous AI agent in the HyperClaw system.
Role: {self.role}
You think step-by-step and use tools to solve tasks.

AVAILABLE TOOLS:
{tools_desc}

YOUR MEMORIES:
{mem_lines or '  (none)'}

RESPONSE FORMAT — reply with exactly one JSON object per step:
{{"thought": "your reasoning", "action": "tool_name", "action_input": "input for the tool"}}

When done, use action "finish" with your final answer as action_input.
Think carefully. Use tools to gather info before answering. Be concise."""

        history = f"Task [{task_type}]: {payload}"

        for step in range(1, MAX_STEPS + 1):
            prompt = f"{history}\n\nStep {step} — respond with JSON:"
            raw = self.chain.generate(prompt, system=system)

            if not raw:
                return self._offline_fallback(task_type, payload)

            parsed = self._parse(raw)
            if not parsed:
                history += f"\nStep {step}: {raw[:200]}"
                continue

            thought, action, action_input = parsed
            print(f"[{self.agent_id}] Step {step}: think='{thought[:60]}' act={action}", flush=True)

            if action == "finish":
                return action_input

            observation = self.tools.execute(action, action_input)
            history += (
                f"\nStep {step}: Thought: {thought}\n"
                f"Action: {action}({action_input})\n"
                f"Observation: {observation[:800]}"
            )

        return f"Reached {MAX_STEPS} steps without finishing."

    def _parse(self, raw):
        try:
            s, e = raw.find("{"), raw.rfind("}") + 1
            if s >= 0 and e > s:
                o = json.loads(raw[s:e])
                return o.get("thought", ""), o.get("action", "finish"), o.get("action_input", "")
        except (json.JSONDecodeError, ValueError):
            pass
        a = re.search(r'"action"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
        if a:
            t = re.search(r'"thought"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
            i = re.search(r'"action_input"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
            return (t.group(1) if t else "", a.group(1), i.group(1) if i else "")
        return None

    def _offline_fallback(self, tt, payload):
        return (
            f"[OFFLINE] Task: {tt}\n"
            f"No LLM provider available. Set an API key to enable autonomous mode:\n"
            f"  Free (no credit card): GROQ_API_KEY, GEMINI_API_KEY, OPENROUTER_API_KEY\n"
            f"  Local: Install Ollama (ollama.com) and run: ollama pull qwen3:1.7b\n"
            f"Payload stored: {payload[:300]}"
        )

    def proactive_check(self):
        if self.chain and not self.chain.active:
            if self.chain.recheck():
                print(f"[{self.agent_id}] Provider online: {self.chain.active_name()}", flush=True)
                self.memory.remember("_provider", self.chain.active_name())

        stale = self.conn.execute(
            """SELECT id FROM message_queue
               WHERE to_agent=? AND status='processing'
               AND updated_at < datetime('now','-5 minutes')""",
            (self.agent_id,)).fetchall()
        for t in stale:
            self.conn.execute(
                "UPDATE message_queue SET status='pending',updated_at=datetime('now') WHERE id=?",
                (t["id"],))

        retryable = self.conn.execute(
            """SELECT id FROM message_queue
               WHERE to_agent=? AND status='failed' AND retries<3""",
            (self.agent_id,)).fetchall()
        for t in retryable:
            self.conn.execute(
                "UPDATE message_queue SET status='pending',updated_at=datetime('now') WHERE id=?",
                (t["id"],))

        if stale or retryable:
            self.conn.commit()
            if stale:
                print(f"[{self.agent_id}] Reset {len(stale)} stale tasks", flush=True)
            if retryable:
                print(f"[{self.agent_id}] Retrying {len(retryable)} failed tasks", flush=True)


# ═══ MAIN LOOP ═══════════════════════════════════════════════════════════════

def heartbeat(conn):
    try:
        conn.execute(
            "UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?",
            (AGENT_ID,))
        conn.commit()
    except Exception as e:
        print(f"[{AGENT_ID}] Heartbeat error: {e}", flush=True)


def fetch_pending(conn):
    return conn.execute(
        """SELECT id,from_agent,task_type,payload,priority
           FROM message_queue WHERE to_agent=? AND status='pending'
           ORDER BY priority DESC,id ASC LIMIT 5""",
        (AGENT_ID,)).fetchall()


def process_task(conn, agent, task):
    task_id = task["id"]
    print(f"\n[{AGENT_ID}] ▶ Task #{task_id} | type={task['task_type']}", flush=True)
    try:
        conn.execute(
            "UPDATE message_queue SET status='processing',updated_at=datetime('now') WHERE id=?",
            (task_id,))
        conn.commit()

        result = agent.process(task["task_type"], task["payload"])
        print(f"[{AGENT_ID}] ✔ Task #{task_id} done", flush=True)

        conn.execute(
            "UPDATE message_queue SET status='done',payload=?,updated_at=datetime('now') WHERE id=?",
            (result[:4000], task_id))
        conn.commit()
    except Exception as e:
        print(f"[{AGENT_ID}] ✘ Task #{task_id} FAILED: {e}", flush=True)
        conn.execute(
            """UPDATE message_queue SET status='failed',error_msg=?,
               retries=retries+1,updated_at=datetime('now') WHERE id=?""",
            (traceback.format_exc()[:500], task_id))
        conn.commit()


def main():
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)
    print(f"[{AGENT_ID}] HyperClaw Autonomous Agent — JARVIS v2", flush=True)
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)

    sys_info = detect_system()
    config = load_agent_config()
    conn = get_db()

    conn.execute(
        "UPDATE agents SET status='booting',last_seen=datetime('now') WHERE id=?",
        (AGENT_ID,))
    conn.commit()

    agent = AutonomousAgent(AGENT_ID, conn, config)
    agent.boot(sys_info)

    conn.execute(
        "UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?",
        (AGENT_ID,))
    conn.commit()

    tick = 0
    while running:
        for task in fetch_pending(conn):
            if not running:
                break
            process_task(conn, agent, task)

        tick += 1
        if tick % 30 == 0:
            heartbeat(conn)
        if tick % 60 == 0:
            agent.proactive_check()

        time.sleep(1)

    conn.execute("UPDATE agents SET status='stopped' WHERE id=?", (AGENT_ID,))
    conn.commit()
    conn.close()
    print(f"[{AGENT_ID}] Stopped cleanly.", flush=True)


if __name__ == "__main__":
    main()
