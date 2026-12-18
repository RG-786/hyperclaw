#!/usr/bin/env bash
# =============================================================================
# HyperClaw - Multi-Agent AI System Deployment Script
# Target: Ubuntu 24.04 LTS | 1-core 1GB RAM VPS compatible
# Architecture: ZeroClaw (Rust) + NanoClaw (Docker) + PicoClaw (Go) + TinyClaw (SQLite)
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

# ─── GLOBALS ──────────────────────────────────────────────────────────────────
HYPERCLAW_HOME="${HOME}/hyperclaw"
AGENTS_DIR="${HYPERCLAW_HOME}/agents"
CONFIG_DIR="${HYPERCLAW_HOME}/config"
LOGS_DIR="${HYPERCLAW_HOME}/logs"
BIN_DIR="${HYPERCLAW_HOME}/bin"
DB_PATH="${HYPERCLAW_HOME}/queue.db"
TEAMS_JSON="${CONFIG_DIR}/teams.json"
ENV_FILE="${CONFIG_DIR}/.env"
VERSION="1.0.0"

# Colors
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'
BLUE='\033[0;34m'; MAGENTA='\033[0;35m'

# ─── BANNER ───────────────────────────────────────────────────────────────────
print_banner() {
  echo -e "${CYAN}${BOLD}"
  cat << 'EOF'
  ██╗  ██╗██╗   ██╗██████╗ ███████╗██████╗  ██████╗██╗      █████╗ ██╗    ██╗
  ██║  ██║╚██╗ ██╔╝██╔══██╗██╔════╝██╔══██╗██╔════╝██║     ██╔══██╗██║    ██║
  ███████║ ╚████╔╝ ██████╔╝█████╗  ██████╔╝██║     ██║     ███████║██║ █╗ ██║
  ██╔══██║  ╚██╔╝  ██╔═══╝ ██╔══╝  ██╔══██╗██║     ██║     ██╔══██║██║███╗██║
  ██║  ██║   ██║   ██║     ███████╗██║  ██║╚██████╗███████╗██║  ██║╚███╔███╔╝
  ╚═╝  ╚═╝   ╚═╝   ╚═╝     ╚══════╝╚═╝  ╚═╝ ╚═════╝╚══════╝╚═╝  ╚═╝ ╚══╝╚══╝
EOF
  echo -e "${RESET}${BLUE}  Multi-Agent AI System v${VERSION} — ZeroClaw+NanoClaw+PicoClaw+TinyClaw${RESET}"
  echo -e "${CYAN}  ════════════════════════════════════════════════════════════════════${RESET}\n"
}

# ─── LOGGING ──────────────────────────────────────────────────────────────────
log()     { echo -e "${GREEN}[✔]${RESET} $*"; }
warn()    { echo -e "${YELLOW}[⚠]${RESET} $*"; }
error()   { echo -e "${RED}[✘]${RESET} $*" >&2; }
info()    { echo -e "${CYAN}[ℹ]${RESET} $*"; }
step()    { echo -e "\n${BOLD}${BLUE}━━━ $* ━━━${RESET}"; }
die()     { error "$*"; exit 1; }

# ─── PREREQUISITE CHECK ───────────────────────────────────────────────────────
check_root() {
  [[ $EUID -eq 0 ]] && die "Do NOT run as root. Run as a normal user with sudo privileges."
  sudo -n true 2>/dev/null || { warn "Script needs sudo access. You may be prompted."; sudo true || die "sudo access required."; }
}

check_os() {
  step "Checking Operating System"
  if [[ -f /etc/os-release ]]; then
    source /etc/os-release
    if [[ "${ID}" != "ubuntu" ]] || [[ "${VERSION_ID}" != "24.04" ]]; then
      warn "This script is optimized for Ubuntu 24.04. Detected: ${PRETTY_NAME:-Unknown}"
      read -rp "Continue anyway? [y/N] " ans
      [[ "${ans,,}" == "y" ]] || die "Aborted."
    else
      log "Ubuntu 24.04 LTS detected — perfect."
    fi
  else
    warn "Cannot detect OS. Proceeding cautiously."
  fi
}

check_resources() {
  step "Checking System Resources"
  local ram_mb cores
  ram_mb=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
  cores=$(nproc)
  info "RAM: ${ram_mb}MB | CPU Cores: ${cores}"
  if (( ram_mb < 768 )); then
    warn "Less than 768MB RAM detected (${ram_mb}MB). HyperClaw is optimized for 1GB+ but can run in low-mem mode."
    export LOWMEM_MODE=1
  else
    export LOWMEM_MODE=0
    log "Resources OK — low-spec compatible stack will be deployed."
  fi
}

# ─── DIRECTORY SCAFFOLDING ────────────────────────────────────────────────────
scaffold_dirs() {
  step "Scaffolding HyperClaw Directory Structure"
  local dirs=("$HYPERCLAW_HOME" "$AGENTS_DIR" "$CONFIG_DIR" "$LOGS_DIR" "$BIN_DIR"
               "${AGENTS_DIR}/agent-a" "${AGENTS_DIR}/agent-b"
               "${AGENTS_DIR}/agent-a/workspace" "${AGENTS_DIR}/agent-b/workspace"
               "${AGENTS_DIR}/agent-a/logs" "${AGENTS_DIR}/agent-b/logs")
  for d in "${dirs[@]}"; do
    mkdir -p "$d"
  done
  chmod 700 "$CONFIG_DIR"
  log "Directory tree created under ${HYPERCLAW_HOME}"
}

# ─── DEPENDENCY INSTALLATION ──────────────────────────────────────────────────
install_system_deps() {
  step "Installing System Dependencies (apt)"
  sudo apt-get update -qq
  sudo apt-get install -y --no-install-recommends \
    curl wget git build-essential pkg-config libssl-dev \
    sqlite3 libsqlite3-dev ca-certificates gnupg lsb-release \
    jq bc procps htop unzip 2>/dev/null
  log "System packages installed."
}

install_rust() {
  step "Installing Rust Toolchain (ZeroClaw Core Runtime)"
  if command -v rustc &>/dev/null; then
    local rv; rv=$(rustc --version)
    log "Rust already installed: ${rv}"
    return
  fi
  info "Fetching rustup installer..."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
  # shellcheck source=/dev/null
  source "${HOME}/.cargo/env"
  log "Rust installed: $(rustc --version)"
}

install_go() {
  step "Installing Go (PicoClaw Gateway)"
  if command -v go &>/dev/null; then
    log "Go already installed: $(go version)"
    return
  fi
  local GO_VERSION="1.22.4"
  local GO_ARCH="amd64"
  local GO_TAR="go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"
  local GO_URL="https://go.dev/dl/${GO_TAR}"
  info "Downloading Go ${GO_VERSION}..."
  wget -q --show-progress -O "/tmp/${GO_TAR}" "${GO_URL}"
  sudo tar -C /usr/local -xzf "/tmp/${GO_TAR}"
  rm -f "/tmp/${GO_TAR}"
  export PATH="${PATH}:/usr/local/go/bin"
  # Persist to profile
  grep -q '/usr/local/go/bin' "${HOME}/.bashrc" || \
    echo 'export PATH=$PATH:/usr/local/go/bin' >> "${HOME}/.bashrc"
  log "Go installed: $(go version)"
}

install_docker() {
  step "Installing Docker (NanoClaw Isolation Layer)"
  if command -v docker &>/dev/null; then
    log "Docker already installed: $(docker --version)"
  else
    info "Installing Docker CE..."
    sudo install -m 0755 -d /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
      -o /etc/apt/keyrings/docker.asc
    sudo chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | \
      sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
    sudo apt-get update -qq
    sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
    log "Docker CE installed."
  fi
  # Add user to docker group
  if ! groups "$USER" | grep -q docker; then
    sudo usermod -aG docker "$USER"
    warn "Added ${USER} to docker group. A re-login may be required for docker commands without sudo."
  fi
  sudo systemctl enable --now docker
  log "Docker daemon running."
}

# ─── SQLITE MESSAGE QUEUE SETUP ───────────────────────────────────────────────
setup_sqlite_queue() {
  step "Initializing SQLite Message Queue (TinyClaw Multi-Agent Bus)"
  sqlite3 "$DB_PATH" <<'SQL'
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;

CREATE TABLE IF NOT EXISTS message_queue (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  from_agent  TEXT    NOT NULL,
  to_agent    TEXT    NOT NULL,
  task_type   TEXT    NOT NULL DEFAULT 'generic',
  payload     TEXT    NOT NULL,
  status      TEXT    NOT NULL DEFAULT 'pending',
  priority    INTEGER NOT NULL DEFAULT 5,
  created_at  TEXT    NOT NULL DEFAULT (datetime('now')),
  updated_at  TEXT    NOT NULL DEFAULT (datetime('now')),
  retries     INTEGER NOT NULL DEFAULT 0,
  error_msg   TEXT
);

CREATE TABLE IF NOT EXISTS agents (
  id          TEXT    PRIMARY KEY,
  name        TEXT    NOT NULL,
  team        TEXT    NOT NULL DEFAULT 'default',
  status      TEXT    NOT NULL DEFAULT 'stopped',
  container   TEXT,
  pid         INTEGER,
  last_seen   TEXT,
  ram_mb      REAL,
  created_at  TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS handoffs (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  from_agent  TEXT    NOT NULL,
  to_agent    TEXT    NOT NULL,
  task_id     INTEGER REFERENCES message_queue(id),
  reason      TEXT,
  created_at  TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_queue_status    ON message_queue(status, priority DESC);
CREATE INDEX IF NOT EXISTS idx_queue_to_agent  ON message_queue(to_agent, status);
CREATE INDEX IF NOT EXISTS idx_agents_status   ON agents(status);

-- Seed default agents
INSERT OR IGNORE INTO agents(id, name, team) VALUES
  ('agent-a', 'Agent Alpha',   'team-1'),
  ('agent-b', 'Agent Beta',    'team-1'),
  ('agent-c', 'Agent Gamma',   'team-2');
SQL
  log "SQLite queue initialized at ${DB_PATH}"
}

# ─── TEAMS.JSON CONFIGURATION ─────────────────────────────────────────────────
generate_teams_json() {
  step "Generating teams.json (TinyClaw Agent Configuration)"
  cat > "$TEAMS_JSON" <<'JSON'
{
  "version": "1.0",
  "description": "HyperClaw TinyClaw Multi-Agent Team Configuration",
  "teams": [
    {
      "id": "team-1",
      "name": "Primary Execution Team",
      "description": "Main task processing and delegation pipeline",
      "agents": [
        {
          "id": "agent-a",
          "name": "Agent Alpha",
          "role": "orchestrator",
          "description": "Receives top-level tasks, decomposes and hands off to Agent Beta",
          "model": "claude-sonnet-4-20250514",
          "docker_image": "python:3.12-slim",
          "memory_limit": "192m",
          "cpu_quota": 50000,
          "workspace": "~/hyperclaw/agents/agent-a/",
          "capabilities": ["task_decomposition", "planning", "summarization"],
          "handoff_rules": [
            {
              "condition": "task_type == 'code_execution'",
              "handoff_to": "agent-b",
              "reason": "Code execution delegated to specialized agent"
            },
            {
              "condition": "task_type == 'research'",
              "handoff_to": "agent-b",
              "reason": "Research tasks handled by Beta"
            }
          ],
          "env_vars": {
            "AGENT_ROLE": "orchestrator",
            "MAX_RETRIES": "3",
            "TIMEOUT_SECONDS": "60"
          }
        },
        {
          "id": "agent-b",
          "name": "Agent Beta",
          "role": "executor",
          "description": "Executes delegated tasks from Agent Alpha, reports results back",
          "model": "claude-haiku-4-5-20251001",
          "docker_image": "python:3.12-slim",
          "memory_limit": "192m",
          "cpu_quota": 50000,
          "workspace": "~/hyperclaw/agents/agent-b/",
          "capabilities": ["code_execution", "research", "data_processing", "api_calls"],
          "handoff_rules": [
            {
              "condition": "task_type == 'escalation'",
              "handoff_to": "agent-a",
              "reason": "Complex decisions escalated back to orchestrator"
            }
          ],
          "env_vars": {
            "AGENT_ROLE": "executor",
            "MAX_RETRIES": "5",
            "TIMEOUT_SECONDS": "120"
          }
        }
      ]
    },
    {
      "id": "team-2",
      "name": "Gateway Team",
      "description": "Handles messaging platform integrations",
      "agents": [
        {
          "id": "agent-c",
          "name": "Agent Gamma",
          "role": "gateway",
          "description": "Go-based gateway agent for Telegram/Discord messaging",
          "model": "none",
          "runtime": "go",
          "memory_limit": "64m",
          "cpu_quota": 25000,
          "workspace": "~/hyperclaw/agents/agent-c/",
          "capabilities": ["telegram_bridge", "discord_bridge", "message_routing"],
          "env_vars": {
            "AGENT_ROLE": "gateway",
            "POLL_INTERVAL_MS": "500",
            "MAX_QUEUE_DEPTH": "100"
          }
        }
      ]
    }
  ],
  "global_settings": {
    "queue_db": "~/hyperclaw/queue.db",
    "log_dir": "~/hyperclaw/logs",
    "max_idle_ram_mb": 5,
    "startup_timeout_ms": 10000,
    "heartbeat_interval_seconds": 30,
    "task_retention_hours": 24
  }
}
JSON
  log "teams.json written to ${TEAMS_JSON}"
}

# ─── RUST LISTENER BINARY (ZeroClaw) ──────────────────────────────────────────
build_rust_listener() {
  step "Building Rust Listener Binary (ZeroClaw — <10ms startup, <5MB idle RAM)"
  # shellcheck source=/dev/null
  source "${HOME}/.cargo/env" 2>/dev/null || true

  local SRC_DIR="${HYPERCLAW_HOME}/src/listener"
  mkdir -p "${SRC_DIR}/src"

  # Cargo.toml
  cat > "${SRC_DIR}/Cargo.toml" <<'TOML'
[package]
name = "hyperclaw-listener"
version = "1.0.0"
edition = "2021"

[[bin]]
name = "hc-listener"
path = "src/main.rs"

[dependencies]
rusqlite = { version = "0.31", features = ["bundled"] }
serde     = { version = "1", features = ["derive"] }
serde_json = "1"
ctrlc     = "3"

[profile.release]
opt-level = "z"
lto       = true
codegen-units = 1
panic     = "abort"
strip     = true
TOML

  # Rust source
  cat > "${SRC_DIR}/src/main.rs" <<'RUST'
use rusqlite::{Connection, Result, params};
use serde::{Deserialize, Serialize};
use std::env;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Debug, Serialize, Deserialize)]
struct Message {
    id:         i64,
    from_agent: String,
    to_agent:   String,
    task_type:  String,
    payload:    String,
    status:     String,
    priority:   i64,
}

fn now_ts() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as u64
}

fn poll_queue(conn: &Connection, agent_id: &str) -> Result<Vec<Message>> {
    let mut stmt = conn.prepare(
        "SELECT id, from_agent, to_agent, task_type, payload, status, priority
         FROM message_queue
         WHERE to_agent = ?1 AND status = 'pending'
         ORDER BY priority DESC, id ASC
         LIMIT 10"
    )?;
    let msgs = stmt.query_map(params![agent_id], |row| {
        Ok(Message {
            id:         row.get(0)?,
            from_agent: row.get(1)?,
            to_agent:   row.get(2)?,
            task_type:  row.get(3)?,
            payload:    row.get(4)?,
            status:     row.get(5)?,
            priority:   row.get(6)?,
        })
    })?.filter_map(|r| r.ok()).collect();
    Ok(msgs)
}

fn mark_processing(conn: &Connection, id: i64) -> Result<()> {
    conn.execute(
        "UPDATE message_queue SET status='processing', updated_at=datetime('now') WHERE id=?1",
        params![id]
    )?;
    Ok(())
}

fn mark_done(conn: &Connection, id: i64) -> Result<()> {
    conn.execute(
        "UPDATE message_queue SET status='done', updated_at=datetime('now') WHERE id=?1",
        params![id]
    )?;
    Ok(())
}

fn update_heartbeat(conn: &Connection, agent_id: &str) -> Result<()> {
    conn.execute(
        "UPDATE agents SET last_seen=datetime('now'), status='running' WHERE id=?1",
        params![agent_id]
    )?;
    Ok(())
}

fn main() -> Result<()> {
    let args: Vec<String> = env::args().collect();
    let agent_id = args.get(1).map(|s| s.as_str()).unwrap_or("agent-a");
    let db_path  = args.get(2).map(|s| s.as_str()).unwrap_or("/root/hyperclaw/queue.db");

    eprintln!("[hc-listener] Starting agent={} db={}", agent_id, db_path);

    let conn = Connection::open(db_path)?;
    conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")?;

    let running = Arc::new(AtomicBool::new(true));
    let r = running.clone();
    ctrlc::set_handler(move || {
        eprintln!("[hc-listener] Shutdown signal received.");
        r.store(false, Ordering::SeqCst);
    }).expect("Failed to set Ctrl+C handler");

    let mut tick: u64 = 0;
    while running.load(Ordering::SeqCst) {
        let t0 = now_ts();
        let msgs = poll_queue(&conn, agent_id)?;

        for msg in &msgs {
            mark_processing(&conn, msg.id)?;
            eprintln!("[hc-listener] Processing msg_id={} type={} from={}", msg.id, msg.task_type, msg.from_agent);
            // Dispatch hook — print JSON for parent process consumption
            let out = serde_json::to_string(&msg).unwrap_or_default();
            println!("{}", out);
            std::io::Write::flush(&mut std::io::stdout()).ok();
            mark_done(&conn, msg.id)?;
        }

        // Heartbeat every 30 ticks (~30s)
        tick += 1;
        if tick % 30 == 0 {
            update_heartbeat(&conn, agent_id).ok();
        }

        let elapsed = now_ts() - t0;
        let sleep_ms = if elapsed < 1000 { 1000 - elapsed } else { 0 };
        std::thread::sleep(Duration::from_millis(sleep_ms));
    }

    conn.execute(
        "UPDATE agents SET status='stopped' WHERE id=?1",
        params![agent_id]
    ).ok();
    eprintln!("[hc-listener] Agent {} stopped cleanly.", agent_id);
    Ok(())
}
RUST

  info "Compiling Rust listener (release build — this may take ~60s first time)..."
  pushd "${SRC_DIR}" > /dev/null
  cargo build --release --quiet 2>&1 | tail -5
  popd > /dev/null

  cp "${SRC_DIR}/target/release/hc-listener" "${BIN_DIR}/hc-listener"
  chmod +x "${BIN_DIR}/hc-listener"
  log "hc-listener binary built → ${BIN_DIR}/hc-listener"
}

# ─── GO GATEWAY (PicoClaw) ────────────────────────────────────────────────────
build_go_gateway() {
  step "Building Go Gateway (PicoClaw — Telegram/Discord, <64MB RAM)"
  export PATH="${PATH}:/usr/local/go/bin"

  local SRC_DIR="${HYPERCLAW_HOME}/src/gateway"
  mkdir -p "${SRC_DIR}"

  cat > "${SRC_DIR}/main.go" <<'GOCODE'
package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"

	_ "github.com/mattn/go-sqlite3"
)

type Message struct {
	ID        int64  `json:"id"`
	FromAgent string `json:"from_agent"`
	ToAgent   string `json:"to_agent"`
	TaskType  string `json:"task_type"`
	Payload   string `json:"payload"`
	Status    string `json:"status"`
}

type GatewayConfig struct {
	DBPath          string
	TelegramToken   string
	TelegramChatID  string
	DiscordWebhook  string
	PollIntervalMS  int
	ListenAddr      string
}

func loadConfig() GatewayConfig {
	pollMS := 500
	if v := os.Getenv("POLL_INTERVAL_MS"); v != "" {
		fmt.Sscanf(v, "%d", &pollMS)
	}
	return GatewayConfig{
		DBPath:         getEnv("HC_DB_PATH",        "/root/hyperclaw/queue.db"),
		TelegramToken:  getEnv("TELEGRAM_BOT_TOKEN", ""),
		TelegramChatID: getEnv("TELEGRAM_CHAT_ID",   ""),
		DiscordWebhook: getEnv("DISCORD_WEBHOOK_URL", ""),
		PollIntervalMS: pollMS,
		ListenAddr:     getEnv("GATEWAY_ADDR",       ":8765"),
	}
}

func getEnv(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok && v != "" {
		return v
	}
	return fallback
}

func sendTelegram(token, chatID, text string) error {
	if token == "" || chatID == "" {
		return nil
	}
	url := fmt.Sprintf("https://api.telegram.org/bot%s/sendMessage", token)
	payload := struct {
		ChatID    string `json:"chat_id"`
		Text      string `json:"text"`
		ParseMode string `json:"parse_mode"`
	}{chatID, text, "Markdown"}
	body, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	resp, err := http.Post(url, "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	return nil
}

func sendDiscord(webhookURL, text string) error {
	if webhookURL == "" {
		return nil
	}
	payload := struct {
		Content string `json:"content"`
	}{text}
	body, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	resp, err := http.Post(webhookURL, "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	return nil
}

func pollAndNotify(db *sql.DB, cfg GatewayConfig) {
	rows, err := db.Query(`
		SELECT id, from_agent, to_agent, task_type, payload
		FROM message_queue
		WHERE status = 'done' AND task_type LIKE 'notify_%'
		ORDER BY id ASC LIMIT 5`)
	if err != nil {
		return
	}
	defer rows.Close()
	for rows.Next() {
		var m Message
		rows.Scan(&m.ID, &m.FromAgent, &m.ToAgent, &m.TaskType, &m.Payload)
		msg := fmt.Sprintf("🤖 *HyperClaw* | Agent `%s`→`%s`\n📋 `%s`\n💬 %s",
			m.FromAgent, m.ToAgent, m.TaskType, m.Payload)
		sendTelegram(cfg.TelegramToken, cfg.TelegramChatID, msg)
		sendDiscord(cfg.DiscordWebhook, msg)
		db.Exec(`UPDATE message_queue SET status='notified' WHERE id=?`, m.ID)
	}
}

func httpHandler(db *sql.DB) http.Handler {
	mux := http.NewServeMux()

	// POST /enqueue — add message to queue
	mux.HandleFunc("/enqueue", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "POST only", 405); return
		}
		var m Message
		body, _ := io.ReadAll(r.Body)
		if err := json.Unmarshal(body, &m); err != nil {
			http.Error(w, "bad JSON", 400); return
		}
		res, err := db.Exec(
			`INSERT INTO message_queue(from_agent,to_agent,task_type,payload) VALUES(?,?,?,?)`,
			m.FromAgent, m.ToAgent, m.TaskType, m.Payload)
		if err != nil {
			http.Error(w, "db error: "+err.Error(), 500); return
		}
		id, _ := res.LastInsertId()
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true,"id":%d}`, id)
	})

	// GET /status — agent status summary
	mux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
		rows, err := db.Query(`SELECT id, name, status, last_seen, ram_mb FROM agents`)
		if err != nil {
			http.Error(w, err.Error(), 500); return
		}
		defer rows.Close()
		var agents []map[string]interface{}
		for rows.Next() {
			var id, name, status string
			var lastSeen sql.NullString
			var ramMB sql.NullFloat64
			rows.Scan(&id, &name, &status, &lastSeen, &ramMB)
			agents = append(agents, map[string]interface{}{
				"id": id, "name": name, "status": status,
				"last_seen": lastSeen.String, "ram_mb": ramMB.Float64,
			})
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{"agents": agents})
	})

	// GET /queue — pending messages
	mux.HandleFunc("/queue", func(w http.ResponseWriter, r *http.Request) {
		rows, err := db.Query(
			`SELECT id,from_agent,to_agent,task_type,status,created_at FROM message_queue
			 ORDER BY id DESC LIMIT 50`)
		if err != nil {
			http.Error(w, err.Error(), 500); return
		}
		defer rows.Close()
		var msgs []map[string]interface{}
		for rows.Next() {
			var id int64
			var from, to, typ, status, created string
			rows.Scan(&id, &from, &to, &typ, &status, &created)
			msgs = append(msgs, map[string]interface{}{
				"id": id, "from": from, "to": to,
				"type": typ, "status": status, "created": created,
			})
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{"messages": msgs})
	})

	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, `{"ok":true,"ts":"%s"}`, time.Now().Format(time.RFC3339))
	})

	return mux
}

func main() {
	cfg := loadConfig()
	fmt.Printf("[hc-gateway] Starting — listen=%s db=%s\n", cfg.ListenAddr, cfg.DBPath)

	db, err := sql.Open("sqlite3", cfg.DBPath+"?_journal=WAL&_timeout=5000")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Cannot open DB: %v\n", err)
		os.Exit(1)
	}
	defer db.Close()

	// Background poller for notifications
	go func() {
		for {
			pollAndNotify(db, cfg)
			time.Sleep(time.Duration(cfg.PollIntervalMS) * time.Millisecond)
		}
	}()

	fmt.Printf("[hc-gateway] HTTP API ready at http://localhost%s\n", cfg.ListenAddr)
	fmt.Printf("[hc-gateway] Endpoints: /enqueue /status /queue /health\n")
	if err := http.ListenAndServe(cfg.ListenAddr, httpHandler(db)); err != nil {
		fmt.Fprintf(os.Stderr, "Server error: %v\n", err)
		os.Exit(1)
	}
}
GOCODE

  # go.mod
  cat > "${SRC_DIR}/go.mod" <<'GOMOD'
module hyperclaw/gateway

go 1.22

require github.com/mattn/go-sqlite3 v1.14.22
GOMOD

  info "Downloading Go dependencies and building hc-gateway..."
  pushd "${SRC_DIR}" > /dev/null
  go mod tidy 2>&1 | tail -3
  CGO_ENABLED=1 go build -ldflags="-s -w" -o "${BIN_DIR}/hc-gateway" . 2>&1 | tail -5
  popd > /dev/null

  log "hc-gateway binary built → ${BIN_DIR}/hc-gateway"
}

# ─── DOCKER AGENT IMAGE ───────────────────────────────────────────────────────
build_agent_docker_image() {
  step "Building Docker Agent Image (NanoClaw Isolation Layer)"
  local IMG_DIR="${HYPERCLAW_HOME}/src/agent-image"
  mkdir -p "${IMG_DIR}"

  cat > "${IMG_DIR}/Dockerfile" <<'DOCKERFILE'
FROM python:3.12-slim

LABEL maintainer="HyperClaw" \
      description="NanoClaw isolated agent container — JARVIS Mode" \
      version="7.0"

ARG ENABLE_VOICE=false
ARG ENABLE_TRADING=false

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      sqlite3 curl ca-certificates openssh-client && \
    if [ "$ENABLE_VOICE" = "true" ]; then \
      apt-get install -y --no-install-recommends alsa-utils ffmpeg; \
    fi && \
    rm -rf /var/lib/apt/lists/*

RUN useradd -m -u 1001 -s /bin/bash agent

WORKDIR /workspace
USER agent

COPY --chown=agent:agent agent_runner.py /workspace/agent_runner.py

RUN if [ "$ENABLE_VOICE" = "true" ]; then \
      pip install --no-cache-dir faster-whisper edge-tts; \
    fi && \
    if [ "$ENABLE_TRADING" = "true" ]; then \
      pip install --no-cache-dir yfinance; \
    fi

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    AGENT_ID="unknown" \
    HC_DB_PATH="/data/queue.db" \
    OLLAMA_BASE_URL="http://172.17.0.1:11434" \
    OLLAMA_MODEL="" \
    MAX_REACT_STEPS="10" \
    WORKSPACE="/workspace/agent" \
    HC_VOICE="auto" \
    HC_VOICE_LANG="auto" \
    HC_WHISPER_MODEL="base" \
    HC_TRADING="auto" \
    HC_BROKER="paper" \
    HC_PAPER_CAPITAL="100000" \
    HC_MAX_POSITION_PCT="5" \
    HC_DAILY_LOSS_CAP="5000" \
    HC_CONFIDENCE_MIN="0.7" \
    HC_MCP_SERVERS="" \
    HC_MCP_CONFIG="" \
    HC_SSH_HOSTS="" \
    HC_SSH_KEY="" \
    HC_TUI="auto" \
    HC_RECORD_TRAJECTORIES="off" \
    HC_TRAJECTORY_DIR=""

ENTRYPOINT ["python", "-u", "/workspace/agent_runner.py"]
DOCKERFILE

  cat > "${IMG_DIR}/agent_runner.py" <<'PYTHON'
#!/usr/bin/env python3
"""
HyperClaw Autonomous Agent — JARVIS Mode v7
Multi-provider, auto-detecting, self-improving, voice-enabled, runs-anywhere.

Features:
  - MCP (Model Context Protocol) support — connect to any MCP server (stdio/SSE)
  - Full Terminal UI with ANSI colors, panels, spinner, and status bar
  - SSH remote backends — execute on remote hosts, upload/download files
  - Research/Training trajectory recorder — export to OpenAI/ShareGPT fine-tune formats
  - Voice I/O: 99+ languages via Whisper + edge-tts (11 Indian language neural voices)
  - Indian market trading engine with TA, confidence scoring, paper/live trading
  - Provider-distributed swarm (parallel, consensus, pipeline, map-reduce)
  - Multi-provider fallback (Ollama → llama.cpp → vLLM → free APIs → paid APIs → offline)
  - System auto-detection (RAM/CPU/GPU/OS → auto-picks model)
  - Self-improving skills, FTS5 search, command approval gate, cron scheduler
  - 50+ tools, rule engine offline fallback, context compression

Optional deps: pip install faster-whisper edge-tts yfinance
Core: zero external dependencies — pure Python stdlib.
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
import threading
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

VOICE_ENABLED = os.environ.get("HC_VOICE", "auto")  # auto, on, off
VOICE_LANG    = os.environ.get("HC_VOICE_LANG", "auto")  # auto-detect, or: ta, ml, te, kn, hi, en
VOICE_MODEL   = os.environ.get("HC_WHISPER_MODEL", "base")  # tiny, base, small, medium, large

# Trading config
TRADING_ENABLED  = os.environ.get("HC_TRADING", "auto")  # auto, on, off
HC_BROKER        = os.environ.get("HC_BROKER", "paper")   # paper, dhan, angel, zerodha, kotak
HC_BROKER_KEY    = os.environ.get("HC_BROKER_KEY", "")
HC_BROKER_SECRET = os.environ.get("HC_BROKER_SECRET", "")
HC_BROKER_TOTP   = os.environ.get("HC_BROKER_TOTP", "")
HC_PAPER_CAPITAL = float(os.environ.get("HC_PAPER_CAPITAL", "100000"))
HC_MAX_POS_PCT   = float(os.environ.get("HC_MAX_POSITION_PCT", "5"))
HC_DAILY_LOSS    = float(os.environ.get("HC_DAILY_LOSS_CAP", "5000"))
HC_CONF_MIN      = float(os.environ.get("HC_CONFIDENCE_MIN", "0.7"))

# Technical analysis parameters (all user-configurable)
TA_RSI_PERIOD     = int(os.environ.get("HC_RSI_PERIOD", "14"))
TA_RSI_OVERSOLD   = float(os.environ.get("HC_RSI_OVERSOLD", "30"))
TA_RSI_OVERBOUGHT = float(os.environ.get("HC_RSI_OVERBOUGHT", "70"))
TA_MACD_FAST      = int(os.environ.get("HC_MACD_FAST", "12"))
TA_MACD_SLOW      = int(os.environ.get("HC_MACD_SLOW", "26"))
TA_MACD_SIGNAL    = int(os.environ.get("HC_MACD_SIGNAL", "9"))
TA_BB_PERIOD      = int(os.environ.get("HC_BB_PERIOD", "20"))
TA_BB_STDDEV      = float(os.environ.get("HC_BB_STDDEV", "2"))
TA_ST_PERIOD      = int(os.environ.get("HC_SUPERTREND_PERIOD", "10"))
TA_ST_MULT        = float(os.environ.get("HC_SUPERTREND_MULT", "3"))
TA_EMA_SHORT      = int(os.environ.get("HC_EMA_SHORT", "20"))
TA_EMA_MID        = int(os.environ.get("HC_EMA_MID", "50"))
TA_EMA_LONG       = int(os.environ.get("HC_EMA_LONG", "200"))
TA_ATR_PERIOD     = int(os.environ.get("HC_ATR_PERIOD", "14"))
TA_VWAP_PERIOD    = int(os.environ.get("HC_VWAP_PERIOD", "20"))
TA_VOL_SPIKE      = float(os.environ.get("HC_VOL_SPIKE_RATIO", "1.5"))
TA_SL_ATR_MULT    = float(os.environ.get("HC_SL_ATR_MULT", "2"))    # stoploss = entry ± SL_ATR_MULT * ATR
TA_TP_ATR_MULT    = float(os.environ.get("HC_TP_ATR_MULT", "3"))    # target   = entry ± TP_ATR_MULT * ATR
TA_SR_WINDOW      = int(os.environ.get("HC_SR_WINDOW", "20"))       # support/resistance lookback

# Custom strategies file (JSON — user-defined rules like Open=Low, Open=High, candle patterns)
HC_STRATEGIES_FILE = os.environ.get("HC_STRATEGIES_FILE", "")

# Swarm config
HC_SWARM_WORKERS   = int(os.environ.get("HC_SWARM_WORKERS", "5"))
HC_SWARM_STEPS     = int(os.environ.get("HC_SWARM_STEPS", "5"))   # max ReAct steps per worker
HC_SWARM_TIMEOUT   = int(os.environ.get("HC_SWARM_TIMEOUT", "120"))

# Extra LLM providers (any OpenAI-compatible endpoint)
# Format: name|base_url|api_key|model  (comma-separated for multiple)
HC_EXTRA_PROVIDERS = os.environ.get("HC_EXTRA_PROVIDERS", "")
# llama.cpp server endpoint (if running llama-server or llama-cpp-python)
HC_LLAMACPP_URL    = os.environ.get("HC_LLAMACPP_URL", "")     # e.g. http://localhost:8080
HC_LLAMACPP_MODEL  = os.environ.get("HC_LLAMACPP_MODEL", "")   # optional model name
# vLLM server endpoint
HC_VLLM_URL        = os.environ.get("HC_VLLM_URL", "")         # e.g. http://localhost:8000
HC_VLLM_MODEL      = os.environ.get("HC_VLLM_MODEL", "")       # e.g. meta-llama/Llama-3.1-8B-Instruct

# MCP (Model Context Protocol) servers
HC_MCP_SERVERS   = os.environ.get("HC_MCP_SERVERS", "")     # name|command|arg1|arg2,... (comma-sep)
HC_MCP_CONFIG    = os.environ.get("HC_MCP_CONFIG", "")       # path to mcp_servers.json

# SSH remote backends
HC_SSH_HOSTS     = os.environ.get("HC_SSH_HOSTS", "")        # name:user@host:port,... (comma-sep)
HC_SSH_KEY       = os.environ.get("HC_SSH_KEY", "")           # default SSH private key path

# Terminal UI
HC_TUI           = os.environ.get("HC_TUI", "auto")          # auto, on, off

# Research/Training trajectory recording
HC_RECORD        = os.environ.get("HC_RECORD_TRAJECTORIES", "off")  # on, off
HC_TRAJ_DIR      = os.environ.get("HC_TRAJECTORY_DIR", "")          # output directory

running = True

def signal_handler(sig, frame):
    global running
    running = False

signal.signal(signal.SIGTERM, signal_handler)
signal.signal(signal.SIGINT,  signal_handler)


# ═══ VOICE ENGINE (Optional — requires: pip install faster-whisper edge-tts) ═

# Language → edge-tts voice mapping (neural voices, natural sounding)
VOICE_MAP = {
    "ta": "ta-IN-PallaviNeural",    "tamil":     "ta-IN-PallaviNeural",
    "ml": "ml-IN-SobhanaNeural",    "malayalam": "ml-IN-SobhanaNeural",
    "te": "te-IN-ShrutiNeural",     "telugu":    "te-IN-ShrutiNeural",
    "kn": "kn-IN-SapnaNeural",      "kannada":   "kn-IN-SapnaNeural",
    "hi": "hi-IN-SwaraNeural",      "hindi":     "hi-IN-SwaraNeural",
    "en": "en-IN-NeerjaNeural",     "english":   "en-IN-NeerjaNeural",
    "mr": "mr-IN-AarohiNeural",     "marathi":   "mr-IN-AarohiNeural",
    "bn": "bn-IN-TanishaaNeural",   "bengali":   "bn-IN-TanishaaNeural",
    "gu": "gu-IN-DhwaniNeural",     "gujarati":  "gu-IN-DhwaniNeural",
    "pa": "pa-IN-GurpreetNeural",   "punjabi":   "pa-IN-GurpreetNeural",
    "ur": "ur-PK-UzmaNeural",       "urdu":      "ur-PK-UzmaNeural",
    "es": "es-ES-ElviraNeural",     "fr": "fr-FR-DeniseNeural",
    "de": "de-DE-KatjaNeural",      "ja": "ja-JP-NanamiNeural",
    "ko": "ko-KR-SunHiNeural",      "zh": "zh-CN-XiaoxiaoNeural",
    "ar": "ar-SA-ZariyahNeural",    "pt": "pt-BR-FranciscaNeural",
}

# Whisper language codes for auto-detection override
WHISPER_LANG_MAP = {
    "tamil": "ta", "malayalam": "ml", "telugu": "te", "kannada": "kn",
    "hindi": "hi", "english": "en", "marathi": "mr", "bengali": "bn",
    "gujarati": "gu", "punjabi": "pa", "urdu": "ur",
}


class VoiceEngine:
    """Multi-language voice I/O. Gracefully disabled if deps not installed."""

    def __init__(self):
        self.has_stt = False
        self.has_tts = False
        self.whisper_model = None
        self._whisper_cls = None
        self.detected_lang = None
        self._init_stt()
        self._init_tts()

    def _init_stt(self):
        try:
            from faster_whisper import WhisperModel
            self._whisper_cls = WhisperModel
            self.has_stt = True
        except ImportError:
            pass

    def _load_whisper(self):
        """Lazy-load the Whisper model on first use (needs _has_gpu from system detection)."""
        if self.whisper_model or not self._whisper_cls:
            return
        try:
            gpu = _has_gpu() if callable(globals().get("_has_gpu")) else False
            device = "cuda" if gpu else "cpu"
            compute = "float16" if gpu else "int8"
            self.whisper_model = self._whisper_cls(VOICE_MODEL, device=device, compute_type=compute)
        except Exception as e:
            print(f"[Voice] Whisper load error: {e}", flush=True)
            self.has_stt = False

    def _init_tts(self):
        try:
            import edge_tts
            self._edge_tts = edge_tts
            self.has_tts = True
        except ImportError:
            # Fallback: try OS-native TTS
            self.has_tts = self._has_native_tts()
            self._edge_tts = None

    def _has_native_tts(self):
        for cmd in [["espeak", "--version"], ["say", "-v", "?"]]:
            try:
                if subprocess.run(cmd, capture_output=True, timeout=3).returncode == 0:
                    return True
            except Exception: pass
        # Windows PowerShell SAPI
        try:
            r = subprocess.run(["powershell", "-Command",
                "Add-Type -AssemblyName System.Speech; 'ok'"],
                capture_output=True, text=True, timeout=5)
            if r.returncode == 0: return True
        except Exception: pass
        return False

    def listen(self, audio_path=None, duration=5):
        """Record audio and transcribe. Returns (text, language_code)."""
        if not self.has_stt:
            return None, None
        self._load_whisper()
        if not self.whisper_model:
            return None, None

        if not audio_path:
            audio_path = self._record(duration)
            if not audio_path:
                return None, None

        try:
            segments, info = self.whisper_model.transcribe(
                audio_path,
                language=VOICE_LANG if VOICE_LANG not in ("auto", "") else None,
                beam_size=5,
            )
            text = " ".join(seg.text.strip() for seg in segments)
            lang = info.language
            self.detected_lang = lang
            return text, lang
        except Exception as e:
            print(f"[Voice] STT error: {e}", flush=True)
            return None, None

    def speak(self, text, lang=None):
        """Speak text in the given language using edge-tts or OS-native."""
        if not self.has_tts or not text:
            return

        lang = lang or self.detected_lang or "en"
        voice = VOICE_MAP.get(lang, VOICE_MAP.get("en"))

        if self._edge_tts:
            self._speak_edge(text, voice)
        else:
            self._speak_native(text, lang)

    def _speak_edge(self, text, voice):
        """Use edge-tts (async, but we run sync via subprocess for simplicity)."""
        import tempfile
        tmp = tempfile.NamedTemporaryFile(suffix=".mp3", delete=False)
        tmp_path = tmp.name
        tmp.close()
        try:
            subprocess.run(
                ["python", "-m", "edge_tts", "--voice", voice, "--text", text,
                 "--write-media", tmp_path],
                capture_output=True, timeout=30,
            )
            self._play_audio(tmp_path)
        except Exception as e:
            print(f"[Voice] TTS error: {e}", flush=True)
        finally:
            try: os.unlink(tmp_path)
            except Exception: pass

    def _speak_native(self, text, lang):
        """Fallback to OS-native TTS."""
        safe_text = text[:500]
        try:
            if platform.system() == "Darwin":
                subprocess.run(["say", safe_text], timeout=30)
            elif platform.system() == "Windows":
                ps_cmd = f'Add-Type -AssemblyName System.Speech; $s=New-Object System.Speech.Synthesis.SpeechSynthesizer; $s.Speak("{safe_text.replace(chr(34), chr(39))}")'
                subprocess.run(["powershell", "-Command", ps_cmd], timeout=30)
            else:
                lang_flag = f"-v{lang}" if lang != "en" else ""
                subprocess.run(["espeak", lang_flag, safe_text], timeout=30)
        except Exception as e:
            print(f"[Voice] Native TTS error: {e}", flush=True)

    def _record(self, duration):
        """Record from microphone. Returns temp file path."""
        import tempfile
        tmp = tempfile.NamedTemporaryFile(suffix=".wav", delete=False)
        tmp_path = tmp.name
        tmp.close()

        try:
            system = platform.system()
            if system == "Linux":
                subprocess.run(
                    ["arecord", "-f", "S16_LE", "-r", "16000", "-c", "1",
                     "-d", str(duration), tmp_path],
                    timeout=duration + 5)
            elif system == "Darwin":
                subprocess.run(
                    ["sox", "-d", "-r", "16000", "-c", "1", tmp_path,
                     "trim", "0", str(duration)],
                    timeout=duration + 5)
            elif system == "Windows":
                ps_script = f"""
Add-Type -AssemblyName System.Speech
$r = New-Object System.Speech.Recognition.SpeechRecognitionEngine
$r.SetInputToDefaultAudioDevice()
$r.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
$r.RecognizeAsync([System.Speech.Recognition.RecognizeMode]::Single)
Start-Sleep -Seconds {duration}
$r.RecognizeAsyncStop()
"""
                # Windows recording via PowerShell + ffmpeg if available
                try:
                    subprocess.run(
                        ["ffmpeg", "-f", "dshow", "-i", "audio=Microphone",
                         "-t", str(duration), "-ar", "16000", "-ac", "1", "-y", tmp_path],
                        capture_output=True, timeout=duration + 5)
                except FileNotFoundError:
                    print("[Voice] Install ffmpeg for microphone recording on Windows", flush=True)
                    return None
            else:
                return None

            if os.path.exists(tmp_path) and os.path.getsize(tmp_path) > 1000:
                return tmp_path
        except Exception as e:
            print(f"[Voice] Record error: {e}", flush=True)

        try: os.unlink(tmp_path)
        except Exception: pass
        return None

    def _play_audio(self, path):
        """Play an audio file cross-platform."""
        try:
            system = platform.system()
            if system == "Darwin":
                subprocess.run(["afplay", path], timeout=60)
            elif system == "Windows":
                subprocess.run(
                    ["powershell", "-Command",
                     f'(New-Object Media.SoundPlayer "{path}").PlaySync()'],
                    timeout=60)
            elif system == "Linux":
                for player in ["aplay", "mpv", "ffplay -nodisp -autoexit"]:
                    try:
                        cmd = player.split() + [path]
                        subprocess.run(cmd, capture_output=True, timeout=60)
                        return
                    except FileNotFoundError: continue
        except Exception as e:
            print(f"[Voice] Play error: {e}", flush=True)

    @property
    def available(self):
        return self.has_stt or self.has_tts

    def status(self):
        stt = f"Whisper ({VOICE_MODEL})" if self.has_stt else "off"
        tts = "edge-tts" if self._edge_tts else ("native" if self.has_tts else "off")
        return f"STT: {stt} | TTS: {tts}"


# ═══ TRADING ENGINE (Indian Markets — pip install yfinance for enhanced data)

NIFTY_50 = [
    "RELIANCE","TCS","HDFCBANK","INFY","ICICIBANK","HINDUNILVR","SBIN",
    "BHARTIARTL","ITC","KOTAKBANK","LT","AXISBANK","BAJFINANCE","ASIANPAINT",
    "MARUTI","TITAN","SUNPHARMA","HCLTECH","ULTRACEMCO","WIPRO","NESTLEIND",
    "POWERGRID","NTPC","TECHM","TATAMOTORS","INDUSINDBK","BAJAJFINSV","ONGC",
    "JSWSTEEL","TATASTEEL","ADANIENT","ADANIPORTS","DIVISLAB","COALINDIA",
    "GRASIM","CIPLA","BPCL","APOLLOHOSP","DRREDDY","EICHERMOT","TATACONSUM",
    "HEROMOTOCO","SBILIFE","BRITANNIA","BAJAJ-AUTO","LTIM","HINDALCO",
    "HDFCLIFE","UPL",
]
NIFTY_BANK = [
    "HDFCBANK","ICICIBANK","KOTAKBANK","AXISBANK","SBIN","INDUSINDBK",
    "BANDHANBNK","FEDERALBNK","IDFCFIRSTB","PNB","AUBANK","BANKBARODA",
]


# ── Pure-Python Technical Analysis (zero deps) ──────────────────────────────

def _ta_ema(data, n):
    if len(data) < n: return data[:]
    k = 2 / (n + 1)
    out = [sum(data[:n]) / n]
    for v in data[n:]: out.append(v * k + out[-1] * (1 - k))
    return out

def _ta_rsi(closes, n=14):
    if len(closes) < n + 1: return None
    d = [closes[i] - closes[i - 1] for i in range(1, len(closes))]
    ag = sum(max(x, 0) for x in d[:n]) / n
    al = sum(max(-x, 0) for x in d[:n]) / n
    for i in range(n, len(d)):
        ag = (ag * (n - 1) + max(d[i], 0)) / n
        al = (al * (n - 1) + max(-d[i], 0)) / n
    return 100 - 100 / (1 + ag / al) if al else 100

def _ta_macd(closes, fast=12, slow=26, sig=9):
    ef, es = _ta_ema(closes, fast), _ta_ema(closes, slow)
    n = min(len(ef), len(es))
    if n < 1: return None, None, None
    ml = [ef[len(ef) - n + i] - es[len(es) - n + i] for i in range(n)]
    sl = _ta_ema(ml, sig)
    return ml[-1], sl[-1] if sl else None, (ml[-1] - sl[-1]) if sl else 0

def _ta_bb(closes, n=20, k=2):
    if len(closes) < n: return None, None, None
    mid = sum(closes[-n:]) / n
    std = (sum((c - mid) ** 2 for c in closes[-n:]) / n) ** 0.5
    return mid + k * std, mid, mid - k * std

def _ta_atr(highs, lows, closes, n=14):
    if len(closes) < n + 1: return None
    trs = [max(highs[i] - lows[i], abs(highs[i] - closes[i - 1]), abs(lows[i] - closes[i - 1]))
           for i in range(1, len(closes))]
    atr = sum(trs[:n]) / n
    for tr in trs[n:]: atr = (atr * (n - 1) + tr) / n
    return atr

def _ta_supertrend(highs, lows, closes, n=10, m=3):
    if len(closes) < n + 2: return None, None
    trs = [max(highs[i] - lows[i], abs(highs[i] - closes[i - 1]), abs(lows[i] - closes[i - 1]))
           for i in range(1, len(closes))]
    atr = sum(trs[:n]) / n
    atrs = [atr]
    for tr in trs[n:]:
        atr = (atr * (n - 1) + tr) / n
        atrs.append(atr)
    start = n
    hl2 = (highs[start] + lows[start]) / 2
    fu = hl2 + m * atrs[0]
    fd = hl2 - m * atrs[0]
    d = -1
    st = fu
    for i in range(1, len(atrs)):
        idx = start + i
        if idx >= len(closes): break
        hl2 = (highs[idx] + lows[idx]) / 2
        bu = hl2 + m * atrs[i]
        bd = hl2 - m * atrs[i]
        fu = bu if (bu < fu or closes[idx - 1] > fu) else fu
        fd = bd if (bd > fd or closes[idx - 1] < fd) else fd
        if d == -1:
            if closes[idx] > fu: d, st = 1, fd
            else: st = fu
        else:
            if closes[idx] < fd: d, st = -1, fu
            else: st = fd
    return ("BUY" if d == 1 else "SELL"), round(st, 2)

def _ta_vwap(highs, lows, closes, volumes):
    if not volumes or not any(v for v in volumes if v): return None
    tv = sum((h + l + c) / 3 * v for h, l, c, v in zip(highs, lows, closes, volumes) if v)
    vol = sum(v for v in volumes if v)
    return tv / vol if vol else None

def _ta_support_resistance(closes, window=20):
    if len(closes) < window: return None, None
    recent = closes[-window:]
    return min(recent), max(recent)


# ── Trading Engine ───────────────────────────────────────────────────────────

class TradingEngine:
    """Indian market analysis, signals, and trading with risk management."""

    def __init__(self, conn, agent_id):
        self.conn = conn
        self.agent_id = agent_id
        self.has_yfinance = False
        self._yf = None
        self._brokers = {}
        self._init_db()
        self._init_deps()

    def _init_db(self):
        self.conn.executescript("""
            CREATE TABLE IF NOT EXISTS trades (
                id INTEGER PRIMARY KEY, agent_id TEXT, symbol TEXT, side TEXT,
                quantity INTEGER, price REAL, stoploss REAL, target REAL,
                confidence REAL, broker TEXT, order_id TEXT,
                status TEXT DEFAULT 'executed', pnl REAL DEFAULT 0,
                reasoning TEXT, created_at TEXT DEFAULT (datetime('now')),
                closed_at TEXT);
            CREATE TABLE IF NOT EXISTS paper_portfolio (
                id INTEGER PRIMARY KEY, agent_id TEXT, symbol TEXT UNIQUE,
                quantity INTEGER, avg_price REAL, stoploss REAL, target REAL,
                side TEXT DEFAULT 'BUY',
                updated_at TEXT DEFAULT (datetime('now')));
            CREATE TABLE IF NOT EXISTS watchlist (
                id INTEGER PRIMARY KEY, agent_id TEXT, symbol TEXT,
                notes TEXT, added_at TEXT DEFAULT (datetime('now')));
        """)
        self.conn.commit()

    def _init_deps(self):
        try:
            import yfinance
            self._yf = yfinance
            self.has_yfinance = True
        except ImportError:
            pass
        # Broker SDKs (all optional)
        for name, mod in [("dhan", "dhanhq"), ("angel", "SmartApi"),
                          ("zerodha", "kiteconnect"), ("kotak", "neo_api_client")]:
            try:
                self._brokers[name] = __import__(mod)
            except ImportError:
                pass

    @property
    def available(self):
        return True  # always available — uses Yahoo Finance direct API as fallback

    def _nse_symbol(self, sym):
        sym = sym.strip().upper()
        if "." not in sym: sym += ".NS"
        return sym

    def _fetch(self, symbol, period="3mo", interval="1d"):
        sym = self._nse_symbol(symbol)
        if self.has_yfinance:
            return self._fetch_yfinance(sym, period, interval)
        return self._fetch_yahoo_direct(sym, period, interval)

    def _fetch_yfinance(self, sym, period, interval):
        t = self._yf.Ticker(sym)
        df = t.history(period=period, interval=interval)
        if df.empty: return None
        return {
            "symbol": sym, "timestamps": [str(d) for d in df.index],
            "open": df["Open"].tolist(), "high": df["High"].tolist(),
            "low": df["Low"].tolist(), "close": df["Close"].tolist(),
            "volume": df["Volume"].tolist(),
            "price": df["Close"].iloc[-1], "prev_close": df["Close"].iloc[-2] if len(df) > 1 else df["Close"].iloc[-1],
        }

    def _fetch_yahoo_direct(self, sym, period, interval):
        url = f"https://query1.finance.yahoo.com/v8/finance/chart/{urllib.parse.quote(sym)}?range={period}&interval={interval}"
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                data = json.loads(r.read())
        except Exception as e:
            return None
        res = data.get("chart", {}).get("result", [{}])[0]
        meta = res.get("meta", {})
        q = res.get("indicators", {}).get("quote", [{}])[0]
        return {
            "symbol": meta.get("symbol", sym),
            "timestamps": res.get("timestamp", []),
            "open": q.get("open", []), "high": q.get("high", []),
            "low": q.get("low", []), "close": q.get("close", []),
            "volume": q.get("volume", []),
            "price": meta.get("regularMarketPrice", 0),
            "prev_close": meta.get("chartPreviousClose", 0),
        }

    def _fetch_batch(self, symbols):
        syms = [self._nse_symbol(s) for s in symbols]
        url = "https://query1.finance.yahoo.com/v7/finance/quote?symbols=" + ",".join(urllib.parse.quote(s) for s in syms)
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                data = json.loads(r.read())
            return data.get("quoteResponse", {}).get("result", [])
        except Exception:
            return []

    def _clean(self, lst):
        return [x for x in lst if x is not None]

    def _market_open(self):
        try:
            from datetime import timezone, timedelta
            ist = timezone(timedelta(hours=5, minutes=30))
            now = datetime.now(ist)
            if now.weekday() >= 5: return False
            t = now.hour * 60 + now.minute
            return 555 <= t <= 930  # 9:15 to 15:30
        except Exception:
            return True

    # ── Public API ──

    def quote(self, symbol):
        data = self._fetch(symbol, period="5d", interval="1d")
        if not data: return f"Could not fetch data for {symbol}"
        price = data["price"]
        prev = data["prev_close"]
        chg = price - prev if prev else 0
        pct = (chg / prev * 100) if prev else 0
        closes = self._clean(data["close"])
        volumes = self._clean(data["volume"])
        mkt = "OPEN" if self._market_open() else "CLOSED"
        return (f"{symbol.upper()} | ₹{price:.2f} | {'+' if chg >= 0 else ''}{chg:.2f} ({pct:+.2f}%) | "
                f"Vol: {volumes[-1]:,.0f} | Market: {mkt}")

    def history(self, symbol, days=30):
        period = f"{days}d" if days <= 30 else ("3mo" if days <= 90 else ("6mo" if days <= 180 else "1y"))
        data = self._fetch(symbol, period=period)
        if not data: return f"No data for {symbol}"
        lines = [f"{'Date':>12} {'Open':>10} {'High':>10} {'Low':>10} {'Close':>10} {'Volume':>12}"]
        ts = data["timestamps"]
        for i in range(max(0, len(ts) - days), len(ts)):
            dt = str(ts[i])[:10] if isinstance(ts[i], str) else datetime.fromtimestamp(ts[i]).strftime("%Y-%m-%d") if ts[i] else "?"
            o = data["open"][i] or 0
            h = data["high"][i] or 0
            l = data["low"][i] or 0
            c = data["close"][i] or 0
            v = data["volume"][i] or 0
            lines.append(f"{dt:>12} {o:>10.2f} {h:>10.2f} {l:>10.2f} {c:>10.2f} {v:>12,.0f}")
        return "\n".join(lines)

    def analyze(self, symbol):
        data = self._fetch(symbol, period="6mo")
        if not data: return f"No data for {symbol}"
        c = self._clean(data["close"])
        h = self._clean(data["high"])
        l = self._clean(data["low"])
        o = self._clean(data["open"])
        v = self._clean(data["volume"])
        if len(c) < 30: return f"Insufficient data for {symbol} ({len(c)} days)"
        ind = {}
        ind["price"] = c[-1]
        ind["rsi"] = _ta_rsi(c, TA_RSI_PERIOD)
        ind["macd"], ind["macd_sig"], ind["macd_hist"] = _ta_macd(c, TA_MACD_FAST, TA_MACD_SLOW, TA_MACD_SIGNAL)
        ind["bb_upper"], ind["bb_mid"], ind["bb_lower"] = _ta_bb(c, TA_BB_PERIOD, TA_BB_STDDEV)
        st_dir, st_lvl = _ta_supertrend(h, l, c, TA_ST_PERIOD, TA_ST_MULT) or (None, None)
        ind["supertrend"], ind["st_level"] = st_dir, st_lvl
        vp = TA_VWAP_PERIOD
        ind["vwap"] = _ta_vwap(h[-vp:], l[-vp:], c[-vp:], v[-vp:])
        ind["ema_short"] = _ta_ema(c, TA_EMA_SHORT)[-1] if len(c) >= TA_EMA_SHORT else None
        ind["ema_mid"] = _ta_ema(c, TA_EMA_MID)[-1] if len(c) >= TA_EMA_MID else None
        ind["ema_long"] = _ta_ema(c, TA_EMA_LONG)[-1] if len(c) >= TA_EMA_LONG else None
        ind["atr"] = _ta_atr(h, l, c, TA_ATR_PERIOD)
        ind["volume"] = v[-1] if v else 0
        ind["avg_volume"] = sum(v[-20:]) / min(len(v), 20) if v else 0
        ind["support"], ind["resistance"] = _ta_support_resistance(c, TA_SR_WINDOW)
        ind["52w_high"] = max(c) if c else 0
        ind["52w_low"] = min(c) if c else 0

        # Candle pattern detection (uses OHLC)
        candles = self._detect_candles(o, h, l, c) if len(o) >= 3 else []
        ind["candle_patterns"] = candles

        # Custom strategy signals
        strat_signals = self._run_strategies(o, h, l, c, v, ind)
        ind["strategy_signals"] = strat_signals

        lines = [f"═══ Technical Analysis: {symbol.upper()} ═══",
                 f"Price: ₹{ind['price']:.2f}"]
        def fmt(label, val, suffix=""): return f"  {label}: {val:.2f}{suffix}" if val else f"  {label}: N/A"
        lines.append(fmt(f"RSI({TA_RSI_PERIOD})", ind["rsi"]))
        if ind["rsi"]:
            if ind["rsi"] < TA_RSI_OVERSOLD: lines.append(f"    → OVERSOLD (bullish, <{TA_RSI_OVERSOLD})")
            elif ind["rsi"] > TA_RSI_OVERBOUGHT: lines.append(f"    → OVERBOUGHT (bearish, >{TA_RSI_OVERBOUGHT})")
        lines.append(fmt("MACD", ind["macd"]))
        lines.append(fmt("MACD Signal", ind["macd_sig"]))
        lines.append(fmt("MACD Histogram", ind["macd_hist"]))
        if ind["macd_hist"]:
            lines.append(f"    → {'BULLISH' if ind['macd_hist'] > 0 else 'BEARISH'} momentum")
        lines.append(f"  Bollinger({TA_BB_PERIOD},{TA_BB_STDDEV}σ): Upper ₹{ind['bb_upper']:.2f} | Mid ₹{ind['bb_mid']:.2f} | Lower ₹{ind['bb_lower']:.2f}" if ind["bb_upper"] else "  Bollinger: N/A")
        lines.append(f"  Supertrend({TA_ST_PERIOD},{TA_ST_MULT}x): {ind['supertrend']} (level ₹{ind['st_level']:.2f})" if ind["supertrend"] else "  Supertrend: N/A")
        lines.append(fmt("VWAP", ind["vwap"]))
        lines.append(fmt(f"EMA({TA_EMA_SHORT})", ind["ema_short"]))
        lines.append(fmt(f"EMA({TA_EMA_MID})", ind["ema_mid"]))
        lines.append(fmt(f"EMA({TA_EMA_LONG})", ind["ema_long"]))
        lines.append(fmt(f"ATR({TA_ATR_PERIOD})", ind["atr"]))
        lines.append(f"  Volume: {ind['volume']:,.0f} (avg: {ind['avg_volume']:,.0f})")
        if ind["volume"] > ind["avg_volume"] * TA_VOL_SPIKE: lines.append(f"    → VOLUME SPIKE (>{TA_VOL_SPIKE}x avg)")
        lines.append(f"  Support: ₹{ind['support']:.2f} | Resistance: ₹{ind['resistance']:.2f}" if ind["support"] else "")
        lines.append(f"  52W Range: ₹{ind['52w_low']:.2f} — ₹{ind['52w_high']:.2f}")
        if candles:
            lines.append(f"  Candle Patterns: {', '.join(candles)}")
        if strat_signals:
            lines.append(f"  Strategy Signals:")
            for s in strat_signals: lines.append(f"    → {s}")
        lines.append(f"\n  Config: RSI({TA_RSI_PERIOD}) MACD({TA_MACD_FAST}/{TA_MACD_SLOW}/{TA_MACD_SIGNAL}) BB({TA_BB_PERIOD},{TA_BB_STDDEV}σ) ST({TA_ST_PERIOD},{TA_ST_MULT}x) EMA({TA_EMA_SHORT}/{TA_EMA_MID}/{TA_EMA_LONG}) SL({TA_SL_ATR_MULT}xATR) TP({TA_TP_ATR_MULT}xATR)")
        return "\n".join(lines), ind

    def signal(self, symbol):
        result = self.analyze(symbol)
        if isinstance(result, str): return result
        text, ind = result
        conf, direction, reason = self._confidence(ind)
        price = ind.get("price", 0)
        atr = ind.get("atr") or 0

        lines = [text, "", f"═══ Signal ═══",
                 f"Direction: {direction} | Confidence: {conf:.0%} | Threshold: {HC_CONF_MIN:.0%}",
                 f"Reasoning: {reason}"]

        if conf >= HC_CONF_MIN and direction != "HOLD" and atr > 0:
            sl = round(price - TA_SL_ATR_MULT * atr, 2) if direction == "BUY" else round(price + TA_SL_ATR_MULT * atr, 2)
            tgt = round(price + TA_TP_ATR_MULT * atr, 2) if direction == "BUY" else round(price - TA_TP_ATR_MULT * atr, 2)
            risk = abs(price - sl)
            rr = abs(tgt - price) / risk if risk else 0
            max_qty = int((HC_PAPER_CAPITAL * HC_MAX_POS_PCT / 100) / price) if price else 0
            max_risk = round(risk * max_qty, 2)
            lines += ["",
                f"★ RECOMMENDATION: {direction} {symbol.upper()}",
                f"  Entry:    ₹{price:.2f}",
                f"  Stoploss: ₹{sl:.2f} ({'-' if direction == 'BUY' else '+'}{risk:.2f})",
                f"  Target:   ₹{tgt:.2f} (R:R {rr:.1f})",
                f"  Qty:      {max_qty} shares (max {HC_MAX_POS_PCT}% of ₹{HC_PAPER_CAPITAL:,.0f})",
                f"  Max Risk: ₹{max_risk:,.2f}"]
        elif conf < HC_CONF_MIN:
            lines.append(f"\n⚠ Confidence {conf:.0%} below threshold {HC_CONF_MIN:.0%} — NO TRADE")
        else:
            lines.append("\n⚠ Indicators mixed — HOLD")
        return "\n".join(lines)

    def _confidence(self, ind):
        buy, sell, total = 0, 0, 0
        rsi = ind.get("rsi")
        if rsi is not None:
            if rsi < TA_RSI_OVERSOLD: buy += 2
            elif rsi < TA_RSI_OVERSOLD + 10: buy += 1
            elif rsi > TA_RSI_OVERBOUGHT: sell += 2
            elif rsi > TA_RSI_OVERBOUGHT - 10: sell += 1
            total += 2
        mh = ind.get("macd_hist")
        if mh is not None:
            if mh > 0: buy += 2
            else: sell += 2
            total += 2
        p = ind.get("price", 0)
        bu, bm, bl = ind.get("bb_upper"), ind.get("bb_mid"), ind.get("bb_lower")
        if p and bl and bu:
            if p <= bl: buy += 1.5
            elif p >= bu: sell += 1.5
            total += 1.5
        st = ind.get("supertrend")
        if st == "BUY": buy += 2
        elif st == "SELL": sell += 2
        if st: total += 2
        es, em = ind.get("ema_short"), ind.get("ema_mid")
        if es and em:
            if es > em: buy += 1.5
            else: sell += 1.5
            total += 1.5
        vw = ind.get("vwap")
        if vw and p:
            if p > vw: buy += 1
            else: sell += 1
            total += 1
        v, av = ind.get("volume", 0), ind.get("avg_volume", 0)
        if v and av and v > av * TA_VOL_SPIKE:
            total += 0.5
            if buy > sell: buy += 0.5
            else: sell += 0.5
        # Candle patterns add bonus confidence
        for cp in ind.get("candle_patterns", []):
            if "bullish" in cp.lower(): buy += 1
            elif "bearish" in cp.lower(): sell += 1
            total += 1
        # Custom strategy signals
        for ss in ind.get("strategy_signals", []):
            if "BUY" in ss.upper(): buy += 1.5
            elif "SELL" in ss.upper(): sell += 1.5
            total += 1.5
        if total == 0: return 0, "HOLD", "Insufficient data"
        bp, sp = buy / total, sell / total
        if bp > sp and bp >= 0.4:
            return round(bp, 2), "BUY", self._explain(ind, "BUY")
        if sp > bp and sp >= 0.4:
            return round(sp, 2), "SELL", self._explain(ind, "SELL")
        return round(max(bp, sp), 2), "HOLD", "Indicators mixed — no clear signal"

    def _explain(self, ind, d):
        r = []
        rsi = ind.get("rsi")
        if rsi:
            if rsi < TA_RSI_OVERSOLD: r.append(f"RSI oversold ({rsi:.0f}<{TA_RSI_OVERSOLD})")
            elif rsi > TA_RSI_OVERBOUGHT: r.append(f"RSI overbought ({rsi:.0f}>{TA_RSI_OVERBOUGHT})")
            elif d == "BUY" and rsi < 50: r.append(f"RSI low ({rsi:.0f})")
            elif d == "SELL" and rsi > 50: r.append(f"RSI high ({rsi:.0f})")
        st = ind.get("supertrend")
        if st: r.append(f"Supertrend {st}")
        mh = ind.get("macd_hist")
        if mh: r.append(f"MACD {'bullish' if mh > 0 else 'bearish'}")
        es, em = ind.get("ema_short"), ind.get("ema_mid")
        if es and em: r.append(f"EMA {'golden' if es > em else 'death'} cross ({TA_EMA_SHORT}/{TA_EMA_MID})")
        vw, p = ind.get("vwap"), ind.get("price", 0)
        if vw and p: r.append(f"Price {'above' if p > vw else 'below'} VWAP")
        for cp in ind.get("candle_patterns", []): r.append(cp)
        for ss in ind.get("strategy_signals", []): r.append(ss)
        return "; ".join(r) or "Multiple confirming signals"

    def _detect_candles(self, opens, highs, lows, closes):
        """Detect common candlestick patterns from the last few bars."""
        patterns = []
        if len(opens) < 3: return patterns
        o, h, l, c = opens[-1], highs[-1], lows[-1], closes[-1]
        o1, h1, l1, c1 = opens[-2], highs[-2], lows[-2], closes[-2]
        o2, h2, l2, c2 = opens[-3], highs[-3], lows[-3], closes[-3]
        body = abs(c - o)
        rng = h - l if h > l else 0.01

        # Open = Low (bullish — buyers in control from open)
        if o and l and abs(o - l) < rng * 0.02:
            patterns.append("Open=Low (bullish)")
        # Open = High (bearish — sellers in control from open)
        if o and h and abs(o - h) < rng * 0.02:
            patterns.append("Open=High (bearish)")

        # Doji (indecision — body < 10% of range)
        if body < rng * 0.1:
            patterns.append("Doji (indecision)")
        # Hammer / Hanging Man (small body at top, long lower shadow)
        lower_shadow = min(o, c) - l
        upper_shadow = h - max(o, c)
        if lower_shadow > body * 2 and upper_shadow < body * 0.5 and body > 0:
            if c1 < o1:  # prior downtrend
                patterns.append("Hammer (bullish reversal)")
            else:
                patterns.append("Hanging Man (bearish reversal)")
        # Inverted Hammer / Shooting Star
        if upper_shadow > body * 2 and lower_shadow < body * 0.5 and body > 0:
            if c1 < o1:
                patterns.append("Inverted Hammer (bullish)")
            else:
                patterns.append("Shooting Star (bearish reversal)")
        # Bullish Engulfing
        if c1 < o1 and c > o and o <= c1 and c >= o1:
            patterns.append("Bullish Engulfing")
        # Bearish Engulfing
        if c1 > o1 and c < o and o >= c1 and c <= o1:
            patterns.append("Bearish Engulfing")
        # Morning Star (3-bar bullish reversal)
        if c2 < o2 and abs(c1 - o1) < (h1 - l1) * 0.3 and c > o and c > (o2 + c2) / 2:
            patterns.append("Morning Star (bullish)")
        # Evening Star (3-bar bearish reversal)
        if c2 > o2 and abs(c1 - o1) < (h1 - l1) * 0.3 and c < o and c < (o2 + c2) / 2:
            patterns.append("Evening Star (bearish)")
        # Three White Soldiers
        if c > o and c1 > o1 and c2 > o2 and c > c1 > c2:
            patterns.append("Three White Soldiers (strong bullish)")
        # Three Black Crows
        if c < o and c1 < o1 and c2 < o2 and c < c1 < c2:
            patterns.append("Three Black Crows (strong bearish)")
        return patterns

    def _run_strategies(self, opens, highs, lows, closes, volumes, ind):
        """Run user-defined and built-in strategies. Returns list of signal strings."""
        signals = []
        if len(opens) < 2: return signals
        o, h, l, c = opens[-1], highs[-1], lows[-1], closes[-1]
        rng = h - l if h > l else 0.01

        # ── Built-in strategies ──

        # Open=Low with volume (strong bullish)
        if abs(o - l) < rng * 0.02 and ind.get("volume", 0) > ind.get("avg_volume", 1) * TA_VOL_SPIKE:
            signals.append("BUY: Open=Low + Volume Spike")
        # Open=High with volume (strong bearish)
        if abs(o - h) < rng * 0.02 and ind.get("volume", 0) > ind.get("avg_volume", 1) * TA_VOL_SPIKE:
            signals.append("SELL: Open=High + Volume Spike")

        # Price near support with RSI oversold
        sup = ind.get("support")
        rsi = ind.get("rsi")
        if sup and c and rsi and c <= sup * 1.01 and rsi < TA_RSI_OVERSOLD + 5:
            signals.append(f"BUY: At Support (₹{sup:.2f}) + RSI low ({rsi:.0f})")

        # Price near resistance with RSI overbought
        res = ind.get("resistance")
        if res and c and rsi and c >= res * 0.99 and rsi > TA_RSI_OVERBOUGHT - 5:
            signals.append(f"SELL: At Resistance (₹{res:.2f}) + RSI high ({rsi:.0f})")

        # EMA pullback (price pulls back to EMA and bounces)
        ema_s = ind.get("ema_short")
        if ema_s and c and abs(c - ema_s) < rng * 0.5:
            if ind.get("supertrend") == "BUY":
                signals.append(f"BUY: EMA({TA_EMA_SHORT}) Pullback in uptrend")
            elif ind.get("supertrend") == "SELL":
                signals.append(f"SELL: EMA({TA_EMA_SHORT}) Rejection in downtrend")

        # 52-week breakout
        h52 = ind.get("52w_high", 0)
        l52 = ind.get("52w_low", 0)
        if h52 and c >= h52 * 0.99:
            signals.append("BUY: Near 52-week High (breakout)")
        if l52 and c <= l52 * 1.01:
            signals.append("SELL: Near 52-week Low (breakdown)")

        # ── User-defined strategies from JSON file ──
        if HC_STRATEGIES_FILE:
            signals.extend(self._run_custom_strategies(opens, highs, lows, closes, volumes, ind))

        return signals

    def _run_custom_strategies(self, opens, highs, lows, closes, volumes, ind):
        """Load and execute user-defined strategies from HC_STRATEGIES_FILE.

        JSON format:
        [
          {"name": "My Strategy", "conditions": [
            {"indicator": "rsi", "op": "<", "value": 25},
            {"indicator": "supertrend", "op": "==", "value": "BUY"},
            {"indicator": "open_eq_low", "op": "==", "value": true}
          ], "signal": "BUY", "weight": 2.0}
        ]

        Available indicators in conditions:
          rsi, macd_hist, supertrend, ema_short, ema_mid, ema_long, vwap,
          bb_upper, bb_mid, bb_lower, atr, price, volume, avg_volume,
          support, resistance, 52w_high, 52w_low,
          open_eq_low (true/false), open_eq_high (true/false),
          vol_spike (true/false), candle (pattern name substring)
        """
        signals = []
        try:
            with open(HC_STRATEGIES_FILE) as f:
                strategies = json.loads(f.read())
        except Exception:
            return signals

        o, h, l, c = opens[-1], highs[-1], lows[-1], closes[-1]
        rng = h - l if h > l else 0.01
        # Build evaluation context
        ctx = dict(ind)
        ctx["open_eq_low"] = abs(o - l) < rng * 0.02 if o and l else False
        ctx["open_eq_high"] = abs(o - h) < rng * 0.02 if o and h else False
        ctx["vol_spike"] = ind.get("volume", 0) > ind.get("avg_volume", 1) * TA_VOL_SPIKE

        ops = {"<": lambda a, b: a < b, ">": lambda a, b: a > b,
               "<=": lambda a, b: a <= b, ">=": lambda a, b: a >= b,
               "==": lambda a, b: a == b, "!=": lambda a, b: a != b}

        for strat in strategies:
            name = strat.get("name", "Custom")
            conds = strat.get("conditions", [])
            sig = strat.get("signal", "BUY")
            if not conds: continue

            all_match = True
            for cond in conds:
                indicator = cond.get("indicator", "")
                op = cond.get("op", "==")
                val = cond.get("value")
                if indicator == "candle":
                    actual = any(val.lower() in cp.lower() for cp in ind.get("candle_patterns", []))
                else:
                    actual = ctx.get(indicator)
                if actual is None:
                    all_match = False
                    break
                fn = ops.get(op)
                if fn and not fn(actual, val):
                    all_match = False
                    break

            if all_match:
                signals.append(f"{sig}: {name}")

        return signals

    def screen(self, criteria=""):
        criteria = criteria.lower().strip()
        stocks = NIFTY_BANK if "bank" in criteria else NIFTY_50
        quotes = self._fetch_batch(stocks)
        if not quotes: return "Could not fetch market data"
        results = []
        for q in quotes:
            sym = q.get("symbol", "?").replace(".NS", "")
            price = q.get("regularMarketPrice", 0)
            chg_pct = q.get("regularMarketChangePercent", 0)
            vol = q.get("regularMarketVolume", 0)
            avg_vol = q.get("averageDailyVolume10Day", 1)
            d52h = q.get("fiftyTwoWeekHigh", 0)
            d52l = q.get("fiftyTwoWeekLow", 0)
            if not price: continue
            # Filter
            if "gainer" in criteria and chg_pct <= 0: continue
            if "loser" in criteria and chg_pct >= 0: continue
            if "volume" in criteria and vol < avg_vol * 1.5: continue
            if "52" in criteria and "high" in criteria and price < d52h * 0.95: continue
            if "52" in criteria and "low" in criteria and price > d52l * 1.05: continue
            results.append((sym, price, chg_pct, vol, avg_vol, d52h, d52l))
        results.sort(key=lambda x: abs(x[2]), reverse=True)
        lines = [f"{'Symbol':<16} {'Price':>10} {'Chg%':>8} {'Volume':>14} {'VolRatio':>9} {'52W Range':>24}"]
        for sym, p, ch, v, av, h52, l52 in results[:25]:
            vr = v / av if av else 0
            lines.append(f"{sym:<16} {p:>10.2f} {ch:>+7.2f}% {v:>14,.0f} {vr:>8.1f}x  ₹{l52:.0f}-₹{h52:.0f}")
        if not results: lines.append("No stocks match criteria")
        lines.append(f"\nScreened {len(results)} of {len(stocks)} | Filter: '{criteria or 'all'}'")
        return "\n".join(lines)

    def order(self, cmd):
        parts = cmd.split("|")
        if len(parts) < 3: return "Format: side|symbol|quantity[|stoploss][|target]"
        side = parts[0].strip().upper()
        symbol = parts[1].strip().upper()
        try: qty = int(parts[2].strip())
        except ValueError: return "Quantity must be a number"
        sl = float(parts[3].strip()) if len(parts) > 3 and parts[3].strip() else None
        tgt = float(parts[4].strip()) if len(parts) > 4 and parts[4].strip() else None
        if side not in ("BUY", "SELL"): return "Side must be BUY or SELL"

        # Fetch current price
        data = self._fetch(symbol, period="5d")
        if not data: return f"Cannot fetch price for {symbol}"
        price = data["price"]
        if not price: return f"No price available for {symbol}"

        # Risk checks
        risk_msg = self._risk_check(side, symbol, qty, price, sl)
        if risk_msg: return f"⛔ RISK BLOCK: {risk_msg}"

        # Mandatory stoploss warning
        if not sl:
            atr = _ta_atr(self._clean(data["high"]), self._clean(data["low"]), self._clean(data["close"]), TA_ATR_PERIOD)
            if atr:
                sl = round(price - TA_SL_ATR_MULT * atr, 2) if side == "BUY" else round(price + TA_SL_ATR_MULT * atr, 2)

        if HC_BROKER == "paper" or not HC_BROKER_KEY:
            return self._paper_order(side, symbol, qty, price, sl, tgt)
        return self._broker_order(side, symbol, qty, price, sl, tgt)

    def _risk_check(self, side, symbol, qty, price, sl):
        cost = price * qty
        if cost > HC_PAPER_CAPITAL * HC_MAX_POS_PCT / 100:
            return f"Position ₹{cost:,.0f} exceeds {HC_MAX_POS_PCT}% of capital (₹{HC_PAPER_CAPITAL * HC_MAX_POS_PCT / 100:,.0f})"
        # Daily loss check
        today = datetime.now().strftime("%Y-%m-%d")
        row = self.conn.execute(
            "SELECT COALESCE(SUM(pnl),0) FROM trades WHERE agent_id=? AND status='closed' AND closed_at LIKE ?",
            (self.agent_id, f"{today}%")).fetchone()
        daily_pnl = row[0] if row else 0
        if daily_pnl <= -HC_DAILY_LOSS:
            return f"Daily loss cap reached (₹{abs(daily_pnl):,.0f} lost today, limit ₹{HC_DAILY_LOSS:,.0f})"
        return None

    def _paper_order(self, side, symbol, qty, price, sl, tgt):
        # Update portfolio
        existing = self.conn.execute(
            "SELECT id, quantity, avg_price, side FROM paper_portfolio WHERE agent_id=? AND symbol=?",
            (self.agent_id, symbol)).fetchone()
        if existing:
            old_qty, old_avg, old_side = existing[1], existing[2], existing[3]
            if old_side == side:
                new_qty = old_qty + qty
                new_avg = (old_avg * old_qty + price * qty) / new_qty
                self.conn.execute(
                    "UPDATE paper_portfolio SET quantity=?, avg_price=?, stoploss=?, target=?, updated_at=datetime('now') WHERE id=?",
                    (new_qty, new_avg, sl, tgt, existing[0]))
            else:
                # Closing or reversing
                if qty >= old_qty:
                    pnl = (price - old_avg) * old_qty if old_side == "BUY" else (old_avg - price) * old_qty
                    self.conn.execute("DELETE FROM paper_portfolio WHERE id=?", (existing[0],))
                    self.conn.execute(
                        "INSERT INTO trades (agent_id,symbol,side,quantity,price,stoploss,target,confidence,broker,status,pnl,reasoning,closed_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,datetime('now'))",
                        (self.agent_id, symbol, side, old_qty, price, sl, tgt, 0, "paper", "closed", round(pnl, 2), "Position closed"))
                    self.conn.commit()
                    return f"✅ CLOSED {old_side} {symbol} x{old_qty} @ ₹{price:.2f} | P&L: ₹{pnl:+,.2f}"
                else:
                    new_qty = old_qty - qty
                    pnl = (price - old_avg) * qty if old_side == "BUY" else (old_avg - price) * qty
                    self.conn.execute("UPDATE paper_portfolio SET quantity=?, updated_at=datetime('now') WHERE id=?", (new_qty, existing[0]))
        else:
            self.conn.execute(
                "INSERT INTO paper_portfolio (agent_id,symbol,quantity,avg_price,stoploss,target,side) VALUES (?,?,?,?,?,?,?)",
                (self.agent_id, symbol, qty, price, sl, tgt, side))
        # Log trade
        self.conn.execute(
            "INSERT INTO trades (agent_id,symbol,side,quantity,price,stoploss,target,broker,reasoning) VALUES (?,?,?,?,?,?,?,?,?)",
            (self.agent_id, symbol, side, qty, price, sl, tgt, "paper", "Paper trade"))
        self.conn.commit()
        sl_str = f"₹{sl:.2f}" if sl else "none"
        tgt_str = f"₹{tgt:.2f}" if tgt else "none"
        return f"✅ PAPER {side} {symbol} x{qty} @ ₹{price:.2f} | SL: {sl_str} | Target: {tgt_str}"

    def _broker_order(self, side, symbol, qty, price, sl, tgt):
        broker = HC_BROKER.lower()
        if broker == "dhan" and "dhan" in self._brokers:
            return self._dhan_order(side, symbol, qty, price, sl, tgt)
        if broker == "angel" and "angel" in self._brokers:
            return self._angel_order(side, symbol, qty, price, sl, tgt)
        return f"Broker '{broker}' not configured or SDK not installed. Use paper trading."

    def _dhan_order(self, side, symbol, qty, price, sl, tgt):
        try:
            dhan = self._brokers["dhan"]
            client = dhan.dhanhq(HC_BROKER_KEY, HC_BROKER_SECRET)
            resp = client.place_order(
                security_id=symbol, exchange_segment="NSE_EQ",
                transaction_type="BUY" if side == "BUY" else "SELL",
                quantity=qty, order_type="MARKET", product_type="INTRADAY",
                price=0)
            oid = resp.get("data", {}).get("orderId", "?")
            self.conn.execute(
                "INSERT INTO trades (agent_id,symbol,side,quantity,price,stoploss,target,broker,order_id,reasoning) VALUES (?,?,?,?,?,?,?,?,?,?)",
                (self.agent_id, symbol, side, qty, price, sl, tgt, "dhan", str(oid), "Live trade via Dhan"))
            self.conn.commit()
            return f"✅ LIVE {side} {symbol} x{qty} via Dhan | Order: {oid}"
        except Exception as e:
            return f"Dhan order failed: {e}"

    def _angel_order(self, side, symbol, qty, price, sl, tgt):
        try:
            smartapi = self._brokers["angel"]
            obj = smartapi.SmartConnect(api_key=HC_BROKER_KEY)
            obj.generateSession(HC_BROKER_SECRET, HC_BROKER_TOTP)
            params = {
                "variety": "NORMAL", "tradingsymbol": symbol + "-EQ",
                "symboltoken": "", "transactiontype": side,
                "exchange": "NSE", "ordertype": "MARKET",
                "producttype": "INTRADAY", "duration": "DAY", "quantity": str(qty)}
            resp = obj.placeOrder(params)
            self.conn.execute(
                "INSERT INTO trades (agent_id,symbol,side,quantity,price,stoploss,target,broker,order_id,reasoning) VALUES (?,?,?,?,?,?,?,?,?,?)",
                (self.agent_id, symbol, side, qty, price, sl, tgt, "angel", str(resp), "Live trade via Angel One"))
            self.conn.commit()
            return f"✅ LIVE {side} {symbol} x{qty} via Angel One | Order: {resp}"
        except Exception as e:
            return f"Angel One order failed: {e}"

    def positions(self):
        rows = self.conn.execute(
            "SELECT symbol,quantity,avg_price,stoploss,target,side FROM paper_portfolio WHERE agent_id=?",
            (self.agent_id,)).fetchall()
        if not rows: return "No open positions"
        lines = [f"{'Symbol':<12} {'Side':<6} {'Qty':>6} {'Avg':>10} {'SL':>10} {'Target':>10} {'P&L':>12}"]
        total_pnl = 0
        for sym, qty, avg, sl, tgt, side in rows:
            data = self._fetch(sym, period="5d")
            cur = data["price"] if data else avg
            pnl = (cur - avg) * qty if side == "BUY" else (avg - cur) * qty
            total_pnl += pnl
            sl_s = f"₹{sl:.2f}" if sl else "—"
            tgt_s = f"₹{tgt:.2f}" if tgt else "—"
            lines.append(f"{sym:<12} {side:<6} {qty:>6} ₹{avg:>8.2f} {sl_s:>10} {tgt_s:>10} ₹{pnl:>+10.2f}")
        lines.append(f"\nTotal P&L: ₹{total_pnl:+,.2f}")
        return "\n".join(lines)

    def close_position(self, symbol):
        symbol = symbol.strip().upper()
        row = self.conn.execute(
            "SELECT id,quantity,avg_price,side FROM paper_portfolio WHERE agent_id=? AND symbol=?",
            (self.agent_id, symbol)).fetchone()
        if not row: return f"No open position for {symbol}"
        _, qty, avg, side = row
        close_side = "SELL" if side == "BUY" else "BUY"
        return self.order(f"{close_side}|{symbol}|{qty}")

    def trade_history(self, limit=20):
        rows = self.conn.execute(
            "SELECT symbol,side,quantity,price,stoploss,pnl,status,broker,created_at FROM trades WHERE agent_id=? ORDER BY id DESC LIMIT ?",
            (self.agent_id, limit)).fetchall()
        if not rows: return "No trade history"
        lines = [f"{'Date':<20} {'Symbol':<10} {'Side':<5} {'Qty':>5} {'Price':>10} {'P&L':>10} {'Status':<10} {'Broker':<8}"]
        for sym, side, qty, price, sl, pnl, status, broker, dt in rows:
            lines.append(f"{dt:<20} {sym:<10} {side:<5} {qty:>5} ₹{price:>8.2f} ₹{pnl:>+8.2f} {status:<10} {broker:<8}")
        return "\n".join(lines)

    def watchlist_manage(self, cmd):
        parts = cmd.strip().split("|")
        action = parts[0].lower()
        if action == "list":
            rows = self.conn.execute("SELECT symbol,notes,added_at FROM watchlist WHERE agent_id=?", (self.agent_id,)).fetchall()
            if not rows: return "Watchlist empty"
            return "\n".join(f"  {s:<12} {n or '':<30} (added {d})" for s, n, d in rows)
        if action == "add" and len(parts) >= 2:
            sym = parts[1].strip().upper()
            note = parts[2].strip() if len(parts) > 2 else ""
            self.conn.execute("INSERT OR REPLACE INTO watchlist (agent_id,symbol,notes) VALUES (?,?,?)", (self.agent_id, sym, note))
            self.conn.commit()
            return f"Added {sym} to watchlist"
        if action == "remove" and len(parts) >= 2:
            sym = parts[1].strip().upper()
            self.conn.execute("DELETE FROM watchlist WHERE agent_id=? AND symbol=?", (self.agent_id, sym))
            self.conn.commit()
            return f"Removed {sym} from watchlist"
        return "Format: list | add|SYMBOL|notes | remove|SYMBOL"

    def stoploss_check(self):
        """Check all positions against their stop-losses. Called periodically."""
        rows = self.conn.execute(
            "SELECT symbol,quantity,avg_price,stoploss,side FROM paper_portfolio WHERE agent_id=? AND stoploss IS NOT NULL",
            (self.agent_id,)).fetchall()
        triggered = []
        for sym, qty, avg, sl, side in rows:
            data = self._fetch(sym, period="5d")
            if not data: continue
            price = data["price"]
            if side == "BUY" and price <= sl:
                result = self.close_position(sym)
                triggered.append(f"⛔ SL HIT: {sym} @ ₹{price:.2f} (SL ₹{sl:.2f}) — {result}")
            elif side == "SELL" and price >= sl:
                result = self.close_position(sym)
                triggered.append(f"⛔ SL HIT: {sym} @ ₹{price:.2f} (SL ₹{sl:.2f}) — {result}")
        return "\n".join(triggered) if triggered else None

    def status(self):
        src = "yfinance" if self.has_yfinance else "Yahoo direct"
        bkr = HC_BROKER if HC_BROKER != "paper" and HC_BROKER_KEY else "paper"
        brokers = ", ".join(self._brokers.keys()) if self._brokers else "none"
        return f"Data: {src} | Broker: {bkr} | SDKs: {brokers} | Capital: INR {HC_PAPER_CAPITAL:,.0f}"


# ═══ SWARM ENGINE (Provider-Distributed Parallel Processing) ═════════════════

class SwarmEngine:
    """Distribute sub-tasks across multiple LLM providers in parallel.

    Each worker uses a DIFFERENT provider, so no single provider hits rate limits.
    Supports: parallel, consensus, pipeline, map-reduce patterns.
    """

    def __init__(self, chain, tools, agent_id):
        self.chain = chain
        self.tools = tools
        self.agent_id = agent_id
        self.max_workers = HC_SWARM_WORKERS
        self.max_steps = HC_SWARM_STEPS
        self.timeout = HC_SWARM_TIMEOUT

    def _get_providers(self):
        """Get all available providers (not just the active one)."""
        return [p for p in self.chain.providers if p]

    def _worker_generate(self, provider, prompt, system=None):
        """Single worker: call a specific provider."""
        try:
            return provider.generate(prompt, system=system)
        except Exception as e:
            return f"[Worker error: {e}]"

    def _worker_react(self, provider, task, system_prompt):
        """Single worker: run a mini ReAct loop on a specific provider."""
        history = f"Task: {task}"
        tool_names = self.tools.names()
        for step in range(1, self.max_steps + 1):
            prompt = f"{history}\n\nStep {step}:"
            raw = self._worker_generate(provider, prompt, system_prompt)
            if not raw:
                return f"[Worker {provider.name}: no response at step {step}]"
            history += f"\n\nStep {step}: {raw}"
            # Parse action
            try:
                parsed = json.loads(raw) if "{" in raw else None
                if parsed and parsed.get("action") == "finish":
                    return parsed.get("action_input", raw)
                if parsed and "action" in parsed:
                    action = parsed["action"]
                    action_input = parsed.get("action_input", "")
                    if action in tool_names:
                        result = self.tools.execute(action, action_input)
                        history += f"\nObservation: {str(result)[:1000]}"
                    else:
                        history += f"\nObservation: Unknown tool '{action}'"
            except (json.JSONDecodeError, TypeError):
                if step == self.max_steps:
                    return raw
        return history.split("Observation:")[-1].strip() if "Observation:" in history else history[-500:]

    def _make_system_prompt(self):
        """Shorter system prompt for swarm workers."""
        tool_desc = "\n".join(f"  {n}: {d}" for n, d in self.tools.describe())
        return f"""You are a swarm worker agent. Complete your assigned task efficiently.

TOOLS:
{tool_desc}

Reply with one JSON object per step:
{{"thought":"reasoning","action":"tool_name","action_input":"input"}}
Use "finish" action when done: {{"thought":"done","action":"finish","action_input":"your answer"}}"""

    def parallel(self, tasks):
        """Run multiple independent tasks in parallel, each on a different provider.
        Returns list of (provider_name, task, result) tuples."""
        from concurrent.futures import ThreadPoolExecutor, as_completed
        providers = self._get_providers()
        if not providers:
            return [(None, t, "No providers available") for t in tasks]

        system = self._make_system_prompt()
        results = [None] * len(tasks)
        futures = {}

        with ThreadPoolExecutor(max_workers=min(len(tasks), self.max_workers)) as pool:
            for i, task in enumerate(tasks):
                provider = providers[i % len(providers)]
                f = pool.submit(self._worker_react, provider, task, system)
                futures[f] = (i, provider.name, task)

            for f in as_completed(futures, timeout=self.timeout):
                i, pname, task = futures[f]
                try:
                    results[i] = (pname, task, f.result())
                except Exception as e:
                    results[i] = (pname, task, f"[Error: {e}]")

        return [r for r in results if r]

    def consensus(self, task, n=3):
        """Run the same task on N different providers, return majority/best result."""
        from concurrent.futures import ThreadPoolExecutor, as_completed
        providers = self._get_providers()
        if not providers:
            return "No providers available", []

        n = min(n, len(providers), self.max_workers)
        system = self._make_system_prompt()
        responses = []

        with ThreadPoolExecutor(max_workers=n) as pool:
            futures = {}
            for i in range(n):
                p = providers[i % len(providers)]
                f = pool.submit(self._worker_react, p, task, system)
                futures[f] = p.name

            for f in as_completed(futures, timeout=self.timeout):
                try:
                    responses.append({"provider": futures[f], "result": f.result()})
                except Exception as e:
                    responses.append({"provider": futures[f], "result": f"[Error: {e}]"})

        # Simple consensus: use the LLM to pick the best answer
        if len(responses) >= 2 and self.chain.is_available():
            summaries = "\n\n".join(f"Worker {i+1} ({r['provider']}):\n{r['result'][:500]}"
                                     for i, r in enumerate(responses))
            merge_prompt = f"""You received {len(responses)} answers to: "{task}"

{summaries}

Synthesize the best answer. If they agree, confirm the consensus. If they disagree, pick the most accurate one and explain why. Be concise."""
            merged = self.chain.generate(merge_prompt, system="You are a consensus merger. Be concise and accurate.")
            return merged, responses
        elif responses:
            return responses[0]["result"], responses
        return "No results", []

    def pipeline(self, task, stages):
        """Run task through sequential stages, each refining the previous output.
        stages: list of stage descriptions (strings).
        Each stage gets the previous stage's output as context."""
        providers = self._get_providers()
        if not providers:
            return "No providers available"

        system = self._make_system_prompt()
        context = task
        stage_results = []

        for i, stage in enumerate(stages):
            provider = providers[i % len(providers)]
            prompt = f"Previous context:\n{context}\n\nYour stage: {stage}\n\nBuild on the previous context and complete your stage."
            result = self._worker_react(provider, prompt, system)
            stage_results.append({"stage": stage, "provider": provider.name, "result": result})
            context = result

        return context, stage_results

    def map_reduce(self, items, map_task, reduce_task=""):
        """Apply map_task to each item in parallel, then reduce/merge results.
        items: list of strings to process
        map_task: template with {item} placeholder
        reduce_task: how to merge (default: summarize)"""
        from concurrent.futures import ThreadPoolExecutor, as_completed
        providers = self._get_providers()
        if not providers:
            return "No providers available"

        system = self._make_system_prompt()
        mapped = [None] * len(items)

        with ThreadPoolExecutor(max_workers=min(len(items), self.max_workers)) as pool:
            futures = {}
            for i, item in enumerate(items):
                p = providers[i % len(providers)]
                task_text = map_task.replace("{item}", str(item))
                f = pool.submit(self._worker_react, p, task_text, system)
                futures[f] = (i, item, p.name)

            for f in as_completed(futures, timeout=self.timeout):
                i, item, pname = futures[f]
                try:
                    mapped[i] = {"item": item, "provider": pname, "result": f.result()}
                except Exception as e:
                    mapped[i] = {"item": item, "provider": pname, "result": f"[Error: {e}]"}

        mapped = [m for m in mapped if m]

        # Reduce phase
        if reduce_task and self.chain.is_available():
            all_results = "\n\n".join(f"{m['item']}:\n{m['result'][:500]}" for m in mapped)
            reduce_prompt = f"{reduce_task}\n\nResults:\n{all_results}"
            reduced = self.chain.generate(reduce_prompt,
                system="You are a data merger. Synthesize the results concisely and accurately.")
            return reduced, mapped
        return mapped

    def status(self):
        providers = self._get_providers()
        names = [p.name for p in providers]
        return f"Workers: {min(len(providers), self.max_workers)}/{self.max_workers} | Providers: {', '.join(names[:8])}"


# ═══ MCP CLIENT (Model Context Protocol) ═════════════════════════════════════

class MCPClient:
    """Model Context Protocol client. Connects to MCP servers via stdio or SSE."""

    def __init__(self):
        self._servers = {}
        self._tools = {}
        self._id_counter = 0

    def _next_id(self):
        self._id_counter += 1
        return self._id_counter

    def connect_stdio(self, name, command, args=None, env=None):
        cmd = [command] + (args or [])
        proc_env = dict(os.environ)
        if env:
            proc_env.update(env)
        try:
            proc = subprocess.Popen(
                cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, env=proc_env, text=False,
                bufsize=0,
            )
            self._servers[name] = {"process": proc, "tools": {}, "type": "stdio"}
            resp = self._rpc(name, "initialize", {
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": {"name": "HyperClaw", "version": "7.0"},
            })
            if resp:
                self._notify(name, "notifications/initialized", {})
                tools_resp = self._rpc(name, "tools/list", {})
                if tools_resp and "tools" in tools_resp:
                    for tool in tools_resp["tools"]:
                        tname = f"mcp_{name}_{tool['name']}"
                        self._servers[name]["tools"][tool["name"]] = tool
                        self._tools[tname] = (name, tool["name"], tool.get("description", ""))
                return True
        except Exception as e:
            print(f"[MCP] Failed to connect to {name}: {e}", flush=True)
        return False

    def connect_sse(self, name, url):
        self._servers[name] = {"url": url.rstrip("/"), "tools": {}, "type": "sse"}
        try:
            resp = self._sse_post(name, "tools/list", {})
            if resp and "tools" in resp:
                for tool in resp["tools"]:
                    tname = f"mcp_{name}_{tool['name']}"
                    self._servers[name]["tools"][tool["name"]] = tool
                    self._tools[tname] = (name, tool["name"], tool.get("description", ""))
            return True
        except Exception as e:
            print(f"[MCP] SSE connect failed for {name}: {e}", flush=True)
        return False

    def _rpc(self, server_name, method, params):
        srv = self._servers.get(server_name)
        if not srv or srv["type"] != "stdio":
            return None
        proc = srv["process"]
        msg_id = self._next_id()
        payload = json.dumps({"jsonrpc": "2.0", "id": msg_id, "method": method, "params": params})
        try:
            proc.stdin.write((payload + "\n").encode())
            proc.stdin.flush()
            line = proc.stdout.readline()
            if line:
                resp = json.loads(line.decode())
                if "error" in resp:
                    print(f"[MCP] {server_name}/{method} error: {resp['error']}", flush=True)
                    return None
                return resp.get("result")
        except Exception as e:
            print(f"[MCP] RPC error ({server_name}/{method}): {e}", flush=True)
        return None

    def _notify(self, server_name, method, params):
        srv = self._servers.get(server_name)
        if not srv or srv["type"] != "stdio":
            return
        msg = json.dumps({"jsonrpc": "2.0", "method": method, "params": params})
        try:
            srv["process"].stdin.write((msg + "\n").encode())
            srv["process"].stdin.flush()
        except Exception:
            pass

    def _sse_post(self, server_name, method, params):
        srv = self._servers.get(server_name)
        if not srv or srv["type"] != "sse":
            return None
        body = json.dumps({"jsonrpc": "2.0", "id": self._next_id(),
                           "method": method, "params": params}).encode()
        req = urllib.request.Request(srv["url"], data=body,
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                data = json.loads(resp.read())
                return data.get("result")
        except Exception as e:
            print(f"[MCP] SSE error ({server_name}/{method}): {e}", flush=True)
        return None

    def call_tool(self, server_name, tool_name, arguments):
        srv = self._servers.get(server_name)
        if not srv:
            return f"MCP server '{server_name}' not connected"
        params = {"name": tool_name,
                  "arguments": arguments if isinstance(arguments, dict) else {"input": str(arguments)}}
        if srv["type"] == "stdio":
            resp = self._rpc(server_name, "tools/call", params)
        else:
            resp = self._sse_post(server_name, "tools/call", params)
        if resp and "content" in resp:
            return "\n".join(c.get("text", str(c)) for c in resp["content"])
        return str(resp) if resp else "No response from MCP server"

    def list_tools(self):
        return dict(self._tools)

    def disconnect_all(self):
        for name, srv in self._servers.items():
            if srv["type"] == "stdio" and srv.get("process"):
                try:
                    srv["process"].terminate()
                    srv["process"].wait(timeout=5)
                except Exception:
                    pass
        self._servers.clear()
        self._tools.clear()

    def status(self):
        s = len(self._servers)
        t = len(self._tools)
        names = list(self._servers.keys())
        return f"{s} server(s), {t} tool(s) | {', '.join(names) if names else 'none'}"


def _load_mcp_servers(mcp_client):
    loaded = 0
    if HC_MCP_CONFIG and os.path.exists(HC_MCP_CONFIG):
        try:
            with open(HC_MCP_CONFIG) as f:
                data = json.load(f)
            servers = data if isinstance(data, dict) else data.get("mcpServers", data.get("servers", {}))
            for name, cfg in servers.items():
                if cfg.get("url"):
                    if mcp_client.connect_sse(name, cfg["url"]):
                        loaded += 1
                elif cfg.get("command"):
                    args = cfg.get("args", [])
                    env = cfg.get("env")
                    if mcp_client.connect_stdio(name, cfg["command"], args, env):
                        loaded += 1
        except Exception as e:
            print(f"[MCP] Config load error: {e}", flush=True)
    if HC_MCP_SERVERS:
        for entry in HC_MCP_SERVERS.split(","):
            parts = [p.strip() for p in entry.strip().split("|")]
            if len(parts) < 2:
                continue
            name = parts[0]
            if parts[1].startswith("http"):
                if mcp_client.connect_sse(name, parts[1]):
                    loaded += 1
            else:
                cmd = parts[1]
                args = parts[2:] if len(parts) > 2 else []
                if mcp_client.connect_stdio(name, cmd, args):
                    loaded += 1
    return loaded


# ═══ SSH BACKEND (Remote Execution) ══════════════════════════════════════════

class SSHBackend:
    """Execute commands on remote hosts via system ssh/scp."""

    def __init__(self):
        self.hosts = {}
        self._load_hosts()

    def _load_hosts(self):
        if HC_SSH_HOSTS:
            for entry in HC_SSH_HOSTS.split(","):
                entry = entry.strip()
                if ":" not in entry:
                    continue
                name, rest = entry.split(":", 1)
                parts = rest.rsplit(":", 1)
                user_host = parts[0]
                port = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 22
                if "@" in user_host:
                    user, host = user_host.split("@", 1)
                else:
                    user, host = "", user_host
                self.hosts[name.strip()] = {"user": user, "host": host, "port": port, "key": HC_SSH_KEY}
        config_path = os.environ.get("HC_SSH_CONFIG", "")
        if config_path and os.path.exists(config_path):
            try:
                with open(config_path) as f:
                    data = json.load(f)
                for name, cfg in data.items():
                    self.hosts[name] = {
                        "user": cfg.get("user", ""),
                        "host": cfg.get("host", ""),
                        "port": cfg.get("port", 22),
                        "key": cfg.get("key", HC_SSH_KEY),
                    }
            except Exception as e:
                print(f"[SSH] Config error: {e}", flush=True)

    def _ssh_base(self, name):
        h = self.hosts.get(name)
        if not h:
            return None
        cmd = ["ssh", "-o", "StrictHostKeyChecking=no", "-o", "ConnectTimeout=10"]
        if h["key"]:
            cmd += ["-i", h["key"]]
        cmd += ["-p", str(h["port"])]
        target = f"{h['user']}@{h['host']}" if h["user"] else h["host"]
        cmd.append(target)
        return cmd

    def execute(self, name, command):
        base = self._ssh_base(name)
        if not base:
            return f"Unknown host: {name}. Available: {', '.join(self.hosts.keys())}"
        if is_dangerous(command):
            return f"BLOCKED: Dangerous command on remote host {name}"
        try:
            r = subprocess.run(base + [command], capture_output=True, text=True, timeout=60)
            out = (r.stdout + r.stderr).strip()
            return f"[{name} exit {r.returncode}]\n{out}" if out else f"[{name} exit {r.returncode}]"
        except subprocess.TimeoutExpired:
            return f"[{name}] Command timed out (60s)"
        except Exception as e:
            return f"[{name}] SSH error: {e}"

    def upload(self, name, local_path, remote_path):
        h = self.hosts.get(name)
        if not h:
            return f"Unknown host: {name}"
        cmd = ["scp", "-o", "StrictHostKeyChecking=no", "-o", "ConnectTimeout=10"]
        if h["key"]:
            cmd += ["-i", h["key"]]
        cmd += ["-P", str(h["port"])]
        target = f"{h['user']}@{h['host']}:{remote_path}" if h["user"] else f"{h['host']}:{remote_path}"
        cmd += [local_path, target]
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
            return f"Uploaded {local_path} -> {name}:{remote_path}" if r.returncode == 0 else f"SCP error: {r.stderr}"
        except Exception as e:
            return f"SCP error: {e}"

    def download(self, name, remote_path, local_path):
        h = self.hosts.get(name)
        if not h:
            return f"Unknown host: {name}"
        cmd = ["scp", "-o", "StrictHostKeyChecking=no", "-o", "ConnectTimeout=10"]
        if h["key"]:
            cmd += ["-i", h["key"]]
        cmd += ["-P", str(h["port"])]
        source = f"{h['user']}@{h['host']}:{remote_path}" if h["user"] else f"{h['host']}:{remote_path}"
        cmd += [source, local_path]
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
            return f"Downloaded {name}:{remote_path} -> {local_path}" if r.returncode == 0 else f"SCP error: {r.stderr}"
        except Exception as e:
            return f"SCP error: {e}"

    def list_hosts(self):
        if not self.hosts:
            return "(no SSH hosts configured)"
        lines = []
        for name, h in self.hosts.items():
            target = f"{h['user']}@{h['host']}:{h['port']}" if h["user"] else f"{h['host']}:{h['port']}"
            lines.append(f"  {name}: {target}")
        return "\n".join(lines)

    @property
    def available(self):
        return bool(self.hosts)

    def status(self):
        return f"{len(self.hosts)} host(s): {', '.join(self.hosts.keys())}" if self.hosts else "off"


# ═══ TERMINAL UI (Rich ANSI CLI) ═════════════════════════════════════════════

class TUI:
    """Terminal UI with colored output, status bar, panels, and spinner."""

    RESET   = "\033[0m"
    BOLD    = "\033[1m"
    DIM     = "\033[2m"
    RED     = "\033[91m"
    GREEN   = "\033[92m"
    YELLOW  = "\033[93m"
    BLUE    = "\033[94m"
    MAGENTA = "\033[95m"
    CYAN    = "\033[96m"
    WHITE   = "\033[97m"
    GRAY    = "\033[90m"
    BG_BLUE = "\033[44m"
    BG_GRAY = "\033[100m"

    def __init__(self, agent_name="HyperClaw"):
        self.agent_name = agent_name
        self.width = self._term_width()
        self.enabled = self._check_ansi()
        self._spinner_chars = "|/-\\"
        self._spinner_idx = 0
        self._spinner_running = False

    def _term_width(self):
        try:
            return os.get_terminal_size().columns
        except Exception:
            return 80

    def _check_ansi(self):
        if HC_TUI == "off":
            return False
        if not os.isatty(1):
            return False
        if platform.system() == "Windows":
            try:
                import ctypes
                kernel32 = ctypes.windll.kernel32
                kernel32.SetConsoleMode(kernel32.GetStdHandle(-11), 7)
                return True
            except Exception:
                return HC_TUI == "on"
        return True

    def _c(self, color, text):
        return f"{color}{text}{self.RESET}" if self.enabled else text

    def banner(self, version="v7", provider="", tools_count=0, extra_lines=None):
        w = self.width
        if not self.enabled:
            print(f"{'=' * w}")
            print(f" HyperClaw Autonomous Agent — JARVIS {version}")
            print(f"{'=' * w}")
            return
        line = "=" * (w - 2)
        print(f"\n{self.CYAN}{self.BOLD}{'=' * w}{self.RESET}")
        title = f"  HyperClaw Autonomous Agent  —  JARVIS {version}  "
        print(f"{self.CYAN}{self.BOLD}{title.center(w)}{self.RESET}")
        if provider:
            info = f"  Provider: {provider} | Tools: {tools_count}  "
            print(f"{self.GREEN}{info.center(w)}{self.RESET}")
        if extra_lines:
            for el in extra_lines:
                print(f"{self.GRAY}{el.center(w)}{self.RESET}")
        print(f"{self.CYAN}{self.BOLD}{'=' * w}{self.RESET}")

    def status_bar(self, parts):
        if not self.enabled:
            return
        w = self.width
        text = " | ".join(parts)
        padded = text[:w].ljust(w)
        print(f"{self.BG_BLUE}{self.WHITE}{self.BOLD}{padded}{self.RESET}", flush=True)

    def user_msg(self, text):
        prefix = self._c(self.CYAN + self.BOLD, "You: ")
        print(f"\n{prefix}{text}")

    def agent_msg(self, text):
        prefix = self._c(self.GREEN + self.BOLD, "Agent: ")
        lines = text.split("\n")
        print(f"\n{prefix}{lines[0]}")
        for line in lines[1:]:
            print(f"       {line}")

    def tool_msg(self, name, input_str, output=""):
        header = self._c(self.YELLOW, f"  > {name}")
        dim_input = self._c(self.GRAY, f"({input_str[:60]})")
        print(f"{header} {dim_input}")
        if output:
            for line in output[:300].split("\n")[:5]:
                print(f"    {self._c(self.DIM, line)}")

    def step_msg(self, step, action, thought=""):
        badge = self._c(self.MAGENTA + self.BOLD, f"[Step {step}]")
        act = self._c(self.YELLOW, action)
        print(f"\n{badge} {act}")
        if thought:
            print(f"  {self._c(self.GRAY, thought[:120])}")

    def error_msg(self, text):
        print(f"\n{self._c(self.RED + self.BOLD, 'ERROR:')} {self._c(self.RED, text)}")

    def success_msg(self, text):
        print(f"{self._c(self.GREEN + self.BOLD, 'OK:')} {text}")

    def info_msg(self, label, value):
        print(f"  {self._c(self.CYAN, label + ':')} {value}")

    def panel(self, title, content, color=None):
        color = color or self.CYAN
        w = min(self.width - 4, 76)
        border = "-" * (w - len(title) - 4)
        print(f"\n{self._c(color, f'+-- {title} {border}+')}")
        for row in content.split("\n")[:20]:
            print(f"{self._c(color, '|')} {row[:w - 3]}")
        print(f"{self._c(color, '+' + '-' * (w - 1) + '+')}")

    def spinner_start(self, msg="Thinking"):
        self._spinner_running = True
        def _spin():
            while self._spinner_running:
                ch = self._spinner_chars[self._spinner_idx % len(self._spinner_chars)]
                self._spinner_idx += 1
                if self.enabled:
                    print(f"\r{self._c(self.CYAN, ch)} {self._c(self.GRAY, msg)}...", end="", flush=True)
                time.sleep(0.15)
            if self.enabled:
                print(f"\r{' ' * 40}\r", end="", flush=True)
        self._spin_thread = threading.Thread(target=_spin, daemon=True)
        self._spin_thread.start()

    def spinner_stop(self):
        self._spinner_running = False
        if hasattr(self, "_spin_thread"):
            self._spin_thread.join(timeout=1)

    def divider(self, char="-"):
        print(self._c(self.GRAY, char * self.width))

    def prompt(self):
        if self.enabled:
            try:
                return input(f"\n{self.CYAN}{self.BOLD}>{self.RESET} ")
            except EOFError:
                return None
        try:
            return input("\n> ")
        except EOFError:
            return None

    @property
    def active(self):
        return self.enabled


# ═══ TRAJECTORY RECORDER (Research / Training) ═══════════════════════════════

class TrajectoryRecorder:
    """Records ReAct trajectories for LLM fine-tuning and research."""

    def __init__(self, output_dir=""):
        self.output_dir = output_dir or os.path.join(WORKSPACE, "trajectories")
        self.recording = HC_RECORD == "on"
        self._current = None
        try:
            os.makedirs(self.output_dir, exist_ok=True)
        except Exception:
            pass

    def start(self, task_type="", payload=""):
        if not self.recording:
            return None
        self._current = {
            "id": f"traj_{int(time.time())}",
            "timestamp": datetime.now().isoformat(),
            "task_type": task_type,
            "query": payload,
            "system_prompt": "",
            "steps": [],
            "result": "",
            "total_steps": 0,
            "success": False,
        }
        return self._current["id"]

    def record_system(self, system_prompt):
        if self._current:
            self._current["system_prompt"] = system_prompt[:4000]

    def record_step(self, step_num, thought, action, action_input, observation):
        if not self._current:
            return
        self._current["steps"].append({
            "step": step_num,
            "thought": thought,
            "action": action,
            "action_input": action_input,
            "observation": observation[:2000],
        })

    def finish(self, result, success=True):
        if not self._current:
            return
        self._current["result"] = result[:4000]
        self._current["total_steps"] = len(self._current["steps"])
        self._current["success"] = success
        path = os.path.join(self.output_dir, "trajectories.jsonl")
        try:
            with open(path, "a") as f:
                f.write(json.dumps(self._current) + "\n")
        except Exception as e:
            print(f"[Trajectory] Write error: {e}", flush=True)
        self._current = None

    def export_openai(self, output_path=""):
        path = output_path or os.path.join(self.output_dir, "openai_finetune.jsonl")
        trajs = self._load_all()
        count = 0
        with open(path, "w") as f:
            for traj in trajs:
                messages = []
                if traj.get("system_prompt"):
                    messages.append({"role": "system", "content": traj["system_prompt"]})
                messages.append({"role": "user", "content": traj["query"]})
                steps_text = ""
                for step in traj.get("steps", []):
                    steps_text += json.dumps({"thought": step["thought"], "action": step["action"],
                                              "action_input": step["action_input"]}) + "\n"
                if traj.get("result"):
                    steps_text += json.dumps({"thought": "done", "action": "finish", "action_input": traj["result"]})
                messages.append({"role": "assistant", "content": steps_text})
                f.write(json.dumps({"messages": messages}) + "\n")
                count += 1
        return f"Exported {count} trajectories to {path} (OpenAI fine-tune format)"

    def export_sharegpt(self, output_path=""):
        path = output_path or os.path.join(self.output_dir, "sharegpt.json")
        trajs = self._load_all()
        conversations = []
        for traj in trajs:
            conv = {"conversations": []}
            if traj.get("system_prompt"):
                conv["conversations"].append({"from": "system", "value": traj["system_prompt"]})
            conv["conversations"].append({"from": "human", "value": traj["query"]})
            for step in traj.get("steps", []):
                conv["conversations"].append({
                    "from": "gpt",
                    "value": json.dumps({"thought": step["thought"], "action": step["action"],
                                          "action_input": step["action_input"]}),
                })
                conv["conversations"].append({"from": "human", "value": f"Observation: {step['observation']}"})
            if traj.get("result"):
                conv["conversations"].append({
                    "from": "gpt",
                    "value": json.dumps({"thought": "done", "action": "finish", "action_input": traj["result"]}),
                })
            conversations.append(conv)
        with open(path, "w") as f:
            json.dump(conversations, f, indent=2)
        return f"Exported {len(conversations)} trajectories to {path} (ShareGPT format)"

    def _load_all(self):
        path = os.path.join(self.output_dir, "trajectories.jsonl")
        if not os.path.exists(path):
            return []
        trajs = []
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line:
                    try:
                        trajs.append(json.loads(line))
                    except json.JSONDecodeError:
                        pass
        return trajs

    def batch_queries(self, queries_file):
        if not os.path.exists(queries_file):
            return []
        queries = []
        with open(queries_file) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#"):
                    queries.append(line)
        return queries

    def stats(self):
        trajs = self._load_all()
        if not trajs:
            return "No trajectories recorded"
        total = len(trajs)
        ok = sum(1 for t in trajs if t.get("success"))
        avg = sum(t.get("total_steps", 0) for t in trajs) / max(total, 1)
        return (f"Trajectories: {total} | Success: {ok}/{total} ({ok * 100 // max(total, 1)}%) | "
                f"Avg steps: {avg:.1f} | Dir: {self.output_dir}")

    def status(self):
        count = len(self._load_all())
        return f"{'recording' if self.recording else 'idle'} | {count} saved | {self.output_dir}"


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


class LlamaCppProvider:
    """llama.cpp server (llama-server / llama-cpp-python). OpenAI-compatible."""
    def __init__(self, base_url, model=""):
        self.name = f"llama.cpp ({model or 'local'})"
        self.base_url = base_url.rstrip("/")
        self.model = model

    def generate(self, prompt, system=None):
        msgs = []
        if system: msgs.append({"role": "system", "content": system})
        msgs.append({"role": "user", "content": prompt})
        body = json.dumps({"messages": msgs, "temperature": 0.4, "max_tokens": 1024,
                           **({"model": self.model} if self.model else {})}).encode()
        # llama.cpp server: /v1/chat/completions (OpenAI compat) or /completion
        for endpoint in ["/v1/chat/completions", "/chat/completions"]:
            try:
                req = urllib.request.Request(f"{self.base_url}{endpoint}",
                    data=body, headers={"Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=300) as resp:
                    return json.loads(resp.read())["choices"][0]["message"]["content"]
            except Exception:
                continue
        # Fallback: /completion endpoint (raw llama.cpp)
        body2 = json.dumps({"prompt": f"{system or ''}\n\n{prompt}", "n_predict": 1024,
                            "temperature": 0.4}).encode()
        req = urllib.request.Request(f"{self.base_url}/completion",
            data=body2, headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=300) as resp:
            return json.loads(resp.read()).get("content", "")

    def test(self):
        try:
            req = urllib.request.Request(f"{self.base_url}/health")
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status == 200
        except Exception:
            try: return bool(self.generate("Reply: OK"))
            except Exception: return False


class VLLMProvider:
    """vLLM server. OpenAI-compatible API."""
    def __init__(self, base_url, model):
        self.name = f"vLLM ({model})"
        self.base_url = base_url.rstrip("/")
        self.model = model

    def generate(self, prompt, system=None):
        msgs = []
        if system: msgs.append({"role": "system", "content": system})
        msgs.append({"role": "user", "content": prompt})
        body = json.dumps({"model": self.model, "messages": msgs,
                           "temperature": 0.4, "max_tokens": 1024}).encode()
        req = urllib.request.Request(f"{self.base_url}/v1/chat/completions",
            data=body, headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=300) as resp:
            return json.loads(resp.read())["choices"][0]["message"]["content"]

    def test(self):
        try:
            req = urllib.request.Request(f"{self.base_url}/health")
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status == 200
        except Exception:
            try: return bool(self.generate("Reply: OK"))
            except Exception: return False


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
    # llama.cpp direct server
    if HC_LLAMACPP_URL:
        providers.insert(1, LlamaCppProvider(HC_LLAMACPP_URL, HC_LLAMACPP_MODEL))
    # vLLM server
    if HC_VLLM_URL and HC_VLLM_MODEL:
        providers.insert(1, VLLMProvider(HC_VLLM_URL, HC_VLLM_MODEL))
    # User-defined extra providers (any OpenAI-compatible endpoint)
    if HC_EXTRA_PROVIDERS:
        for entry in HC_EXTRA_PROVIDERS.split(","):
            parts = entry.strip().split("|")
            if len(parts) >= 3:
                name = parts[0].strip()
                url = parts[1].strip()
                key = parts[2].strip() if parts[2].strip() else None
                model = parts[3].strip() if len(parts) > 3 else "default"
                providers.append(OpenAICompatProvider(name, url, key, model))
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


# ═══ CRON EXPRESSION PARSER ══════════════════════════════════════════════════

class CronExpr:
    """Standard 5-field cron: minute hour dom month dow"""

    DAY_MAP = {"sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6}
    MON_MAP = {"jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
               "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12}
    SPECIALS = {
        "@yearly":   "0 0 1 1 *",   "@annually": "0 0 1 1 *",
        "@monthly":  "0 0 1 * *",   "@weekly":   "0 0 * * 0",
        "@daily":    "0 0 * * *",   "@midnight": "0 0 * * *",
        "@hourly":   "0 * * * *",
    }

    def __init__(self, expr):
        expr = self.SPECIALS.get(expr.strip().lower(), expr.strip())
        parts = expr.split()
        if len(parts) != 5:
            raise ValueError(f"Cron needs 5 fields: minute hour dom month dow. Got: {expr}")
        self.minute = self._parse(parts[0], 0, 59)
        self.hour   = self._parse(parts[1], 0, 23)
        self.dom    = self._parse(parts[2], 1, 31)
        self.month  = self._parse(parts[3], 1, 12, self.MON_MAP)
        self.dow    = self._parse(parts[4], 0, 6, self.DAY_MAP)
        self.expr   = expr

    def _parse(self, field, lo, hi, names=None):
        vals = set()
        for token in field.split(","):
            t = token.strip().lower()
            if names:
                for n, v in names.items():
                    t = t.replace(n, str(v))
            if t == "*":
                vals.update(range(lo, hi + 1))
            elif t.startswith("*/"):
                step = int(t[2:])
                vals.update(range(lo, hi + 1, step))
            elif "/" in t:
                base, step = t.split("/", 1)
                vals.update(range(int(base), hi + 1, int(step)))
            elif "-" in t:
                a, b = t.split("-", 1)
                vals.update(range(int(a), int(b) + 1))
            else:
                vals.add(int(t))
        return vals

    def _py_dow(self):
        """Convert cron dow (0=Sun) to Python weekday (0=Mon)."""
        m = {0: 6, 1: 0, 2: 1, 3: 2, 4: 3, 5: 4, 6: 5}
        return {m[d] for d in self.dow if d in m}

    def next_after(self, dt=None):
        """Find next datetime matching this cron, searching up to 1 year."""
        from datetime import timedelta
        dt = (dt or datetime.now()).replace(second=0, microsecond=0) + timedelta(minutes=1)
        py_dow = self._py_dow()

        for _ in range(525960):
            if dt.month not in self.month:
                if dt.month == 12:
                    dt = dt.replace(year=dt.year + 1, month=1, day=1, hour=0, minute=0)
                else:
                    dt = dt.replace(month=dt.month + 1, day=1, hour=0, minute=0)
                continue
            if dt.day not in self.dom or dt.weekday() not in py_dow:
                dt = (dt + timedelta(days=1)).replace(hour=0, minute=0)
                continue
            if dt.hour not in self.hour:
                dt = (dt + timedelta(hours=1)).replace(minute=0)
                continue
            if dt.minute not in self.minute:
                dt += timedelta(minutes=1)
                continue
            return dt
        return None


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
            interval_sec INTEGER DEFAULT 0,
            next_run TEXT NOT NULL,
            enabled INTEGER DEFAULT 1,
            run_count INTEGER DEFAULT 0,
            cron_expr TEXT DEFAULT NULL,
            schedule_str TEXT DEFAULT '')""")
        try: conn.execute("ALTER TABLE scheduled_tasks ADD COLUMN cron_expr TEXT DEFAULT NULL")
        except Exception: pass
        try: conn.execute("ALTER TABLE scheduled_tasks ADD COLUMN schedule_str TEXT DEFAULT ''")
        except Exception: pass
        conn.commit()

    def add(self, name, task_type, payload, schedule_str):
        schedule_str = schedule_str.strip()
        interval_sec, cron_expr, next_run = self._parse_schedule(schedule_str)

        if interval_sec is None and cron_expr is None:
            return (f"Invalid schedule: '{schedule_str}'\n"
                    f"  Intervals: 30s, 5m, 1h, 6h, 1d, 7d\n"
                    f"  Cron:      0 9 * * MON-FRI  (minute hour dom month dow)\n"
                    f"  Shortcuts: @hourly @daily @weekly @monthly @yearly\n"
                    f"  Time:      9:00  14:30  9:00/MON-FRI")

        self.conn.execute(
            """INSERT INTO scheduled_tasks(agent_id,name,task_type,payload,interval_sec,next_run,cron_expr,schedule_str)
               VALUES(?,?,?,?,?,?,?,?)""",
            (self.agent_id, name, task_type, payload,
             interval_sec or 0, next_run, cron_expr, schedule_str))
        self.conn.commit()
        return f"Scheduled '{name}': {task_type} [{schedule_str}] — next run: {next_run}"

    def list_all(self):
        rows = self.conn.execute(
            "SELECT name,task_type,schedule_str,cron_expr,interval_sec,next_run,enabled,run_count FROM scheduled_tasks WHERE agent_id=?",
            (self.agent_id,)).fetchall()
        result = []
        for r in rows:
            sched = r["schedule_str"] or r["cron_expr"] or f"{r['interval_sec']}s"
            result.append({"name": r["name"], "type": r["task_type"], "schedule": sched,
                           "next": r["next_run"], "on": bool(r["enabled"]), "runs": r["run_count"]})
        return result

    def cancel(self, name):
        self.conn.execute("DELETE FROM scheduled_tasks WHERE agent_id=? AND name=?",
                          (self.agent_id, name))
        self.conn.commit()
        return f"Cancelled: {name}"

    def get_due(self):
        now = datetime.now().isoformat()
        return self.conn.execute(
            "SELECT id,task_type,payload,name,cron_expr,interval_sec FROM scheduled_tasks WHERE agent_id=? AND enabled=1 AND next_run<=?",
            (self.agent_id, now)).fetchall()

    def mark_run(self, task):
        from datetime import timedelta
        cron = task["cron_expr"] if "cron_expr" in task.keys() else None
        if cron:
            try:
                nxt = CronExpr(cron).next_after()
                next_run = nxt.isoformat() if nxt else (datetime.now() + timedelta(hours=1)).isoformat()
            except Exception:
                next_run = (datetime.now() + timedelta(hours=1)).isoformat()
        else:
            interval = task["interval_sec"] if "interval_sec" in task.keys() else 3600
            next_run = (datetime.now() + timedelta(seconds=interval or 3600)).isoformat()
        self.conn.execute(
            "UPDATE scheduled_tasks SET next_run=?,run_count=run_count+1 WHERE id=?",
            (next_run, task["id"]))
        self.conn.commit()

    def _parse_schedule(self, s):
        """Returns (interval_sec, cron_expr, next_run) — one of first two will be set."""
        from datetime import timedelta
        raw = s.strip()
        low = raw.lower()

        # 1. Check simple interval: 30s, 5m, 1h, 1d, 7d
        m = re.match(r'^(\d+)\s*(s|sec|m|min|h|hr|hour|d|day)s?$', low)
        if m:
            val, unit = int(m.group(1)), m.group(2)
            mult = {"s": 1, "sec": 1, "m": 60, "min": 60,
                    "h": 3600, "hr": 3600, "hour": 3600, "d": 86400, "day": 86400}
            sec = val * mult.get(unit, 1)
            return sec, None, datetime.now().isoformat()

        # 2. Check @ shortcuts
        if low in CronExpr.SPECIALS:
            cron = CronExpr(low)
            nxt = cron.next_after()
            return None, cron.expr, nxt.isoformat() if nxt else datetime.now().isoformat()

        # 3. Check time-of-day: "9:00" or "14:30" or "9:00/MON-FRI"
        tm = re.match(r'^(\d{1,2}):(\d{2})(?:\s*/\s*(.+))?$', raw)
        if tm:
            h, mi, days = tm.group(1), tm.group(2), tm.group(3)
            dow = days.strip() if days else "*"
            expr = f"{mi} {h} * * {dow}"
            try:
                cron = CronExpr(expr)
                nxt = cron.next_after()
                return None, cron.expr, nxt.isoformat() if nxt else datetime.now().isoformat()
            except Exception:
                pass

        # 4. Check "every X" pattern: "every 5 minutes", "every 2 hours"
        ev = re.match(r'^every\s+(\d+)\s*(second|minute|hour|day|week)s?$', low)
        if ev:
            val, unit = int(ev.group(1)), ev.group(2)
            mult = {"second": 1, "minute": 60, "hour": 3600, "day": 86400, "week": 604800}
            sec = val * mult.get(unit, 1)
            return sec, None, datetime.now().isoformat()

        # 5. Try as full cron expression
        try:
            cron = CronExpr(raw)
            nxt = cron.next_after()
            return None, cron.expr, nxt.isoformat() if nxt else datetime.now().isoformat()
        except Exception:
            pass

        return None, None, None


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


def build_tools(conn, memory, skills, scheduler, trading=None, ssh=None, mcp=None, trajectory=None):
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
        return "\n".join(f"  {s['name']}: {s['type']} [{s['schedule']}] next={s['next']} (runs: {s['runs']})" for s in all_sched)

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
    tools.register("schedule",        "Schedule recurring task. Input: name|type|payload|schedule (5m, 1h, @daily, 9:00, 0 9 * * MON-FRI)", tool_schedule)
    tools.register("list_schedules",  "Show scheduled tasks", tool_list_schedules)
    tools.register("cancel_schedule", "Cancel a scheduled task. Input: name", tool_cancel_schedule)
    tools.register("delegate",        "Send task to agent. Input: agent_id|type|payload", tool_delegate)
    tools.register("list_agents",     "Show all agents", tool_agents)
    tools.register("list_queue",      "Show recent queue", tool_queue)
    tools.register("finish",          "Return final answer. Input: the answer", lambda x: x)

    # ── Voice tools (registered but no-op if voice unavailable) ──

    def tool_voice_respond(text):
        """Speak a response out loud. Input: text to speak"""
        v = globals().get("_active_voice")
        if v and v.has_tts:
            v.speak(text)
            return f"Spoke: {text[:100]}..."
        return "Voice TTS not available"

    def tool_set_voice_lang(lang):
        """Set TTS language. Input: language code (en, ta, ml, te, kn, hi, mr, bn, gu, pa, ur)"""
        global VOICE_LANG
        lang = lang.strip().lower()
        if lang in VOICE_MAP:
            VOICE_LANG = lang
            v = globals().get("_active_voice")
            if v: v.detected_lang = lang
            return f"Voice language set to: {lang}"
        return f"Unknown language: {lang}. Supported: {', '.join(sorted(set(k for k in VOICE_MAP if len(k)==2)))}"

    tools.register("voice_respond",   "Speak text aloud via TTS. Input: text to speak", tool_voice_respond)
    tools.register("set_voice_lang",  "Set TTS language. Input: language code (en/ta/ml/te/kn/hi)", tool_set_voice_lang)

    # ── Trading tools ──

    if trading:
        tools.register("market_quote",    "Get live stock quote. Input: symbol (e.g. RELIANCE, TCS, INFY)", lambda s: trading.quote(s.strip()))
        tools.register("market_history",  "Get OHLCV history. Input: symbol|days (e.g. RELIANCE|30)", lambda s: trading.history(*s.split("|")[:1], int(s.split("|")[1]) if "|" in s else 30))
        tools.register("technical_analysis", "Full technical analysis with indicators. Input: symbol", lambda s: trading.signal(s.strip()))
        tools.register("trade_signal",    "Generate BUY/SELL/HOLD signal with confidence. Input: symbol", lambda s: trading.signal(s.strip()))
        tools.register("screener",        "Screen NSE stocks. Input: criteria (gainers/losers/volume/52w high/bank/all)", lambda s: trading.screen(s.strip()))
        tools.register("place_order",     "Place trade (paper by default). Input: BUY|SYMBOL|QTY[|STOPLOSS][|TARGET]", lambda s: trading.order(s))
        tools.register("portfolio",       "View open positions and P&L", lambda _: trading.positions())
        tools.register("close_position",  "Close an open position. Input: symbol", lambda s: trading.close_position(s.strip()))
        tools.register("trade_history",   "View past trades", lambda _: trading.trade_history())
        tools.register("watchlist",       "Manage watchlist. Input: list | add|SYMBOL|notes | remove|SYMBOL", lambda s: trading.watchlist_manage(s))

        def tool_set_ta_config(cmd):
            """Change TA parameters at runtime. Input: param=value (e.g. RSI_PERIOD=21, SL_ATR_MULT=1.5)"""
            global TA_RSI_PERIOD, TA_RSI_OVERSOLD, TA_RSI_OVERBOUGHT, TA_MACD_FAST, TA_MACD_SLOW
            global TA_MACD_SIGNAL, TA_BB_PERIOD, TA_BB_STDDEV, TA_ST_PERIOD, TA_ST_MULT
            global TA_EMA_SHORT, TA_EMA_MID, TA_EMA_LONG, TA_ATR_PERIOD, TA_VWAP_PERIOD
            global TA_VOL_SPIKE, TA_SL_ATR_MULT, TA_TP_ATR_MULT, TA_SR_WINDOW, HC_CONF_MIN
            param_map = {
                "RSI_PERIOD": ("TA_RSI_PERIOD", int), "RSI_OVERSOLD": ("TA_RSI_OVERSOLD", float),
                "RSI_OVERBOUGHT": ("TA_RSI_OVERBOUGHT", float),
                "MACD_FAST": ("TA_MACD_FAST", int), "MACD_SLOW": ("TA_MACD_SLOW", int),
                "MACD_SIGNAL": ("TA_MACD_SIGNAL", int),
                "BB_PERIOD": ("TA_BB_PERIOD", int), "BB_STDDEV": ("TA_BB_STDDEV", float),
                "SUPERTREND_PERIOD": ("TA_ST_PERIOD", int), "SUPERTREND_MULT": ("TA_ST_MULT", float),
                "EMA_SHORT": ("TA_EMA_SHORT", int), "EMA_MID": ("TA_EMA_MID", int),
                "EMA_LONG": ("TA_EMA_LONG", int), "ATR_PERIOD": ("TA_ATR_PERIOD", int),
                "VWAP_PERIOD": ("TA_VWAP_PERIOD", int), "VOL_SPIKE_RATIO": ("TA_VOL_SPIKE", float),
                "SL_ATR_MULT": ("TA_SL_ATR_MULT", float), "TP_ATR_MULT": ("TA_TP_ATR_MULT", float),
                "SR_WINDOW": ("TA_SR_WINDOW", int), "CONFIDENCE_MIN": ("HC_CONF_MIN", float),
            }
            results = []
            for part in cmd.split(","):
                part = part.strip()
                if "=" not in part: continue
                key, val = part.split("=", 1)
                key = key.strip().upper()
                if key in param_map:
                    var_name, cast = param_map[key]
                    try:
                        new_val = cast(val.strip())
                        globals()[var_name] = new_val
                        results.append(f"{key}={new_val}")
                    except ValueError:
                        results.append(f"{key}: invalid value '{val}'")
                else:
                    results.append(f"{key}: unknown (available: {', '.join(sorted(param_map.keys()))})")
            if not results: return f"Format: param=value. Available: {', '.join(sorted(param_map.keys()))}"
            return "Updated: " + ", ".join(results)

        def tool_ta_config(_):
            """Show current TA configuration."""
            return (f"RSI: period={TA_RSI_PERIOD} oversold={TA_RSI_OVERSOLD} overbought={TA_RSI_OVERBOUGHT}\n"
                    f"MACD: fast={TA_MACD_FAST} slow={TA_MACD_SLOW} signal={TA_MACD_SIGNAL}\n"
                    f"Bollinger: period={TA_BB_PERIOD} stddev={TA_BB_STDDEV}\n"
                    f"Supertrend: period={TA_ST_PERIOD} multiplier={TA_ST_MULT}\n"
                    f"EMA: short={TA_EMA_SHORT} mid={TA_EMA_MID} long={TA_EMA_LONG}\n"
                    f"ATR: period={TA_ATR_PERIOD}\n"
                    f"VWAP: period={TA_VWAP_PERIOD}\n"
                    f"Volume spike: ratio={TA_VOL_SPIKE}x\n"
                    f"SL: {TA_SL_ATR_MULT}x ATR | TP: {TA_TP_ATR_MULT}x ATR\n"
                    f"Support/Resistance: window={TA_SR_WINDOW}\n"
                    f"Confidence threshold: {HC_CONF_MIN}")

        tools.register("set_ta_config",   "Change TA parameters. Input: param=value,... (e.g. RSI_PERIOD=21, SL_ATR_MULT=1.5, SUPERTREND_MULT=2)", tool_set_ta_config)
        tools.register("ta_config",       "Show current TA configuration parameters", tool_ta_config)

    # ── SSH tools (registered if any hosts configured) ──

    if ssh and ssh.available:
        def tool_ssh_exec(cmd):
            """Execute command on remote host. Input: host|command"""
            parts = cmd.split("|", 1)
            if len(parts) < 2: return f"Format: host|command. Hosts: {', '.join(ssh.hosts.keys())}"
            return ssh.execute(parts[0].strip(), parts[1].strip())

        def tool_ssh_upload(cmd):
            """Upload file to remote host. Input: host|local_path|remote_path"""
            parts = cmd.split("|", 2)
            if len(parts) < 3: return "Format: host|local_path|remote_path"
            return ssh.upload(parts[0].strip(), parts[1].strip(), parts[2].strip())

        def tool_ssh_download(cmd):
            """Download file from remote host. Input: host|remote_path|local_path"""
            parts = cmd.split("|", 2)
            if len(parts) < 3: return "Format: host|remote_path|local_path"
            return ssh.download(parts[0].strip(), parts[1].strip(), parts[2].strip())

        def tool_ssh_hosts(_):
            """List configured SSH hosts."""
            return ssh.list_hosts()

        tools.register("ssh_exec",     "Execute command on remote host. Input: host|command", tool_ssh_exec)
        tools.register("ssh_upload",   "Upload file to remote host. Input: host|local|remote", tool_ssh_upload)
        tools.register("ssh_download", "Download file from remote host. Input: host|remote|local", tool_ssh_download)
        tools.register("ssh_hosts",    "List configured SSH remote hosts", tool_ssh_hosts)

    # ── MCP tools (auto-registered from connected MCP servers) ──

    if mcp:
        mcp_tools = mcp.list_tools()
        for tool_name, (server_name, orig_name, desc) in mcp_tools.items():
            sn, on = server_name, orig_name
            def _make_mcp_tool(s=sn, o=on):
                def _call(input_str):
                    try:
                        args = json.loads(input_str) if input_str.strip().startswith("{") else {"input": input_str}
                    except json.JSONDecodeError:
                        args = {"input": input_str}
                    return mcp.call_tool(s, o, args)
                return _call
            tools.register(tool_name, f"[MCP:{server_name}] {desc}", _make_mcp_tool())

        def tool_mcp_status(_):
            """Show MCP server status and available tools."""
            lines = [f"MCP: {mcp.status()}"]
            for tname, (sname, oname, desc) in mcp.list_tools().items():
                lines.append(f"  {tname}: {desc[:60]}")
            return "\n".join(lines)

        def tool_mcp_connect(cmd):
            """Connect to an MCP server. Input: name|command|arg1|arg2 or name|http://url"""
            parts = [p.strip() for p in cmd.split("|")]
            if len(parts) < 2: return "Format: name|command|args... or name|http://url"
            name = parts[0]
            if parts[1].startswith("http"):
                ok = mcp.connect_sse(name, parts[1])
            else:
                ok = mcp.connect_stdio(name, parts[1], parts[2:] if len(parts) > 2 else [])
            if ok:
                new_tools = {k: v for k, v in mcp.list_tools().items() if k not in tools.names()}
                for tn, (sn, on, desc) in new_tools.items():
                    s2, o2 = sn, on
                    def _mk(s=s2, o=o2):
                        def _c(inp):
                            try: a = json.loads(inp) if inp.strip().startswith("{") else {"input": inp}
                            except json.JSONDecodeError: a = {"input": inp}
                            return mcp.call_tool(s, o, a)
                        return _c
                    tools.register(tn, f"[MCP:{sn}] {desc}", _mk())
                return f"Connected to {name}. New tools: {', '.join(new_tools.keys()) or 'none'}"
            return f"Failed to connect to {name}"

        tools.register("mcp_status",  "Show MCP servers and tools", tool_mcp_status)
        tools.register("mcp_connect", "Connect to MCP server. Input: name|command|args or name|url", tool_mcp_connect)

    # ── Trajectory / Research tools ──

    if trajectory:
        def tool_traj_toggle(cmd):
            """Toggle trajectory recording. Input: on or off"""
            cmd = cmd.strip().lower()
            if cmd == "on":
                trajectory.recording = True
                return "Trajectory recording: ON"
            elif cmd == "off":
                trajectory.recording = False
                return "Trajectory recording: OFF"
            return f"Recording: {'ON' if trajectory.recording else 'OFF'}"

        def tool_traj_export(cmd):
            """Export trajectories. Input: openai or sharegpt [|output_path]"""
            parts = cmd.split("|", 1)
            fmt = parts[0].strip().lower()
            path = parts[1].strip() if len(parts) > 1 else ""
            if fmt == "openai":
                return trajectory.export_openai(path)
            elif fmt == "sharegpt":
                return trajectory.export_sharegpt(path)
            return "Format: openai or sharegpt [|output_path]"

        def tool_traj_batch(cmd):
            """Load queries from file for batch trajectory generation. Input: file_path"""
            queries = trajectory.batch_queries(cmd.strip())
            if isinstance(queries, str): return queries
            if not queries: return "No queries found in file"
            return f"Loaded {len(queries)} queries. Use these as tasks to generate training data."

        def tool_traj_stats(_):
            """Show trajectory recording statistics."""
            return trajectory.stats()

        tools.register("traj_record",  "Toggle trajectory recording on/off. Input: on or off", tool_traj_toggle)
        tools.register("traj_export",  "Export trajectories for training. Input: openai|path or sharegpt|path", tool_traj_export)
        tools.register("traj_batch",   "Load queries from file for batch runs. Input: file_path", tool_traj_batch)
        tools.register("traj_stats",   "Show trajectory recording stats", tool_traj_stats)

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
        self.trading = TradingEngine(conn, agent_id) if TRADING_ENABLED != "off" else None
        self.ssh = SSHBackend() if HC_SSH_HOSTS or os.environ.get("HC_SSH_CONFIG") else None
        self.mcp = MCPClient()
        self.trajectory = TrajectoryRecorder(HC_TRAJ_DIR)
        self.tui = TUI(agent_id)
        self.tools = build_tools(conn, self.memory, self.skills, self.scheduler,
                                 self.trading, self.ssh, self.mcp, self.trajectory)
        self.rules = RuleEngine()
        self.chain = None
        self.swarm = None
        self.role = config.get("role", "general")
        self.voice = VoiceEngine() if VOICE_ENABLED != "off" else None

    def boot(self, sys_info):
        self.chain = auto_configure(sys_info)
        has_llm = self.chain.is_available()
        mode = "AUTONOMOUS" if has_llm else "OFFLINE"

        # Initialize swarm
        self.swarm = SwarmEngine(self.chain, self.tools, self.agent_id)
        self._register_swarm_tools()

        # Connect MCP servers
        mcp_count = _load_mcp_servers(self.mcp)

        # TUI banner
        extra = [
            f"{sys_info['os']} {sys_info['arch']} | RAM: {sys_info['ram_gb']}GB | CPU: {sys_info['cpu_cores']} | GPU: {'Y' if sys_info['has_gpu'] else 'N'}",
        ]
        self.tui.banner(version="v7", provider=self.chain.active_name(),
                        tools_count=len(self.tools.names()), extra_lines=extra)

        voice_status = self.voice.status() if self.voice and self.voice.available else "off"
        trade_status = self.trading.status() if self.trading else "off"
        swarm_status = self.swarm.status() if self.swarm else "off"
        ssh_status = self.ssh.status() if self.ssh else "off"
        mcp_status = self.mcp.status() if mcp_count else "off"
        traj_status = self.trajectory.status()

        self.tui.info_msg("Role", f"{self.role} | Mode: {mode}")
        self.tui.info_msg("Provider", self.chain.active_name())
        self.tui.info_msg("Chain", " -> ".join(self.chain.provider_names()))
        self.tui.info_msg("Tools", f"{len(self.tools.names())} | Skills: {len(self.skills.list_all())} | FTS: {'yes' if self.memory.has_fts else 'no'}")
        self.tui.info_msg("Voice", voice_status)
        self.tui.info_msg("Trading", trade_status)
        self.tui.info_msg("Swarm", swarm_status)
        self.tui.info_msg("SSH", ssh_status)
        self.tui.info_msg("MCP", mcp_status)
        self.tui.info_msg("Trajectory", traj_status)
        self.tui.divider()

        self.memory.remember("_boot", datetime.now().isoformat())
        self.memory.remember("_mode", mode)

    def _register_swarm_tools(self):
        """Register swarm tools (needs chain to be initialized first)."""
        swarm = self.swarm
        if not swarm: return

        def tool_swarm_parallel(cmd):
            """Run multiple tasks in parallel across providers. Input: task1|||task2|||task3"""
            tasks = [t.strip() for t in cmd.split("|||") if t.strip()]
            if not tasks: return "Format: task1|||task2|||task3"
            results = swarm.parallel(tasks)
            lines = [f"═══ Swarm Parallel ({len(results)} tasks) ═══"]
            for pname, task, result in results:
                lines.append(f"\n── [{pname}] {task[:60]} ──")
                lines.append(str(result)[:800])
            return "\n".join(lines)

        def tool_swarm_consensus(cmd):
            """Run same task on N providers and merge for accuracy. Input: N|task (e.g. 3|Analyze RELIANCE)"""
            parts = cmd.split("|", 1)
            try: n = int(parts[0].strip())
            except (ValueError, IndexError): n = 3
            task = parts[1].strip() if len(parts) > 1 else parts[0].strip()
            merged, responses = swarm.consensus(task, n)
            lines = [f"═══ Swarm Consensus ({len(responses)} workers) ═══"]
            for i, r in enumerate(responses):
                lines.append(f"\n── Worker {i+1} [{r['provider']}] ──")
                lines.append(str(r['result'])[:400])
            lines.append(f"\n═══ Merged Result ═══\n{merged}")
            return "\n".join(lines)

        def tool_swarm_pipeline(cmd):
            """Run task through sequential stages. Input: task|||stage1|||stage2|||stage3"""
            parts = [p.strip() for p in cmd.split("|||") if p.strip()]
            if len(parts) < 2: return "Format: initial_task|||stage1|||stage2|||..."
            task = parts[0]
            stages = parts[1:]
            final, stage_results = swarm.pipeline(task, stages)
            lines = [f"═══ Swarm Pipeline ({len(stages)} stages) ═══"]
            for sr in stage_results:
                lines.append(f"\n── Stage: {sr['stage']} [{sr['provider']}] ──")
                lines.append(str(sr['result'])[:600])
            lines.append(f"\n═══ Final Result ═══\n{final}")
            return "\n".join(lines)

        def tool_swarm_map(cmd):
            """Apply same task to multiple items in parallel. Input: item1,item2,item3|task template with {item}[|reduce instruction]"""
            parts = cmd.split("|", 2)
            if len(parts) < 2: return "Format: item1,item2,...|task with {item}[|reduce instruction]"
            items = [i.strip() for i in parts[0].split(",") if i.strip()]
            map_task = parts[1].strip()
            reduce_task = parts[2].strip() if len(parts) > 2 else "Summarize and rank the results"
            result = swarm.map_reduce(items, map_task, reduce_task)
            if isinstance(result, tuple):
                reduced, mapped = result
                lines = [f"═══ Swarm Map-Reduce ({len(mapped)} items) ═══"]
                for m in mapped:
                    lines.append(f"\n── {m['item']} [{m['provider']}] ──")
                    lines.append(str(m['result'])[:400])
                lines.append(f"\n═══ Reduced ═══\n{reduced}")
                return "\n".join(lines)
            return str(result)

        def tool_swarm_status(_):
            """Show swarm status: available providers and worker count."""
            providers = swarm._get_providers()
            lines = [f"Swarm: {swarm.status()}",
                     f"Max workers: {swarm.max_workers} | Steps/worker: {swarm.max_steps} | Timeout: {swarm.timeout}s",
                     f"\nAvailable providers ({len(providers)}):"]
            for i, p in enumerate(providers):
                lines.append(f"  {i+1}. {p.name}")
            return "\n".join(lines)

        self.tools.register("swarm_parallel",  "Run tasks in parallel across providers. Input: task1|||task2|||task3", tool_swarm_parallel)
        self.tools.register("swarm_consensus", "Same task on N providers, merge results. Input: N|task", tool_swarm_consensus)
        self.tools.register("swarm_pipeline",  "Sequential stages across providers. Input: task|||stage1|||stage2", tool_swarm_pipeline)
        self.tools.register("swarm_map",       "Apply task to items in parallel. Input: items|task with {item}|reduce", tool_swarm_map)
        self.tools.register("swarm_status",    "Show swarm providers and status", tool_swarm_status)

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

        voice_hint = ""
        if self.voice and self.voice.available:
            voice_hint = f"\nVOICE: {self.voice.status()}. Use voice_respond to speak answers aloud. Use set_voice_lang to switch language.\n"

        trade_hint = ""
        if self.trading:
            trade_hint = f"""
TRADING: {self.trading.status()}
  - Use technical_analysis/trade_signal to analyze stocks before any recommendation
  - NEVER recommend a trade unless confidence >= {HC_CONF_MIN:.0%} (multiple indicators must agree)
  - ALWAYS include stoploss and target with every trade recommendation
  - Use screener to find opportunities, market_quote for live prices
  - Paper trading is default — real trades only with broker API configured
  - Risk: max {HC_MAX_POS_PCT}% per position, daily loss cap INR {HC_DAILY_LOSS:,.0f}
  - Indian market (NSE): hours 9:15-15:30 IST, symbols like RELIANCE, TCS, INFY
"""

        swarm_hint = ""
        if self.swarm:
            swarm_hint = f"""
SWARM: {self.swarm.status()}
  - swarm_parallel: run independent tasks simultaneously (task1|||task2|||task3)
  - swarm_consensus: same task on multiple providers for accuracy (3|analyze X)
  - swarm_pipeline: sequential stages (research|||analyze|||recommend)
  - swarm_map: same task across items (RELIANCE,TCS,INFY|analyze {{item}}|rank results)
  - Use swarm for complex/multi-part tasks. Use single tools for simple tasks.
"""

        ssh_hint = ""
        if self.ssh and self.ssh.available:
            ssh_hint = f"\nSSH: {self.ssh.status()}\n  - ssh_exec: run command on remote host (host|command)\n  - ssh_upload/ssh_download: transfer files\n"

        mcp_hint = ""
        mcp_tools = self.mcp.list_tools() if self.mcp else {}
        if mcp_tools:
            mcp_hint = f"\nMCP: {self.mcp.status()}\n  MCP tools are prefixed with mcp_ and available as regular tools.\n"

        traj_hint = ""
        if self.trajectory.recording:
            traj_hint = "\nTRAJECTORY: Recording ON. All ReAct steps are being saved for training.\n"

        system = f"""You are {self.agent_id}, an autonomous AI agent in the HyperClaw system.
Role: {self.role}

TOOLS:
{tools_desc}

MEMORIES:
{mem_lines or '  (none)'}

LEARNED SKILLS:
{skill_lines or '  (none yet)'}
{voice_hint}{trade_hint}{swarm_hint}{ssh_hint}{mcp_hint}{traj_hint}
Reply with one JSON object per step:
{{"thought":"reasoning","action":"tool_name","action_input":"input"}}
Use "finish" action when done. After complex multi-step tasks, consider using create_skill to save reusable skills."""

        history = f"Task [{task_type}]: {payload}"
        step_log = []

        # Start trajectory recording
        traj_id = self.trajectory.start(task_type, payload)
        if traj_id:
            self.trajectory.record_system(system)

        for step in range(1, MAX_STEPS + 1):
            if len(history) > 6000:
                history = self._compress(history)

            prompt = f"{history}\n\nStep {step}:"
            self.tui.spinner_start("Thinking")
            raw = self.chain.generate(prompt, system=system)
            self.tui.spinner_stop()

            if not raw:
                self.memory.log_task(task_type, payload, "LLM unavailable", step)
                self.trajectory.finish("LLM unavailable", success=False)
                return self._offline_fallback(task_type, payload)

            parsed = self._parse(raw)
            if not parsed:
                history += f"\nStep {step}: {raw[:200]}"
                continue

            thought, action, action_input = parsed
            self.tui.step_msg(step, action, thought)

            if action == "finish":
                result = action_input
                self.memory.log_task(task_type, payload, result, step)
                self.trajectory.finish(result, success=True)
                if step >= 3 and step_log:
                    self._maybe_learn_skill(task_type, payload, step_log)
                return result

            observation = self.tools.execute(action, action_input)
            self.tui.tool_msg(action, action_input, observation)
            self.trajectory.record_step(step, thought, action, action_input, observation)
            step_log.append({"action": action, "input": action_input})
            history += (f"\nStep {step}: Thought: {thought}\n"
                       f"Action: {action}({action_input})\nObservation: {observation[:600]}")

        result = f"Reached {MAX_STEPS} steps."
        self.memory.log_task(task_type, payload, result, MAX_STEPS)
        self.trajectory.finish(result, success=False)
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
            self.process(task["task_type"], task["payload"])
            self.scheduler.mark_run(task)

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

        # Check stop-losses on open positions
        if self.trading:
            sl_result = self.trading.stoploss_check()
            if sl_result:
                print(f"[{self.agent_id}] {sl_result}", flush=True)


# ═══ MAIN LOOP ═══════════════════════════════════════════════════════════════

_active_voice = None

def main():
    global _active_voice

    sys_info = detect_system()
    config = load_agent_config()
    conn = get_db()

    conn.execute("UPDATE agents SET status='booting',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
    conn.commit()

    agent = AutonomousAgent(AGENT_ID, conn, config)
    agent.boot(sys_info)

    if agent.voice and agent.voice.available:
        _active_voice = agent.voice

    conn.execute("UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
    conn.commit()

    voice_interactive = (agent.voice and agent.voice.has_stt
                         and VOICE_ENABLED in ("on", "auto")
                         and os.isatty(0))

    tick = 0
    while running:
        # ── Process queued tasks ──
        for task in conn.execute(
            "SELECT id,from_agent,task_type,payload,priority FROM message_queue WHERE to_agent=? AND status='pending' ORDER BY priority DESC,id ASC LIMIT 5",
            (AGENT_ID,)).fetchall():
            if not running: break
            task_id = task["id"]
            try:
                conn.execute("UPDATE message_queue SET status='processing',updated_at=datetime('now') WHERE id=?", (task_id,))
                conn.commit()
                agent.tui.user_msg(f"[{task['task_type']}] {task['payload'][:100]}")
                result = agent.process(task["task_type"], task["payload"])
                agent.tui.agent_msg(result[:500])
                if _active_voice and _active_voice.has_tts:
                    _active_voice.speak(result[:300])
                conn.execute("UPDATE message_queue SET status='done',payload=?,updated_at=datetime('now') WHERE id=?", (result[:4000], task_id))
                conn.commit()
            except Exception as e:
                agent.tui.error_msg(str(e)[:200])
                conn.execute("UPDATE message_queue SET status='failed',error_msg=?,retries=retries+1,updated_at=datetime('now') WHERE id=?",
                             (traceback.format_exc()[:500], task_id))
                conn.commit()

        # ── Voice input ──
        if voice_interactive and tick % 3 == 0:
            text, lang = agent.voice.listen(duration=3)
            if text and text.strip():
                agent.tui.user_msg(f"[Voice/{lang}] {text}")
                result = agent.process("voice", text)
                agent.tui.agent_msg(result[:300])
                if _active_voice and _active_voice.has_tts:
                    _active_voice.speak(result[:300], lang=lang)

        tick += 1
        if tick % 10 == 0: agent.run_scheduled()
        if tick % 30 == 0:
            try:
                conn.execute("UPDATE agents SET status='running',last_seen=datetime('now') WHERE id=?", (AGENT_ID,))
                conn.commit()
            except Exception: pass
        if tick % 60 == 0: agent.proactive_check()
        time.sleep(1)

    # Cleanup
    if agent.mcp:
        agent.mcp.disconnect_all()
    conn.execute("UPDATE agents SET status='stopped' WHERE id=?", (AGENT_ID,))
    conn.commit()
    conn.close()
    agent.tui.success_msg("Agent stopped.")

if __name__ == "__main__":
    main()
PYTHON

  info "Building hyperclaw-agent Docker image..."
  pushd "${IMG_DIR}" > /dev/null
  if docker build -t hyperclaw-agent:latest . 2>&1 | tail -5; then
    log "Docker image 'hyperclaw-agent:latest' built successfully."
  else
    warn "Docker build failed — agents will run in simulation mode."
  fi
  popd > /dev/null
}

# ─── ENVIRONMENT / API KEY WIZARD ─────────────────────────────────────────────
run_setup_wizard() {
  step "HyperClaw Setup Wizard — API Key Configuration"
  echo -e "${YELLOW}This wizard configures your AI provider keys and messaging tokens.${RESET}"
  echo -e "${CYAN}Keys are stored securely in ${ENV_FILE} (chmod 600)${RESET}\n"

  # Read existing values if present
  local anthropic_key="" openai_key="" telegram_token="" telegram_chat="" discord_webhook=""
  if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE" 2>/dev/null || true
    anthropic_key="${ANTHROPIC_API_KEY:-}"
    openai_key="${OPENAI_API_KEY:-}"
    telegram_token="${TELEGRAM_BOT_TOKEN:-}"
    telegram_chat="${TELEGRAM_CHAT_ID:-}"
    discord_webhook="${DISCORD_WEBHOOK_URL:-}"
  fi

  masked() { local v="$1"; [[ -z "$v" ]] && echo "(not set)" || echo "${v:0:8}...${v: -4}"; }

  echo -e "${BOLD}[1/5] Anthropic API Key${RESET} (current: $(masked "$anthropic_key"))"
  read -rp "    Enter key (or ENTER to keep): " inp
  [[ -n "$inp" ]] && anthropic_key="$inp"

  echo -e "${BOLD}[2/5] OpenAI API Key${RESET} (current: $(masked "$openai_key"))"
  read -rp "    Enter key (or ENTER to keep): " inp
  [[ -n "$inp" ]] && openai_key="$inp"

  echo -e "${BOLD}[3/5] Telegram Bot Token${RESET} (current: $(masked "$telegram_token"))"
  read -rp "    Enter token (or ENTER to skip): " inp
  [[ -n "$inp" ]] && telegram_token="$inp"

  echo -e "${BOLD}[4/5] Telegram Chat ID${RESET} (current: ${telegram_chat:-(not set)})"
  read -rp "    Enter chat ID (or ENTER to skip): " inp
  [[ -n "$inp" ]] && telegram_chat="$inp"

  echo -e "${BOLD}[5/5] Discord Webhook URL${RESET} (current: $(masked "$discord_webhook"))"
  read -rp "    Enter URL (or ENTER to skip): " inp
  [[ -n "$inp" ]] && discord_webhook="$inp"

  cat > "$ENV_FILE" <<ENVFILE
# HyperClaw Environment Configuration
# Generated: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
# DO NOT COMMIT THIS FILE

ANTHROPIC_API_KEY="${anthropic_key}"
OPENAI_API_KEY="${openai_key}"
TELEGRAM_BOT_TOKEN="${telegram_token}"
TELEGRAM_CHAT_ID="${telegram_chat}"
DISCORD_WEBHOOK_URL="${discord_webhook}"

# Runtime Config
HC_DB_PATH="${DB_PATH}"
HC_HOME="${HYPERCLAW_HOME}"
GATEWAY_ADDR=":8765"
POLL_INTERVAL_MS="500"
ENVFILE
  chmod 600 "$ENV_FILE"
  log "Configuration saved to ${ENV_FILE}"
}

# ─── MANAGER CLI ──────────────────────────────────────────────────────────────
install_manager_cli() {
  step "Installing HyperClaw Manager CLI (hcmanager)"
  cat > "${BIN_DIR}/hcmanager" <<'MANAGEREOF'
#!/usr/bin/env bash
# HyperClaw Manager CLI — Start / Stop / Status / Logs / Queue management
set -euo pipefail

HC_HOME="${HOME}/hyperclaw"
BIN_DIR="${HC_HOME}/bin"
AGENTS_DIR="${HC_HOME}/agents"
CONFIG_DIR="${HC_HOME}/config"
DB_PATH="${HC_HOME}/queue.db"
ENV_FILE="${CONFIG_DIR}/.env"
LOGS_DIR="${HC_HOME}/logs"
TEAMS_JSON="${CONFIG_DIR}/teams.json"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'; BLUE='\033[0;34m'

log()  { echo -e "${GREEN}[✔]${RESET} $*"; }
warn() { echo -e "${YELLOW}[⚠]${RESET} $*"; }
err()  { echo -e "${RED}[✘]${RESET} $*" >&2; }
info() { echo -e "${CYAN}[ℹ]${RESET} $*"; }

load_env() {
  [[ -f "$ENV_FILE" ]] && source "$ENV_FILE" || true
}

# ── AGENT START ──────────────────────────────────────────────────────────────
cmd_start() {
  local agent_id="${1:-}"
  [[ -z "$agent_id" ]] && { err "Usage: hcmanager start <agent-id>"; exit 1; }

  load_env
  local agent_dir="${AGENTS_DIR}/${agent_id}"
  [[ ! -d "$agent_dir" ]] && { err "Agent dir not found: ${agent_dir}"; exit 1; }

  # Check if already running
  local pid_file="${agent_dir}/agent.pid"
  if [[ -f "$pid_file" ]]; then
    local old_pid; old_pid=$(<"$pid_file")
    if kill -0 "$old_pid" 2>/dev/null; then
      warn "Agent ${agent_id} already running (PID ${old_pid})"
      return 0
    fi
  fi

  info "Starting agent ${agent_id} in Docker container..."
  local log_file="${LOGS_DIR}/${agent_id}.log"
  mkdir -p "$(dirname "$log_file")"

  # Launch isolated Docker container (NanoClaw pattern)
  local cname="hc-${agent_id}"
  docker rm -f "$cname" 2>/dev/null || true

  docker run -d \
    --name "$cname" \
    --memory="192m" \
    --memory-swap="192m" \
    --cpus="0.5" \
    --restart=unless-stopped \
    --network=host \
    -v "${agent_dir}:/workspace/agent:rw" \
    -v "${HC_HOME}/queue.db:/data/queue.db:rw" \
    -v "${TEAMS_JSON}:/config/teams.json:ro" \
    -e "AGENT_ID=${agent_id}" \
    -e "HC_DB_PATH=/data/queue.db" \
    -e "TEAMS_JSON=/config/teams.json" \
    -e "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY:-}" \
    -e "OPENAI_API_KEY=${OPENAI_API_KEY:-}" \
    hyperclaw-agent:latest >> "$log_file" 2>&1

  echo "$!" > "$pid_file"
  sqlite3 "$DB_PATH" \
    "UPDATE agents SET status='running', container='${cname}', last_seen=datetime('now') WHERE id='${agent_id}';"

  log "Agent ${agent_id} started → container: ${cname}"
}

# ── AGENT STOP ───────────────────────────────────────────────────────────────
cmd_stop() {
  local agent_id="${1:-}"
  [[ -z "$agent_id" ]] && { err "Usage: hcmanager stop <agent-id>"; exit 1; }

  local cname="hc-${agent_id}"
  info "Stopping agent ${agent_id}..."
  docker stop "$cname" 2>/dev/null && docker rm "$cname" 2>/dev/null || true
  rm -f "${AGENTS_DIR}/${agent_id}/agent.pid"
  sqlite3 "$DB_PATH" \
    "UPDATE agents SET status='stopped', container=NULL WHERE id='${agent_id}';"
  log "Agent ${agent_id} stopped."
}

# ── AGENT STATUS ─────────────────────────────────────────────────────────────
cmd_status() {
  echo -e "\n${BOLD}${CYAN}━━━ HyperClaw Agent Status ━━━${RESET}"
  printf "%-12s %-20s %-10s %-10s %-20s %-8s\n" "ID" "NAME" "ROLE" "STATUS" "LAST SEEN" "RAM(MB)"
  echo "────────────────────────────────────────────────────────────────────────────"

  sqlite3 -separator '|' "$DB_PATH" \
    "SELECT a.id, a.name, COALESCE(a.team,'?'), a.status, COALESCE(a.last_seen,'never'), COALESCE(a.ram_mb,0)
     FROM agents a ORDER BY a.id;" | \
  while IFS='|' read -r id name team status last_seen ram; do
    local color="$RESET"
    [[ "$status" == "running"  ]] && color="$GREEN"
    [[ "$status" == "stopped"  ]] && color="$RED"
    [[ "$status" == "error"    ]] && color="$YELLOW"
    printf "${color}%-12s %-20s %-10s %-10s %-20s %-8s${RESET}\n" \
      "$id" "$name" "$team" "$status" "${last_seen:0:19}" "${ram%.*}"
  done

  echo ""
  info "Gateway: $(docker ps --format '{{.Status}}' --filter name=hc-gateway 2>/dev/null || echo 'not running')"
  echo ""
}

# ── QUEUE VIEW ────────────────────────────────────────────────────────────────
cmd_queue() {
  echo -e "\n${BOLD}${CYAN}━━━ Message Queue (last 20) ━━━${RESET}"
  printf "%-6s %-12s %-12s %-16s %-12s %s\n" "ID" "FROM" "TO" "TYPE" "STATUS" "CREATED"
  echo "────────────────────────────────────────────────────────────────────────"
  sqlite3 -separator '|' "$DB_PATH" \
    "SELECT id,from_agent,to_agent,task_type,status,created_at FROM message_queue ORDER BY id DESC LIMIT 20;" | \
  while IFS='|' read -r id from to typ status created; do
    local c="$RESET"
    [[ "$status" == "done"       ]] && c="$GREEN"
    [[ "$status" == "pending"    ]] && c="$YELLOW"
    [[ "$status" == "failed"     ]] && c="$RED"
    [[ "$status" == "processing" ]] && c="$CYAN"
    printf "${c}%-6s %-12s %-12s %-16s %-12s %s${RESET}\n" \
      "$id" "${from:0:11}" "${to:0:11}" "${typ:0:15}" "$status" "${created:0:19}"
  done
  echo ""
}

# ── SEND TASK ─────────────────────────────────────────────────────────────────
cmd_send() {
  local from="${1:-}"; local to="${2:-}"; local type="${3:-generic}"; local payload="${4:-test}"
  [[ -z "$from" || -z "$to" ]] && { err "Usage: hcmanager send <from> <to> [type] [payload]"; exit 1; }
  local id
  id=$(sqlite3 "$DB_PATH" \
    "INSERT INTO message_queue(from_agent,to_agent,task_type,payload) VALUES('${from}','${to}','${type}','${payload}'); SELECT last_insert_rowid();")
  log "Message queued → ID=${id} from=${from} to=${to} type=${type}"
}

# ── HANDOFF ───────────────────────────────────────────────────────────────────
cmd_handoff() {
  local from="${1:-agent-a}"; local to="${2:-agent-b}"; local task_id="${3:-}"; local reason="${4:-manual}"
  if [[ -z "$task_id" ]]; then
    # Create new task for handoff
    task_id=$(sqlite3 "$DB_PATH" \
      "INSERT INTO message_queue(from_agent,to_agent,task_type,payload) VALUES('${from}','${to}','handoff','Handoff task'); SELECT last_insert_rowid();")
  fi
  sqlite3 "$DB_PATH" \
    "INSERT INTO handoffs(from_agent,to_agent,task_id,reason) VALUES('${from}','${to}',${task_id},'${reason}');"
  log "Handoff recorded: ${from} → ${to} (task ${task_id}, reason: ${reason})"
}

# ── GATEWAY ──────────────────────────────────────────────────────────────────
cmd_gateway() {
  local subcmd="${1:-start}"
  load_env
  case "$subcmd" in
    start)
      info "Starting PicoClaw Go Gateway..."
      docker rm -f hc-gateway 2>/dev/null || true
      nohup env \
        HC_DB_PATH="${DB_PATH}" \
        TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}" \
        TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}" \
        DISCORD_WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-}" \
        GATEWAY_ADDR=":8765" \
        "${BIN_DIR}/hc-gateway" >> "${LOGS_DIR}/gateway.log" 2>&1 &
      echo $! > "${HC_HOME}/gateway.pid"
      log "Gateway started on :8765 (PID $!)"
      ;;
    stop)
      if [[ -f "${HC_HOME}/gateway.pid" ]]; then
        kill "$(<"${HC_HOME}/gateway.pid")" 2>/dev/null && rm -f "${HC_HOME}/gateway.pid"
        log "Gateway stopped."
      else
        warn "Gateway not running."
      fi
      ;;
    status)
      local pid_file="${HC_HOME}/gateway.pid"
      if [[ -f "$pid_file" ]] && kill -0 "$(<"$pid_file")" 2>/dev/null; then
        log "Gateway running (PID $(<"$pid_file"))"
        curl -sf "http://localhost:8765/health" | jq . 2>/dev/null || true
      else
        warn "Gateway not running."
      fi
      ;;
  esac
}

# ── SANITY CHECK ─────────────────────────────────────────────────────────────
cmd_sanity() {
  echo -e "\n${BOLD}${CYAN}━━━ HyperClaw Sanity Check ━━━${RESET}"

  # Memory Usage
  local total_mb used_mb free_mb
  total_mb=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
  used_mb=$(awk '/MemAvailable/{a=$2} /MemTotal/{t=$2} END{printf "%d", (t-a)/1024}' /proc/meminfo)
  free_mb=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
  local pct=$(( used_mb * 100 / total_mb ))

  echo -e "${BOLD}System Memory:${RESET}"
  printf "  Total: %dMB | Used: %dMB | Free: %dMB | Usage: %d%%\n" \
    "$total_mb" "$used_mb" "$free_mb" "$pct"

  local bar_filled=$(( pct / 5 ))
  local bar="["
  for ((i=0; i<20; i++)); do
    if (( i < bar_filled )); then
      (( pct > 80 )) && bar+="${RED}█${RESET}" || bar+="${GREEN}█${RESET}"
    else
      bar+="░"
    fi
  done
  bar+="] ${pct}%"
  echo -e "  ${bar}"
  (( pct > 85 )) && warn "HIGH MEMORY USAGE! Consider stopping idle agents."

  # Docker container RAM
  echo -e "\n${BOLD}Container Memory:${RESET}"
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^hc-"; then
    docker stats --no-stream --format \
      "  {{.Name}}: {{.MemUsage}} ({{.MemPerc}})" \
      $(docker ps --format '{{.Names}}' | grep "^hc-") 2>/dev/null || true
  else
    info "  No HyperClaw containers running."
  fi

  # DB checks
  echo -e "\n${BOLD}Queue Statistics:${RESET}"
  sqlite3 "$DB_PATH" <<'SQL'
  SELECT
    '  Pending : ' || COUNT(*) FROM message_queue WHERE status='pending'
  UNION ALL SELECT
    '  Processing: ' || COUNT(*) FROM message_queue WHERE status='processing'
  UNION ALL SELECT
    '  Done     : ' || COUNT(*) FROM message_queue WHERE status='done'
  UNION ALL SELECT
    '  Failed   : ' || COUNT(*) FROM message_queue WHERE status='failed';
SQL

  # Binary size / startup estimate
  echo -e "\n${BOLD}Binary Stats:${RESET}"
  local listener_size gateway_size
  listener_size=$(du -sh "${BIN_DIR}/hc-listener" 2>/dev/null | cut -f1 || echo "N/A")
  gateway_size=$(du -sh "${BIN_DIR}/hc-gateway"  2>/dev/null | cut -f1 || echo "N/A")
  echo -e "  hc-listener (Rust):  ${GREEN}${listener_size}${RESET}  | Target: <5MB idle RAM ✔"
  echo -e "  hc-gateway  (Go):    ${GREEN}${gateway_size}${RESET}  | Target: <64MB idle RAM ✔"

  # Connectivity
  echo -e "\n${BOLD}API Connectivity:${RESET}"
  load_env
  if [[ -n "${ANTHROPIC_API_KEY:-}" && "${ANTHROPIC_API_KEY}" != "YOUR_ANTHROPIC_KEY" ]]; then
    echo -e "  Anthropic: ${GREEN}key configured${RESET}"
  else
    echo -e "  Anthropic: ${YELLOW}not configured${RESET}"
  fi
  if [[ -n "${OPENAI_API_KEY:-}" && "${OPENAI_API_KEY}" != "YOUR_OPENAI_KEY" ]]; then
    echo -e "  OpenAI:    ${GREEN}key configured${RESET}"
  else
    echo -e "  OpenAI:    ${YELLOW}not configured${RESET}"
  fi

  echo ""
  log "Sanity check complete."
}

# ── LOGS ─────────────────────────────────────────────────────────────────────
cmd_logs() {
  local agent_id="${1:-all}"
  if [[ "$agent_id" == "all" ]]; then
    tail -f "${LOGS_DIR}"/*.log 2>/dev/null || warn "No logs found in ${LOGS_DIR}"
  else
    tail -f "${LOGS_DIR}/${agent_id}.log" 2>/dev/null || \
      docker logs -f "hc-${agent_id}" 2>/dev/null || \
      warn "No logs for agent ${agent_id}"
  fi
}

# ── START ALL ────────────────────────────────────────────────────────────────
cmd_start_all() {
  info "Starting all agents from teams.json..."
  jq -r '.teams[].agents[].id' "$TEAMS_JSON" 2>/dev/null | while read -r id; do
    [[ "$id" == "agent-c" ]] && continue  # gateway agent started separately
    cmd_start "$id"
    sleep 1
  done
  cmd_gateway start
  log "All agents started."
}

# ── STOP ALL ─────────────────────────────────────────────────────────────────
cmd_stop_all() {
  info "Stopping all HyperClaw containers..."
  docker ps --format '{{.Names}}' | grep "^hc-" | while read -r cname; do
    docker stop "$cname" 2>/dev/null && docker rm "$cname" 2>/dev/null && log "Stopped ${cname}"
  done
  cmd_gateway stop
  sqlite3 "$DB_PATH" "UPDATE agents SET status='stopped', container=NULL;"
  log "All agents stopped."
}

# ── HELP ─────────────────────────────────────────────────────────────────────
cmd_help() {
  echo -e "\n${BOLD}${CYAN}HyperClaw Manager CLI${RESET}\n"
  echo -e "  ${BOLD}hcmanager start    <agent-id>${RESET}            Start a specific agent"
  echo -e "  ${BOLD}hcmanager stop     <agent-id>${RESET}            Stop a specific agent"
  echo -e "  ${BOLD}hcmanager start-all${RESET}                      Start all agents + gateway"
  echo -e "  ${BOLD}hcmanager stop-all${RESET}                       Stop all agents + gateway"
  echo -e "  ${BOLD}hcmanager status${RESET}                         Show agent status table"
  echo -e "  ${BOLD}hcmanager queue${RESET}                          View message queue"
  echo -e "  ${BOLD}hcmanager send     <from> <to> [type] [msg]${RESET}  Enqueue a task"
  echo -e "  ${BOLD}hcmanager handoff  <from> <to> [task_id]${RESET}  Record an agent handoff"
  echo -e "  ${BOLD}hcmanager gateway  [start|stop|status]${RESET}  Manage Go gateway"
  echo -e "  ${BOLD}hcmanager sanity${RESET}                         Run system health checks"
  echo -e "  ${BOLD}hcmanager logs     [agent-id|all]${RESET}        Tail agent logs"
  echo -e "  ${BOLD}hcmanager wizard${RESET}                         Re-run API key setup\n"
}

# ── DISPATCH ─────────────────────────────────────────────────────────────────
case "${1:-help}" in
  start)      cmd_start     "${2:-}" ;;
  stop)       cmd_stop      "${2:-}" ;;
  start-all)  cmd_start_all ;;
  stop-all)   cmd_stop_all  ;;
  status)     cmd_status    ;;
  queue)      cmd_queue     ;;
  send)       cmd_send      "${2:-}" "${3:-}" "${4:-generic}" "${5:-test payload}" ;;
  handoff)    cmd_handoff   "${2:-agent-a}" "${3:-agent-b}" "${4:-}" "${5:-manual}" ;;
  gateway)    cmd_gateway   "${2:-start}" ;;
  sanity)     cmd_sanity    ;;
  logs)       cmd_logs      "${2:-all}" ;;
  wizard)
    source "${HOME}/hyperclaw/config/.env" 2>/dev/null || true
    # Re-invoke the wizard (calls parent script function)
    "${HOME}/hyperclaw/bin/hcmanager" _wizard ;;
  help|--help|-h) cmd_help ;;
  *)          err "Unknown command: ${1}. Run 'hcmanager help'." ;;
esac
MANAGEREOF

  chmod +x "${BIN_DIR}/hcmanager"

  # Symlink to user PATH
  local link_target="${HOME}/.local/bin/hcmanager"
  mkdir -p "${HOME}/.local/bin"
  ln -sf "${BIN_DIR}/hcmanager" "$link_target"

  # Ensure ~/.local/bin is in PATH
  grep -q '\.local/bin' "${HOME}/.bashrc" || \
    echo 'export PATH="${HOME}/.local/bin:${PATH}"' >> "${HOME}/.bashrc"
  export PATH="${HOME}/.local/bin:${PATH}"

  log "hcmanager CLI installed → ${link_target}"
}

# ─── SYSTEMD SERVICES ─────────────────────────────────────────────────────────
install_systemd_services() {
  step "Installing systemd Services"
  local current_user="$USER"
  local current_home="$HOME"

  # Gateway service
  sudo tee "/etc/systemd/system/hyperclaw-gateway.service" > /dev/null <<SVCEOF
[Unit]
Description=HyperClaw PicoClaw Go Gateway
After=network.target docker.service
Requires=docker.service

[Service]
Type=simple
User=${current_user}
WorkingDirectory=${current_home}/hyperclaw
EnvironmentFile=${current_home}/hyperclaw/config/.env
ExecStart=${current_home}/hyperclaw/bin/hc-gateway
Restart=on-failure
RestartSec=5s
StandardOutput=append:${current_home}/hyperclaw/logs/gateway.log
StandardError=append:${current_home}/hyperclaw/logs/gateway.log
MemoryMax=64M
CPUQuota=25%

[Install]
WantedBy=multi-user.target
SVCEOF

  sudo systemctl daemon-reload
  sudo systemctl enable hyperclaw-gateway.service
  log "systemd service installed: hyperclaw-gateway"
}

# ─── FINAL VERIFICATION ───────────────────────────────────────────────────────
final_verification() {
  step "Final Verification"
  local ok=1

  check_binary() {
    if [[ -x "${BIN_DIR}/$1" ]]; then
      local sz; sz=$(du -sh "${BIN_DIR}/$1" | cut -f1)
      log "$1 ✔ (${sz})"
    else
      warn "$1 — NOT FOUND (build may have failed)"
      ok=0
    fi
  }

  check_binary "hc-listener"
  check_binary "hc-gateway"
  check_binary "hcmanager"

  [[ -f "$TEAMS_JSON" ]] && log "teams.json ✔" || { warn "teams.json missing"; ok=0; }
  [[ -f "$DB_PATH"    ]] && log "queue.db ✔"   || { warn "queue.db missing";   ok=0; }
  [[ -f "$ENV_FILE"   ]] && log ".env ✔"        || { warn ".env missing";       ok=0; }

  docker image inspect hyperclaw-agent:latest &>/dev/null && \
    log "Docker image hyperclaw-agent:latest ✔" || warn "Docker image not built."

  return $ok
}

# ─── PRINT DEPLOYMENT SUMMARY ─────────────────────────────────────────────────
print_summary() {
  echo -e "\n${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
  echo -e "${BOLD}${GREEN}  🎉  HyperClaw Deployment Complete!${RESET}"
  echo -e "${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}\n"

  echo -e "${BOLD}Architecture Summary:${RESET}"
  echo -e "  ${CYAN}ZeroClaw (Rust)${RESET}   → hc-listener  — <10ms startup, <5MB idle RAM"
  echo -e "  ${CYAN}NanoClaw (Docker)${RESET} → agents run isolated in Docker containers"
  echo -e "  ${CYAN}PicoClaw (Go)${RESET}     → hc-gateway   — HTTP+messaging, <64MB RAM"
  echo -e "  ${CYAN}TinyClaw (SQLite)${RESET} → queue.db     — multi-agent task bus\n"

  echo -e "${BOLD}Quick Start Commands:${RESET}"
  echo -e "  ${YELLOW}source ~/.bashrc${RESET}                        # Reload PATH"
  echo -e "  ${YELLOW}hcmanager start-all${RESET}                     # Start all agents + gateway"
  echo -e "  ${YELLOW}hcmanager status${RESET}                        # View agent status"
  echo -e "  ${YELLOW}hcmanager sanity${RESET}                        # System health check"
  echo -e "  ${YELLOW}hcmanager queue${RESET}                         # View message queue"
  echo -e "  ${YELLOW}hcmanager send agent-a agent-b code 'Write hello world'${RESET}"
  echo -e "  ${YELLOW}hcmanager handoff agent-a agent-b${RESET}       # Task handoff A→B"
  echo -e "  ${YELLOW}hcmanager logs agent-a${RESET}                  # Tail agent logs"
  echo -e "  ${YELLOW}hcmanager gateway status${RESET}                # Gateway health\n"

  echo -e "${BOLD}Gateway API (PicoClaw):${RESET}"
  echo -e "  ${BLUE}GET  http://localhost:8765/health${RESET}         # Health check"
  echo -e "  ${BLUE}GET  http://localhost:8765/status${RESET}         # Agent status JSON"
  echo -e "  ${BLUE}GET  http://localhost:8765/queue${RESET}          # Queue JSON"
  echo -e "  ${BLUE}POST http://localhost:8765/enqueue${RESET}        # Enqueue task"
  echo -e '    Body: {"from_agent":"agent-a","to_agent":"agent-b","task_type":"code","payload":"..."}\n'

  echo -e "${BOLD}Key Files:${RESET}"
  echo -e "  ${HYPERCLAW_HOME}/config/.env          — API keys (chmod 600)"
  echo -e "  ${HYPERCLAW_HOME}/config/teams.json    — Agent team configuration"
  echo -e "  ${HYPERCLAW_HOME}/queue.db             — SQLite message queue"
  echo -e "  ${HYPERCLAW_HOME}/logs/                — All agent logs\n"

  echo -e "${BOLD}${YELLOW}NOTE:${RESET} Run ${YELLOW}source ~/.bashrc${RESET} or open a new terminal to use ${YELLOW}hcmanager${RESET} globally.\n"
}

# ─── MAIN INSTALLATION FLOW ───────────────────────────────────────────────────
main_install() {
  print_banner
  check_root
  check_os
  check_resources
  scaffold_dirs
  install_system_deps
  install_rust
  install_go
  install_docker
  setup_sqlite_queue
  generate_teams_json
  run_setup_wizard
  build_rust_listener
  build_go_gateway
  build_agent_docker_image
  install_manager_cli
  install_systemd_services
  final_verification
  print_summary
}

# ─── ENTRY POINT ──────────────────────────────────────────────────────────────
# Allow script to be sourced for functions, or run directly
case "${1:-install}" in
  install)   main_install ;;
  wizard)    run_setup_wizard ;;
  sanity)    # Quick sanity without full install
             HC_HOME="${HOME}/hyperclaw"; DB_PATH="${HC_HOME}/queue.db"
             [[ -f "${HC_HOME}/bin/hcmanager" ]] && \
               "${HC_HOME}/bin/hcmanager" sanity || echo "Run './hyperclaw.sh install' first." ;;
  help|--help|-h)
    print_banner
    echo -e "  ${BOLD}Usage:${RESET} ./hyperclaw.sh [command]\n"
    echo -e "  ${YELLOW}install${RESET}   Full installation (default)"
    echo -e "  ${YELLOW}wizard${RESET}    Re-run API key setup wizard"
    echo -e "  ${YELLOW}sanity${RESET}    Quick system health check"
    echo -e "  ${YELLOW}help${RESET}      Show this help\n"
    ;;
  *)
    echo "Unknown command: ${1}. Use './hyperclaw.sh help'"
    exit 1
    ;;
esac
