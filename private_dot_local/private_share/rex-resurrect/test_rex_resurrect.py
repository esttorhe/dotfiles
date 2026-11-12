# ABOUTME: Exercise rex-resurrect against the live local Rex server with disposable rrtest- sessions.
# ABOUTME: Cover layout round trips, program restore, duplicate protection, and the save/restore guard.
import json
import shutil
import subprocess
import time
import uuid

import pytest
import rex_resurrect as rr

SHELL = "com.superlogical.terminal.shell"


@pytest.fixture
def state_dir(tmp_path, monkeypatch):
    """Keep snapshots and state away from the real ~/.local/state/rex-resurrect."""
    monkeypatch.setenv("REX_RESURRECT_STATE", str(tmp_path))
    return tmp_path


@pytest.fixture
def label():
    """A unique session label; any session left with it is destroyed afterwards."""
    name = f"rrtest-{uuid.uuid4().hex[:8]}"
    yield name
    for session in rr.list_sessions():
        if session["label"].startswith(name):
            rr.rex("kill", session["session_id"], json_output=False)


def make_split_session(name, tmp_path):
    """Two tabs: the first split right 70/30, its right side split again top/bottom."""
    left, top, bottom, other = (
        tmp_path / d for d in ("left", "top", "bottom", "other")
    )
    for d in (left, top, bottom, other):
        d.mkdir()
    created = rr.api(
        "session.create",
        {
            "label": name,
            "initial_windows": [
                {
                    "window_label": "editor",
                    "layout": {
                        "split": {
                            "direction": "horizontal",
                            "ratio": 0.7,
                            "before": {
                                "block": {
                                    "flavor": SHELL,
                                    "options": {"cwd": str(left)},
                                }
                            },
                            "after": {
                                "split": {
                                    "direction": "vertical",
                                    "ratio": 0.5,
                                    "before": {
                                        "block": {
                                            "flavor": SHELL,
                                            "options": {"cwd": str(top)},
                                        }
                                    },
                                    "after": {
                                        "block": {
                                            "flavor": SHELL,
                                            "options": {"cwd": str(bottom)},
                                        }
                                    },
                                }
                            },
                        }
                    },
                },
                {
                    "window_label": "logs",
                    "layout": {
                        "block": {"flavor": SHELL, "options": {"cwd": str(other)}}
                    },
                },
            ],
        },
    )
    wait_for_shells(created["session_id"])
    return created["session_id"], [str(d) for d in (left, top, bottom, other)]


def wait_for_shells(session_id, timeout=15):
    """Shells report their directory once they reach a prompt."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        panes = [
            p
            for w in rr.snapshot_session(session_id)["windows"]
            for p in rr.window_panes(w)
        ]
        if all(p["cwd"] for p in panes):
            return
        time.sleep(0.5)
    raise AssertionError("shells never reported a working directory")


def shape(node):
    """The layout without volatile details: directions, rounded ratios, and directories."""
    if "split" in node:
        s = node["split"]
        return [
            s["direction"],
            round(s["ratio"], 2),
            shape(s["before"]),
            shape(s["after"]),
        ]
    return node["pane"]["cwd"]


def test_snapshot_captures_tabs_splits_and_directories(label, tmp_path):
    session_id, dirs = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    assert snap["label"] == label
    assert [w["label"] for w in snap["windows"]] == ["editor", "logs"]
    assert shape(snap["windows"][0]["layout"]) == [
        "horizontal",
        0.7,
        dirs[0],
        ["vertical", 0.5, dirs[1], dirs[2]],
    ]
    assert shape(snap["windows"][1]["layout"]) == dirs[3]


def test_restore_rebuilds_the_same_layout(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    before = rr.snapshot_session(session_id)
    rr.rex("kill", session_id, json_output=False)

    result = rr.restore({"version": 1, "sessions": [before]})
    assert result["restored"] == [label]
    restored_id = rr.session_id_for_label(label)
    wait_for_shells(restored_id)
    after = rr.snapshot_session(restored_id)
    assert [w["label"] for w in after["windows"]] == ["editor", "logs"]
    assert [shape(w["layout"]) for w in after["windows"]] == [
        shape(w["layout"]) for w in before["windows"]
    ]


def test_restore_skips_sessions_that_already_exist(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    result = rr.restore({"version": 1, "sessions": [snap]})
    assert result["skipped"] == [label]
    assert [s["label"] for s in rr.list_sessions()].count(label) == 1


def wait_for_foreground(session_id, block_id, name, timeout=15):
    """The program in front in the block once it is name, or the last one seen."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        found = rr.resolve_foreground(rr.block_call(session_id, block_id, "process"))
        if found.get("name") == name:
            break
        time.sleep(0.5)
    return found


def process_cwd(pid):
    """The working directory of the shell that started a live process, as lsof reports it.
    The shell's, because programs such as top run setuid root and lsof can't read theirs."""
    parent = subprocess.run(
        ["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True, check=False
    ).stdout.strip()
    out = subprocess.run(
        ["lsof", "-a", "-p", parent, "-d", "cwd", "-Fn"],
        capture_output=True,
        text=True,
        check=False,
    ).stdout
    return next((line[1:] for line in out.splitlines() if line.startswith("n")), None)


def type_command(session_id, block_id, command):
    rr.rex("send", "-s", session_id, "-b", block_id, command, json_output=False)
    rr.rex("send-key", "-s", session_id, "-b", block_id, "enter", json_output=False)


def test_restore_relaunches_programs_in_blocks_rex_kept(label, tmp_path):
    """Rex brings back its sessions and block ids after a restart, but not their programs."""
    session_id, _ = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    pane = rr.panes(snap["windows"][0]["layout"])[1]
    pane["program"] = "top"

    result = rr.restore({"version": 1, "sessions": [snap]})

    assert result["skipped"] == [label]
    assert result["relaunched"] == [pane["block_id"]]
    found = wait_for_foreground(session_id, pane["block_id"], "top")
    assert found["name"] == "top"
    assert process_cwd(found["pid"]) == pane["cwd"]


def test_restore_leaves_kept_blocks_that_are_already_busy(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    pane = rr.panes(snap["windows"][0]["layout"])[0]
    type_command(session_id, pane["block_id"], "top")
    wait_for_foreground(session_id, pane["block_id"], "top")
    pane["program"] = "nvim"

    result = rr.restore({"version": 1, "sessions": [snap]})

    assert result["relaunched"] == []
    process = rr.block_call(session_id, pane["block_id"], "process")
    assert rr.resolve_foreground(process)["name"] == "top"


def test_restore_relaunches_a_known_program_in_its_directory(label, tmp_path):
    work = tmp_path / "work"
    work.mkdir()
    snap = {
        "label": label,
        "windows": [
            {
                "label": "monitor",
                "active": True,
                "layout": rr.pane_node("", str(work), "top", None),
            }
        ],
    }
    rr.restore({"version": 1, "sessions": [snap]})
    restored_id = rr.session_id_for_label(label)
    block_id = rr.panes(rr.snapshot_session(restored_id)["windows"][0]["layout"])[0][
        "block_id"
    ]
    found = wait_for_foreground(restored_id, block_id, "top")
    assert found["name"] == "top"
    assert process_cwd(found["pid"]) == str(work)


def test_snapshot_sees_a_program_behind_a_terminal_proxy(label, tmp_path):
    """A proxy such as atuin's pty-proxy runs the program on a terminal of its own, so Rex
    reports the proxy in front; script(1) puts top behind one the same way."""
    session_id, _ = make_split_session(label, tmp_path)
    pane = rr.panes(rr.snapshot_session(session_id)["windows"][0]["layout"])[0]
    type_command(session_id, pane["block_id"], "script -q /dev/null top")
    assert wait_for_foreground(session_id, pane["block_id"], "top")["name"] == "top"

    snap = rr.snapshot_session(session_id)

    assert rr.panes(snap["windows"][0]["layout"])[0]["program"] == "top"


def test_restore_leaves_a_block_busy_behind_a_terminal_proxy(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    pane = rr.panes(snap["windows"][0]["layout"])[0]
    type_command(session_id, pane["block_id"], "script -q /dev/null top")
    wait_for_foreground(session_id, pane["block_id"], "top")
    pane["program"] = "nvim"

    result = rr.restore({"version": 1, "sessions": [snap]})

    assert result["relaunched"] == []


FLOAT_BOUNDS = [0.45, 0.06, 0.52, 0.82]


def add_floating(session_id, cwd, label, minimized=False):
    """A floating pane over the session's first tab, like the ones rex-run opens."""
    window_id = rr.api("session.view", {"session_id": session_id})["windows"][0][
        "window_id"
    ]
    made = rr.api(
        "session.new_layer",
        {
            "session_id": session_id,
            "window_id": window_id,
            "bounds": FLOAT_BOUNDS,
            "layout": {
                "block": {"flavor": SHELL, "label": label, "options": {"cwd": cwd}}
            },
        },
    )
    if minimized:
        rr.api(
            "session.set_layer_state",
            {"session_id": session_id, "layer_id": made["layer_id"], "state": "minimized"},
        )
    wait_for_shells(session_id)
    return made["block_ids"][0]


def floating_layers(session_id):
    """Each tab's floating layers as Rex reports them, keyed by tab label."""
    view = rr.api("session.view", {"session_id": session_id})
    return {
        w.get("label") or "": [l for l in w["layers"] if l.get("kind") == "floating"]
        for w in view["windows"]
    }


def test_snapshot_captures_floating_panes(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    worker = tmp_path / "worker"
    worker.mkdir()
    block_id = add_floating(session_id, str(worker), "worker", minimized=True)

    snap = rr.snapshot_session(session_id)

    [layer] = snap["windows"][0]["floating"]
    assert [round(n, 2) for n in layer["bounds"]] == FLOAT_BOUNDS
    assert layer["state"] == "minimized"
    [pane] = rr.panes(layer["layout"])
    assert (pane["block_id"], pane["label"], pane["cwd"]) == (
        block_id,
        "worker",
        str(worker),
    )
    assert snap["windows"][1]["floating"] == []


def test_restore_relaunches_programs_in_floating_blocks_rex_kept(label, tmp_path):
    """Floating panes survive a server restart like tiled ones, without their programs."""
    session_id, _ = make_split_session(label, tmp_path)
    worker = tmp_path / "worker"
    worker.mkdir()
    block_id = add_floating(session_id, str(worker), "worker")
    snap = rr.snapshot_session(session_id)
    rr.panes(snap["windows"][0]["floating"][0]["layout"])[0]["program"] = "top"

    result = rr.restore({"version": 1, "sessions": [snap]})

    assert result["relaunched"] == [block_id]
    found = wait_for_foreground(session_id, block_id, "top")
    assert found["name"] == "top"
    assert process_cwd(found["pid"]) == str(worker)


def test_restore_rebuilds_floating_panes_with_their_programs(label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    worker = tmp_path / "worker"
    worker.mkdir()
    add_floating(session_id, str(worker), "worker", minimized=True)
    before = rr.snapshot_session(session_id)
    rr.panes(before["windows"][0]["floating"][0]["layout"])[0]["program"] = "top"
    rr.rex("kill", session_id, json_output=False)

    result = rr.restore({"version": 1, "sessions": [before]})

    assert result["restored"] == [label]
    restored_id = rr.session_id_for_label(label)
    [layer] = floating_layers(restored_id)["editor"]
    assert [round(n, 2) for n in layer["bounds"]] == FLOAT_BOUNDS
    assert layer["state"] == "minimized"
    [block] = layer["blocks"]
    assert block["label"] == "worker"
    found = wait_for_foreground(restored_id, block["block_id"], "top")
    assert found["name"] == "top"
    assert process_cwd(found["pid"]) == str(worker)
    assert floating_layers(restored_id)["logs"] == []


def test_program_detection_uses_the_live_process_and_title():
    shell_proc = {
        "foreground": {"name": "fish"},
        "ancestors": [{"name": "fish", "cwd": "/tmp"}],
    }
    top_proc = {
        "foreground": {"name": "top"},
        "ancestors": [{"name": "fish", "cwd": "/srv"}],
    }
    claude_proc = {
        "foreground": {"name": "claude"},
        "ancestors": [{"name": "fish", "cwd": "/w"}],
    }
    assert rr.program_for(shell_proc, {"title": "~/x"}) is None
    assert rr.program_for(top_proc, {"title": "top"}) == ("top", None)
    assert rr.program_for(claude_proc, {"title": "✳ fix-login-redirect"}) == (
        "claude",
        "fix-login-redirect",
    )
    assert rr.program_for(claude_proc, {"title": "claude"}) == ("claude", None)


@pytest.fixture
def claude_dir(tmp_path, monkeypatch):
    """A Claude config dir with per-process session files, away from the real ~/.claude."""
    config = tmp_path / "claude"
    (config / "sessions").mkdir(parents=True)
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(config))
    return config


def test_claude_session_id_comes_from_the_running_instance_file(claude_dir):
    (claude_dir / "sessions" / "4242.json").write_text(
        json.dumps({"pid": 4242, "sessionId": "0bdd8e21-e7bd"})
    )
    (claude_dir / "sessions" / "77.json").write_text("{not json")
    assert rr.claude_session_id(4242) == "0bdd8e21-e7bd"
    assert rr.claude_session_id(5151) is None
    assert rr.claude_session_id(77) is None
    assert rr.claude_session_id(None) is None


def test_program_detection_prefers_the_exact_claude_session_over_the_title(claude_dir):
    (claude_dir / "sessions" / "4242.json").write_text(
        json.dumps({"pid": 4242, "sessionId": "0bdd8e21-e7bd"})
    )
    claude_proc = {
        "foreground": {"name": "claude", "pid": 4242},
        "ancestors": [{"name": "fish", "cwd": "/w"}],
    }
    assert rr.program_for(claude_proc, {"title": "✳ shared title"}) == (
        "claude",
        "0bdd8e21-e7bd",
    )


def test_unidentified_claude_pane_restores_through_the_picker(claude_dir, monkeypatch):
    """--continue would put every such pane in a directory into the same conversation."""
    replies = {
        "process": {
            "foreground": {"name": "claude", "pid": 9999},
            "ancestors": [{"name": "fish", "cwd": "/w"}],
        },
        "pwd": {"pwd": "file:///w"},
        "title": {"title": "claude"},
    }
    monkeypatch.setattr(
        rr, "block_call", lambda session_id, block_id, method: replies[method]
    )
    pane = rr.snapshot_pane("s", {"block_id": "b", "label": "shell"})["pane"]
    assert pane["program"] == "claude"
    assert pane["session_name"] is None
    assert pane["picker"] is True
    assert rr.launch_command("claude", None, picker=pane["picker"]) == "claude --resume"


def test_launch_command_resumes_named_claude_sessions():
    assert rr.launch_command("nvim", None) == "nvim"
    assert (
        rr.launch_command("claude", "it's done") == "claude --resume 'it'\"'\"'s done'"
    )
    assert rr.launch_command("claude", None) == "claude --continue"


def test_save_writes_a_snapshot_and_keeps_only_the_newest(state_dir, label, tmp_path):
    make_split_session(label, tmp_path)
    for _ in range(3):
        rr.save(force=True, keep=2)
        time.sleep(1.1)
    snapshots = sorted((state_dir / "snapshots").glob("*.json"))
    assert len(snapshots) == 2
    latest = json.loads((state_dir / "last.json").read_text())
    assert label in [s["label"] for s in latest["sessions"]]


def test_tick_restores_once_per_server_and_then_saves(state_dir, label, tmp_path):
    session_id, _ = make_split_session(label, tmp_path)
    snap = rr.snapshot_session(session_id)
    rr.rex("kill", session_id, json_output=False)
    (state_dir / "last.json").write_text(json.dumps({"version": 1, "sessions": [snap]}))

    first = rr.tick()
    assert first["restored"] == [label]
    second = rr.tick()
    assert second["restored"] == []
    assert second["saved"] is True
    assert [s["label"] for s in rr.list_sessions()].count(label) == 1


def test_snapshot_leaves_out_a_lone_idle_shell_in_home(label):
    created = rr.api(
        "session.create",
        {
            "label": label,
            "initial_windows": [
                {
                    "layout": {
                        "block": {
                            "flavor": SHELL,
                            "options": {"cwd": str(rr.Path.home())},
                        }
                    }
                }
            ],
        },
    )
    wait_for_shells(created["session_id"])
    assert label not in [s["label"] for s in rr.snapshot_all()["sessions"]]


def test_unforced_save_refuses_before_this_server_has_been_restored(
    state_dir, label, tmp_path
):
    make_split_session(label, tmp_path)
    (state_dir / "last.json").write_text(json.dumps({"version": 1, "sessions": []}))
    assert rr.save(force=False)["saved"] is False
    assert json.loads((state_dir / "last.json").read_text())["sessions"] == []


TMUX = shutil.which("tmux") or "/opt/homebrew/bin/tmux"


@pytest.fixture
def tmux_socket(tmp_path):
    """A private tmux server, so the real one is never read or changed."""
    name = f"rrtest-{uuid.uuid4().hex[:8]}"
    yield name
    subprocess.run([TMUX, "-L", name, "kill-server"], capture_output=True, check=False)


def tmux(socket, *args):
    return subprocess.run(
        [TMUX, "-L", socket, "-f", "/dev/null", *args],
        capture_output=True,
        text=True,
        check=True,
    ).stdout


def test_parse_tmux_layout_turns_three_columns_into_nested_splits():
    tree = rr.parse_tmux_layout(
        "a1b2,120x40,0,0{40x40,0,0,1,39x40,41,0,2,39x40,81,0,3}"
    )
    assert tree[0] == "split" and tree[1] == "horizontal"
    assert tree[3] == ("pane", 1)
    assert tree[4][0] == "split" and tree[4][3:] == (("pane", 2), ("pane", 3))
    assert round(tree[2], 2) == 0.34


def test_parse_tmux_layout_reads_the_json_format_of_newer_tmux():
    layout = (
        '{"V":2,"L":{"t":"h","w":120,"h":40,"x":0,"y":0,"c":['
        '{"t":"p","w":60,"h":40,"x":0,"y":0,"l":0,"i":0,"I":"%0"},'
        '{"t":"p","w":59,"h":40,"x":61,"y":0,"a":true,"i":1,"I":"%1"}]}}'
    )
    assert rr.parse_tmux_layout(layout) == (
        "split",
        "horizontal",
        61 / 120,
        ("pane", 0),
        ("pane", 1),
    )
    single = '{"V":2,"L":{"t":"p","w":120,"h":40,"x":0,"y":0,"a":true,"i":0,"I":"%2"}}'
    assert rr.parse_tmux_layout(single) == ("pane", 2)


def test_import_tmux_copies_sessions_windows_splits_and_directories(
    tmux_socket, tmp_path
):
    left, right, solo = (tmp_path / d for d in ("left", "right", "solo"))
    for d in (left, right, solo):
        d.mkdir()
    tmux(
        tmux_socket,
        "new-session",
        "-d",
        "-s",
        "work",
        "-n",
        "code",
        "-x",
        "120",
        "-y",
        "40",
        "-c",
        str(left),
    )
    tmux(tmux_socket, "split-window", "-h", "-t", "work:code", "-c", str(right))
    tmux(tmux_socket, "new-window", "-d", "-t", "work", "-n", "notes", "-c", str(solo))
    time.sleep(1)

    snap = rr.import_tmux(TMUX, socket=tmux_socket)
    work = next(s for s in snap["sessions"] if s["label"] == "work")
    assert [w["label"] for w in work["windows"]] == ["code", "notes"]
    code = work["windows"][0]["layout"]
    assert code["split"]["direction"] == "horizontal"
    assert [p["cwd"] for p in rr.panes(code)] == [str(left), str(right)]
    assert rr.panes(work["windows"][1]["layout"])[0]["cwd"] == str(solo)


def test_tmux_claude_panes_resume_by_name_or_open_the_picker():
    named = rr.tmux_program("claude", "✳ DPA – Replies")
    unnamed = rr.tmux_program("claude", "claude --dangerously ~/w/g/a/widgets")
    assert named == ("claude", "DPA – Replies")
    assert rr.launch_command(*unnamed, picker=True) == "claude --resume"
    assert rr.tmux_program("fish", "~/w") == (None, None)


def test_restore_without_start_types_the_command_but_leaves_it_unrun(label, tmp_path):
    snap = {
        "label": label,
        "windows": [
            {
                "label": "monitor",
                "active": True,
                "layout": rr.pane_node("", str(tmp_path), "top", None),
            }
        ],
    }
    rr.restore({"version": 1, "sessions": [snap]}, start=False)
    restored_id = rr.session_id_for_label(label)
    block_id = rr.panes(rr.snapshot_session(restored_id)["windows"][0]["layout"])[0][
        "block_id"
    ]
    time.sleep(3)
    process = rr.block_call(restored_id, block_id, "process")
    assert (process.get("foreground") or {}).get("name") != "top"
    screen = rr.rex(
        "capture", "-s", restored_id, "-b", block_id, "--trim", json_output=False
    )
    assert "top" in screen
