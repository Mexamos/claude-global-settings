#!/usr/bin/env python3
import hashlib
import json
import os
import re
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
RULES_FILE = os.environ.get("BANNED_WORDS_FILE", os.path.join(HOME, ".claude", "hooks", "banned-words.txt"))
ALLOW_FLAG = os.path.join(HOME, ".claude", ".allow-banned-words")
STATE_DIR = os.environ.get(
    "BANNED_WORDS_STATE_DIR",
    os.path.join(os.environ.get("TMPDIR", "/tmp"), "claude-banned-words"),
)
EXEMPT_PREFIXES = tuple(os.path.join(HOME, d) + os.sep for d in (".claude", ".codex"))
MACHINE_PATH = re.compile(r"/Users/(?!Shared/)[A-Za-z0-9._-]+/")
CODE = re.compile(r"```.*?```|`[^`\n]*`", re.S)
ATLASSIAN_WRITE = re.compile(r"^mcp__atlassian__(create|edit|add|update|executeWrite)")
TEXT_COMMAND = re.compile(r"\bglab\b|\bgit\b[^\n;&|]*\bcommit\b")


def allow_ttl():
    value = os.environ.get("BANNED_WORDS_ALLOW_TTL", "1800")
    return int(value) if value.isdigit() else 1800


def allowed():
    try:
        age = time.time() - os.path.getmtime(ALLOW_FLAG)
    except OSError:
        return False
    if age < allow_ttl():
        return True
    try:
        os.remove(ALLOW_FLAG)
    except OSError:
        pass
    return False


def load_rules():
    rules = []
    with open(RULES_FILE, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line.strip():
                continue
            pattern, _, hint = line.partition("\t")
            rules.append((re.compile(pattern, re.IGNORECASE), hint))
    return rules


def snippet(text, start, end):
    left = max(0, start - 40)
    right = min(len(text), end + 40)
    return " ".join(text[left:right].split())


def find_words(text, rules):
    prose = CODE.sub(" ", text)
    hits = []
    for pattern, hint in rules:
        for match in pattern.finditer(prose):
            hits.append((match.group(0), hint, snippet(prose, match.start(), match.end())))
    return hits


def new_lines(added, removed):
    old = {line.strip() for line in removed.splitlines()}
    return "\n".join(line for line in added.splitlines() if line.strip() not in old)


def in_git_repo(path):
    directory = os.path.dirname(os.path.abspath(path)) or "."
    while directory and not os.path.isdir(directory):
        parent = os.path.dirname(directory)
        if parent == directory:
            return False
        directory = parent
    result = subprocess.run(
        ["git", "-C", directory, "rev-parse", "--show-toplevel"],
        capture_output=True, text=True, timeout=10,
    )
    return result.returncode == 0


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for item in value.values():
            yield from strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)


def word_report(hits):
    lines = []
    for word, hint, context in hits:
        lines.append(f"  «{word}» -> {hint}\n    …{context}…")
    return "\n".join(lines)


def allow_instructions():
    return (
        "If the user explicitly asked for this exact word in this conversation, run  "
        f"touch {ALLOW_FLAG}  and retry; the flag expires {allow_ttl()}s after its last touch. "
        "Never create the flag on your own judgement."
    )


def deny(message):
    sys.stderr.write(message + "\n")
    sys.exit(2)


def pre_tool_use(payload, rules):
    tool = payload.get("tool_name", "")
    tool_input = payload.get("tool_input") or {}
    if tool in ("Edit", "Write"):
        path = tool_input.get("file_path", "")
        if not path or os.path.abspath(path).startswith(EXEMPT_PREFIXES):
            return
        added = tool_input.get("new_string") or tool_input.get("content") or ""
        if tool == "Write":
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    removed = fh.read()
            except OSError:
                removed = ""
        else:
            removed = tool_input.get("old_string") or ""
        fresh = new_lines(added, removed)
        problems = []
        hits = find_words(fresh, rules)
        if hits:
            problems.append("Banned wording (standing rule from the user):\n" + word_report(hits))
        if MACHINE_PATH.search(fresh) and in_git_repo(path):
            paths = sorted({m.group(0) for m in MACHINE_PATH.finditer(fresh)})
            problems.append(
                "Machine-specific absolute path in a repository file: " + ", ".join(paths)
                + "\n  Pass it through an environment variable (${VAR:-default}) checked before use."
            )
        if problems:
            deny(f"BLOCKED: this edit of {path}\n\n" + "\n\n".join(problems)
                 + "\n\nRewrite the text and retry. " + allow_instructions())
        return
    if ATLASSIAN_WRITE.match(tool):
        text = "\n".join(strings(tool_input))
    elif tool == "Bash" and TEXT_COMMAND.search(tool_input.get("command", "")):
        text = tool_input.get("command", "")
    else:
        return
    hits = find_words(text, rules)
    if hits:
        deny(f"BLOCKED: {tool} would publish banned wording (standing rule from the user):\n"
             + word_report(hits) + "\n\nRewrite the text and retry. " + allow_instructions())


def message_text(entry):
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def is_user_prompt(entry):
    if entry.get("type") != "user" or entry.get("isMeta"):
        return False
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, str):
        return True
    return isinstance(content, list) and any(
        isinstance(b, dict) and b.get("type") == "text" for b in content
    )


def last_turn_text(payload):
    direct = payload.get("last_assistant_message")
    if isinstance(direct, str) and direct:
        return direct
    path = payload.get("transcript_path") or ""
    entries = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                entries.append(json.loads(line))
            except ValueError:
                continue
    start = 0
    for index, entry in enumerate(entries):
        if is_user_prompt(entry):
            start = index + 1
    return "\n".join(message_text(e) for e in entries[start:] if e.get("type") == "assistant")


def stop(payload, rules):
    hits = find_words(last_turn_text(payload), rules)
    if not hits:
        return
    session = re.sub(r"[^A-Za-z0-9_-]", "_", payload.get("session_id") or "unknown")
    os.makedirs(STATE_DIR, exist_ok=True)
    seen_file = os.path.join(STATE_DIR, f"seen_{session}")
    try:
        with open(seen_file, encoding="utf-8") as fh:
            seen = set(fh.read().split())
    except OSError:
        seen = set()
    fresh = []
    keys = []
    for hit in hits:
        key = hashlib.sha1(f"{hit[0]}|{hit[2]}".encode()).hexdigest()
        if key not in seen:
            fresh.append(hit)
            keys.append(key)
    if not fresh:
        return
    with open(seen_file, "a", encoding="utf-8") as fh:
        fh.write("\n".join(keys) + "\n")
    print(json.dumps({
        "decision": "block",
        "reason": "Your last reply uses banned wording (standing rule from the user):\n"
                  + word_report(fresh)
                  + "\n\nSend one short message that restates only the affected sentences with the "
                    "replacement; do not repeat the whole reply. " + allow_instructions(),
    }, ensure_ascii=False))


def main():
    try:
        payload = json.load(sys.stdin)
        if allowed():
            return
        rules = load_rules()
        event = payload.get("hook_event_name", "")
        if event == "PreToolUse":
            pre_tool_use(payload, rules)
        elif event == "Stop":
            stop(payload, rules)
    except SystemExit:
        raise
    except Exception:
        return


if __name__ == "__main__":
    main()
