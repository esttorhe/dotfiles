#!/usr/bin/env python3
# ABOUTME: Kitty-style keyboard hints for Rex: labels URLs, paths, hashes and IPs on a pane's screen.
# ABOUTME: Copies, opens or types the picked text; runs in the floating pane init.lua's hints action opens.
"""Keyboard hints for Rex, modeled on kitty's hints kitten.

Runs inside a floating layer that init.lua's `hints` action places over a pane.
It reads that pane's screen, labels the URLs, paths, hashes and IPs on it, and
acts on the one whose label you type:

  label (lowercase)  copy the text; a URL also opens in the browser
  LABEL (uppercase)  type the text into the pane
  Tab                cycle the match type: smart, line, word
  Backspace          undo the last label key
  Esc / Ctrl-C       close

Usage: hints.py SESSION_ID BLOCK_ID

Shared in a Slack thread.
"""

import json
import os
import re
import select
import shutil
import subprocess
import sys
import termios
import tty
import unicodedata

ALPHABET = "asdfghjklqwertyuiopzxcvbnm"
MODES = ["smart", "line", "word"]

URL = r"(?:https?|ftp|file|ssh|git)://[^\s<>\"'`]+|www\.[^\s<>\"'`]+"
PATH = (r"(?:~|\.{1,2})?/[\w.@+~-]+(?:/[\w.@+~-]*)*(?::\d+){0,2}"
        r"|[\w.@+-]+(?:/[\w.@+~-]+)+(?::\d+){0,2}")
HASH = r"\b[0-9a-f]{7,40}\b"
IP = r"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"
SMART = [URL, PATH, IP, HASH]

TRAILING_PUNCT = ".,;:!?'\")]}>"


def rex(*args, stdin=None):
    return subprocess.run(["rex", *args], input=stdin, capture_output=True, text=True)


def block_call(session, block, method, args=None):
    r = rex("block", "call", "-s", session, "-b", block, method, json.dumps(args or {}))
    if r.returncode != 0:
        raise SystemExit(r.stderr.strip())
    return json.loads(r.stdout)


def width(ch):
    if unicodedata.combining(ch):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in "WF" else 1


def screen_rows(session, block):
    """The pane's visible rows, as the text format returns them."""
    rows = block_call(session, block, "size")["rows"]
    content = block_call(session, block, "format", {"trim": True})["content"]
    lines = content.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines[-rows:]


def logical_lines(rows, columns):
    """Join rows the terminal wrapped, keeping each char's (row, index) cell."""
    out, text, cells = [], [], []
    for r, row in enumerate(rows):
        for i, ch in enumerate(row):
            text.append(ch)
            cells.append((r, i))
        if sum(width(c) for c in row) < columns:
            out.append(("".join(text), cells))
            text, cells = [], []
    if text:
        out.append(("".join(text), cells))
    return out


def clean(s, start, end):
    """Drop trailing punctuation unless it closes a bracket inside the match."""
    while end > start and s[end - 1] in TRAILING_PUNCT:
        closer = s[end - 1]
        opener = {")": "(", "]": "[", "}": "{", ">": "<"}.get(closer)
        if opener and s[start:end].count(opener) >= s[start:end].count(closer):
            break
        end -= 1
    return start, end


def find_matches(lines, mode):
    matches = []
    for text, cells in lines:
        taken = []
        if mode == "line":
            stripped = text.strip()
            if stripped:
                start = text.index(stripped)
                taken.append((start, start + len(stripped)))
        elif mode == "word":
            for m in re.finditer(r"[^\s'\"`()\[\]{}<>,;|]{3,}", text):
                taken.append(clean(text, m.start(), m.end()))
        else:
            for pattern in SMART:
                for m in re.finditer(pattern, text):
                    s, e = clean(text, m.start(), m.end())
                    if e - s < 3 or any(s < te and ts < e for ts, te in taken):
                        continue
                    taken.append((s, e))
        for s, e in sorted(taken):
            if e > s:
                matches.append({"text": text[s:e], "cells": cells[s:e]})
    return matches


def labels(n):
    """Prefix-free labels, all the same length."""
    if n <= len(ALPHABET):
        return list(ALPHABET[:n])
    out = [""]
    while len(out) < n:
        out = [p + c for p in out for c in ALPHABET]
    return out[:n]


def label_matches(matches):
    # Bottom-most matches are usually the most recent output: label them first.
    for m, label in zip(reversed(matches), labels(len(matches))):
        m["label"] = label


DIM, MATCH, HINT, TYPED, RESET = "\x1b[0;2m", "\x1b[0;32m", "\x1b[0;1;30;43m", "\x1b[0;1;30;46m", "\x1b[0m"


def draw(rows, matches, typed):
    cols, height = shutil.get_terminal_size()
    style = {}
    for m in matches:
        if not m["label"].startswith(typed):
            continue
        for cell in m["cells"]:
            style[cell] = (MATCH, None)
        label = m["label"]
        for k, cell in enumerate(m["cells"][: len(label)]):
            style[cell] = (TYPED if k < len(typed) else HINT, label[k])

    offset = max(0, len(rows) - height)
    out = ["\x1b[H\x1b[2J"]
    for y, row in enumerate(rows[offset:]):
        r = y + offset
        out.append(f"\x1b[{y + 1};1H")
        used, current = 0, None
        for i, ch in enumerate(row):
            sgr, sub = style.get((r, i), (DIM, None))
            ch = sub or ch
            w = width(ch)
            if used + w > cols:
                break
            if sgr != current:
                out.append(sgr)
                current = sgr
            out.append(ch)
            used += w
        out.append(RESET)
    sys.stdout.write("".join(out))
    sys.stdout.flush()


def read_key(fd):
    data = os.read(fd, 1)
    if data == b"\x1b":
        # Swallow the rest of an escape sequence, such as an arrow key.
        while select.select([fd], [], [], 0.03)[0]:
            data += os.read(fd, 16)
    return data.decode(errors="ignore")


def is_url(text):
    return re.fullmatch(URL, text) is not None


def copy(text):
    if shutil.which("pbcopy"):
        subprocess.run(["pbcopy"], input=text, text=True)
    elif shutil.which("wl-copy"):
        subprocess.run(["wl-copy"], input=text, text=True)
    elif shutil.which("xclip"):
        subprocess.run(["xclip", "-selection", "clipboard"], input=text, text=True)


def open_url(url):
    if url.startswith("www."):
        url = "https://" + url
    opener = "open" if shutil.which("open") else "xdg-open"
    # Wait for the opener: the layer closes when this script exits.
    subprocess.run([opener, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   start_new_session=True, timeout=5)


def act(session, block, text, insert):
    if insert:
        rex("send", "-s", session, "-b", block, text)
    else:
        copy(text)
        if is_url(text):
            open_url(text)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    session, block = sys.argv[1], sys.argv[2]
    columns = block_call(session, block, "size")["columns"]
    rows = screen_rows(session, block)
    lines = logical_lines(rows, columns)

    mode, typed = 0, ""
    matches = find_matches(lines, MODES[mode])
    label_matches(matches)

    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    sys.stdout.write("\x1b[?1049h\x1b[?25l")
    chosen = None
    try:
        tty.setraw(fd)
        while True:
            draw(rows, matches, typed)
            key = read_key(fd)
            if key in ("\x1b", "\x03"):
                break
            if key == "\t":
                mode, typed = (mode + 1) % len(MODES), ""
                matches = find_matches(lines, MODES[mode])
                label_matches(matches)
            elif key in ("\x7f", "\x08"):
                typed = typed[:-1]
            elif len(key) == 1 and key.lower() in ALPHABET:
                candidate = typed + key.lower()
                hits = [m for m in matches if m["label"].startswith(candidate)]
                if not hits:
                    continue
                typed = candidate
                if len(hits) == 1 and hits[0]["label"] == typed:
                    chosen = (hits[0]["text"], key.isupper())
                    break
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        sys.stdout.write("\x1b[?25h\x1b[?1049l")
        sys.stdout.flush()

    if chosen:
        act(session, block, *chosen)


if __name__ == "__main__":
    main()
