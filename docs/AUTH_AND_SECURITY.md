# [0] Authentication & Security Architecture

This document describes the authentication mechanisms, NickServ account validation, Access Control Lists (ACL), and command execution sandboxing in **[0]**.

---

## 1. Authentication Layers

```
  +--------------------------------------------------------------+
  |                   IRC Connection Handshake                   |
  +--------------------------------------------------------------+
                                 |
                                 v
  [1] SASL PLAIN Authentication (TLS 6697)
      - Sends SASL credentials during registration if configured.
                                 |
                                 v
  [2] Automated NickServ Identification
      - Primary: Sent upon successful :connect event.
      - Reactive: Automatically triggers when NickServ issues NOTICE prompt.
      - Error Recovery: Triggers on numeric 477 (channel requires registration),
        identifies, and retries joining protected channels.
                                 |
                                 v
  [3] Account-Based ACL Verification (Hooks::ACLHook)
      - Resolves m.user.authname (verified NickServ account).
      - Rejects unauthenticated nickname spoofing.
```

---

## 2. NickServ Integration & Password Management

Passwords are encrypted/stored in `etc/extendobot.sqlite3` under the `config` collection with key `pass`.

### Secure Password Provisioning

#### Option A: Command-Line Tool (`setup_db.py`)
Recommended for initial configuration without exposing secrets in chat:
```bash
python setup_db.py set-pass ircd "MyNickServPassword"
```

#### Option B: Private Message Command (`:bot.setpass`)
Allowed only via direct private message (`/msg [0]`) and strictly restricted to Superadmin (ACL 9001):
```text
/msg [0] :bot.setpass MyNickServPassword
```
The bot immediately saves the password to SQLite and issues `/msg NickServ IDENTIFY <password>`.

---

## 3. Access Control System (ACL)

Access control is managed through `plugins/ACL.rb` and enforced by `Hooks::ACLHook`.

### NickServ Account Resolution
Traditional IRC bots check `m.user.nick`, making them vulnerable to nick-spoofing if an unauthorized user switches their nickname. `[0]` verifies whether the user is registered and identified with NickServ:
- Reads `m.user.authname` or checks `m.user.authed?`.
- If the user is **not** identified with NickServ, privileged commands are immediately denied:
  `[ACLHook] REJECTED: User 'attacker' is NOT identified with NickServ (spoofing prevented).`

### Permission Levels

| Level | Role | Allowed Capabilities |
|---|---|---|
| **0** | Public | General commands (`:ai`, `:art`, `:remind`, `:quote`, `:help`, `:commands`). |
| **10** | Registered | Trusted users. List AI models (`:ai.models`), create art captures. |
| **50** | Moderator / Operator | Switch AI models (`:ai.setmodel`), configure flood throttles (`:throttle.set`), set AI system prompt (`:ai.system`), kick/ban. |
| **100** | Administrator | Channel join/part (`:bot.join`, `:bot.part`), plugin reload (`:plug.reload`), core hotswap. |
| **9001** | Superadmin | Bot owner. NickServ password setting (`:bot.setpass`), raw protocol (`:rawcmd`), sandboxed shell execution (`:raw.exec`, `:raw.eval`). |

### Managing ACL via IRC
```text
:acl                       - List all ACL assignments for this network
:acl.get <nick>            - Check permission level for user
:acl.add <nick> <level>    - Grant permission level
:acl.mod <nick> <level>    - Modify existing permission level
:acl.rm <nick>             - Revoke access level
```

---

## 4. Execution Sandboxing (`classes/Sandbox.rb` & `plugins/RawDog.rb`)

For administrative maintenance, `plugins/RawDog.rb` provides shell execution (`:raw <cmd>`) and Ruby snippet evaluation (`:raw.eval <code>`).

### Sandboxing Protections
1. **Privilege Requirement:** Hard-coded to ACL level **9001**.
2. **Subprocess Isolation:** Commands are executed inside isolated subprocesses rather than within the running bot interpreter.
3. **Execution Timeouts:** Subprocesses are terminated after a strict timeout (default: 10 seconds) to prevent infinite loops from hanging system resources.
4. **Output Capture & Truncation:** Output is captured through pipes and capped to prevent terminal overflow.
