#!/usr/bin/env python3
"""
[0] SQLite Database Setup & Management Script
Allows configuring IRC networks, autojoin channels, bot nicknames, and ACLs.
"""

import os
import sys
import sqlite3
import getpass

DB_PATH = os.path.join(os.path.dirname(__file__), "etc", "extendobot.sqlite3")

def get_db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    init_schema(conn)
    return conn

def init_schema(conn):
    conn.executescript("""
        CREATE TABLE IF NOT EXISTS servers (
            name TEXT PRIMARY KEY,
            host TEXT NOT NULL,
            port INTEGER DEFAULT 6667,
            ssl INTEGER DEFAULT 0,
            autoconnect INTEGER DEFAULT 1
        );

        CREATE TABLE IF NOT EXISTS channels (
            server TEXT NOT NULL,
            channel TEXT NOT NULL,
            autojoin INTEGER DEFAULT 1,
            PRIMARY KEY (server, channel)
        );

        CREATE TABLE IF NOT EXISTS config (
            server TEXT NOT NULL,
            key TEXT NOT NULL,
            val TEXT NOT NULL,
            PRIMARY KEY (server, key)
        );

        CREATE TABLE IF NOT EXISTS acl (
            server TEXT NOT NULL,
            user TEXT NOT NULL,
            level TEXT NOT NULL,
            PRIMARY KEY (server, user)
        );

        CREATE TABLE IF NOT EXISTS votes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            server TEXT NOT NULL,
            user TEXT NOT NULL,
            voter TEXT NOT NULL,
            value INTEGER NOT NULL,
            created_at INTEGER
        );

        CREATE TABLE IF NOT EXISTS urls (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            server TEXT NOT NULL,
            channel TEXT NOT NULL,
            user TEXT,
            url TEXT NOT NULL,
            time INTEGER
        );

        CREATE TABLE IF NOT EXISTS logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            server TEXT NOT NULL,
            channel TEXT NOT NULL,
            user TEXT NOT NULL,
            text TEXT NOT NULL,
            time INTEGER
        );

        CREATE TABLE IF NOT EXISTS reminders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            server TEXT NOT NULL,
            channel TEXT,
            user TEXT NOT NULL,
            timestamp INTEGER NOT NULL,
            content TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS markov_ngrams (
            head TEXT PRIMARY KEY,
            tails TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS excuses (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            string TEXT UNIQUE NOT NULL
        );

        CREATE TABLE IF NOT EXISTS success (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            string TEXT UNIQUE NOT NULL
        );
    """)
    conn.commit()

def list_all():
    conn = get_db()
    print("\n=== SERVERS ===")
    servers = conn.execute("SELECT * FROM servers").fetchall()
    if not servers:
        print("  (no servers configured yet)")
    for s in servers:
        print(f"  [{s['name']}] host={s['host']}:{s['port']} ssl={'yes' if s['ssl'] else 'no'} autoconnect={bool(s['autoconnect'])}")

    print("\n=== CHANNELS ===")
    chans = conn.execute("SELECT * FROM channels").fetchall()
    if not chans:
        print("  (no channels configured yet)")
    for c in chans:
        print(f"  {c['channel']} on server '{c['server']}' (autojoin={bool(c['autojoin'])})")

    print("\n=== CONFIG ===")
    configs = conn.execute("SELECT * FROM config").fetchall()
    if not configs:
        print("  (no config keys set)")
    for cfg in configs:
        val_display = "****" if "pass" in cfg['key'].lower() else cfg['val']
        print(f"  [{cfg['server']}] {cfg['key']} = {val_display}")

    print("\n=== ACL USERS ===")
    acls = conn.execute("SELECT * FROM acl").fetchall()
    if not acls:
        print("  (no ACL users configured)")
    for a in acls:
        print(f"  {a['user']} on server '{a['server']}' -> Level {a['level']}")
    print()

def add_server(name, host, port=6667, ssl=0, autoconnect=1, nick="[0]", password=None, channels=None, admin=None):
    conn = get_db()
    conn.execute(
        "INSERT OR REPLACE INTO servers (name, host, port, ssl, autoconnect) VALUES (?, ?, ?, ?, ?)",
        (name, host, port, ssl, autoconnect)
    )
    conn.execute(
        "INSERT OR REPLACE INTO config (server, key, val) VALUES (?, ?, ?)",
        (name, "nick", nick)
    )
    if password:
        conn.execute(
            "INSERT OR REPLACE INTO config (server, key, val) VALUES (?, ?, ?)",
            (name, "pass", password)
        )
    if channels:
        for ch in channels:
            ch = ch.strip()
            if not ch.startswith("#"):
                ch = "#" + ch
            conn.execute(
                "INSERT OR REPLACE INTO channels (server, channel, autojoin) VALUES (?, ?, 1)",
                (name, ch)
            )
    if admin:
        conn.execute(
            "INSERT OR REPLACE INTO acl (server, user, level) VALUES (?, ?, '100')",
            (name, admin)
        )
    conn.commit()
    print(f"Successfully configured server '{name}' ({host}:{port}) with nick '{nick}'.")

def set_password(server_name, password=None):
    conn = get_db()
    row = conn.execute("SELECT name FROM servers WHERE name = ? OR host LIKE ?", (server_name, f"{server_name}%")).fetchone()
    canonical_name = row['name'] if row else server_name

    if not password:
        password = getpass.getpass(f"Enter NickServ/SASL password for [0] on '{canonical_name}': ").strip()
        if not password:
            print("Password cannot be empty.")
            return False

    conn.execute(
        "INSERT OR REPLACE INTO config (server, key, val) VALUES (?, 'pass', ?)",
        (canonical_name, password)
    )
    conn.commit()
    print(f"Successfully saved NickServ/SASL password for server '{canonical_name}' in SQLite database.")
    return True

def remove_server(name):
    conn = get_db()
    conn.execute("DELETE FROM servers WHERE name = ?", (name,))
    conn.execute("DELETE FROM channels WHERE server = ?", (name,))
    conn.execute("DELETE FROM config WHERE server = ?", (name,))
    conn.execute("DELETE FROM acl WHERE server = ?", (name,))
    conn.commit()
    print(f"Removed server '{name}' and its associated channels, config, and ACLs.")

def main():
    if len(sys.argv) < 2 or sys.argv[1] == "list":
        list_all()
        print("Usage:")
        print("  python setup_db.py list")
        print("  python setup_db.py add <name> <host:port> <nick> [admin_nick] [channel1,channel2,...]")
        print("  python setup_db.py set-pass <name> [password]")
        print("  python setup_db.py remove <name>")
        print("Example:")
        print("  python setup_db.py add libera irc.libera.chat:6697 mybot oz '#chat,#bots'")
        print("  python setup_db.py set-pass ircd")
        return

    cmd = sys.argv[1].lower()
    if cmd in ("del-pass", "clear-pass", "rm-pass"):
        if len(sys.argv) < 3:
            print("Usage: python setup_db.py del-pass <server_name>")
            sys.exit(1)
        srv = sys.argv[2]
        conn = get_db()
        conn.execute("DELETE FROM config WHERE (server = ? OR server = (SELECT name FROM servers WHERE name = ? OR host LIKE ?)) AND key = 'pass'", (srv, srv, f"{srv}%"))
        conn.commit()
        print(f"Removed password for server '{srv}'.")
        list_all()
        return

    if cmd in ("set-pass", "pass", "setpass", "password"):
        if len(sys.argv) < 3:
            print("Usage: python setup_db.py set-pass <server_name> [password]")
            sys.exit(1)
        srv = sys.argv[2]
        pwd = sys.argv[3] if len(sys.argv) > 3 else None
        set_password(srv, pwd)
        list_all()
        return
    if cmd == "remove" or cmd == "rm":
        if len(sys.argv) < 3:
            print("Usage: python setup_db.py remove <name>")
            sys.exit(1)
        remove_server(sys.argv[2])
        list_all()
        return

    if cmd == "add":
        if len(sys.argv) < 5:
            print("Usage: python setup_db.py add <name> <host:port> <nick> [admin_nick] [channels]")
            sys.exit(1)
        name = sys.argv[2]
        host_port = sys.argv[3]
        nick = sys.argv[4]
        admin = sys.argv[5] if len(sys.argv) > 5 else None
        channels = sys.argv[6].split(",") if len(sys.argv) > 6 else []

        if ":" in host_port:
            host, port_str = host_port.split(":", 1)
            port = int(port_str)
        else:
            host = host_port
            port = 6667
        ssl = 1 if port == 6697 else 0

        add_server(name, host, port, ssl, 1, nick, channels=channels, admin=admin)
        list_all()

if __name__ == "__main__":
    main()
