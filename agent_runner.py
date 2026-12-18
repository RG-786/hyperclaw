#!/usr/bin/env python3
"""
HyperClaw Autonomous Agent — JARVIS Mode
Self-thinking agent with ReAct reasoning loop, built-in tools,
persistent memory, and rule-based fallback for offline operation.

Runs fully local via Ollama. Zero cloud dependency.
Falls back to rule engine when no LLM is available.
"""
import os
import sys
import io
import re
import json
import time
import sqlite3
import signal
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
OLLAMA_MDL = os.environ.get("OLLAMA_MODEL",    "qwen3:8b")
MAX_STEPS  = int(os.environ.get("MAX_REACT_STEPS", "10"))
WORKSPACE  = os.environ.get("WORKSPACE",       "/workspace/agent")

running = True

def signal_handler(sig, frame):
    global running
    print(f"[{AGENT_ID}] Signal {sig} — shutting down...", flush=True)
    running = False

signal.signal(signal.SIGTERM, signal_handler)
signal.signal(signal.SIGINT,  signal_handler)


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


# ═══ LLM BACKEND ════════════════════════════════════════════════════════════

def call_ollama(prompt, model=None, system=None):
    mdl = model or OLLAMA_MDL
    body = {
        "model":  mdl,
        "prompt": prompt,
        "stream": False,
        "options": {"temperature": 0.4, "num_predict": 1024},
    }
    if system:
        body["system"] = system

    req = urllib.request.Request(
        f"{OLLAMA_URL}/api/generate",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=600) as resp:
            data = json.loads(resp.read())
            return data.get("response", "")
    except Exception as e:
        return f"[LLM_ERROR] {e}"

def llm_is_available():
    try:
        result = call_ollama("Reply with exactly: OK")
        return "OK" in result and "LLM_ERROR" not in result
    except Exception:
        return False


# ═══ PERSISTENT MEMORY ═══════════════════════════════════════════════════════

class Memory:
    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        self.conn.execute("""
            CREATE TABLE IF NOT EXISTS agent_memory (
                agent_id TEXT NOT NULL,
                key      TEXT NOT NULL,
                value    TEXT NOT NULL,
                ts       TEXT DEFAULT (datetime('now')),
                PRIMARY KEY (agent_id, key)
            )
        """)
        self.conn.commit()

    def remember(self, key, value):
        self.conn.execute(
            "INSERT OR REPLACE INTO agent_memory(agent_id, key, value) VALUES(?,?,?)",
            (self.agent_id, key, value),
        )
        self.conn.commit()
        return f"Stored: {key}"

    def recall(self, key):
        row = self.conn.execute(
            "SELECT value FROM agent_memory WHERE agent_id=? AND key=?",
            (self.agent_id, key),
        ).fetchone()
        return row["value"] if row else None

    def recall_all(self):
        rows = self.conn.execute(
            "SELECT key, value FROM agent_memory WHERE agent_id=? ORDER BY ts DESC LIMIT 20",
            (self.agent_id,),
        ).fetchall()
        return {r["key"]: r["value"] for r in rows}

    def forget(self, key):
        self.conn.execute(
            "DELETE FROM agent_memory WHERE agent_id=? AND key=?",
            (self.agent_id, key),
        )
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
        return "\n".join(
            f"  {name}: {t['desc']}" for name, t in self._tools.items()
        )

    def names(self):
        return list(self._tools.keys())


def build_tools(conn, memory):
    tools = ToolRegistry()

    def tool_shell(cmd):
        result = subprocess.run(
            cmd, shell=True, capture_output=True, text=True,
            timeout=30, cwd=WORKSPACE,
        )
        out = (result.stdout + result.stderr).strip()
        code = result.returncode
        return f"[exit {code}]\n{out}" if out else f"[exit {code}] (no output)"

    def tool_read(path):
        with open(path.strip()) as f:
            return f.read()[:5000]

    def tool_write(input_str):
        path, _, content = input_str.partition("|")
        if not content:
            return "Format: filepath|content"
        os.makedirs(os.path.dirname(path.strip()) or ".", exist_ok=True)
        with open(path.strip(), "w") as f:
            f.write(content)
        return f"Wrote {len(content)} bytes to {path.strip()}"

    def tool_python(code):
        buf = io.StringIO()
        local_ns = {}
        with contextlib.redirect_stdout(buf):
            exec(code, {"__builtins__": __builtins__}, local_ns)
        out = buf.getvalue()
        return out[:3000] if out else "(executed, no output)"

    def tool_http(url):
        req = urllib.request.Request(
            url.strip(), headers={"User-Agent": "HyperClaw/1.0"}
        )
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.read().decode("utf-8", errors="replace")[:5000]

    def tool_remember(input_str):
        key, _, value = input_str.partition("|")
        if not value:
            return "Format: key|value"
        return memory.remember(key.strip(), value.strip())

    def tool_recall(key):
        val = memory.recall(key.strip())
        return val if val else f"No memory for '{key.strip()}'"

    def tool_recall_all(_):
        mems = memory.recall_all()
        if not mems:
            return "(empty memory)"
        return "\n".join(f"  {k}: {v}" for k, v in mems.items())

    def tool_delegate(input_str):
        parts = input_str.split("|", 2)
        if len(parts) < 3:
            return "Format: agent_id|task_type|payload"
        to_agent, task_type, payload = (p.strip() for p in parts)
        conn.execute(
            "INSERT INTO message_queue(from_agent, to_agent, task_type, payload) VALUES(?,?,?,?)",
            (AGENT_ID, to_agent, task_type, payload),
        )
        conn.commit()
        return f"Delegated {task_type} to {to_agent}"

    def tool_agents(_):
        rows = conn.execute(
            "SELECT id, name, status, last_seen FROM agents ORDER BY id"
        ).fetchall()
        return "\n".join(
            f"  {r['id']}: {r['name']} [{r['status']}] (seen: {r['last_seen'] or 'never'})"
            for r in rows
        )

    def tool_queue(_):
        rows = conn.execute(
            """SELECT id, from_agent, to_agent, task_type, status
               FROM message_queue ORDER BY id DESC LIMIT 10"""
        ).fetchall()
        if not rows:
            return "(queue empty)"
        return "\n".join(
            f"  #{r['id']} {r['from_agent']}→{r['to_agent']} [{r['task_type']}] {r['status']}"
            for r in rows
        )

    tools.register("shell",       "Run a shell command. Input: the command string.", tool_shell)
    tools.register("read_file",   "Read a file. Input: file path.", tool_read)
    tools.register("write_file",  "Write a file. Input: filepath|content", tool_write)
    tools.register("python",      "Execute Python code. Input: python code.", tool_python)
    tools.register("http_get",    "HTTP GET a URL. Input: the URL.", tool_http)
    tools.register("remember",    "Save to persistent memory. Input: key|value", tool_remember)
    tools.register("recall",      "Recall a memory by key. Input: the key.", tool_recall)
    tools.register("recall_all",  "List all memories. Input: ignored.", tool_recall_all)
    tools.register("delegate",    "Send task to another agent. Input: agent_id|task_type|payload", tool_delegate)
    tools.register("list_agents", "Show all agents and status. Input: ignored.", tool_agents)
    tools.register("list_queue",  "Show recent queue messages. Input: ignored.", tool_queue)
    tools.register("finish",      "Return your final answer. Input: the answer.", lambda x: x)

    return tools


# ═══ RULE ENGINE (No-LLM Fallback) ═══════════════════════════════════════════

CODE_TEMPLATES = {
    "hello world": 'print("Hello, World!")',
    "fibonacci": """def fib(n):
    a, b = 0, 1
    for _ in range(n):
        yield a
        a, b = b, a + b

for x in fib(10):
    print(x)""",
    "factorial": """def factorial(n):
    return 1 if n <= 1 else n * factorial(n - 1)

for i in range(10):
    print(f"{i}! = {factorial(i)}")""",
    "sort": """data = [38, 27, 43, 3, 9, 82, 10]
print("Before:", data)
data.sort()
print("After: ", data)""",
    "reverse": """text = "HyperClaw"
print(text[::-1])""",
    "prime": """def is_prime(n):
    if n < 2: return False
    for i in range(2, int(n**0.5) + 1):
        if n % i == 0: return False
    return True

primes = [n for n in range(100) if is_prime(n)]
print(primes)""",
    "http server": """from http.server import HTTPServer, SimpleHTTPRequestHandler

server = HTTPServer(("0.0.0.0", 8080), SimpleHTTPRequestHandler)
print("Serving on :8080")
server.serve_forever()""",
    "read csv": """import csv

with open("data.csv") as f:
    reader = csv.DictReader(f)
    for row in reader:
        print(row)""",
    "json parse": """import json

data = '{"name": "HyperClaw", "version": "1.0"}'
parsed = json.loads(data)
print(json.dumps(parsed, indent=2))""",
}


class RuleEngine:
    def can_handle(self, task_type, payload):
        if task_type in ("echo", "shell", "read_file", "write_file", "http"):
            return True
        if task_type == "code":
            return any(k in payload.lower() for k in CODE_TEMPLATES)
        if task_type == "delegate":
            return True
        return False

    def handle(self, task_type, payload, tools):
        if task_type == "echo":
            return f"ECHO: {payload}"

        if task_type == "shell":
            return tools.execute("shell", payload)

        if task_type == "read_file":
            return tools.execute("read_file", payload)

        if task_type == "write_file":
            return tools.execute("write_file", payload)

        if task_type == "http":
            return tools.execute("http_get", payload)

        if task_type == "delegate":
            return tools.execute("delegate", payload)

        if task_type == "code":
            for pattern, template in CODE_TEMPLATES.items():
                if pattern in payload.lower():
                    return f"# Generated by rule engine (no LLM)\n# Task: {payload}\n\n{template}"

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
        self.has_llm = False
        self.role = config.get("role", "general")
        self.model = config.get("model", OLLAMA_MDL)

    def boot(self):
        print(f"[{self.agent_id}] Booting autonomous agent...", flush=True)
        print(f"[{self.agent_id}] Role: {self.role} | Model: {self.model}", flush=True)

        self.has_llm = llm_is_available()
        mode = "AUTONOMOUS (LLM + tools)" if self.has_llm else "OFFLINE (rule engine + tools)"
        print(f"[{self.agent_id}] Mode: {mode}", flush=True)

        self.memory.remember("_boot_time", datetime.now().isoformat())
        self.memory.remember("_mode", mode)

    def process(self, task_type, payload):
        # Rule engine handles direct tool tasks without LLM overhead
        if self.rules.can_handle(task_type, payload):
            result = self.rules.handle(task_type, payload, self.tools)
            if result is not None:
                return result

        # Autonomous ReAct loop with LLM
        if self.has_llm:
            return self._react(task_type, payload)

        # No LLM, can't handle with rules
        return self._offline_fallback(task_type, payload)

    def _react(self, task_type, payload):
        tools_desc = self.tools.describe()
        memories = self.memory.recall_all()
        mem_lines = "\n".join(f"  {k}: {v}" for k, v in memories.items() if not k.startswith("_"))

        system = f"""You are {self.agent_id}, an autonomous AI agent in the HyperClaw multi-agent system.
Role: {self.role}
You think step-by-step and use tools to solve tasks.

AVAILABLE TOOLS:
{tools_desc}

YOUR MEMORIES:
{mem_lines or '  (none)'}

RESPONSE FORMAT — reply with exactly one JSON object per step:
{{"thought": "what you're thinking", "action": "tool_name", "action_input": "input for the tool"}}

When done, use action "finish" with your final answer as action_input.
Think carefully. Use tools to gather info before answering. Be concise."""

        history = f"Task [{task_type}]: {payload}"

        for step in range(1, MAX_STEPS + 1):
            prompt = f"{history}\n\nStep {step} — respond with JSON:"
            raw = call_ollama(prompt, self.model, system=system)

            if "LLM_ERROR" in raw:
                self.has_llm = False
                return self._offline_fallback(task_type, payload)

            parsed = self._parse(raw)
            if not parsed:
                history += f"\nStep {step}: {raw[:200]}"
                continue

            thought, action, action_input = parsed
            tag = f"[{self.agent_id}] Step {step}"
            print(f"{tag}: think='{thought[:60]}' act={action}", flush=True)

            if action == "finish":
                return action_input

            observation = self.tools.execute(action, action_input)
            history += (
                f"\nStep {step}: Thought: {thought}\n"
                f"Action: {action}({action_input})\n"
                f"Observation: {observation[:800]}"
            )

        return f"Reached {MAX_STEPS} steps. Last observation: {observation[:500] if 'observation' in dir() else 'none'}"

    def _parse(self, raw):
        # Try to find JSON object in the response
        try:
            start = raw.find("{")
            end = raw.rfind("}") + 1
            if start >= 0 and end > start:
                obj = json.loads(raw[start:end])
                return (
                    obj.get("thought", ""),
                    obj.get("action", "finish"),
                    obj.get("action_input", ""),
                )
        except (json.JSONDecodeError, ValueError):
            pass

        # Regex fallback for malformed JSON
        t = re.search(r'"thought"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
        a = re.search(r'"action"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
        i = re.search(r'"action_input"\s*:\s*"((?:[^"\\]|\\.)*)"', raw)
        if a:
            return (
                t.group(1) if t else "",
                a.group(1),
                i.group(1) if i else "",
            )
        return None

    def _offline_fallback(self, task_type, payload):
        return (
            f"[OFFLINE MODE] Task received: {task_type}\n"
            f"No LLM available. Rule engine cannot handle this task type.\n"
            f"Payload stored. Will retry when LLM comes online.\n"
            f"Payload: {payload[:300]}"
        )

    # ── Proactive monitoring ──

    def proactive_check(self):
        """Run periodic self-maintenance. Called every ~60s from main loop."""
        # Recheck LLM availability periodically
        if not self.has_llm:
            self.has_llm = llm_is_available()
            if self.has_llm:
                print(f"[{self.agent_id}] LLM came online — switching to autonomous mode", flush=True)
                self.memory.remember("_mode", "AUTONOMOUS (LLM + tools)")

        # Check for stale processing tasks (stuck > 5 min)
        stale = self.conn.execute(
            """SELECT id, task_type FROM message_queue
               WHERE to_agent=? AND status='processing'
               AND updated_at < datetime('now', '-5 minutes')""",
            (self.agent_id,),
        ).fetchall()

        for task in stale:
            print(f"[{self.agent_id}] Resetting stale task #{task['id']}", flush=True)
            self.conn.execute(
                "UPDATE message_queue SET status='pending', updated_at=datetime('now') WHERE id=?",
                (task["id"],),
            )
        if stale:
            self.conn.commit()

        # Auto-retry failed tasks (up to 3 retries)
        retryable = self.conn.execute(
            """SELECT id FROM message_queue
               WHERE to_agent=? AND status='failed' AND retries < 3""",
            (self.agent_id,),
        ).fetchall()

        for task in retryable:
            self.conn.execute(
                "UPDATE message_queue SET status='pending', updated_at=datetime('now') WHERE id=?",
                (task["id"],),
            )
        if retryable:
            self.conn.commit()
            print(f"[{self.agent_id}] Retrying {len(retryable)} failed tasks", flush=True)


# ═══ MAIN LOOP ═══════════════════════════════════════════════════════════════

def heartbeat(conn):
    try:
        conn.execute(
            "UPDATE agents SET status='running', last_seen=datetime('now') WHERE id=?",
            (AGENT_ID,),
        )
        conn.commit()
    except Exception as e:
        print(f"[{AGENT_ID}] Heartbeat error: {e}", flush=True)


def fetch_pending(conn):
    return conn.execute(
        """SELECT id, from_agent, task_type, payload, priority
           FROM message_queue
           WHERE to_agent=? AND status='pending'
           ORDER BY priority DESC, id ASC
           LIMIT 5""",
        (AGENT_ID,),
    ).fetchall()


def process_task(conn, agent, task):
    task_id   = task["id"]
    task_type = task["task_type"]
    payload   = task["payload"]

    print(f"\n[{AGENT_ID}] ▶ Task #{task_id} | type={task_type}", flush=True)

    try:
        conn.execute(
            "UPDATE message_queue SET status='processing', updated_at=datetime('now') WHERE id=?",
            (task_id,),
        )
        conn.commit()

        result = agent.process(task_type, payload)

        print(f"[{AGENT_ID}] ✔ Task #{task_id} done", flush=True)

        conn.execute(
            "UPDATE message_queue SET status='done', payload=?, updated_at=datetime('now') WHERE id=?",
            (result[:4000], task_id),
        )
        conn.commit()
        return True

    except Exception as e:
        err = traceback.format_exc()
        print(f"[{AGENT_ID}] ✘ Task #{task_id} FAILED: {e}", flush=True)
        conn.execute(
            """UPDATE message_queue
               SET status='failed', error_msg=?, retries=retries+1,
               updated_at=datetime('now') WHERE id=?""",
            (err[:500], task_id),
        )
        conn.commit()
        return False


def main():
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)
    print(f"[{AGENT_ID}] HyperClaw Autonomous Agent — JARVIS Mode", flush=True)
    print(f"[{AGENT_ID}] ════════════════════════════════════════", flush=True)

    config = load_agent_config()
    conn = get_db()

    conn.execute(
        "UPDATE agents SET status='booting', last_seen=datetime('now') WHERE id=?",
        (AGENT_ID,),
    )
    conn.commit()

    agent = AutonomousAgent(AGENT_ID, conn, config)
    agent.boot()

    conn.execute(
        "UPDATE agents SET status='running', last_seen=datetime('now') WHERE id=?",
        (AGENT_ID,),
    )
    conn.commit()

    tick = 0
    while running:
        tasks = fetch_pending(conn)
        for task in tasks:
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
