#!/usr/bin/env python3
"""
HyperClaw Autonomous Agent — JARVIS Mode v3
Multi-provider, auto-detecting, self-improving, runs-anywhere autonomous agent.

Features:
  - Multi-provider fallback (Ollama → free APIs → paid APIs → offline)
  - System auto-detection (RAM/CPU/GPU/OS → auto-picks model)
  - Self-improving skills (learns tools from experience)
  - FTS5 full-text conversation search
  - Command approval gate (blocks dangerous commands)
  - Scheduled tasks (cron-like recurring jobs)
  - Context compression (summarizes long histories)
  - 21 built-in tools
  - Rule engine offline fallback

Runs on: Linux, macOS, Windows, Android (Termux) — any device with Python 3.8+
Zero external dependencies — pure Python stdlib.
"""
import os
import sys
import io
import re
import json
import time
import glob as globmod
import sqlite3
import signal
import platform
import subprocess
import traceback
import contextlib
import urllib.request
import urllib.parse
from datetime import datetime

# ═══ CONFIG ══════════════════════════════════════════════════════════════════

AGENT_ID   = os.environ.get("AGENT_ID",       "agent-unknown")
DB_PATH    = os.environ.get("HC_DB_PATH",      "/data/queue.db")
TEAM_FILE  = os.environ.get("TEAMS_JSON",      "/config/teams.json")
OLLAMA_URL = os.environ.get("OLLAMA_BASE_URL", "http://172.17.0.1:11434")
OLLAMA_MDL = os.environ.get("OLLAMA_MODEL",    "")
MAX_STEPS  = int(os.environ.get("MAX_REACT_STEPS", "12"))
WORKSPACE  = os.environ.get("WORKSPACE",       "/workspace/agent")

running = True

def signal_handler(sig, frame):
    global running
    running = False

signal.signal(signal.SIGTERM, signal_handler)
signal.signal(signal.SIGINT,  signal_handler)


# ═══ SYSTEM DETECTION ════════════════════════════════════════════════════════

def detect_system():
    return {
        "os":        platform.system().lower(),
        "arch":      platform.machine(),
        "cpu_cores": os.cpu_count() or 1,
        "ram_gb":    _get_ram_gb(),
        "has_gpu":   _has_gpu(),
        "has_docker": _cmd_exists("docker"),
        "has_ollama": _check_ollama(),
        "is_mobile": bool(os.environ.get("TERMUX_VERSION") or os.environ.get("ANDROID_ROOT")),
    }

def _get_ram_gb():
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    return round(int(line.split()[1]) / 1048576, 1)
    except Exception: pass
    try:
        r = subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True, timeout=5)
        if r.returncode == 0: return round(int(r.stdout.strip()) / (1024**3), 1)
    except Exception: pass
    try:
        r = subprocess.run(["powershell", "-Command",
            "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"],
            capture_output=True, text=True, timeout=10)
        if r.returncode == 0 and r.stdout.strip().isdigit():
            return round(int(r.stdout.strip()) / (1024**3), 1)
    except Exception: pass
    return 1.0

def _has_gpu():
    try: return subprocess.run(["nvidia-smi"], capture_output=True, timeout=5).returncode == 0
    except Exception: return False

def _cmd_exists(cmd):
    for c in [["which", cmd], ["where", cmd]]:
        try:
            if subprocess.run(c, capture_output=True, timeout=5).returncode == 0: return True
        except Exception: pass
    return False

def _check_ollama():
    for base in [OLLAMA_URL, "http://localhost:11434", "http://127.0.0.1:11434"]:
        try:
            with urllib.request.urlopen(urllib.request.Request(f"{base}/api/tags"), timeout=3): return True
        except Exception: continue
    return False

def _pick_ollama_model(ram_gb, has_gpu):
    if has_gpu or ram_gb >= 16: return "qwen3:8b"
    if ram_gb >= 8:  return "qwen3:4b"
    if ram_gb >= 4:  return "qwen3:1.7b"
    if ram_gb >= 2:  return "qwen3:0.6b"
    return None


# ═══ LLM PROVIDERS ═══════════════════════════════════════════════════════════

class OllamaProvider:
    def __init__(self, base_url, model):
        self.name = f"Ollama ({model})"
        self.base_url = base_url.rstrip("/")
        self.model = model

    def generate(self, prompt, system=None):
        body = {"model": self.model, "prompt": prompt, "stream": False,
                "options": {"temperature": 0.4, "num_predict": 1024}}
        if system: body["system"] = system
        req = urllib.request.Request(f"{self.base_url}/api/generate",
            data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=600) as resp:
            return json.loads(resp.read()).get("response", "")

    def test(self):
        try: return "OK" in self.generate("Reply: OK")
        except Exception: return False


class OpenAICompatProvider:
    def __init__(self, name, base_url, api_key, model):
        self.name = name
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.model = model

    def generate(self, prompt, system=None):
        msgs = []
        if system: msgs.append({"role": "system", "content": system})
        msgs.append({"role": "user", "content": prompt})
        body = json.dumps({"model": self.model, "messages": msgs,
                           "temperature": 0.4, "max_tokens": 1024}).encode()
        headers = {"Content-Type": "application/json"}
        if self.api_key: headers["Authorization"] = f"Bearer {self.api_key}"
        req = urllib.request.Request(f"{self.base_url}/chat/completions",
                                    data=body, headers=headers)
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.loads(resp.read())["choices"][0]["message"]["content"]

    def test(self):
        try: r = self.generate("Reply with exactly: OK"); return bool(r and len(r) < 100)
        except Exception: return False


class AnthropicProvider:
    def __init__(self, api_key, model="claude-sonnet-4-20250514"):
        self.name = f"Anthropic ({model})"
        self.api_key = api_key
        self.model = model

    def generate(self, prompt, system=None):
        body = {"model": self.model, "max_tokens": 1024,
                "messages": [{"role": "user", "content": prompt}]}
        if system: body["system"] = system
        req = urllib.request.Request("https://api.anthropic.com/v1/messages",
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json", "x-api-key": self.api_key,
                     "anthropic-version": "2023-06-01"})
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.loads(resp.read())["content"][0]["text"]

    def test(self):
        try: return bool(self.generate("Reply: OK"))
        except Exception: return False


class ProviderChain:
    def __init__(self, providers):
        self.providers = providers
        self.active = None

    def generate(self, prompt, system=None):
        if self.active:
            try:
                r = self.active.generate(prompt, system)
                if r: return r
            except Exception: self.active = None
        for p in self.providers:
            try:
                r = p.generate(prompt, system)
                if r:
                    self.active = p
                    return r
            except Exception: continue
        return None

    def is_available(self):
        if self.active: return True
        for p in self.providers:
            if p.test(): self.active = p; return True
        return False

    def active_name(self):
        return self.active.name if self.active else "none"

    def provider_names(self):
        return [p.name for p in self.providers]

    def recheck(self):
        self.active = None
        return self.is_available()


FREE_PROVIDERS = [
    ("GROQ_API_KEY",       "Groq",       "https://api.groq.com/openai/v1",                          "llama-3.3-70b-versatile"),
    ("GEMINI_API_KEY",     "Gemini",      "https://generativelanguage.googleapis.com/v1beta/openai",  "gemini-2.0-flash"),
    ("OPENROUTER_API_KEY", "OpenRouter",  "https://openrouter.ai/api/v1",                            "meta-llama/llama-3.1-8b-instruct:free"),
    ("COHERE_API_KEY",     "Cohere",      "https://api.cohere.ai/compatibility/v1",                   "command-a"),
    ("CEREBRAS_API_KEY",   "Cerebras",    "https://api.cerebras.ai/v1",                               "llama-3.3-70b"),
    ("SAMBANOVA_API_KEY",  "SambaNova",   "https://api.sambanova.ai/v1",                              "Meta-Llama-3.1-8B-Instruct"),
    ("CLOD_API_KEY",       "CLōD",        "https://api.clod.io/v1",                                   "gemma-4-31b-it"),
]

ZERO_CONFIG_PROVIDERS = [
    ("OVHcloud", "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1", "Qwen/Qwen3.5-32B-A3B"),
]


def auto_configure(sys_info):
    providers = []
    if sys_info["has_ollama"]:
        model = OLLAMA_MDL or _pick_ollama_model(sys_info["ram_gb"], sys_info["has_gpu"])
        if model:
            base = OLLAMA_URL
            for url in [OLLAMA_URL, "http://localhost:11434", "http://127.0.0.1:11434"]:
                try:
                    with urllib.request.urlopen(urllib.request.Request(f"{url}/api/tags"), timeout=3):
                        base = url; break
                except Exception: continue
            providers.append(OllamaProvider(base, model))
    for env_key, name, base_url, model in FREE_PROVIDERS:
        key = os.environ.get(env_key, "")
        if key: providers.append(OpenAICompatProvider(name, base_url, key, model))
    for name, base_url, model in ZERO_CONFIG_PROVIDERS:
        providers.append(OpenAICompatProvider(name, base_url, None, model))
    oai = os.environ.get("OPENAI_API_KEY", "")
    if oai: providers.append(OpenAICompatProvider("OpenAI", "https://api.openai.com/v1", oai, "gpt-4o-mini"))
    ant = os.environ.get("ANTHROPIC_API_KEY", "")
    if ant: providers.append(AnthropicProvider(ant))
    return ProviderChain(providers)


# ═══ DATABASE ════════════════════════════════════════════════════════════════

def get_db():
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    return conn

def load_agent_config():
    if not os.path.exists(TEAM_FILE): return {}
    with open(TEAM_FILE) as f: data = json.load(f)
    for team in data.get("teams", []):
        for agent in team.get("agents", []):
            if agent["id"] == AGENT_ID: return agent
    return {}


# ═══ PERSISTENT MEMORY + FTS5 SEARCH ════════════════════════════════════════

class Memory:
    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        conn.execute("""CREATE TABLE IF NOT EXISTS agent_memory (
            agent_id TEXT NOT NULL, key TEXT NOT NULL,
            value TEXT NOT NULL, ts TEXT DEFAULT (datetime('now')),
            PRIMARY KEY (agent_id, key))""")
        conn.execute("""CREATE TABLE IF NOT EXISTS task_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agent_id TEXT, task_type TEXT, payload TEXT,
            result TEXT, steps INTEGER DEFAULT 0,
            ts TEXT DEFAULT (datetime('now')))""")
        self._init_fts()
        conn.commit()

    def _init_fts(self):
        try:
            self.conn.execute("""CREATE VIRTUAL TABLE IF NOT EXISTS task_history_fts
                USING fts5(payload, result, content='task_history', content_rowid='id')""")
            self.has_fts = True
        except Exception:
            self.has_fts = False

    def remember(self, key, value):
        self.conn.execute("INSERT OR REPLACE INTO agent_memory(agent_id,key,value) VALUES(?,?,?)",
                          (self.agent_id, key, value))
        self.conn.commit()
        return f"Stored: {key}"

    def recall(self, key):
        row = self.conn.execute("SELECT value FROM agent_memory WHERE agent_id=? AND key=?",
                                (self.agent_id, key)).fetchone()
        return row["value"] if row else None

    def recall_all(self):
        rows = self.conn.execute("SELECT key,value FROM agent_memory WHERE agent_id=? ORDER BY ts DESC LIMIT 20",
                                 (self.agent_id,)).fetchall()
        return {r["key"]: r["value"] for r in rows}

    def forget(self, key):
        self.conn.execute("DELETE FROM agent_memory WHERE agent_id=? AND key=?", (self.agent_id, key))
        self.conn.commit()
        return f"Forgot: {key}"

    def log_task(self, task_type, payload, result, steps):
        cur = self.conn.execute(
            "INSERT INTO task_history(agent_id,task_type,payload,result,steps) VALUES(?,?,?,?,?)",
            (self.agent_id, task_type, payload[:2000], result[:2000], steps))
        if self.has_fts:
            try:
                self.conn.execute("INSERT INTO task_history_fts(rowid,payload,result) VALUES(?,?,?)",
                                  (cur.lastrowid, payload[:2000], result[:2000]))
            except Exception: pass
        self.conn.commit()

    def search(self, query, limit=5):
        if self.has_fts:
            try:
                rows = self.conn.execute(
                    """SELECT h.task_type, h.payload, h.result, h.ts
                       FROM task_history_fts f JOIN task_history h ON f.rowid = h.id
                       WHERE task_history_fts MATCH ? AND h.agent_id=?
                       ORDER BY rank LIMIT ?""",
                    (query, self.agent_id, limit)).fetchall()
                return [{"type": r["task_type"], "payload": r["payload"][:200],
                         "result": r["result"][:200], "when": r["ts"]} for r in rows]
            except Exception: pass
        rows = self.conn.execute(
            """SELECT task_type,payload,result,ts FROM task_history
               WHERE agent_id=? AND (payload LIKE ? OR result LIKE ?)
               ORDER BY ts DESC LIMIT ?""",
            (self.agent_id, f"%{query}%", f"%{query}%", limit)).fetchall()
        return [{"type": r["task_type"], "payload": r["payload"][:200],
                 "result": r["result"][:200], "when": r["ts"]} for r in rows]


# ═══ APPROVAL GATE ═══════════════════════════════════════════════════════════

DANGEROUS_PATTERNS = [
    r"rm\s+(-[rf]+\s+)?[/~]", r"rm\s+-[rf]+\s+\*", r"mkfs\b", r"dd\s+if=",
    r">\s*/dev/sd", r"chmod\s+(-R\s+)?777\s+/", r"shutdown", r"reboot",
    r"halt\b", r"poweroff", r":\(\)\{.*\}", r"fork\s*bomb",
    r"DROP\s+(TABLE|DATABASE)", r"DELETE\s+FROM\s+\w+\s*;?\s*$",
    r"TRUNCATE\s+TABLE", r"curl.*\|\s*(ba)?sh", r"wget.*\|\s*(ba)?sh",
    r"python.*-c.*import\s+os.*system", r"eval\s*\(.*input",
]

DANGEROUS_RE = [re.compile(p, re.IGNORECASE) for p in DANGEROUS_PATTERNS]


def is_dangerous(cmd):
    for pattern in DANGEROUS_RE:
        if pattern.search(cmd):
            return True
    return False


# ═══ SKILL ENGINE (Self-Improving) ═══════════════════════════════════════════

class SkillEngine:
    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        conn.execute("""CREATE TABLE IF NOT EXISTS agent_skills (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agent_id TEXT NOT NULL,
            name TEXT NOT NULL,
            description TEXT NOT NULL,
            steps TEXT NOT NULL,
            use_count INTEGER DEFAULT 0,
            success_count INTEGER DEFAULT 0,
            created_at TEXT DEFAULT (datetime('now')),
            updated_at TEXT DEFAULT (datetime('now')),
            UNIQUE(agent_id, name))""")
        conn.commit()

    def save(self, name, description, steps):
        steps_json = json.dumps(steps)
        self.conn.execute(
            """INSERT OR REPLACE INTO agent_skills(agent_id,name,description,steps,updated_at)
               VALUES(?,?,?,?,datetime('now'))""",
            (self.agent_id, name, description, steps_json))
        self.conn.commit()
        return f"Skill saved: {name}"

    def find(self, query):
        rows = self.conn.execute(
            """SELECT name,description,steps,use_count,success_count FROM agent_skills
               WHERE agent_id=? AND (name LIKE ? OR description LIKE ?)
               ORDER BY success_count DESC LIMIT 3""",
            (self.agent_id, f"%{query}%", f"%{query}%")).fetchall()
        return [{"name": r["name"], "description": r["description"],
                 "steps": json.loads(r["steps"]),
                 "uses": r["use_count"], "successes": r["success_count"]} for r in rows]

    def list_all(self):
        rows = self.conn.execute(
            """SELECT name,description,use_count,success_count FROM agent_skills
               WHERE agent_id=? ORDER BY use_count DESC LIMIT 20""",
            (self.agent_id,)).fetchall()
        return [{"name": r["name"], "desc": r["description"],
                 "uses": r["use_count"], "ok": r["success_count"]} for r in rows]

    def record_use(self, name, success):
        self.conn.execute(
            """UPDATE agent_skills SET use_count=use_count+1,
               success_count=success_count+?, updated_at=datetime('now')
               WHERE agent_id=? AND name=?""",
            (1 if success else 0, self.agent_id, name))
        self.conn.commit()

    def update_steps(self, name, new_steps):
        self.conn.execute(
            "UPDATE agent_skills SET steps=?,updated_at=datetime('now') WHERE agent_id=? AND name=?",
            (json.dumps(new_steps), self.agent_id, name))
        self.conn.commit()


# ═══ SCHEDULER ═══════════════════════════════════════════════════════════════

class Scheduler:
    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        conn.execute("""CREATE TABLE IF NOT EXISTS scheduled_tasks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agent_id TEXT NOT NULL,
            name TEXT NOT NULL,
            task_type TEXT NOT NULL,
            payload TEXT NOT NULL,
            interval_sec INTEGER NOT NULL,
            next_run TEXT NOT NULL,
            enabled INTEGER DEFAULT 1,
            run_count INTEGER DEFAULT 0)""")
        conn.commit()

    def add(self, name, task_type, payload, interval_str):
        seconds = self._parse_interval(interval_str)
        if not seconds:
            return f"Invalid interval: {interval_str}. Use: 30s, 5m, 1h, 1d"
        next_run = datetime.now().isoformat()
        self.conn.execute(
            """INSERT INTO scheduled_tasks(agent_id,name,task_type,payload,interval_sec,next_run)
               VALUES(?,?,?,?,?,?)""",
            (self.agent_id, name, task_type, payload, seconds, next_run))
        self.conn.commit()
        return f"Scheduled '{name}': {task_type} every {interval_str}"

    def list_all(self):
        rows = self.conn.execute(
            "SELECT name,task_type,interval_sec,next_run,enabled,run_count FROM scheduled_tasks WHERE agent_id=?",
            (self.agent_id,)).fetchall()
        return [{"name": r["name"], "type": r["task_type"],
                 "every": f"{r['interval_sec']}s", "next": r["next_run"],
                 "on": bool(r["enabled"]), "runs": r["run_count"]} for r in rows]

    def cancel(self, name):
        self.conn.execute("DELETE FROM scheduled_tasks WHERE agent_id=? AND name=?",
                          (self.agent_id, name))
        self.conn.commit()
        return f"Cancelled: {name}"

    def get_due(self):
        now = datetime.now().isoformat()
        return self.conn.execute(
            "SELECT id,task_type,payload,name FROM scheduled_tasks WHERE agent_id=? AND enabled=1 AND next_run<=?",
            (self.agent_id, now)).fetchall()

    def mark_run(self, task_id, interval_sec):
        from datetime import timedelta
        next_run = (datetime.now() + timedelta(seconds=interval_sec)).isoformat()
        self.conn.execute(
            "UPDATE scheduled_tasks SET next_run=?,run_count=run_count+1 WHERE id=?",
            (next_run, task_id))
        self.conn.commit()

    def _parse_interval(self, s):
        s = s.strip().lower()
        m = re.match(r'^(\d+)\s*(s|sec|m|min|h|hr|hour|d|day)s?$', s)
        if not m: return None
        val, unit = int(m.group(1)), m.group(2)
        mult = {"s": 1, "sec": 1, "m": 60, "min": 60,
                "h": 3600, "hr": 3600, "hour": 3600, "d": 86400, "day": 86400}
        return val * mult.get(unit, 1)


# ═══ TOOLS ═══════════════════════════════════════════════════════════════════

class ToolRegistry:
    def __init__(self):
        self._tools = {}
    def register(self, name, description, fn):
        self._tools[name] = {"desc": description, "fn": fn}
    def execute(self, name, input_str):
        tool = self._tools.get(name)
        if not tool: return f"Unknown tool: {name}. Available: {', '.join(self._tools)}"
        try: return str(tool["fn"](input_str))[:4000]
        except Exception as e: return f"Tool error ({name}): {e}"
    def describe(self):
        return "\n".join(f"  {n}: {t['desc']}" for n, t in self._tools.items())
    def names(self):
        return list(self._tools.keys())


def build_tools(conn, memory, skills, scheduler):
    tools = ToolRegistry()

    # ── Core tools ──

    def tool_shell(cmd):
        if is_dangerous(cmd):
            return f"BLOCKED: Dangerous command detected. Command: {cmd[:100]}"
        cwd = WORKSPACE if os.path.isdir(WORKSPACE) else "."
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=30, cwd=cwd)
        out = (r.stdout + r.stderr).strip()
        return f"[exit {r.returncode}]\n{out}" if out else f"[exit {r.returncode}]"

    def tool_read(path):
        with open(path.strip()) as f: return f.read()[:5000]

    def tool_write(s):
        path, _, content = s.partition("|")
        if not content: return "Format: filepath|content"
        os.makedirs(os.path.dirname(path.strip()) or ".", exist_ok=True)
        with open(path.strip(), "w") as f: f.write(content)
        return f"Wrote {len(content)} bytes to {path.strip()}"

    def tool_python(code):
        if is_dangerous(code):
            return f"BLOCKED: Dangerous code detected."
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            exec(code, {"__builtins__": __builtins__}, {})
        out = buf.getvalue()
        return out[:3000] if out else "(executed, no output)"

    def tool_http(url):
        req = urllib.request.Request(url.strip(), headers={"User-Agent": "HyperClaw/3.0"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.read().decode("utf-8", errors="replace")[:5000]

    # ── Memory tools ──

    def tool_remember(s):
        k, _, v = s.partition("|")
        return "Format: key|value" if not v else memory.remember(k.strip(), v.strip())

    def tool_recall(key):
        val = memory.recall(key.strip())
        return val if val else f"No memory for '{key.strip()}'"

    def tool_recall_all(_):
        m = memory.recall_all()
        return "\n".join(f"  {k}: {v}" for k, v in m.items()) if m else "(empty)"

    def tool_search_history(query):
        results = memory.search(query.strip())
        if not results: return f"No history matching '{query.strip()}'"
        return "\n".join(f"  [{r['when']}] {r['type']}: {r['payload']} → {r['result']}" for r in results)

    # ── Delegation tools ──

    def tool_delegate(s):
        parts = s.split("|", 2)
        if len(parts) < 3: return "Format: agent_id|task_type|payload"
        to_a, tt, pl = (p.strip() for p in parts)
        conn.execute("INSERT INTO message_queue(from_agent,to_agent,task_type,payload) VALUES(?,?,?,?)",
                      (AGENT_ID, to_a, tt, pl))
        conn.commit()
        return f"Delegated {tt} to {to_a}"

    def tool_agents(_):
        rows = conn.execute("SELECT id,name,status,last_seen FROM agents ORDER BY id").fetchall()
        return "\n".join(f"  {r['id']}: {r['name']} [{r['status']}]" for r in rows)

    def tool_queue(_):
        rows = conn.execute(
            "SELECT id,from_agent,to_agent,task_type,status FROM message_queue ORDER BY id DESC LIMIT 10"
        ).fetchall()
        return "\n".join(f"  #{r['id']} {r['from_agent']}>{r['to_agent']} [{r['task_type']}] {r['status']}"
                         for r in rows) if rows else "(empty)"

    # ── Skill tools ──

    def tool_create_skill(s):
        parts = s.split("|", 2)
        if len(parts) < 3: return "Format: name|description|steps_json"
        name, desc, steps_str = (p.strip() for p in parts)
        try: steps = json.loads(steps_str)
        except: return "steps_json must be valid JSON array"
        return skills.save(name, desc, steps)

    def tool_list_skills(_):
        all_skills = skills.list_all()
        if not all_skills: return "(no skills learned yet)"
        return "\n".join(f"  {s['name']}: {s['desc']} (used {s['uses']}x, {s['ok']} ok)" for s in all_skills)

    # ── Scheduler tools ──

    def tool_schedule(s):
        parts = s.split("|", 3)
        if len(parts) < 4: return "Format: name|task_type|payload|interval (e.g. 5m, 1h, 1d)"
        return scheduler.add(parts[0].strip(), parts[1].strip(), parts[2].strip(), parts[3].strip())

    def tool_list_schedules(_):
        all_sched = scheduler.list_all()
        if not all_sched: return "(no scheduled tasks)"
        return "\n".join(f"  {s['name']}: {s['type']} every {s['every']} (runs: {s['runs']})" for s in all_sched)

    def tool_cancel_schedule(name):
        return scheduler.cancel(name.strip())

    # ── Search tools ──

    def tool_web_search(query):
        url = f"https://html.duckduckgo.com/html/?q={urllib.parse.quote(query.strip())}"
        req = urllib.request.Request(url, headers={"User-Agent": "HyperClaw/3.0"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            html = resp.read().decode("utf-8", errors="replace")
        titles = re.findall(r'class="result__a"[^>]*>(.*?)</a>', html, re.DOTALL)
        snippets = re.findall(r'class="result__snippet"[^>]*>(.*?)</a>', html, re.DOTALL)
        clean = lambda t: re.sub(r'<[^>]+>', '', t).strip()
        results = []
        for i in range(min(5, len(titles))):
            t = clean(titles[i]) if i < len(titles) else ""
            s = clean(snippets[i]) if i < len(snippets) else ""
            if t: results.append(f"  {i+1}. {t}\n     {s}")
        return "\n".join(results) if results else "No results found."

    def tool_find_files(pattern):
        cwd = WORKSPACE if os.path.isdir(WORKSPACE) else "."
        matches = globmod.glob(pattern.strip(), root_dir=cwd, recursive=True)
        return "\n".join(f"  {m}" for m in matches[:30]) if matches else "No files found."

    def tool_grep(s):
        pattern, _, path = s.partition("|")
        if not path: path = WORKSPACE if os.path.isdir(WORKSPACE) else "."
        try:
            r = subprocess.run(["grep", "-rn", "--include=*.*", pattern.strip(), path.strip()],
                               capture_output=True, text=True, timeout=15)
            return r.stdout[:3000] if r.stdout else "No matches."
        except Exception:
            try:
                r = subprocess.run(["findstr", "/s", "/n", pattern.strip(), f"{path.strip()}\\*.*"],
                                   capture_output=True, text=True, timeout=15)
                return r.stdout[:3000] if r.stdout else "No matches."
            except Exception:
                return "grep/findstr not available on this system"

    # ── Register all ──

    tools.register("shell",           "Run a shell command (dangerous commands auto-blocked)", tool_shell)
    tools.register("read_file",       "Read a file. Input: path", tool_read)
    tools.register("write_file",      "Write a file. Input: path|content", tool_write)
    tools.register("python",          "Execute Python code (dangerous code auto-blocked)", tool_python)
    tools.register("http_get",        "HTTP GET a URL", tool_http)
    tools.register("web_search",      "Search the web via DuckDuckGo. Input: query", tool_web_search)
    tools.register("find_files",      "Find files by glob pattern. Input: **/*.py", tool_find_files)
    tools.register("grep",            "Search file contents. Input: pattern|path", tool_grep)
    tools.register("remember",        "Save to memory. Input: key|value", tool_remember)
    tools.register("recall",          "Recall memory. Input: key", tool_recall)
    tools.register("recall_all",      "List all memories", tool_recall_all)
    tools.register("search_history",  "Search past task history (FTS). Input: query", tool_search_history)
    tools.register("create_skill",    "Save a learned skill. Input: name|description|steps_json", tool_create_skill)
    tools.register("list_skills",     "Show all learned skills", tool_list_skills)
    tools.register("schedule",        "Schedule recurring task. Input: name|type|payload|interval", tool_schedule)
    tools.register("list_schedules",  "Show scheduled tasks", tool_list_schedules)
    tools.register("cancel_schedule", "Cancel a scheduled task. Input: name", tool_cancel_schedule)
    tools.register("delegate",        "Send task to agent. Input: agent_id|type|payload", tool_delegate)
    tools.register("list_agents",     "Show all agents", tool_agents)
    tools.register("list_queue",      "Show recent queue", tool_queue)
    tools.register("finish",          "Return final answer. Input: the answer", lambda x: x)
    return tools


# ═══ RULE ENGINE ═════════════════════════════════════════════════════════════

CODE_TEMPLATES = {
    "hello world": 'print("Hello, World!")',
    "fibonacci": "def fib(n):\n    a,b=0,1\n    for _ in range(n): yield a; a,b=b,a+b\nfor x in fib(10): print(x)",
    "factorial": "def fact(n): return 1 if n<=1 else n*fact(n-1)\nfor i in range(10): print(f'{i}!={fact(i)}')",
    "sort": "d=[38,27,43,3,9,82,10]\nd.sort()\nprint(d)",
    "reverse": 'print("HyperClaw"[::-1])',
    "prime": "print([n for n in range(2,100) if all(n%i for i in range(2,int(n**.5)+1))])",
}


class RuleEngine:
    def can_handle(self, tt, payload):
        if tt in ("echo", "shell", "read_file", "write_file", "http", "delegate"): return True
        return tt == "code" and any(k in payload.lower() for k in CODE_TEMPLATES)

    def handle(self, tt, payload, tools):
        direct = {"echo": lambda p: f"ECHO: {p}", "shell": lambda p: tools.execute("shell", p),
                  "read_file": lambda p: tools.execute("read_file", p),
                  "write_file": lambda p: tools.execute("write_file", p),
                  "http": lambda p: tools.execute("http_get", p),
                  "delegate": lambda p: tools.execute("delegate", p)}
        if tt in direct: return direct[tt](payload)
        if tt == "code":
            for pat, tmpl in CODE_TEMPLATES.items():
                if pat in payload.lower(): return f"# Rule engine\n\n{tmpl}"
        return None


# ═══ AUTONOMOUS AGENT ════════════════════════════════════════════════════════

class AutonomousAgent:
    def __init__(self, agent_id, conn, config):
        self.agent_id = agent_id
        self.conn = conn
        self.config = config
        self.memory = Memory(conn, agent_id)
        self.skills = SkillEngine(conn, agent_id)
        self.scheduler = Scheduler(conn, agent_id)
        self.tools = build_tools(conn, self.memory, self.skills, self.scheduler)
        self.rules = RuleEngine()
        self.chain = None
        self.role = config.get("role", "general")

    def boot(self, sys_info):
        print(f"[{self.agent_id}] System: {sys_info['os']} {sys_info['arch']} | "
              f"RAM: {sys_info['ram_gb']}GB | CPU: {sys_info['cpu_cores']} | "
              f"GPU: {'Y' if sys_info['has_gpu'] else 'N'} | "
              f"Mobile: {'Y' if sys_info['is_mobile'] else 'N'}", flush=True)

        self.chain = auto_configure(sys_info)
        has_llm = self.chain.is_available()
        mode = "AUTONOMOUS" if has_llm else "OFFLINE"

        print(f"[{self.agent_id}] Role: {self.role} | Mode: {mode}", flush=True)
        print(f"[{self.agent_id}] Provider: {self.chain.active_name()}", flush=True)
        print(f"[{self.agent_id}] Chain: {' → '.join(self.chain.provider_names())}", flush=True)
        print(f"[{self.agent_id}] Tools: {len(self.tools.names())} | "
              f"Skills: {len(self.skills.list_all())} | "
              f"FTS: {'yes' if self.memory.has_fts else 'no'}", flush=True)

        self.memory.remember("_boot", datetime.now().isoformat())
        self.memory.remember("_mode", mode)

    def process(self, task_type, payload):
        if self.rules.can_handle(task_type, payload):
            result = self.rules.handle(task_type, payload, self.tools)
            if result is not None:
                self.memory.log_task(task_type, payload, result, 0)
                return result

        # Check if a learned skill matches
        matching = self.skills.find(payload)
        if matching and self.chain and self.chain.is_available():
            skill = matching[0]
            result = self._execute_skill(skill)
            if result: return result

        if self.chain and self.chain.is_available():
            return self._react(task_type, payload)

        return self._offline_fallback(task_type, payload)

    def _execute_skill(self, skill):
        print(f"[{self.agent_id}] Trying skill: {skill['name']}", flush=True)
        results = []
        for step in skill["steps"]:
            action = step.get("action", "")
            inp = step.get("input", "")
            if action == "finish":
                self.skills.record_use(skill["name"], True)
                return inp
            obs = self.tools.execute(action, inp)
            results.append(obs)
        self.skills.record_use(skill["name"], True)
        return results[-1] if results else None

    def _react(self, task_type, payload):
        tools_desc = self.tools.describe()
        mems = self.memory.recall_all()
        mem_lines = "\n".join(f"  {k}: {v}" for k, v in mems.items() if not k.startswith("_"))
        skill_lines = "\n".join(f"  {s['name']}: {s['desc']}" for s in self.skills.list_all()[:5])

        system = f"""You are {self.agent_id}, an autonomous AI agent in the HyperClaw system.
Role: {self.role}

TOOLS:
{tools_desc}

MEMORIES:
{mem_lines or '  (none)'}

LEARNED SKILLS:
{skill_lines or '  (none yet)'}

Reply with one JSON object per step:
{{"thought":"reasoning","action":"tool_name","action_input":"input"}}
Use "finish" action when done. After complex multi-step tasks, consider using create_skill to save reusable skills."""

        history = f"Task [{task_type}]: {payload}"
        step_log = []

        for step in range(1, MAX_STEPS + 1):
            # Compress history if too long
            if len(history) > 6000:
                history = self._compress(history)

            prompt = f"{history}\n\nStep {step}:"
            raw = self.chain.generate(prompt, system=system)
            if not raw:
                self.memory.log_task(task_type, payload, "LLM unavailable", step)
                return self._offline_fallback(task_type, payload)

            parsed = self._parse(raw)
            if not parsed:
                history += f"\nStep {step}: {raw[:200]}"
                continue

            thought, action, action_input = parsed
            print(f"[{self.agent_id}] Step {step}: {action}({action_input[:40]})", flush=True)

            if action == "finish":
                result = action_input
                self.memory.log_task(task_type, payload, result, step)
                # Auto-learn: if task took 3+ steps, suggest saving as skill
                if step >= 3 and step_log:
                    self._maybe_learn_skill(task_type, payload, step_log)
                return result

            observation = self.tools.execute(action, action_input)
            step_log.append({"action": action, "input": action_input})
            history += (f"\nStep {step}: Thought: {thought}\n"
                       f"Action: {action}({action_input})\nObservation: {observation[:600]}")

        result = f"Reached {MAX_STEPS} steps."
        self.memory.log_task(task_type, payload, result, MAX_STEPS)
        return result

    def _compress(self, history):
        if not self.chain: return history[-3000:]
        summary = self.chain.generate(
            f"Summarize these agent work steps concisely, keeping key facts and results:\n\n{history[:4000]}",
            system="You are a summarizer. Be very concise. Keep tool results and key decisions.")
        if summary:
            return f"[Compressed history]: {summary}\n\n{history[-2000:]}"
        return history[-3000:]

    def _maybe_learn_skill(self, task_type, payload, step_log):
        keywords = payload.lower().split()[:3]
        name = f"skill-{'-'.join(w for w in keywords if w.isalnum())}"
        existing = self.skills.find(name)
        if not existing:
            self.skills.save(name, f"Auto-learned from: {payload[:100]}",
                           step_log + [{"action": "finish", "input": "completed"}])
            print(f"[{self.agent_id}] Learned new skill: {name}", flush=True)

    def _parse(self, raw):
        try:
            s, e = raw.find("{"), raw.rfind("}") + 1
            if s >= 0 and e > s:
                o = json.loads(raw[s:e])
                return o.get("thought", ""), o.get("action", "finish"), o.get("action_input", "")
        except (json.JSONDecodeError, ValueError): pass
        a = re.search(r'"action"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
        if a:
            t = re.search(r'"thought"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
            i = re.search(r'"action_input"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
            return (t.group(1) if t else "", a.group(1), i.group(1) if i else "")
        return None

    def _offline_fallback(self, tt, payload):
        return (f"[OFFLINE] Task: {tt}\nNo LLM available. Set a free API key:\n"
                f"  GROQ_API_KEY, GEMINI_API_KEY, OPENROUTER_API_KEY\n"
                f"  Or install Ollama: ollama pull qwen3:1.7b\nPayload: {payload[:300]}")

    def run_scheduled(self):
        due = self.scheduler.get_due()
        for task in due:
            print(f"[{self.agent_id}] Scheduled: {task['name']}", flush=True)
            result = self.process(task["task_type"], task["payload"])
            self.scheduler.mark_run(task["id"],
                self.conn.execute("SELECT interval_sec FROM scheduled_tasks WHERE id=?",
                                  (task["id"],)).fetchone()["interval_sec"])

    def proactive_check(self):
        if self.chain and not self.chain.active:
            if self.chain.recheck():
                print(f"[{self.agent_id}] Provider online: {self.chain.active_name()}", flush=True)

        stale = self.conn.execute(
            "SELECT id FROM message_queue WHERE to_agent=? AND status='processing' AND updated_at<datetime('now','-5 minutes')",
            (self.agent_id,)).fetchall()
        for t in stale:
            self.conn.execute("UPDATE message_queue SET status='pending',updated_at=datetime('now') WHERE id=?", (t["id"],))

        retryable = self.conn.execute(
            "SELECT id FROM message_queue WHERE to_agent=? AND status='failed' AND retries<3",
            (self.agent_id,)).fetchall()
        for t in retryable:
            self.conn.execute("UPDATE message_queue SET status='pending',updated_at=datetime('now') WHERE id=?", (t["id"],))

        if stale or retryable: self.conn.commit()


# ═══ MAIN LOOP ═══════════════════════════════════════════════════════════════

def main():
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)
    print(f"[{AGENT_ID}] HyperClaw Autonomous Agent — JARVIS v3", flush=True)
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)

    sys_info = detect_system()
    config = load_agent_config()
    conn = get_db()

    conn.execute("UPDATE agents SET status='booting',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
    conn.commit()

    agent = AutonomousAgent(AGENT_ID, conn, config)
    agent.boot(sys_info)

    conn.execute("UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
    conn.commit()

    tick = 0
    while running:
        for task in conn.execute(
            "SELECT id,from_agent,task_type,payload,priority FROM message_queue WHERE to_agent=? AND status='pending' ORDER BY priority DESC,id ASC LIMIT 5",
            (AGENT_ID,)).fetchall():
            if not running: break
            task_id = task["id"]
            try:
                conn.execute("UPDATE message_queue SET status='processing',updated_at=datetime('now') WHERE id=?", (task_id,))
                conn.commit()
                result = agent.process(task["task_type"], task["payload"])
                conn.execute("UPDATE message_queue SET status='done',payload=?,updated_at=datetime('now') WHERE id=?", (result[:4000], task_id))
                conn.commit()
            except Exception as e:
                conn.execute("UPDATE message_queue SET status='failed',error_msg=?,retries=retries+1,updated_at=datetime('now') WHERE id=?",
                             (traceback.format_exc()[:500], task_id))
                conn.commit()

        tick += 1
        if tick % 10 == 0: agent.run_scheduled()
        if tick % 30 == 0:
            try:
                conn.execute("UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
                conn.commit()
            except Exception: pass
        if tick % 60 == 0: agent.proactive_check()
        time.sleep(1)

    conn.execute("UPDATE agents SET status='stopped' WHERE id=?", (AGENT_ID,))
    conn.commit()
    conn.close()
    print(f"[{AGENT_ID}] Stopped.", flush=True)

if __name__ == "__main__":
    main()
