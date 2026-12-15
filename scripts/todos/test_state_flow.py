#!/usr/bin/env python3
"""Tests for the execute/review half of scripts/todos/state.py.

Run: python3 scripts/todos/test_state_flow.py (also run by harness-ci.yml).

evaluate() is where "a different agent re-ran the evidence" becomes a rule
instead of a hope (spec §5.2): a verifier that passes while the staged tree
moved, or leaves the working tree dirty, must void the verdict.
"""

import contextlib
import copy
import datetime
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import types
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import state  # noqa: E402
import land  # noqa: E402

FAILURES = []


def check(label, condition, detail=""):
    print(f"  {'PASS' if condition else 'FAIL'}  {label}{'' if condition else f'  -- {detail}'}")
    if not condition:
        FAILURES.append(label)


def rec(id_, files, cls="ready", size="s"):
    return {"id": id_, "class": cls, "evidence": "e", "blocked_on": "", "owner_question": "",
            "predicted_files": files, "size": size, "needs_e2e": False, "notes_for_siblings": ""}


def ready_run(specs, workers=3):
    todos = [{"id": i, "path": f"todos/{i}-pending-p3-x.md", "priority": "p3"} for i, _ in specs]
    run = state.new_run("r", "sweep", workers, todos, [i for i, _ in specs])
    state.record_triage(run, [rec(i, f) for i, f in specs])
    state.accept_ready(run)
    return run


def worker(ids, tree="T1", status="staged"):
    return {"ids": ids, "status": status, "worktree": "/wt/g1", "branch": "worktree-g1", "tree_id": tree,
            "files_changed": ["a.py"], "ac_file": ".sweep-evidence/g1/ac.json", "tests_run": ["pytest a"],
            "blockers": "", "discoveries": "", "summary": "done"}


def verdict(ids, before="T1", after="T1", clean=True, result="pass", ac_ok=True, edits=(), note=""):
    return {"ids": ids, "verdict": result, "ac": [{"todo": ids[0], "index": 0, "verified": ac_ok, "note": note}],
            "test_edits_flagged": list(edits), "commands_rerun": 1,
            "tree_id_before": before, "tree_id_after": after, "clean_after": clean, "reasons": []}


def worktree_run(todo_id, gid, branch, worktree="", tree_id=None, main_root=""):
    entry = {"stage": "staged", "group": gid, "worktree": worktree, "branch": branch, "main_root": main_root}
    if tree_id is not None:
        entry["tree_id"] = tree_id
    return {"todos": {todo_id: entry}, "groups": {gid: {"ids": [todo_id]}}}


def clean_git(repo, *args):
    """A PR worktree the review left alone: HEAD at H and nothing in `status` (todo 480)."""
    return "H\n" if args[0] == "rev-parse" else ""


def ingest(run, results, round_no, git=clean_git):
    """ingest_review for a group whose round baseline review-args took from clean_git, as it would
    before any real round. The residue tests below drive ingest_review with real git instead."""
    for result in results:
        for _, entry in state._group_entries(run, result["group"]):
            if entry.get("review_baseline", {}).get("round") != round_no:
                entry["review_baseline"] = {"round": round_no, "head": "H", "files": {}}
    return state.ingest_review(run, results, round_no, git=git)


def main():
    check("evaluate passes a clean, matching verdict", state.evaluate(worker(["1"]), verdict(["1"])) is None)
    check("no verdict is a problem", state.evaluate(worker(["1"]), None) == "no verdict")
    check("a failing verdict is a problem", "fail" in state.evaluate(worker(["1"]), verdict(["1"], result="fail")))
    check("a tree that moved during verification voids the verdict",
          "tree changed" in state.evaluate(worker(["1"]), verdict(["1"], after="T2")))
    check("a verifier that starts on a different tree voids it",
          "tree changed" in state.evaluate(worker(["1"]), verdict(["1"], before="T0")))
    check("a dirty working tree after verification voids it",
          "not clean" in state.evaluate(worker(["1"]), verdict(["1"], clean=False)))
    check("a pass with an unverified criterion is a problem",
          "unverified" in state.evaluate(worker(["1"]), verdict(["1"], ac_ok=False)))
    empty_ac = verdict(["1"])
    empty_ac["ac"] = []
    check("a pass with an empty ac list is a problem", "coverage" in state.evaluate(worker(["1"]), empty_ac))
    check("a pass whose ac covers only one of two todos is a problem",
          "coverage" in state.evaluate(worker(["1", "2"]), verdict(["1", "2"])))
    mismatched = verdict(["1"])
    mismatched["ids"] = ["2"]
    check("a verdict naming different todos than the worker is a problem",
          "different todos" in state.evaluate(worker(["1"]), mismatched))

    check("slots alternate between two banks", [state.slot_for(w, p, 3) for w, p in [(0, 1), (0, 3), (1, 1), (2, 2)]]
          == [1, 3, 4, 2])

    run = ready_run([("1", ["a.py"]), ("2", ["b.py"]), ("3", ["c.py"]), ("4", ["d.py"])], workers=2)
    state.apply_grouping(run)
    check("grouping stores waves no wider than the worker count",
          all(len(w) <= 2 for w in run["waves"]) and sum(len(w) for w in run["waves"]) == 4, run["waves"])
    briefs = state.execute_args(run, 0, "/main")
    check("execute_args marks the wave executing",
          all(run["todos"][i]["stage"] == "executing" for b in briefs for i in b["ids"]))
    check("briefs carry slots 1..workers for wave 0", [b["slot"] for b in briefs] == [1, 2])
    check("briefs are self-contained", set(briefs[0]) >= {"run_id", "group", "ids", "todo_paths", "owner_decisions",
                                                           "plan_needed", "verify_only", "in_scope_files",
                                                           "lanes_held", "lanes_forbidden", "slot", "evidence_dir",
                                                           "main_root"}, briefs[0])
    check("a wave cannot start before the previous wave has executed",
          raises(lambda: state.execute_args(run, 1, "/main")))

    g_ok, g_bad = briefs[0]["group"], briefs[1]["group"]
    ids_ok, ids_bad = briefs[0]["ids"], briefs[1]["ids"]
    outcome = state.ingest_execute(run, [
        {"group": g_ok, "ids": ids_ok, "worker": worker(ids_ok), "verdict": verdict(ids_ok), "retried": False},
        {"group": g_bad, "ids": ids_bad, "worker": worker(ids_bad), "verdict": verdict(ids_bad, after="T9"),
         "retried": True},
    ])
    check("a verified group moves to verified", all(run["todos"][i]["stage"] == "verified" for i in ids_ok), outcome)
    check("a voided verdict moves to failed with the reason",
          all(run["todos"][i]["stage"] == "failed" and "tree changed" in run["todos"][i]["reason"] for i in ids_bad))
    check("worktree and branch are recorded", run["todos"][ids_ok[0]]["worktree"] == "/wt/g1")
    # F9: land.py's flip_acs reads verified_ac off the run entry (state.py, not tested until now).
    check("ingest_execute stores the verdict's ac list as verified_ac",
          run["todos"][ids_ok[0]]["verified_ac"] == verdict(ids_ok)["ac"], run["todos"][ids_ok[0]])

    briefs1 = state.execute_args(run, 1, "/main")
    check("wave 1 uses the second slot bank", [b["slot"] for b in briefs1] == [3, 4][:len(briefs1)], briefs1)
    ids_w = briefs1[0]["ids"]
    state.ingest_execute(run, [{"group": briefs1[0]["group"], "ids": ids_w, "worker": None, "verdict": None,
                                "retried": False}] + [
        {"group": b["group"], "ids": b["ids"], "worker": worker(b["ids"], status="blocked") | {"blockers": "needs key"},
         "verdict": None, "retried": False} for b in briefs1[1:]])
    check("a worker that returned nothing fails", run["todos"][ids_w[0]]["stage"] == "failed")
    if len(briefs1) > 1:
        check("a blocked worker blocks with its blocker", run["todos"][briefs1[1]["ids"][0]]["reason"] == "needs key")

    state.set_group(run, g_ok, "pr_open", pr=861)
    git_calls = []

    def fake_git(repo, *args):
        git_calls.append((repo, args))
        return "backend/apps/x/views.py\0docs/a b.md\0" if args[0] == "diff" else clean_git(repo, *args)

    items = state.review_args(run, 1, 0, git=fake_git)
    check("review_args lists open PRs in the wave", [i["group"] for i in items] == [g_ok] and items[0]["pr"] == 861)
    check("review_args computes changed_files from the worktree's diff, NUL-split (todo 478)",
          items[0]["changed_files"] == ["backend/apps/x/views.py", "docs/a b.md"]
          and git_calls[-1] == ("/wt/g1", ("diff", "--name-only", "--no-renames", "-z", "origin/main...HEAD")),
          (items[0], git_calls))

    def gone_git(repo, *args):
        raise RuntimeError(f"git {' '.join(args)} failed: cannot change to '{repo}'")

    check("review_args fails loudly when a PR worktree is gone (runbook: ensure-worktree first)",
          raises(lambda: state.review_args(run, 1, 0, git=gone_git), RuntimeError))
    # B2: Land archived the todo before review, so the prompts need both paths.
    check("review_args gives the archived todo paths, as land.archive writes them",
          items[0]["todo_paths"] == [f"todos/archive/{i}-completed-p3-x.md" for i in ids_ok], items[0])
    check("review_args gives the pending (merge-base) paths as origin_paths",
          items[0]["origin_paths"] == [run["todos"][i]["path"] for i in ids_ok], items[0])
    rerun_finding = [{"severity": "low", "file": "a.py", "line": 9, "summary": "should not land", "suggested_fix": ""}]
    res = ingest(run, [{"group": g_ok, "ids": ids_ok, "findings": rerun_finding, "blocking": [],
                                     "reviewers_ok": False, "repair": None, "verdict": None}], 1)
    check("an incomplete review asks for a rerun and adds no followups",
          res[g_ok] == "rerun" and run["todos"][ids_ok[0]].get("review_round", 0) == 0
          and run["groups"][g_ok].get("followups", []) == [])
    blocking = [{"severity": "high", "file": "a.py", "line": 1, "summary": "bug", "suggested_fix": ""}]
    # G2: the repair verdict's ac carries a distinct note from the original ingest_execute
    # verdict (which used the default note=""), so this can tell "updated from the repair"
    # apart from "still holding the value the first ingest_execute call set" -- the same
    # ids/ac_ok would otherwise make an identical ac list either way, proving nothing.
    repair_verdict = verdict(ids_ok, before="T5", after="T5", edits=["tests/test_a.py"], note="repair")
    # Todo 478: a critical refuted in a REAL round-1 ingest holds the PR. Todo 482 changed WHEN: the round-1
    # ingest holds it itself (it used to return clean and hold at round 2), so the engine no longer pays for
    # a commit, a push and a whole round 2 whose outcome is already fixed.
    via_r1 = copy.deepcopy(run)
    crit = {"severity": "critical", "file": "d.py", "line": 4, "summary": "dismissed in round 1", "suggested_fix": "",
            "also": [], "refutations": ["no", "no"]}
    r1 = ingest(via_r1, [{"group": g_ok, "ids": ids_ok, "findings": [], "blocking": [],
                                       "reviewers_ok": True, "repair": None, "verdict": None, "refuted": [crit]}], 1)
    e_r1 = via_r1["todos"][ids_ok[0]]
    check("482 AC1: a critical dismissed in round 1 returns held from the round-1 ingest",
          r1[g_ok] == "held" and e_r1["stage"] == "blocked" and e_r1["reason"].startswith("held for the owner")
          and "(round 1)" in e_r1["reason"] and e_r1.get("held_round") == 1, (r1, e_r1))
    state.clear_hold(via_r1, g_ok, "owner: a false positive (2026-09-28)")
    check("482: clearing a round-1 hold resumes at round 2 (pr_open, round 1 done), not at reviewed",
          all(via_r1["todos"][i]["stage"] == "pr_open" and via_r1["todos"][i]["review_round"] == 1
              and "held_round" not in via_r1["todos"][i] for i in ids_ok), via_r1["todos"][ids_ok[0]])
    again = copy.deepcopy(via_r1)
    reworded = copy.deepcopy(via_r1)
    r2 = ingest(via_r1, [{"group": g_ok, "ids": ids_ok, "findings": [], "blocking": [],
                                       "reviewers_ok": True, "repair": None, "verdict": None, "refuted": [crit]}], 2)
    check("482: the cleared critical, dismissed again in round 2, does not hold again",
          r2[g_ok] == "clean" and via_r1["todos"][ids_ok[0]]["stage"] == "reviewed", (r2, via_r1["todos"][ids_ok[0]]))
    # #880 round 2: _merge_refuted rewrites the location's line when round 2 phrases it another way, so a hold
    # cleared by the line's exact text held again. The owner cleared the location.
    r2w = ingest(reworded, [{"group": g_ok, "ids": ids_ok, "findings": [], "blocking": [], "reviewers_ok": True,
                             "repair": None, "verdict": None, "refuted": [dict(crit, summary="said another way")]}], 2)
    e_w = reworded["todos"][ids_ok[0]]
    check("482: a cleared critical reworded in round 2 does not hold again, though its line gained the phrasing",
          r2w[g_ok] == "clean" and e_w["stage"] == "reviewed"
          and e_w["refuted"] == ["critical: d.py:4 dismissed in round 1 | also: said another way"], (r2w, e_w))
    check("482: a cleared location is keyed by severity, file and line; an unlabelled line only by its text",
          state._location("critical: a/b c.py:12 x | also: y") == "critical: a/b c.py:12"
          and state._location("high: d.py:4 dismissed") != state._location("critical: d.py:4 dismissed")
          and state._location("d.py:4 written before 478") == "d.py:4 written before 478",
          [state._location(x) for x in ("critical: a/b c.py:12 x | also: y", "d.py:4 written before 478")])
    fresh = dict(crit, line=5, summary="a new critical in round 2")
    r2b = ingest(again, [{"group": g_ok, "ids": ids_ok, "findings": [], "blocking": [],
                                       "reviewers_ok": True, "repair": None, "verdict": None, "refuted": [fresh]}], 2)
    check("482: a new critical dismissed in round 2 still holds after a round-1 hold was cleared",
          r2b[g_ok] == "held" and "d.py:5" in again["todos"][ids_ok[0]]["reason"], again["todos"][ids_ok[0]])
    state.clear_hold(again, g_ok, "owner: also fine (2026-09-28)")
    check("482: clearing a round-2 hold still goes to reviewed",
          again["todos"][ids_ok[0]]["stage"] == "reviewed" and again["todos"][ids_ok[0]]["review_round"] == 2,
          again["todos"][ids_ok[0]])
    staged_hold = copy.deepcopy(run)
    got = ingest(staged_hold, [{"group": g_ok, "ids": ids_ok, "findings": [], "reviewers_ok": True, "residue": [],
                                "blocking": [{"severity": "high", "file": "a.py", "line": 1, "summary": "bug",
                                              "suggested_fix": ""}], "refuted": [crit],
                                "repair": worker(ids_ok, tree="T7"),
                                "verdict": verdict(ids_ok, before="T7", after="T7")}], 1)[g_ok]
    e_sh = staged_hold["todos"][ids_ok[0]]
    check("482: a round-1 hold with a verified repair records the repair's tree and says it waits uncommitted",
          got == "held" and e_sh["tree_id"] == "T7" and "a verified repair waits staged, uncommitted" in e_sh["reason"],
          (got, e_sh))
    failed_hold = copy.deepcopy(run)
    got = ingest(failed_hold, [{"group": g_ok, "ids": ids_ok, "findings": [], "reviewers_ok": True, "residue": [],
                                "blocking": [{"severity": "high", "file": "a.py", "line": 1, "summary": "bug",
                                              "suggested_fix": ""}], "refuted": [crit],
                                "repair": worker(ids_ok, status="failed"), "verdict": None}], 1)[g_ok]
    reason = failed_hold["todos"][ids_ok[0]]["reason"]
    check("482: a failed round-1 repair blocks (not a hold) and its reason still names the dismissed critical",
          got == "blocked" and reason.startswith("round-1 repair failed")
          and "1 critical finding(s) dismissed only by refuters" in reason, reason)

    res = ingest(run, [{"group": g_ok, "ids": ids_ok, "findings": blocking, "blocking": blocking,
                                     "reviewers_ok": True, "residue": [], "repair": worker(ids_ok, tree="T5"),
                                     "verdict": repair_verdict}],
                              1)
    check("a verified round-1 repair is staged for the main session to commit", res[g_ok] == "repair-staged")
    check("a round-1 repair updates verified_ac from the repair's (distinct) verdict",
          run["todos"][ids_ok[0]]["verified_ac"] == repair_verdict["ac"], run["todos"][ids_ok[0]])
    check("a round-1 repair's flagged test edits carry into round 2",
          "tests/test_a.py" in state.review_args(run, 2, 0, git=fake_git)[0]["test_edits"])
    check("an invalid round number is refused", raises(lambda: state.review_args(run, 4, 0), ValueError))
    low = [{"severity": "low", "file": "a.py", "line": 2, "summary": "nit", "suggested_fix": ""}]

    # Todo 478: a critical that only the refuters dismissed holds the PR for the owner, from either round.

    def refuted(sev, line, also=()):
        return {"severity": sev, "file": "c.py", "line": line, "summary": f"{sev} {line}", "suggested_fix": "",
                "also": list(also), "refutations": ["no", "no"]}

    def round2(r, refs, blocking_=()):
        return ingest(r, [{"group": g_ok, "ids": ids_ok, "findings": [], "blocking": list(blocking_),
                                        "reviewers_ok": True, "repair": None, "verdict": None,
                                        "refuted": refs}], 2)[g_ok]

    held = copy.deepcopy(run)
    got = round2(held, [refuted("critical", 7, also=["same line, other words"])])
    entry = held["todos"][ids_ok[0]]
    check("a critical dismissed only by refuters in round 2 holds the PR (blocked, not reviewed)",
          got == "held" and entry["stage"] == "blocked" and "held for the owner" in entry["reason"]
          and "critical: c.py:7 critical 7" in entry["reason"], (got, entry))
    check("a refuted record keeps its severity and every phrasing",
          entry["refuted"] == ["critical: c.py:7 critical 7 | also: same line, other words"], entry["refuted"])
    earlier = copy.deepcopy(run)
    for i in ids_ok:
        earlier["todos"][i]["refuted"] = ["critical: c.py:9 dismissed in round 1"]
    check("a critical dismissed in round 1 still holds the PR at a clean round 2",
          round2(earlier, []) == "held" and earlier["todos"][ids_ok[0]]["stage"] == "blocked")
    # A two-member group (the fixture's is one todo): the critical sits only on the second member.
    pair = copy.deepcopy(run)
    pair["todos"]["9998"] = copy.deepcopy(pair["todos"][ids_ok[0]])
    pair["groups"][g_ok]["ids"] = list(ids_ok) + ["9998"]
    pair["todos"]["9998"]["refuted"] = ["critical: c.py:11 only on the second member"]
    res_pair = ingest(pair, [{"group": g_ok, "ids": list(ids_ok) + ["9998"], "findings": [],
                                           "blocking": [], "reviewers_ok": True, "repair": None,
                                           "verdict": None, "refuted": []}], 2)[g_ok]
    check("a critical on any group member holds the PR, not just the first member's",
          res_pair == "held" and "only on the second member" in pair["todos"][ids_ok[0]]["reason"],
          (res_pair, pair["todos"][ids_ok[0]].get("reason")))
    old = copy.deepcopy(run)
    for i in ids_ok:
        old["todos"][i]["refuted"] = ["c.py:9 written before severity labels"]
    check("an unlabelled refuted entry (older run file) fails closed: it holds the PR",
          round2(old, []) == "held")

    # The owner clears a hold; nothing else can.
    check("clear_hold needs the owner's decision (blank or whitespace is refused)",
          raises(lambda: state.clear_hold(held, g_ok, ""), state.TransitionError)
          and raises(lambda: state.clear_hold(held, g_ok, "   "), state.TransitionError))
    for i in ids_ok:
        held["todos"][i]["owner_decision"] = "use FCM topics (2026-09-27)"
    state.clear_hold(held, g_ok, "owner: the critical is a false positive (2026-09-28)")
    check("clear_hold moves a held group to reviewed and adds the decision to the triage one",
          all(held["todos"][i]["stage"] == "reviewed" and held["todos"][i]["review_round"] == 2
              and held["todos"][i]["owner_decision"] == "use FCM topics (2026-09-27); hold cleared: owner: the "
              "critical is a false positive (2026-09-28)" for i in ids_ok), held["todos"][ids_ok[0]])
    check("clear_hold refuses a group that is not held",
          raises(lambda: state.clear_hold(held, g_ok, "again"), state.TransitionError))
    plain = copy.deepcopy(run)
    for i in ids_ok:
        plain["todos"][i].update(stage="blocked", reason="2 blocking findings after round 2")
    check("clear_hold refuses a group blocked for any other reason",
          raises(lambda: state.clear_hold(plain, g_ok, "owner: ok"), state.TransitionError))

    body = state.refuted_comment(earlier, g_ok)
    check("refuted_comment lists every dismissed finding under a heading",
          body.startswith("**Dismissed by refuters, not fixed**") and "- critical: c.py:9 dismissed in round 1" in body, body)
    check("refuted_comment is empty when nothing was dismissed", state.refuted_comment(run, g_ok) == "")
    with tempfile.TemporaryDirectory() as tmp:
        rf, out = os.path.join(tmp, "run.json"), os.path.join(tmp, "comment.md")
        state.save(earlier, rf)
        rc = state.main(["refuted-comment", rf, g_ok, "--out", out])
        check("the refuted-comment command writes the body to --out for gh --body-file",
              rc == 0 and Path(out).read_text() == body)

    many = copy.deepcopy(run)
    check("a refuted high alone does not hold the PR, and refuted records are never capped",
          round2(many, [refuted("high", n) for n in range(15)]) == "clean"
          and len(many["todos"][ids_ok[0]]["refuted"]) == 15)
    both = copy.deepcopy(run)
    check("a still-blocking finding wins over a refuted critical, and the reason still names the critical",
          round2(both, [refuted("critical", 7)], blocking_=[refuted("high", 8)]) == "blocked"
          and "blocking findings after round 2" in both["todos"][ids_ok[0]]["reason"]
          and "1 critical finding(s) dismissed only by refuters" in both["todos"][ids_ok[0]]["reason"],
          both["todos"][ids_ok[0]]["reason"])

    res = ingest(run, [{"group": g_ok, "ids": ids_ok, "findings": low, "blocking": [],
                                     "reviewers_ok": True, "repair": None, "verdict": None,
                                     "refuted": [{"severity": "high", "file": "b.py", "line": 3, "summary": "maybe",
                                                  "suggested_fix": "", "also": [], "refutations": ["no", "no"]}]}], 2)
    check("a finding both refuters dismissed is kept for the wrap-up",
          run["todos"][ids_ok[0]]["refuted"] == ["high: b.py:3 maybe"], run["todos"][ids_ok[0]])
    check("a clean round 2 moves to reviewed", res[g_ok] == "clean"
          and all(run["todos"][i]["stage"] == "reviewed" for i in ids_ok))
    # Todo 529: stored once for the group, with the severity first.
    check("non-blocking findings are kept as follow-ups", run["groups"][g_ok]["followups"] == ["low: a.py:2 nit"],
          run["groups"][g_ok])

    state.annotate(run, g_ok, branch="feat/1-x")
    check("annotate records a field without a stage change",
          run["todos"][ids_ok[0]]["branch"] == "feat/1-x" and run["todos"][ids_ok[0]]["stage"] == "reviewed")
    stage_before = run["todos"][ids_ok[0]]["stage"]
    check("annotate refuses to set 'stage'", raises(lambda: state.annotate(run, g_ok, stage="archived")))
    check("the stage is unchanged after the rejected annotate", run["todos"][ids_ok[0]]["stage"] == stage_before)

    for i in ids_bad:
        state.transition(run, i, "ready")
    waves_before = len(run["waves"])
    state.apply_grouping(run)
    new_gid = run["todos"][ids_bad[0]]["group"]
    check("a retried todo is regrouped into a new, appended wave",
          len(run["waves"]) == waves_before + 1 and run["waves"][-1] == [new_gid] and new_gid not in (g_ok, g_bad),
          run["waves"])
    check("regrouping keeps the earlier groups", g_ok in run["groups"] and g_bad in run["groups"])
    check("the old group no longer counts the retried todo", state._group_entries(run, g_bad) == [])
    # F1: regrouping a failed-and-retried todo must not empty other waves, and the
    # execute_args gate must see past an emptied same-parity wave to an earlier one.
    run1 = ready_run([("f1", ["e1.py"]), ("f2", ["e2.py"]), ("f3", ["e3.py"]), ("f4", ["e4.py"])], workers=1)
    state.apply_grouping(run1)
    check("f1 setup: four singleton waves", len(run1["waves"]) == 4 and all(len(w) == 1 for w in run1["waves"]))
    fb0 = state.execute_args(run1, 0, "/m")
    fg0, fid0 = fb0[0]["group"], fb0[0]["ids"]
    state.ingest_execute(run1, [{"group": fg0, "ids": fid0, "worker": worker(fid0), "verdict": verdict(fid0),
                                 "retried": False}])
    state.set_group(run1, fg0, "pr_open", pr=1)
    fb1 = state.execute_args(run1, 1, "/m")
    fg1, fid1 = fb1[0]["group"], fb1[0]["ids"]
    state.ingest_execute(run1, [{"group": fg1, "ids": fid1, "worker": None, "verdict": None, "retried": False}])
    for i in fid1:
        state.transition(run1, i, "ready")
    wave2_before, wave3_before = list(run1["waves"][2]), list(run1["waves"][3])
    state.apply_grouping(run1)
    check("waves 2 and 3 keep their original groups after an earlier wave regroups",
          run1["waves"][2] == wave2_before and run1["waves"][3] == wave3_before, run1["waves"])
    new_g = run1["todos"][fid1[0]]["group"]
    check("the retried todo goes into a new, appended wave",
          len(run1["waves"]) == 5 and new_g not in (fg0, fg1) and run1["waves"][4] == [new_g], run1["waves"])
    check("execute_args refuses a wave whose earlier same-parity wave is still pr_open",
          raises(lambda: state.execute_args(run1, 2, "/m"), state.TransitionError))
    # R1(d): the emptied wave 1 (W-2 for wave 3) must not hide wave 0, still further back and unresolved.
    check("execute_args refuses a wave even further out while an emptied wave hides an earlier blocker",
          raises(lambda: state.execute_args(run1, 3, "/m"), state.TransitionError))
    # R1(d), isolated from R4's W-1 check: wave 0 stuck at pr_open, wave 1 emptied, wave
    # 2 independently resolved past ready/executing (so R4's own W-1 check is satisfied)
    # -- only the "waves 0..W-2" range check can still catch wave 0 here.
    run1d = ready_run([("d0", ["dd0.py"]), ("d1", ["dd1.py"]), ("d2", ["dd2.py"]), ("d3", ["dd3.py"])], workers=1)
    state.apply_grouping(run1d)
    g0d, g1d, g2d = (run1d["waves"][w][0] for w in (0, 1, 2))
    state.transition(run1d, "d0", "executing", group=g0d, slot=1, wave=0, main_root="/m")
    state.transition(run1d, "d0", "staged", worktree="/wt0", branch="b0", tree_id="T0", ac_file="a0")
    state.transition(run1d, "d0", "verified", test_edits=[], verified_ac=[])
    state.transition(run1d, "d0", "pr_open", pr=1)  # left unresolved
    run1d["todos"]["d1"].pop("group", None)  # simulates: d1 retried, its group now empty
    state.transition(run1d, "d2", "executing", group=g2d, slot=1, wave=2, main_root="/m")
    state.transition(run1d, "d2", "staged", worktree="/wt2", branch="b2", tree_id="T2", ac_file="a2")
    state.transition(run1d, "d2", "verified", test_edits=[], verified_ac=[])
    state.transition(run1d, "d2", "pr_open", pr=2)
    state.transition(run1d, "d2", "reviewed", review_round=2)
    state.transition(run1d, "d2", "merged")  # past ready/executing, so R4's W-1 check is quiet
    check("R1(d) isolated: a far-earlier unresolved wave still blocks past an emptied, resolved one",
          raises(lambda: state.execute_args(run1d, 3, "/m"), state.TransitionError))
    # R1(c): once wave 0 clears, the emptied wave 1 must dispatch nothing (not raise, not include fid1).
    state.set_group(run1, fg0, "reviewed")
    state.set_group(run1, fg0, "merged")
    check("an emptied wave dispatches nothing once its blocker clears",
          state.execute_args(run1, 1, "/m") == [])

    # R2: a retry must not let a dependent group keep running in the wrong order.
    # X (g1) <- Y (g2, independent) <- Z (g3, depends on X). X fails and retries;
    # Z's group must be dropped too (its dep group is now empty) and rescheduled
    # at least 2 waves after X's new placement.
    run2 = ready_run([("x1", ["dep_x.py"]), ("y1", ["dep_y.py"]), ("z1", ["dep_z.py"])], workers=1)
    run2["todos"]["z1"]["dependencies"] = ["x1"]
    state.apply_grouping(run2)
    check("r2 setup: 3 waves, Z's group depends on X's group",
          len(run2["waves"]) == 3
          and run2["groups"][run2["waves"][2][0]]["deps"] == [run2["waves"][0][0]], run2["waves"])
    bx = state.execute_args(run2, 0, "/m")
    gx, idx = bx[0]["group"], bx[0]["ids"]
    state.ingest_execute(run2, [{"group": gx, "ids": idx, "worker": None, "verdict": None, "retried": False}])
    for i in idx:
        state.transition(run2, i, "ready")
    by = state.execute_args(run2, 1, "/m")
    gy, idy = by[0]["group"], by[0]["ids"]
    state.ingest_execute(run2, [{"group": gy, "ids": idy, "worker": worker(idy), "verdict": verdict(idy),
                                 "retried": False}])
    old_z_group = run2["todos"]["z1"]["group"]
    state.apply_grouping(run2)
    check("R2: Z's group is dropped once its dependency's group is empty",
          run2["todos"]["z1"]["group"] != old_z_group)
    new_x_wave = next(w for w, gids in enumerate(run2["waves"]) if run2["todos"][idx[0]]["group"] in gids)
    new_z_wave = next(w for w, gids in enumerate(run2["waves"]) if run2["todos"]["z1"]["group"] in gids)
    check("R2: Z's new wave comes at least 2 waves after X's new wave",
          new_z_wave >= new_x_wave + 2, (new_x_wave, new_z_wave))
    check("R2: execute_args for Z's old wave no longer dispatches Z",
          "z1" not in [i for b in state.execute_args(run2, 2, "/m") for i in b["ids"]])
    check("R2: Y (no dependency) is untouched by the ungrouping",
          run2["todos"]["y1"]["group"] == gy)

    # S1 (probe P4): a PARTLY emptied dependency group must also release its
    # dependents. x1 and x2 share a group (same predicted file); z depends on
    # x1. x1 is retried (ungrouped) but x2 is separately blocked, so the
    # group still lists x2 -- it must still count as stale.
    run4 = ready_run([("x1", ["shared4.py"]), ("x2", ["shared4.py"]), ("z1", ["depz4.py"])], workers=1)
    run4["todos"]["z1"]["dependencies"] = ["x1"]
    state.apply_grouping(run4)
    g1_4 = run4["todos"]["x1"]["group"]
    check("s1 setup: x1 and x2 share a group; z's group depends on it",
          run4["todos"]["x2"]["group"] == g1_4
          and run4["groups"][run4["todos"]["z1"]["group"]]["deps"] == [g1_4])
    # Drive x1 to failed-then-ready (retried) and x2 to blocked directly via transition(),
    # rather than through execute_args/ingest_execute: the two must diverge, and a single
    # shared-group worker result cannot express that (one worker, one outcome, one PR).
    state.transition(run4, "x1", "executing", group=g1_4, slot=1, wave=0, main_root="/m")
    state.transition(run4, "x1", "staged", worktree="/wtx1", branch="bx1", tree_id="Tx1", ac_file="ax1")
    state.transition(run4, "x1", "failed", reason="verifier disagreed")
    state.transition(run4, "x1", "ready")
    state.transition(run4, "x2", "blocked", reason="owner decision")
    old_z4_group = run4["todos"]["z1"]["group"]
    state.apply_grouping(run4)
    check("S1: a partly emptied dependency group (x2 still present, blocked) still releases its dependent",
          run4["todos"]["z1"]["group"] != old_z4_group)
    new_x1_wave = next(w for w, gids in enumerate(run4["waves"]) if run4["todos"]["x1"]["group"] in gids)
    new_z4_wave = next(w for w, gids in enumerate(run4["waves"]) if run4["todos"]["z1"]["group"] in gids)
    check("S1: z's new wave comes at least 2 waves after x1's new wave",
          new_z4_wave >= new_x1_wave + 2, (new_x1_wave, new_z4_wave))

    # S2: the ungrouping fixpoint must be transitive, not a single pass. Chain
    # x1 <- m1 <- a1 (a1 depends on m1, m1 depends on x1). x1 retries; both m1
    # and a1 must be ungrouped and re-placed >= 2 waves after their dependency
    # -- ids are chosen ("a1" sorts before "m1") so a single, non-repeating
    # pass would ungroup m1 but miss a1 (a1 is visited before m1 in that pass).
    run_chain = ready_run([("x1", ["chx.py"]), ("m1", ["chm.py"]), ("a1", ["cha.py"])], workers=1)
    run_chain["todos"]["m1"]["dependencies"] = ["x1"]
    run_chain["todos"]["a1"]["dependencies"] = ["m1"]
    state.apply_grouping(run_chain)
    bxc = state.execute_args(run_chain, 0, "/m")
    gxc, idxc = bxc[0]["group"], bxc[0]["ids"]
    state.ingest_execute(run_chain, [{"group": gxc, "ids": idxc, "worker": None, "verdict": None,
                                      "retried": False}])
    for i in idxc:
        state.transition(run_chain, i, "ready")
    old_m_group, old_a_group = run_chain["todos"]["m1"]["group"], run_chain["todos"]["a1"]["group"]
    state.apply_grouping(run_chain)
    check("S2: the transitive fixpoint ungroups both M and A, not just M",
          run_chain["todos"]["m1"]["group"] != old_m_group and run_chain["todos"]["a1"]["group"] != old_a_group,
          (run_chain["todos"]["m1"]["group"], run_chain["todos"]["a1"]["group"]))
    new_x_wave_c = next(w for w, gids in enumerate(run_chain["waves"]) if run_chain["todos"]["x1"]["group"] in gids)
    new_m_wave_c = next(w for w, gids in enumerate(run_chain["waves"]) if run_chain["todos"]["m1"]["group"] in gids)
    new_a_wave_c = next(w for w, gids in enumerate(run_chain["waves"]) if run_chain["todos"]["a1"]["group"] in gids)
    check("S2: M's new wave is at least 2 waves after X's new wave", new_m_wave_c >= new_x_wave_c + 2)
    check("S2: A's new wave is at least 2 waves after M's new wave", new_a_wave_c >= new_m_wave_c + 2)

    # R4: evaluate() compares verdict/worker ids order-insensitively.
    reordered = verdict(["1", "2"])
    reordered["ids"] = ["2", "1"]
    reordered["ac"] = [{"todo": "1", "index": 0, "verified": True, "note": ""},
                        {"todo": "2", "index": 0, "verified": True, "note": ""}]
    check("evaluate compares verdict/worker ids order-insensitively",
          state.evaluate(worker(["1", "2"]), reordered) is None)

    # R4: dispatch order restored -- W-1 still "ready" (never executed) refuses the next wave.
    run_order = ready_run([("o1", ["oo1.py"]), ("o2", ["oo2.py"])], workers=1)
    state.apply_grouping(run_order)
    check("execute_args refuses a wave while the previous wave is still ready, not just executing",
          raises(lambda: state.execute_args(run_order, 1, "/m"), state.TransitionError))

    # F6: followups are capped at 10 in total across review rounds, not per call.
    run6 = ready_run([("f6", ["z.py"])], workers=1)
    state.apply_grouping(run6)
    g6 = run6["waves"][0][0]
    state.execute_args(run6, 0, "/m")
    state.ingest_execute(run6, [{"group": g6, "ids": ["f6"], "worker": worker(["f6"]), "verdict": verdict(["f6"]),
                                 "retried": False}])
    state.set_group(run6, g6, "pr_open", pr=42)
    many = [{"severity": "low", "file": "f.py", "line": n, "summary": "n", "suggested_fix": ""} for n in range(15)]
    ingest(run6, [{"group": g6, "ids": ["f6"], "findings": many, "blocking": [],
                                "reviewers_ok": True, "repair": None, "verdict": None}], 1)
    ingest(run6, [{"group": g6, "ids": ["f6"], "findings": many, "blocking": [],
                                "reviewers_ok": True, "repair": None, "verdict": None}], 2)
    check("followups are capped at 10 total across rounds, not per call",
          len(run6["groups"][g6]["followups"]) <= 10, run6["groups"][g6]["followups"])

    # R4: within-call duplicate findings are stored once, and two rounds with the
    # same 3 findings store 3 (not 6).
    run_dup = ready_run([("fd", ["dup.py"])], workers=1)
    state.apply_grouping(run_dup)
    gd = run_dup["waves"][0][0]
    state.execute_args(run_dup, 0, "/m")
    state.ingest_execute(run_dup, [{"group": gd, "ids": ["fd"], "worker": worker(["fd"]), "verdict": verdict(["fd"]),
                                    "retried": False}])
    state.set_group(run_dup, gd, "pr_open", pr=7)
    within_call_dup = [{"severity": "low", "file": "a.py", "line": 5, "summary": "dup", "suggested_fix": ""}] * 2
    ingest(run_dup, [{"group": gd, "ids": ["fd"], "findings": within_call_dup, "blocking": [],
                                   "reviewers_ok": True, "repair": None, "verdict": None}], 1)
    check("within-call duplicate findings are stored once",
          run_dup["groups"][gd]["followups"] == ["low: a.py:5 dup"], run_dup["groups"][gd]["followups"])
    three = [{"severity": "low", "file": f"f{n}.py", "line": n, "summary": "x", "suggested_fix": ""}
             for n in range(3)]
    run_dup["groups"][gd].update(followups=[], followups_seen=[])
    run_dup["todos"]["fd"]["review_round"] = 0  # a fresh round 1 (todo 468 refuses a round-1 re-ingest)
    ingest(run_dup, [{"group": gd, "ids": ["fd"], "findings": three, "blocking": [],
                                   "reviewers_ok": True, "repair": None, "verdict": None}], 1)
    ingest(run_dup, [{"group": gd, "ids": ["fd"], "findings": three, "blocking": [],
                                   "reviewers_ok": True, "repair": None, "verdict": None}], 2)
    check("two rounds with the same 3 findings store 3, not 6",
          len(run_dup["groups"][gd]["followups"]) == 3, run_dup["groups"][gd]["followups"])

    # B5: the verifier's group-level reasons reach the recorded fail reason.
    run_rs = ready_run([("rs", ["rs.py"])], workers=1)
    state.apply_grouping(run_rs)
    grs = run_rs["waves"][0][0]
    state.execute_args(run_rs, 0, "/m")
    edited = verdict(["rs"], result="fail") | {"reasons": ["acceptance criteria were edited"]}
    state.ingest_execute(run_rs, [{"group": grs, "ids": ["rs"], "worker": worker(["rs"]), "verdict": edited,
                                   "retried": True}])
    check("ingest_execute appends the verdict's reasons to the fail reason",
          run_rs["todos"]["rs"]["stage"] == "failed"
          and run_rs["todos"]["rs"]["reason"] == "verifier: fail: acceptance criteria were edited",
          run_rs["todos"]["rs"])
    run_nr = ready_run([("nr", ["nr.py"])], workers=1)
    state.apply_grouping(run_nr)
    gnr = run_nr["waves"][0][0]
    state.execute_args(run_nr, 0, "/m")
    state.ingest_execute(run_nr, [{"group": gnr, "ids": ["nr"], "worker": worker(["nr"]),
                                   "verdict": verdict(["nr"], after="T9") | {"reasons": []}, "retried": False}])
    check("an empty reasons list leaves the fail reason unchanged",
          run_nr["todos"]["nr"]["reason"] == "staged tree changed during verification", run_nr["todos"]["nr"])

    # B5/B7: round-1 repair failures name their cause.
    def review_run(todo_id):
        rr = ready_run([(todo_id, [f"{todo_id}.py"])], workers=1)
        state.apply_grouping(rr)
        gid = rr["waves"][0][0]
        state.execute_args(rr, 0, "/m")
        state.ingest_execute(rr, [{"group": gid, "ids": [todo_id], "worker": worker([todo_id]),
                                   "verdict": verdict([todo_id]), "retried": False}])
        state.set_group(rr, gid, "pr_open", pr=5)
        return rr, gid

    high = [{"severity": "high", "file": "a.py", "line": 1, "summary": "bug", "suggested_fix": ""}]
    run_rb, grb = review_run("rb")
    res = ingest(run_rb, [{"group": grb, "ids": ["rb"], "findings": high, "blocking": high,
                                        "reviewers_ok": True, "residue": [], "repair": worker(["rb"], status="blocked")
                                        | {"blockers": "needs the deps lane"},
                                        "repair_blockers": "needs the deps lane", "verdict": None}], 1)
    check("a blocked round-1 repair records its blockers, not 'no verdict'",
          res[grb] == "blocked" and run_rb["todos"]["rb"]["reason"]
          == "round-1 repair failed: repair blocked: needs the deps lane", run_rb["todos"]["rb"])
    run_rv, grv = review_run("rv")
    ingest(run_rv, [{"group": grv, "ids": ["rv"], "findings": high, "blocking": high,
                                  "reviewers_ok": True, "residue": [], "repair": worker(["rv"], tree="T5"),
                                  "verdict": verdict(["rv"], before="T5", after="T5", result="fail")
                                  | {"reasons": ["tree not clean before verification"]}}], 1)
    check("a failed repair verdict's reasons reach the blocked reason",
          run_rv["todos"]["rv"]["reason"]
          == "round-1 repair failed: verifier: fail: tree not clean before verification", run_rv["todos"]["rv"])

    # F3: ensure_worktree must run git against the real repo, recover a worktree whose
    # directory vanished but whose branch still holds the commit, and refuse to trust
    # a re-add that silently lost uncommitted (staged-only) work.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "--allow-empty", "-m", "init"], check=True)
        git = lambda *a: state.run_git(repo, *a[1:])

        wt = Path(tmp) / "worker-wt"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g1", str(wt)], check=True)
        (wt / "a.py").write_text("x = 1\n")
        subprocess.run(["git", "-C", str(wt), "add", "a.py"], check=True)
        subprocess.run(["git", "-C", str(wt), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "-m", "work"], check=True)
        committed_tree = subprocess.run(["git", "-C", str(wt), "write-tree"], capture_output=True,
                                         text=True).stdout.strip()
        shutil.rmtree(wt)
        run_c = worktree_run("c1", "gc", "worktree-g1", worktree=str(wt), tree_id=committed_tree)
        path, err = expect(lambda: state.ensure_worktree(run_c, "gc", Path(tmp) / "scratch", git=git))
        check("a missing worktree with committed work is re-added from its branch",
              err is None and path is not None and Path(path).is_dir() and path.endswith("gc"), err or path)
        check("the run file points at the new worktree", err is None and run_c["todos"]["c1"]["worktree"] == path)
        path2, err2 = expect(lambda: state.ensure_worktree(run_c, "gc", Path(tmp) / "scratch"))
        check("an existing worktree whose tree still matches is left alone", err2 is None and path2 == path, err2)

        # R3: a resumed Land stages and commits its own edits (todos/, docs/reviews/,
        # .secrets.baseline) on top of the recorded tree_id -- that must be accepted,
        # not read as lost work; any other changed path must still raise.
        land_wt = Path(tmp) / "scratch" / "gc"
        (land_wt / "todos").mkdir(exist_ok=True)
        (land_wt / "todos" / "100-completed-p3-x.md").write_text("archived by land\n")
        subprocess.run(["git", "-C", str(land_wt), "add", "-A"], check=True)
        land_path, err3 = expect(lambda: state.ensure_worktree(run_c, "gc", Path(tmp) / "scratch"))
        check("a resumed Land's todos/ edit is accepted, not read as lost work",
              err3 is None and land_path == str(land_wt), err3)

        source_wt = Path(tmp) / "worker-wt3"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g1-src", str(source_wt),
                        "worktree-g1"], check=True)
        (source_wt / "a.py").write_text("x = 2\n")
        subprocess.run(["git", "-C", str(source_wt), "add", "-A"], check=True)
        run_src = worktree_run("src1", "gsrc", "worktree-g1-src", worktree=str(source_wt), tree_id=committed_tree)
        check("a change to a source file outside Land's write-set still raises",
              raises(lambda: state.ensure_worktree(run_src, "gsrc", Path(tmp) / "scratch"), RuntimeError))

        wt2 = Path(tmp) / "worker-wt2"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g2", str(wt2)], check=True)
        (wt2 / "b.py").write_text("y = 2\n")
        subprocess.run(["git", "-C", str(wt2), "add", "b.py"], check=True)
        staged_tree = subprocess.run(["git", "-C", str(wt2), "write-tree"], capture_output=True,
                                      text=True).stdout.strip()
        shutil.rmtree(wt2)
        run_s = worktree_run("s1", "gs", "worktree-g2", worktree=str(wt2), tree_id=staged_tree)
        check("a worktree that lost its only (uncommitted) staged work raises",
              raises(lambda: state.ensure_worktree(run_s, "gs", Path(tmp) / "scratch", git=git), RuntimeError))
        # R4: a failed tree check must not leave a changed worktree path recorded.
        check("a failed tree check leaves the entry's worktree unchanged",
              run_s["todos"]["s1"]["worktree"] == str(wt2))

        existing = Path(tmp) / "scratch3" / "gd"
        existing.mkdir(parents=True)
        (existing / "keep.txt").write_text("mine")
        run_d = worktree_run("d1", "gd", "worktree-g1", worktree=str(Path(tmp) / "gone3"))
        check("a non-empty target directory is never touched",
              raises(lambda: state.ensure_worktree(run_d, "gd", Path(tmp) / "scratch3", git=git), RuntimeError)
              and (existing / "keep.txt").exists())

        # S3: an empty current tree must be rejected even when the recorded tree held
        # only todos/ files -- the ls-tree emptiness guard, not just the path allowlist
        # (a diff from a todos/-only tree to nothing would otherwise pass the allowlist).
        todos_only_wt = Path(tmp) / "worker-wt4"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g4", str(todos_only_wt)],
                       check=True)
        (todos_only_wt / "todos").mkdir()
        (todos_only_wt / "todos" / "100-x.md").write_text("hello\n")
        subprocess.run(["git", "-C", str(todos_only_wt), "add", "-A"], check=True)
        todos_only_tree = subprocess.run(["git", "-C", str(todos_only_wt), "write-tree"], capture_output=True,
                                          text=True).stdout.strip()
        (todos_only_wt / "todos" / "100-x.md").unlink()
        subprocess.run(["git", "-C", str(todos_only_wt), "add", "-A"], check=True)
        run_empty = worktree_run("e1", "ge", "worktree-g4", worktree=str(todos_only_wt), tree_id=todos_only_tree)
        check("an empty current tree is rejected even though the recorded tree held only todos/ files",
              raises(lambda: state.ensure_worktree(run_empty, "ge", Path(tmp) / "scratch"), RuntimeError))

        # S4: a path that merely starts with the same letters (no slash) must still be
        # rejected -- proves the prefix check's trailing slash is load-bearing.
        slash_wt = Path(tmp) / "worker-wt5"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g5", str(slash_wt)],
                       check=True)
        slash_baseline = subprocess.run(["git", "-C", str(slash_wt), "write-tree"], capture_output=True,
                                         text=True).stdout.strip()
        (slash_wt / "todos_x").mkdir()
        (slash_wt / "todos_x" / "f.md").write_text("not really todos/\n")
        (slash_wt / "docs" / "reviews-old").mkdir(parents=True)
        (slash_wt / "docs" / "reviews-old" / "r.md").write_text("not really docs/reviews/\n")
        subprocess.run(["git", "-C", str(slash_wt), "add", "-A"], check=True)
        run_slash = worktree_run("sl1", "gslash", "worktree-g5", worktree=str(slash_wt), tree_id=slash_baseline)
        check("todos_x/ and docs/reviews-old/ are rejected -- the prefix check's trailing slash matters",
              raises(lambda: state.ensure_worktree(run_slash, "gslash", Path(tmp) / "scratch"), RuntimeError))

    # Todo 512 (owner decision 2026-10-01): a pre-commit fixer rewriting a verified file during the
    # Land commit -- trailing whitespace, blank lines at end of file -- is not lost work. On PR #907
    # end-of-file-fixer dropped one trailing blank line from a .md and ensure-worktree refused.
    # Todo 513 (owner decision 2026-10-01) tightened it: a path passes only when its new contents are
    # exactly what trailing-whitespace (--markdown-linebreak-ext=md) and end-of-file-fixer make of the
    # verified ones. Anything else -- whitespace added, a final newline dropped, a .md hard break
    # removed, a line ending flipped either way -- is still a real change and still refuses.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "--allow-empty", "-m", "init"], check=True)
        fx = Path(tmp) / "worker-fx"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-fx", str(fx)], check=True)
        verified = {"doc.md": b"# Doc\n\ntext  \nmore\t\n\n", "b.py": b"a = 1\nb = 2\n", "c.txt": b"no newline",
                    "bin.dat": b"\0x  \n", "todos/100-x.md": b"todo\n",
                    "web/docs/patterns/p.md": b"# P\n\ntext\n\n", "notes.txt": b"x  \ny\t\n\n",
                    "s.py": b'S = """\nline  \n"""\n', "crlf.txt": b"a \r\nb\r\n\r\n"}
        verified_links = {"link": "b.py \n"}  # its fixer output, as a blob, is b"b.py\n"
        for rel, data in verified.items():
            (fx / rel).parent.mkdir(parents=True, exist_ok=True)
            (fx / rel).write_bytes(data)
        for rel, target in verified_links.items():
            os.symlink(target, fx / rel)
        subprocess.run(["git", "-C", str(fx), "add", "-A"], check=True)
        recorded = subprocess.run(["git", "-C", str(fx), "write-tree"], capture_output=True, text=True).stdout.strip()

        def fixer_case(label, changes, accepted, chmod=None, links=None, gitlink=None):
            """Apply `changes` ({path: bytes, or None to delete}), an optional chmod, `links` ({path:
            symlink target}, replacing what is there) and an optional `gitlink` (a path whose index
            entry becomes a submodule, mode 160000), stage them, run ensure_worktree against the
            recorded tree, then put the verified tree back."""
            for rel, data in changes.items():
                if data is None:
                    (fx / rel).unlink()
                else:
                    (fx / rel).write_bytes(data)
            if chmod:
                os.chmod(fx / chmod, 0o755)
            for rel, target in (links or {}).items():
                (fx / rel).unlink()
                os.symlink(target, fx / rel)
            subprocess.run(["git", "-C", str(fx), "add", "-A"], check=True)
            if gitlink:
                head = subprocess.run(["git", "-C", str(fx), "rev-parse", "HEAD"], capture_output=True,
                                      text=True).stdout.strip()
                subprocess.run(["git", "-C", str(fx), "update-index", "--cacheinfo", f"160000,{head},{gitlink}"],
                               check=True)
            run_fx = worktree_run("fx1", "gfx", "worktree-fx", worktree=str(fx), tree_id=recorded)
            _, err = expect(lambda: state.ensure_worktree(run_fx, "gfx", Path(tmp) / "scratch"))
            ok = err is None if accepted else isinstance(err, RuntimeError) and "lost its staged work" in str(err)
            check(f"512: {label}", ok, err)
            for rel in list(changes) + list(links or {}):
                (fx / rel).unlink(missing_ok=True)
                if rel in verified_links:
                    os.symlink(verified_links[rel], fx / rel)
                elif rel in verified:
                    (fx / rel).write_bytes(verified[rel])
            if chmod:
                os.chmod(fx / chmod, 0o644)
            if gitlink:
                blob = subprocess.run(["git", "-C", str(fx), "rev-parse", f"{recorded}:{gitlink}"],
                                      capture_output=True, text=True).stdout.strip()
                subprocess.run(["git", "-C", str(fx), "update-index", "--cacheinfo", f"100644,{blob},{gitlink}"],
                               check=True)
            subprocess.run(["git", "-C", str(fx), "add", "-A"], check=True)
            back = subprocess.run(["git", "-C", str(fx), "write-tree"], capture_output=True, text=True).stdout.strip()
            check(f"512: ({label}) -- the verified tree is restored", back == recorded, back)

        # doc.md's "text  " is a .md hard break: trailing-whitespace keeps it, and strips the tab.
        fixer_case("end-of-file-fixer dropping a trailing blank line is accepted (the PR #907 case)",
                   {"doc.md": b"# Doc\n\ntext  \nmore\n"}, True)
        fixer_case("... also for a file three directories deep, as on PR #907",
                   {"web/docs/patterns/p.md": b"# P\n\ntext\n"}, True)
        fixer_case("... and a real change three directories deep still refuses",
                   {"web/docs/patterns/p.md": b"# P\n\nother\n"}, False)
        fixer_case("trailing-whitespace stripping lines is accepted", {"notes.txt": b"x\ny\n"}, True)
        fixer_case("end-of-file-fixer adding a missing final newline is accepted", {"c.txt": b"no newline\n"}, True)
        fixer_case("a fixer change beside Land's own todos/ edit is accepted",
                   {"doc.md": b"# Doc\n\ntext  \nmore\n", "todos/100-x.md": b"todo, archived\n"}, True)
        fixer_case("a real content change still refuses", {"b.py": b"a = 1\nb = 3\n"}, False)
        fixer_case("whitespace inside a line still refuses", {"b.py": b"a  = 1\nb = 2\n"}, False)
        fixer_case("a blank line removed mid-file still refuses", {"doc.md": b"# Doc\ntext  \nmore\t\n\n"}, False)
        fixer_case("a blank line added mid-file still refuses", {"b.py": b"a = 1\n\nb = 2\n"}, False)
        fixer_case("a fixer change beside a real change still refuses",
                   {"doc.md": b"# Doc\n\ntext  \nmore\n", "b.py": b"a = 1\n"}, False)
        fixer_case("a deleted verified file still refuses", {"b.py": None}, False)
        fixer_case("an added file outside Land's paths still refuses", {"new.py": b"x = 1\n"}, False)
        fixer_case("a mode change with the same content still refuses", {}, False, chmod="b.py")
        fixer_case("a binary file's trailing-space change still refuses", {"bin.dat": b"\0x\n"}, False)
        # Todo 513 findings 1 and 9: only what the fixers would write passes, never the reverse.
        fixer_case("513: trailing whitespace added still refuses", {"b.py": b"a = 1 \nb = 2\n"}, False)
        fixer_case("513: a trailing \\v added still refuses", {"b.py": b"a = 1\x0b\nb = 2\n"}, False)
        fixer_case("513: a blank line added at end of file still refuses", {"b.py": b"a = 1\nb = 2\n\n"}, False)
        fixer_case("513: a dropped final newline still refuses", {"b.py": b"a = 1\nb = 2"}, False)
        fixer_case("513: a .md hard break removed still refuses (the hook keeps it)",
                   {"doc.md": b"# Doc\n\ntext\nmore\n"}, False)
        fixer_case("513: an end-of-file fix that leaves the other fixer's whitespace still refuses",
                   {"notes.txt": b"x  \ny\t\n"}, False)
        fixer_case("513: LF flipped to CRLF still refuses", {"b.py": b"a = 1\r\nb = 2\r\n"}, False)
        fixer_case("513: CRLF flipped to LF still refuses (owner decision, though mixed-line-ending makes it)",
                   {"crlf.txt": b"a\nb\n"}, False)
        # Todo 514 F7 (owner decision 2026-10-10): kept on purpose. The port models trailing-whitespace and
        # end-of-file-fixer only; mixed-line-ending (--fix=lf) is not modelled, so this is not the configured
        # chain's full output, only those two fixers' (the bytes differ from the verified ones by whitespace).
        fixer_case("513/514: ... while trailing-whitespace + end-of-file-fixer output that keeps CRLF is accepted "
                   "(mixed-line-ending is not modelled)",
                   {"crlf.txt": b"a\r\nb\r\n"}, True)
        # Finding 8: the fixer strips trailing whitespace inside a string literal on every commit, so the
        # verified bytes could never ship as they were; the result is accepted on purpose.
        fixer_case("513: trailing whitespace stripped inside a .py string literal is accepted",
                   {"s.py": b'S = """\nline\n"""\n'}, True)
        # Finding 10: symlinks and submodules fail closed, even when the bytes are the fixers' output.
        fixer_case("513: a symlink whose target loses trailing whitespace, as a fixer would, still refuses", {},
                   False, links={"link": "b.py\n"})
        fixer_case("513: a file turned into a symlink (120000) to its fixer output still refuses", {}, False,
                   links={"c.txt": "no newline\n"})
        fixer_case("513: a file turned into a submodule (160000) still refuses", {}, False, gitlink="c.txt")

        # Todo 512's recovery for a wedged CI run, as todo 513 findings 11/12 asked: after a Land commit
        # that carries its own todos/ edit and a fixer rewrite (so the index is no longer the recorded
        # tree and ensure_worktree must go through _land_only_diff), an empty commit keeps the tree.
        def git_out(*args):
            return subprocess.run(["git", "-C", str(fx), *args], capture_output=True, text=True).stdout.strip()

        (fx / "todos" / "100-x.md").write_bytes(b"todo, archived\n")
        (fx / "doc.md").write_bytes(b"# Doc\n\ntext  \nmore\n")
        subprocess.run(["git", "-C", str(fx), "add", "-A"], check=True)
        landed = git_out("write-tree")
        run_fx = worktree_run("fx1", "gfx", "worktree-fx", worktree=str(fx), tree_id=recorded)
        _, err = expect(lambda: state.ensure_worktree(run_fx, "gfx", Path(tmp) / "scratch"))
        check("513: the Land tree differs from the recorded one and ensure-worktree accepts it",
              landed != recorded and err is None, err)
        subprocess.run(["git", "-C", str(fx), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "-m", "land"], check=True)
        quiet = subprocess.run(["git", "-C", str(fx), "diff", "--cached", "--quiet", "HEAD"]).returncode
        # Todo 514 F8: this check and the next pin git's own behaviour, not repo code; the runbook recovery
        # itself is pinned only by its text (runbook_tests). The ensure_worktree checks around them are real.
        check("513 (git behaviour, not repo code): after the Land commit nothing is staged against HEAD",
              quiet == 0, quiet)
        subprocess.run(["git", "-C", str(fx), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "--allow-empty", "-m", "ci: retrigger a wedged run"], check=True)
        check("513 (git behaviour, not repo code): the empty commit keeps the index tree and HEAD's tree",
              git_out("write-tree") == landed and git_out("rev-parse", "HEAD^{tree}") == landed
              and git_out("rev-parse", "HEAD~1^{tree}") == landed,
              (git_out("write-tree"), git_out("rev-parse", "HEAD^{tree}"), landed))
        path_fx, err = expect(lambda: state.ensure_worktree(run_fx, "gfx", Path(tmp) / "scratch"))
        check("512: an empty commit on top of the Land commit passes ensure-worktree unchanged",
              err is None and path_fx == str(fx), err)
        # Findings 3/4: why the runbook checks `diff --cached --quiet HEAD` before the empty commit --
        # ensure_worktree lets a staged todos/ edit through, and the commit would push it unreviewed.
        (fx / "todos" / "100-x.md").write_bytes(b"todo, edited after review\n")
        subprocess.run(["git", "-C", str(fx), "add", "-A"], check=True)
        _, err = expect(lambda: state.ensure_worktree(run_fx, "gfx", Path(tmp) / "scratch"))
        quiet = subprocess.run(["git", "-C", str(fx), "diff", "--cached", "--quiet", "HEAD"]).returncode
        check("513: a staged todos/ edit passes ensure-worktree, so only the HEAD check catches it",
              err is None and quiet == 1, (err, quiet))

    # R4: ensure_worktree must use the entry's main_root for -C, not the process cwd.
    # Uses the real run_git (no override) and runs from a cwd outside the repo, so a
    # regression to a hardcoded "." would fail (that cwd is not a git repo at all).
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "--allow-empty", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(repo), "branch", "worktree-mr"], check=True)
        run_mr = worktree_run("m1", "gmr", "worktree-mr", worktree=str(Path(tmp) / "gone-mr"), main_root=str(repo))
        elsewhere = Path(tmp) / "elsewhere"
        elsewhere.mkdir()
        prev_cwd = os.getcwd()
        os.chdir(elsewhere)
        try:
            path_mr, err_mr = expect(lambda: state.ensure_worktree(run_mr, "gmr", Path(tmp) / "scratch-mr"))
        finally:
            os.chdir(prev_cwd)
        check("ensure_worktree uses the entry's main_root for -C, not the process cwd",
              err_mr is None and path_mr is not None and Path(path_mr).is_dir() and path_mr.endswith("gmr"),
              err_mr)

    # Final review I3: the execute gate reads every in-run dependency by stage. The reviewer's
    # probe: 401 <- 402, one worker, waves [[g1], [], [g2]].
    def dep_run():
        rd = ready_run([("401", ["dep401.py"]), ("402", ["dep402.py"])], workers=1)
        rd["todos"]["402"]["dependencies"] = ["401"]
        state.apply_grouping(rd)
        b0 = state.execute_args(rd, 0, "/m")
        state.ingest_execute(rd, [{"group": b0[0]["group"], "ids": ["401"], "worker": None, "verdict": None,
                                   "retried": False}])
        return rd, next(w for w, gids in enumerate(rd["waves"]) if rd["todos"]["402"]["group"] in gids)

    run_b, w402 = dep_run()
    state.transition(run_b, "401", "blocked", reason="owner said no")
    for w in range(1, w402):
        state.execute_args(run_b, w, "/m")
    briefs_b, err_b = expect(lambda: state.execute_args(run_b, w402, "/m"))
    check("I3: a blocked dependency blocks its dependent instead of handing it out",
          err_b is None and briefs_b == [] and run_b["todos"]["402"]["stage"] == "blocked"
          and run_b["todos"]["402"]["reason"] == "dependency 401 blocked", err_b or run_b["todos"]["402"])

    run_r, w402 = dep_run()
    state.transition(run_r, "401", "ready")  # retried: its group is popped, so _group_entries hides it
    for w in range(1, w402):
        state.execute_args(run_r, w, "/m")
    check("I3: a retried dependency holds its dependent (execute_args refuses, nothing is handed out)",
          raises(lambda: state.execute_args(run_r, w402, "/m")) and run_r["todos"]["402"]["stage"] == "ready",
          run_r["todos"]["402"])

    # The gate itself, isolated from the wave gate: a dependency with no group edge at all (the
    # fold-in below drops edges to in-run todos past ready) still holds its dependent.
    run_e = ready_run([("501", ["e501.py"]), ("502", ["e502.py"])], workers=2)
    state.apply_grouping(run_e)
    run_e["todos"]["502"]["dependencies"] = ["501"]
    check("I3: a same-wave dependency with no group edge holds its dependent",
          len(run_e["waves"][0]) == 2 and raises(lambda: state.execute_args(run_e, 0, "/m"))
          and run_e["todos"]["501"]["stage"] == "ready", run_e["waves"])

    # Fold-in (T7 P5): 403 depends on 401 and 402. 401 reaches pr_open, 402 fails and is retried.
    # 403 is regrouped with 402, and must wait for 401 -- not be blocked for good.
    run_p = ready_run([("401", ["p401.py"]), ("402", ["p402.py"]), ("403", ["p403.py"])], workers=2)
    run_p["todos"]["403"]["dependencies"] = ["401", "402"]
    state.apply_grouping(run_p)
    bp = state.execute_args(run_p, 0, "/m")
    by_id = {b["ids"][0]: b for b in bp}
    state.ingest_execute(run_p, [
        {"group": by_id["401"]["group"], "ids": ["401"], "worker": worker(["401"]), "verdict": verdict(["401"]),
         "retried": False},
        {"group": by_id["402"]["group"], "ids": ["402"], "worker": None, "verdict": None, "retried": False}])
    state.set_group(run_p, by_id["401"]["group"], "pr_open", pr=9)
    state.transition(run_p, "402", "ready")
    result_p = state.apply_grouping(run_p)
    check("I3: a regrouped todo whose other dependency is pr_open waits, it is not blocked",
          run_p["todos"]["403"]["stage"] == "ready" and "group" in run_p["todos"]["403"]
          and "403" not in result_p["unschedulable"], (run_p["todos"]["403"], result_p))

    # Fold-in, deadlock guard: a dependent placed earlier must be regrouped when its dependency
    # is retried later, or its wave would wait forever on a dependency placed after it.
    run_d = ready_run([("601", ["d601.py"]), ("602", ["d602.py"])], workers=2)
    run_d["todos"]["602"]["dependencies"] = ["601"]
    state.apply_grouping(run_d)
    g602 = run_d["todos"]["602"]["group"]
    state.transition(run_d, "601", "executing", group=run_d["todos"]["601"]["group"], slot=1, wave=0, main_root="/m")
    state.transition(run_d, "601", "failed", reason="x")
    state.transition(run_d, "601", "ready")
    run_d["groups"][g602]["deps"] = []  # as if placed with the edge dropped (dependency was past ready)
    state.apply_grouping(run_d)
    w601 = next(w for w, gids in enumerate(run_d["waves"]) if run_d["todos"]["601"]["group"] in gids)
    w602 = next(w for w, gids in enumerate(run_d["waves"]) if run_d["todos"]["602"]["group"] in gids)
    check("I3: a dependent is regrouped with its retried dependency and placed after it",
          run_d["todos"]["602"]["group"] != g602 and w602 >= w601 + 2, (w601, w602, run_d["waves"]))

    # Re-review N1: the gate blocks ONE member of a two-member group (402, sharing a file with 403;
    # since B-2 an xs todo with a dependency edge is never bundled, so the group is a shared-file one).
    # The blocked member must leave the group entirely, or Land and review read it as the group's
    # first member, and a dependent of the member that ran (404 <- 403) is blocked on it.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "--allow-empty", "-m", "init"], check=True)
        wt = Path(tmp) / "wt403"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-n1", str(wt)], check=True)
        (wt / "backend").mkdir()
        (wt / "backend" / "n403.py").write_text("x = 1\n")
        subprocess.run(["git", "-C", str(wt), "add", "-A"], check=True)
        tree403 = subprocess.run(["git", "-C", str(wt), "write-tree"], capture_output=True, text=True).stdout.strip()

        todos_n1 = [{"id": i, "path": f"todos/{i}-pending-p3-x.md", "priority": "p3"} for i in ("401", "402", "403",
                                                                                                "404")]
        run_n1 = state.new_run("r", "sweep", 1, todos_n1, ["401", "402", "403", "404"])
        state.record_triage(run_n1, [rec("401", ["n401.py"]), rec("402", ["backend/n402.py", "backend/n1-shared.py"]),
                                     rec("403", ["backend/n403.py", "backend/n1-shared.py"]), rec("404", ["n404.py"])])
        state.accept_ready(run_n1)
        run_n1["todos"]["402"]["dependencies"] = ["401"]
        run_n1["todos"]["404"]["dependencies"] = ["403"]
        state.apply_grouping(run_n1)
        g2 = run_n1["todos"]["403"]["group"]
        check("N1 setup: 402 and 403 share one group", run_n1["todos"]["402"].get("group") == g2
              and sorted(run_n1["groups"][g2]["ids"]) == ["402", "403"], run_n1["groups"])
        wave_of_n1 = {i: next(w for w, gids in enumerate(run_n1["waves"]) if run_n1["todos"][i]["group"] in gids)
                      for i in ("401", "403", "404")}
        b0 = state.execute_args(run_n1, 0, "/m")
        state.ingest_execute(run_n1, [{"group": b0[0]["group"], "ids": ["401"], "retried": False, "verdict": None,
                                       "worker": worker(["401"], status="blocked") | {"blockers": "owner"}}])
        briefs_n1 = []
        for w in range(1, wave_of_n1["403"] + 1):
            briefs_n1 = state.execute_args(run_n1, w, "/m")
        check("N1: the gate blocks 402 and dispatches only 403",
              [b["ids"] for b in briefs_n1] == [["403"]] and run_n1["todos"]["402"]["stage"] == "blocked", briefs_n1)
        check("N1: the gate-blocked member leaves the group (entry and recorded ids)",
              "group" not in run_n1["todos"]["402"] and run_n1["groups"][g2]["ids"] == ["403"],
              (run_n1["todos"]["402"].get("group"), run_n1["groups"][g2]["ids"]))
        state.ingest_execute(run_n1, [{"group": g2, "ids": ["403"], "retried": False,
                                       "worker": worker(["403"], tree=tree403) | {"worktree": str(wt),
                                                                                  "branch": "worktree-n1"},
                                       "verdict": verdict(["403"], before=tree403, after=tree403)}])
        _, err = expect(lambda: state.set_group(run_n1, g2, "pr_open", pr=9))
        check("N1: set_group moves the group that ran to pr_open", err is None
              and run_n1["todos"]["403"]["stage"] == "pr_open", err)
        path_n1, err = expect(lambda: state.ensure_worktree(run_n1, g2, Path(tmp) / "scratch"))
        check("N1: ensure_worktree finds the member that ran", err is None and path_n1 == str(wt), err)
        items, err = expect(lambda: state.review_args(run_n1, 1, wave_of_n1["403"], git=lambda *a: ""))
        check("N1: review_args lists the group", err is None and [i["group"] for i in (items or [])] == [g2]
              and items[0]["ids"] == ["403"], err or items)
        _, err = expect(lambda: (state.set_group(run_n1, g2, "reviewed"), state.set_group(run_n1, g2, "merged")))
        briefs_404 = []
        for w in range(wave_of_n1["403"] + 1, wave_of_n1["404"] + 1):
            got, err = expect(lambda: state.execute_args(run_n1, w, "/m"))
            briefs_404 = got or []
        check("N1: a dependent of the member that ran is dispatched, not blocked on the gate-blocked member",
              err is None and [b["ids"] for b in briefs_404] == [["404"]]
              and run_n1["todos"]["404"]["stage"] == "executing", err or run_n1["todos"]["404"])

    # PR #861 B-1: a member that depends on a gate-blocked member of the SAME group (directly or
    # through a chain inside the group) is blocked too, never handed out alone.
    def intra_group_run(chain):
        ids = ["x1"] + chain
        rb1 = ready_run([("x1", ["bx.py"])] + [(i, ["b1-shared.py"]) for i in chain], workers=1)
        rb1["todos"][chain[0]]["dependencies"] = ["x1"]
        for dependent, dependency in zip(chain[1:], chain):
            rb1["todos"][dependent]["dependencies"] = [dependency]
        state.apply_grouping(rb1)
        gid = rb1["todos"][chain[0]]["group"]
        wave = next(w for w, gids in enumerate(rb1["waves"]) if gid in gids)
        b0 = state.execute_args(rb1, 0, "/m")
        state.ingest_execute(rb1, [{"group": b0[0]["group"], "ids": ["x1"], "retried": False, "verdict": None,
                                    "worker": worker(["x1"], status="blocked") | {"blockers": "owner"}}])
        out = []
        for w in range(1, wave + 1):
            got, err = expect(lambda: state.execute_args(rb1, w, "/m"))
            out = got if err is None else [err]
        return rb1, gid, ids, out

    rb1, gb1, _, out = intra_group_run(["a1", "b1"])
    check("B-1: A (dep X blocked) and B (dep A, same group) are both blocked; nothing is handed out",
          out == [] and [rb1["todos"][i]["stage"] for i in ("a1", "b1")] == ["blocked", "blocked"]
          and rb1["todos"]["b1"]["reason"] == "dependency a1 blocked" and rb1["groups"][gb1]["ids"] == [],
          (out, {i: rb1["todos"][i].get("reason") for i in ("a1", "b1")}, rb1["groups"][gb1]["ids"]))
    rb1, gb1, _, out = intra_group_run(["a1", "b1", "c1"])
    check("B-1: a chain inside the group (C <- B <- A <- X) blocks all three, each naming its blocked dependency",
          out == [] and [rb1["todos"][i]["reason"] for i in ("a1", "b1", "c1")]
          == ["dependency x1 blocked", "dependency a1 blocked", "dependency b1 blocked"]
          and "group" not in rb1["todos"]["c1"],
          (out, {i: (rb1["todos"][i]["stage"], rb1["todos"][i].get("reason")) for i in ("a1", "b1", "c1")}))

    # Final review I5: a worker that stops short still has a worktree; record it.
    run_w = ready_run([("701", ["w701.py"]), ("702", ["w702.py"]), ("703", ["w703.py"])], workers=3)
    state.apply_grouping(run_w)
    bw = {b["ids"][0]: b for b in state.execute_args(run_w, 0, "/m")}
    blocked_worker = worker(["701"], status="blocked") | {"worktree": "/wt/a1", "branch": "worktree-agent-a1",
                                                          "tree_id": "TB", "blockers": "device check"}
    state.ingest_execute(run_w, [
        {"group": bw["701"]["group"], "ids": ["701"], "worker": blocked_worker, "verdict": None, "retried": False},
        {"group": bw["702"]["group"], "ids": ["702"], "worker": worker(["702"], status="failed")
         | {"worktree": "/wt/a2", "branch": "worktree-agent-a2"}, "verdict": None, "retried": False},
        {"group": bw["703"]["group"], "ids": ["703"], "worker": None, "verdict": None, "retried": True,
         "worktree": "/wt/a3"}])
    e701, e702, e703 = (run_w["todos"][i] for i in ("701", "702", "703"))
    check("I5: a blocked worker's worktree, branch, tree and ac file are recorded",
          e701["stage"] == "blocked" and (e701.get("worktree"), e701.get("branch"), e701.get("tree_id"),
                                          e701.get("ac_file")) == ("/wt/a1", "worktree-agent-a1", "TB",
                                                                   ".sweep-evidence/g1/ac.json"), e701)
    check("I5: a failed worker's worktree is recorded", e702["stage"] == "failed" and e702.get("worktree") == "/wt/a2",
          e702)
    check("I5: a dead retry keeps the first attempt's worktree from the result",
          e703["stage"] == "failed" and e703.get("worktree") == "/wt/a3", e703)

    # Final review m10: only a PR number is coerced to an int.
    check("m10: _parse_fields coerces only pr",
          state._parse_fields(["pr=861", "tree_id=0123", "reason=404", "branch=412"])
          == {"pr": 861, "tree_id": "0123", "reason": "404", "branch": "412"})

    # Final review m11: predicted files are repo-relative, or they silently miss a lane.
    run_n = state.new_run("r", "sweep", 1, [{"id": "801", "path": "todos/801-pending-p3-x.md", "priority": "p3"}],
                          ["801"])
    state.record_triage(run_n, [rec("801", ["./backend/plant_community_backend/settings.py",
                                            "/abs/elsewhere.py", "web/a.ts"])])
    t801 = run_n["todos"]["801"]["triage"]
    check("m11: a leading ./ is stripped, so the settings lane is found",
          t801["predicted_files"] == ["backend/plant_community_backend/settings.py", "web/a.ts"]
          and state.group.lanes_for(t801) == {"settings"}, t801)
    check("m11: an absolute path is dropped and noted on the record", t801.get("dropped_files") == ["/abs/elsewhere.py"],
          t801)

    # Final review m2: spec §5.2's clean check -- an unstaged change outside Land's paths refuses.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        (repo / "todos").mkdir()
        (repo / "a.py").write_text("x = 1\n")
        (repo / "todos" / "t.md").write_text("t\n")
        subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "-m", "init"], check=True)
        wt = Path(tmp) / "wt-clean"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-m2", str(wt)], check=True)
        (wt / "b.py").write_text("y = 2\n")
        subprocess.run(["git", "-C", str(wt), "add", "b.py"], check=True)
        staged = subprocess.run(["git", "-C", str(wt), "write-tree"], capture_output=True, text=True).stdout.strip()
        run_m2 = worktree_run("m2", "gm2", "worktree-m2", worktree=str(wt), tree_id=staged)
        path_m2, err_m2 = expect(lambda: state.ensure_worktree(run_m2, "gm2", Path(tmp) / "scratch"))
        check("m2: staged work alone is clean", err_m2 is None and path_m2 == str(wt), err_m2)
        (wt / "todos" / "t.md").write_text("edited by a resumed Land, not staged yet\n")
        path_m2, err_m2 = expect(lambda: state.ensure_worktree(run_m2, "gm2", Path(tmp) / "scratch"))
        check("m2: an unstaged edit under todos/ (Land's own path) is accepted", err_m2 is None, err_m2)
        (wt / "a.py").write_text("x = 'sed -i after verification'\n")
        check("m2: an unstaged edit to a tracked file outside Land's paths refuses",
              raises(lambda: state.ensure_worktree(run_m2, "gm2", Path(tmp) / "scratch"), RuntimeError))
        (wt / "untracked.log").write_text("test artifact\n")
        (wt / "a.py").write_text("x = 1\n")
        path_m2, err_m2 = expect(lambda: state.ensure_worktree(run_m2, "gm2", Path(tmp) / "scratch"))
        check("m2: an untracked test artifact does not count", err_m2 is None, err_m2)

    # PR #861 B-3 (engine backstop): Land never commits a force-staged ignored file. Only paths the
    # branch ADDED count, so a file already tracked at the base that matches an ignore rule passes.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        (repo / "backend").mkdir()
        (repo / ".gitignore").write_text("backend/.env\n*.log\n")
        (repo / "a.py").write_text("x = 1\n")
        (repo / "legacy.log").write_text("tracked before the ignore rule\n")
        subprocess.run(["git", "-C", str(repo), "add", ".gitignore", "a.py"], check=True)
        subprocess.run(["git", "-C", str(repo), "add", "-f", "legacy.log"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                        "-m", "base"], check=True)
        subprocess.run(["git", "-C", str(repo), "update-ref", "refs/remotes/origin/main", "HEAD"], check=True)
        wt = Path(tmp) / "wt-b3"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "-b", "worktree-b3", str(wt)], check=True)
        (wt / "b.py").write_text("y = 2\n")
        (wt / "legacy.log").write_text("edited, still tracked\n")
        subprocess.run(["git", "-C", str(wt), "add", "b.py", "legacy.log"], check=True)

        def b3_run():
            tree = subprocess.run(["git", "-C", str(wt), "write-tree"], capture_output=True, text=True).stdout.strip()
            return worktree_run("b3", "gb3", "worktree-b3", worktree=str(wt), tree_id=tree)

        path_b3, err_b3 = expect(lambda: state.ensure_worktree(b3_run(), "gb3", Path(tmp) / "scratch"))
        check("B-3: a normal staged change passes, even beside a base-tracked file matching an ignore rule",
              err_b3 is None and path_b3 == str(wt), err_b3)
        (wt / "backend").mkdir(exist_ok=True)
        (wt / "backend" / ".env").write_text("SECRET_KEY=fake-value-for-the-test\n")  # pragma: allowlist secret
        subprocess.run(["git", "-C", str(wt), "add", "-f", "backend/.env"], check=True)
        _, err_b3 = expect(lambda: state.ensure_worktree(b3_run(), "gb3", Path(tmp) / "scratch"))
        check("B-3: a force-staged backend/.env is refused, and the error names it",
              isinstance(err_b3, RuntimeError) and "backend/.env" in str(err_b3) and "legacy.log" not in str(err_b3),
              err_b3)
        subprocess.run(["git", "-C", str(repo), "update-ref", "-d", "refs/remotes/origin/main"], check=True)
        _, err_b3 = expect(lambda: state.ensure_worktree(b3_run(), "gb3", Path(tmp) / "scratch"))
        check("B-3: with no base to compare against, the check fails closed", isinstance(err_b3, RuntimeError), err_b3)

    # Todo 468 (slice B): ensure_worktree's re-add path and its staging backstop.
    def git_(repo, *args):
        return subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", *args],
                              capture_output=True, text=True, check=True).stdout.strip()

    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        (repo / ".gitignore").write_text("backend/.env\n*.log\n")
        (repo / ".worktreeinclude").write_text("# copied into every worktree\nbackend/.env\nweb/.env\n")
        (repo / "a.py").write_text("x = 1\n")
        (repo / "legacy.log").write_text("tracked before the ignore rule\n")
        git_(repo, "add", ".gitignore", ".worktreeinclude", "a.py")
        git_(repo, "add", "-f", "legacy.log")
        git_(repo, "commit", "-q", "-m", "base")
        bare = Path(tmp) / "origin.git"
        subprocess.run(["git", "init", "-q", "--bare", str(bare)], check=True)
        git_(repo, "remote", "add", "origin", str(bare))
        git_(repo, "push", "-q", "origin", "main")
        git_(repo, "fetch", "-q", "origin")
        git_(repo, "branch", "feat/468-b")
        git_(repo, "push", "-q", "origin", "feat/468-b")
        git_(repo, "fetch", "-q", "origin")

        # A failed tree check after a re-add leaves no new worktree behind.
        empty_tree = git_(repo, "hash-object", "-w", "-t", "tree", "/dev/null")  # a real tree, not the branch's
        run_t = worktree_run("t1", "gt1", "feat/468-b", worktree=str(Path(tmp) / "gone"), tree_id=empty_tree,
                             main_root=str(repo))
        _, err = expect(lambda: state.ensure_worktree(run_t, "gt1", Path(tmp) / "scratch"))
        check("468: a failed tree check after a re-add removes the new worktree again",
              isinstance(err, RuntimeError) and "lost its staged work" in str(err)
              and not (Path(tmp) / "scratch" / "gt1").exists()
              and str(Path(tmp) / "scratch" / "gt1") not in git_(repo, "worktree", "list"), err)

        # The local branch is gone but it was pushed: recover from origin/<branch>, with no upstream
        # written (the sandbox denies .git/config writes, so --track would fail there).
        git_(repo, "branch", "-D", "feat/468-b")
        run_o = worktree_run("o1", "go1", "feat/468-b", worktree=str(Path(tmp) / "gone"), main_root=str(repo))
        path_o, err = expect(lambda: state.ensure_worktree(run_o, "go1", Path(tmp) / "scratch"))
        upstream = subprocess.run(["git", "-C", str(repo), "config", "branch.feat/468-b.remote"],
                                  capture_output=True, text=True).stdout.strip()
        check("468: a pushed branch whose local ref is gone is recovered from origin/<branch>, untracked",
              err is None and path_o and git_(path_o, "rev-parse", "HEAD") == git_(repo, "rev-parse", "origin/feat/468-b")
              and upstream == "", err or upstream)

        # A worker that deletes the .env rule from .gitignore can `git add -A` backend/.env without -f.
        wt = Path(path_o)
        (wt / ".gitignore").write_text("*.log\n")
        (wt / "backend").mkdir()
        (wt / "backend" / ".env").write_text("SECRET_KEY=fake-value-for-the-test\n")  # pragma: allowlist secret
        git_(wt, "add", "-A")
        _, err = expect(lambda: state.ensure_worktree(run_o, "go1", Path(tmp) / "scratch"))
        check("468: a .worktreeinclude path the branch adds is refused even after a .gitignore edit",
              isinstance(err, RuntimeError) and "backend/.env" in str(err), err)
        git_(wt, "rm", "-q", "--cached", "backend/.env")
        git_(wt, "checkout", "--", ".gitignore")
        git_(wt, "add", ".gitignore")

        # A git mv of a tracked file onto an ignored path is refused with its real cause.
        git_(wt, "mv", "legacy.log", "moved.log")
        _, err = expect(lambda: state.ensure_worktree(run_o, "go1", Path(tmp) / "scratch"))
        check("468: a rename onto an ignored path is refused, naming the rename, not a force-stage",
              isinstance(err, RuntimeError) and "moved.log" in str(err) and "legacy.log" in str(err)
              and "force-staged" not in str(err), err)

    # Final review m4: a dependency cycle exits 2 with `state: dependency cycle: ...`, not a traceback.
    with tempfile.TemporaryDirectory() as tmp:
        run_c = ready_run([("901", ["c901.py"]), ("902", ["c902.py"])], workers=1)
        run_c["todos"]["901"]["dependencies"] = ["902"]
        run_c["todos"]["902"]["dependencies"] = ["901"]
        runfile = Path(tmp) / "run.json"
        state.save(run_c, runfile)
        script_dir = os.path.dirname(os.path.abspath(__file__))
        result = subprocess.run([sys.executable, os.path.join(script_dir, "state.py"), "group", str(runfile)],
                                capture_output=True, text=True)
        check("m4: a dependency cycle exits 2 with a state: message",
              result.returncode == 2 and result.stderr.startswith("state: dependency cycle")
              and "Traceback" not in result.stderr, (result.returncode, result.stderr[-300:]))

    # F6 (CLI): an out-of-range wave must exit 2 with a message, not an uncaught traceback.
    with tempfile.TemporaryDirectory() as tmp:
        run9 = ready_run([("z1", ["zz.py"])], workers=1)
        state.apply_grouping(run9)
        runfile = Path(tmp) / "run.json"
        state.save(run9, runfile)
        script_dir = os.path.dirname(os.path.abspath(__file__))
        result = subprocess.run([sys.executable, os.path.join(script_dir, "state.py"), "review-args", str(runfile),
                                  "--round", "1", "--wave", "9"], capture_output=True, text=True)
        check("review-args on an out-of-range wave exits 2, not a traceback", result.returncode == 2)
        check("the error is reported as 'state: <message>'", result.stderr.startswith("state: "))

    # todo 469: the pilot's 432 -- a worker blocks, the owner clears the blocker, the todo is re-briefed.
    run = ready_run([("432", ["backend/a.py"])], workers=1)
    state.apply_grouping(run)
    first = state.execute_args(run, 0, "/main")[0]
    state.ingest_execute(run, [{"group": first["group"], "ids": ["432"], "retried": False, "verdict": None,
                                "worker": worker(["432"], status="blocked") | {"blockers": "no backend/.env"}}])
    check("a blocked worker leaves the todo blocked", run["todos"]["432"]["stage"] == "blocked")
    state.transition(run, "432", "ready", reason="blocker cleared by #864")
    regrouped = state.apply_grouping(run)
    again, err = expect(lambda: state.execute_args(run, len(run["waves"]) - 1, "/main"))
    check("a reopened todo is re-briefed in a new group and wave",
          err is None and len(again) == 1 and again[0]["ids"] == ["432"] and again[0]["group"] != first["group"]
          and regrouped["waves"] == [[again[0]["group"]]], err or again)
    check("the re-brief keeps the blocked attempt's worktree findable",
          run["todos"]["432"]["previous"][0]["worktree"] == "/wt/g1", run["todos"]["432"].get("previous"))

    # Todo 468: wave N-1 is still in review or Land while wave N executes, so a worker in wave N
    # must not touch a lane wave N-1 holds -- until that wave has merged.
    def lane_run():
        rl = ready_run([("l1", ["backend/plant_community_backend/settings.py"]), ("l2", ["l2.py"])], workers=1)
        state.apply_grouping(rl)
        bl0 = state.execute_args(rl, 0, "/m")
        state.ingest_execute(rl, [{"group": bl0[0]["group"], "ids": ["l1"], "worker": worker(["l1"]),
                                   "verdict": verdict(["l1"]), "retried": False}])
        state.set_group(rl, bl0[0]["group"], "pr_open", pr=5)
        return rl, bl0[0]["group"]

    settings_doc = state.group.LANE_DOC["settings"]
    run_l, gl1 = lane_run()
    bl1, err = expect(lambda: state.execute_args(run_l, 1, "/m"))
    check("468: lanes_forbidden includes the lanes of the previous wave while it is not merged",
          err is None and bl1[0]["ids"] == ["l2"] and settings_doc in bl1[0]["lanes_forbidden"], err or bl1)
    run_l, gl1 = lane_run()
    state.set_group(run_l, gl1, "reviewed")
    state.set_group(run_l, gl1, "merged")
    bl1, err = expect(lambda: state.execute_args(run_l, 1, "/m"))
    check("468: a merged previous wave no longer forbids its lanes",
          err is None and settings_doc not in bl1[0]["lanes_forbidden"], err or bl1)

    # Todo 468: a member blocked by the owner after grouping (decide/set, not the gate) leaves its
    # group, and its in-group dependent is blocked with it instead of shipping without it.
    run_x = ready_run([("x402", ["xs.py", "x402.py"]), ("x403", ["xs.py", "x403.py"]),
                       ("x404", ["xs.py", "x404.py"])], workers=1)
    run_x["todos"]["x403"]["dependencies"] = ["x402"]
    state.apply_grouping(run_x)
    gx = run_x["todos"]["x402"]["group"]
    state.decide(run_x, "x402", "blocked", decision="Owner: not this sweep")
    bx, err = expect(lambda: state.execute_args(run_x, 0, "/m"))
    check("468: an owner-blocked member's in-group dependent is blocked, and only the rest is handed out",
          err is None and [b["ids"] for b in bx] == [["x404"]] and run_x["todos"]["x403"]["stage"] == "blocked"
          and run_x["todos"]["x403"]["reason"] == "dependency x402 blocked", err or (bx, run_x["todos"]["x403"]))
    check("468: the owner-blocked member and its dependent leave the group",
          "group" not in run_x["todos"]["x402"] and "group" not in run_x["todos"]["x403"]
          and run_x["groups"][gx]["ids"] == ["x404"], (run_x["todos"]["x402"], run_x["groups"][gx]))

    # PR #869 round 1: a retried member keeps its first attempt's `wave`; blocked by the owner after
    # regrouping, it must still leave its new group, and its in-group dependent must block with it.
    run_r2 = ready_run([("r101", ["rx.py", "r101.py"]), ("r102", ["rx.py", "r102.py"])], workers=1)
    run_r2["todos"]["r102"]["dependencies"] = ["r101"]
    state.apply_grouping(run_r2)
    br = state.execute_args(run_r2, 0, "/m")[0]
    state.ingest_execute(run_r2, [{"group": br["group"], "ids": br["ids"], "worker": None, "verdict": None,
                                   "retried": False, "worktree": "/wt/attempt1"}])
    for i in ("r101", "r102"):
        state.transition(run_r2, i, "ready")
    state.apply_grouping(run_r2)
    g_r2 = run_r2["todos"]["r101"]["group"]
    state.decide(run_r2, "r101", "blocked", decision="Owner: drop it")
    got, err = expect(lambda: state.execute_args(run_r2, len(run_r2["waves"]) - 1, "/m"))
    check("PR #869: a retried member blocked after regrouping leaves its group, and blocks its dependent",
          err is None and got == [] and run_r2["todos"]["r102"]["reason"] == "dependency r101 blocked"
          and "group" not in run_r2["todos"]["r101"] and run_r2["groups"][g_r2]["ids"] == [],
          err or (got, run_r2["todos"]["r101"], run_r2["groups"][g_r2]))

    # PR #869 round 1: a retried group is appended after the run's last wave, so it must not hold a lane
    # that wave holds (both e2e here), or two PRs hold one lane at once.
    run_e2 = ready_run([("e101", ["e101.py"]), ("e102", ["e102.py"])], workers=1)
    for i in ("e101", "e102"):
        run_e2["todos"][i]["triage"]["needs_e2e"] = True
    state.apply_grouping(run_e2)
    be = state.execute_args(run_e2, 0, "/m")[0]
    state.ingest_execute(run_e2, [{"group": be["group"], "ids": ["e101"], "worker": None, "verdict": None,
                                   "retried": False}])
    state.transition(run_e2, "e101", "ready")
    state.apply_grouping(run_e2)
    wave_e = {i: next(w for w, gids in enumerate(run_e2["waves"]) if run_e2["todos"][i]["group"] in gids)
              for i in ("e101", "e102")}
    check("PR #869: a regrouped todo is placed 2+ waves after the last wave's holder of its lane",
          wave_e["e101"] - wave_e["e102"] >= 2, (wave_e, run_e2["waves"]))

    # PR #869 round 1: a group holding a lane the previous, unmerged wave still holds is refused, not
    # briefed with that lane quietly dropped from lanes_forbidden.
    run_l, gl1 = lane_run()
    g_l2 = run_l["todos"]["l2"]["group"]
    run_l["groups"][g_l2]["lanes"] = ["settings"]
    check("PR #869: execute_args refuses a group holding a lane the previous wave still holds",
          raises(lambda: state.execute_args(run_l, 1, "/m")) and run_l["todos"]["l2"]["stage"] == "ready")

    # Todo 468: ingest_review takes a round only when it follows the group's review_round, so a stale
    # round-1 output re-ingested later cannot overwrite tree_id and verified_ac.
    run_g = ready_run([("rg", ["rg.py"])], workers=1)
    state.apply_grouping(run_g)
    bg = state.execute_args(run_g, 0, "/m")[0]
    state.ingest_execute(run_g, [{"group": bg["group"], "ids": ["rg"], "worker": worker(["rg"]),
                                  "verdict": verdict(["rg"]), "retried": False}])
    state.set_group(run_g, bg["group"], "pr_open", pr=7)
    clean = {"group": bg["group"], "ids": ["rg"], "findings": [], "blocking": [], "reviewers_ok": True,
             "repair": None, "verdict": None}
    check("468: a round-2 output before round 1 is refused", raises(lambda: ingest(run_g, [clean], 2)))
    ingest(run_g, [clean], 1)
    stale = dict(clean, blocking=[{"severity": "high", "file": "a.py", "line": 1, "summary": "old", "suggested_fix": ""}],
                 repair=worker(["rg"], tree="TSTALE"), verdict=verdict(["rg"], before="TSTALE", after="TSTALE"))
    check("468: a round-1 output re-ingested after round 1 is refused, and tree_id is untouched",
          raises(lambda: ingest(run_g, [stale], 1)) and run_g["todos"]["rg"]["tree_id"] == "T1",
          run_g["todos"]["rg"])
    ingest(run_g, [clean], 2)
    check("468: a round-2 output for a reviewed group is refused",
          run_g["todos"]["rg"]["stage"] == "reviewed" and raises(lambda: ingest(run_g, [clean], 2)))

    # Todo 468: the review-doc lane reaches the plan from the run file, and the brief names the doc.
    doc = "docs/reviews/2026-05-07-1641-full-review.md"
    todos_rv = [{"id": i, "path": f"todos/{i}-pending-p3-x.md", "priority": "p3", "source_review": doc}
                for i in ("rv1", "rv2")]
    run_rv = state.new_run("r", "sweep", 3, todos_rv, ["rv1", "rv2"])
    state.record_triage(run_rv, [rec("rv1", ["rv1.py"]), rec("rv2", ["rv2.py"])])
    state.accept_ready(run_rv)
    state.apply_grouping(run_rv)
    waves_rv = {i: next(w for w, gids in enumerate(run_rv["waves"]) if run_rv["todos"][i]["group"] in gids)
                for i in ("rv1", "rv2")}
    brv = state.execute_args(run_rv, 0, "/m")
    check("468: two todos from one review doc are planned two waves apart, and the brief names the doc",
          abs(waves_rv["rv1"] - waves_rv["rv2"]) >= 2 and any(doc in lane for lane in brv[0]["lanes_held"]),
          (run_rv["waves"], brv))

    residue_tests()
    bookkeeping_tests()
    regression_medium_tests()
    rename_quoting_test()
    reverify_tests()
    reverify_grouping_tests()
    runbook_tests()
    hardening_494_tests()
    worktree_528_tests()
    followups_529_tests()
    fixer_514_tests()
    hand_round_542_tests()
    todo_543_tests()
    todo_497_tests()
    todo_541_tests()
    todo_492_tests()
    todo_546_tests()
    print()
    if FAILURES:
        print(f"FAILED: {len(FAILURES)} check(s): {', '.join(FAILURES)}")
        return 1
    print("All checks passed.")
    return 0


def runbook_tests():
    """Todo 512: the completing-todos runbook steps that cost run 2026-10-01-0121 hand fixes."""
    skill = (Path(os.path.abspath(__file__)).parents[2] / ".claude" / "skills" / "completing-todos"
             / "SKILL.md").read_text()
    merges = [line for line in skill.splitlines() if "gh pr merge" in line]
    check("512: the runbook names how to arm auto-merge", bool(merges), merges)
    check("512: every `gh pr merge` in the runbook passes --repo, so gh never touches a sweep worktree",
          all("--repo" in line for line in merges), [line for line in merges if "--repo" not in line])
    stage_b = skill.split("## Stage B", 1)[1].split("\n2. ", 1)[0]
    check("512: Stage B step 1 says waves start at 0", "Waves start at 0" in stage_b, stage_b)
    # Todo 513 findings 13-15: two waves, so wave 1 exists and only the wave-ordering guard can refuse it.
    run = ready_run([("w1", ["w1.py"]), ("w2", ["w2.py"])], workers=1)
    state.apply_grouping(run)
    _, early = expect(lambda: state.execute_args(run, 1, "/m"))
    check("512: ... a fresh run has waves 0 and 1, and wave 1 waits for wave 0",
          len(run["waves"]) == 2 and isinstance(early, state.TransitionError)
          and "wave 0 has not finished executing" in str(early), (run["waves"], early))
    check("512: ... and wave 0 is a fresh run's first wave", expect(lambda: state.execute_args(run, 0, "/m"))[1] is None)
    merge_section = skill.split("## Merge confirmation", 1)[1].split("\n## ", 1)[0]
    check("512: Merge confirmation gives the wedged-CI recovery (an empty commit between ensure-worktree runs)",
          "--allow-empty" in merge_section and "ensure-worktree" in merge_section, merge_section)
    check("513: the wedged-CI recovery proves the commit is empty before and after it",
          "diff --cached --quiet HEAD" in merge_section and "HEAD~1^{tree}" in merge_section, merge_section)
    waiting = merge_section.split("**Waiting on an armed PR**", 1)[-1].split("\n\n", 1)[0]
    check("601: waiting on an armed PR reads mergeStateStatus and stops on DIRTY, not only on failed checks",
          "**Waiting on an armed PR**" in merge_section and "mergeStateStatus" in waiting
          and "DIRTY" in waiting and "as a stop" in waiting, waiting)
    dirty = merge_section.split("**An armed PR that goes `DIRTY`**", 1)[-1]
    order = ["sandbox off", "ensure-worktree", "merge --no-commit --no-ff origin/main", "--disable-auto",
             "merge --abort", "set-group $RUN G blocked", "pre-commit run --files",
             "add --", "annotate $RUN G --field tree_id=$(/usr/bin/git -C $WT write-tree)", "commit --no-edit",
             "ensure-worktree` again", "push origin <branch>", "autoMergeRequest"]
    found = [dirty.find(step) for step in order]
    check("601: the DIRTY recovery merges origin/main and records, commits, re-checks and pushes in order",
          "**An armed PR that goes `DIRTY`**" in merge_section and -1 not in found and found == sorted(found),
          list(zip(order, found)))
    check("601: ... with a merge commit, never a rebase plus force-push",
          "never a rebase plus force-push" in dirty and "no `--force`" in dirty, dirty)
    check("601: ... naming the mechanical conflicts, and stopping the group for the owner on any other",
          all(p in dirty for p in ("`todos/`", "`docs/LEARNINGS.md`", "`.secrets.baseline`", "`generated_at`",
                                   "line number", "stops the group for the owner", "set-group $RUN G blocked")),
          dirty)
    check("601: ... rebuilding a conflicted todo file from origin/main, never concatenating both sides",
          "rebuild from origin/main, never concatenate both sides" in dirty
          and "\"ours\" is the branch and \"theirs\" is origin/main" in " ".join(dirty.split())
          and "show origin/main:<main path>" in dirty and "re-apply this branch's own changes" in dirty
          and "keep both sides" not in dirty, dirty)
    check("601: ... disarming auto-merge before blocking the group on a non-mechanical conflict",
          "gh pr merge <n> --repo $GH_REPO --disable-auto" in dirty and "auto-merge disarmed" in dirty, dirty)
    check("601: ... stopping even a clean merge before it commits",
          "merge --no-commit --no-ff origin/main" in dirty and "stops even a clean merge" in dirty, dirty)
    flat = " ".join(dirty.split())
    check("616 #1/#5: the DIRTY merge commit skips kimi and records `kimi: skipped` (owner decision 2026-10-11)",
          "SKIP_KIMI_REVIEW=1 /usr/bin/git -C $WT commit --no-edit" in dirty and "`kimi: skipped`" in dirty
          and "fixer rewrote files" in flat and "A hook failure no fixer resolves stops the group" in flat, dirty)
    check("616 #2: step 4 runs every criterion's command and stops the group, never pushing, when a gate fails",
          "whose files the merge touched" not in flat and "so run them all" in flat
          and "If any gate fails" in flat and "never commit or push it" in flat, dirty)
    check("616 #4: a conflicted todo keeps the branch's side and reads origin/main at its pre-archive path, "
          "into a scratch file first",
          "show origin/main:<main path> > $TMPDIR/<name>.main" in dirty
          and "pre-archive `pending` name" in flat and "show origin/main:<path> > $WT/<path>" not in dirty, dirty)
    # Todo 637 #1: two placeholders, the branch side read from HEAD (stage :2 is at the completed name only when
    # git saw a rename) and the save checked, so an empty .branch copy never stands in for the branch's ticks.
    check("637 #1: the branch side is saved from HEAD at its own path and checked non-empty, never from :2:",
          "show HEAD:<branch path> > $TMPDIR/<name>.branch" in dirty and "test -s $TMPDIR/<name>.branch" in dirty
          and "show :2:<path>" not in dirty, dirty)
    check("637 #5: a fixer-only pre-commit rewrite in step 4 is staged and re-run, not a gate failure",
          "only rewrote a resolved file, which is not a failure" in flat and "run it again" in flat, dirty)
    check("637 #3: the recovery's kimi skip has a recorded home the wrap-up counts, and names the hand-resolved hunks",
          "--field kimi_recovery=skipped" in flat and "hunks resolved by hand" in flat
          and "`kimi_recovery=skipped`" in " ".join(skill.split("## Wrap-up", 1)[1].split()), dirty)
    sandbox_off = skill.split("**Sandbox-off steps**", 1)[1].split("\n## ", 1)[0]
    check("601: the DIRTY recovery merge is listed among the sandbox-off steps", "`DIRTY`" in sandbox_off,
          sandbox_off)
    step6 = skill.split("## Stage D", 1)[1].split("\n6. ", 1)[1].split("\n7. ", 1)[0]
    check("513: Stage D step 6 says what to do when a fixer aborts the Land commit",
          "fixer" in step6 and "diff --name-only" in step6 and "re-run step 1" in step6, step6)
    root = Path(os.path.abspath(__file__)).parents[2]
    gate = re.search(r"^GATE_TIMEOUT=(\d+)$", (root / "scripts" / "kimi-precommit.sh").read_text(), re.M)
    hooks = [h for entry in json.loads((root / ".claude" / "settings.json").read_text())["hooks"]["PreToolUse"]
             for h in entry["hooks"] if "kimi-review.sh" in h.get("command", "")]
    # Todo 514 F9: equality (300 == 300) is intended, not a margin. GATE_TIMEOUT is the pre-commit gate's
    # FLOOR since todo 735 (scripts/kimi-gate-lib.sh scales it with the diff to 450 s); the hook cannot follow
    # it past 300 s without editing .claude/settings.json, so the floor is what the two must agree on.
    check("513: the kimi-review PreToolUse hook's timeout is no shorter than the pre-commit gate's",
          bool(gate and hooks) and all(h.get("timeout", 0) >= int(gate.group(1)) for h in hooks), (gate, hooks))
    # Todo 735: the hook stops its own review (HOOK_TIMEOUT) BEFORE Claude Code's cap kills the hook, so it
    # can still log the skip and print NOT REVIEWED. Killed at the cap, it printed nothing and the commit went
    # ahead looking reviewed. Keep at least 15 s between the two for the record and the JSON.
    inner = re.search(r"^HOOK_TIMEOUT=(\d+)$", (root / ".claude" / "hooks" / "kimi-review.sh").read_text(), re.M)
    check("735: the hook's own review timeout leaves >= 15 s under its settings cap to report a skip",
          bool(inner and hooks) and all(h.get("timeout", 0) - int(inner.group(1)) >= 15 for h in hooks),
          (inner, hooks))


def residue_tests():
    """Todo 480, against a real git worktree: what a review leaves in the PR worktree stops the round."""
    with tempfile.TemporaryDirectory() as tmp:
        wt = Path(tmp) / "wt"
        wt.mkdir()

        def sh(*args):
            return subprocess.run(["git", "-C", str(wt), "-c", "user.email=t@t", "-c", "user.name=t", *args],
                                  check=True, capture_output=True, text=True).stdout

        subprocess.run(["git", "init", "-q", "-b", "main", str(wt)], check=True)
        (wt / "a.py").write_text("a = 1\n")
        (wt / "notes.txt").write_text("worker artifact\n")  # untracked before the review: the baseline keeps it
        sh("add", "a.py")
        sh("commit", "-q", "-m", "base")
        sh("update-ref", "refs/remotes/origin/main", "HEAD")
        (wt / "a.py").write_text("a = 2\n")
        sh("commit", "-q", "-am", "the PR")

        def pr_run():
            entry = {"stage": "pr_open", "group": "g1", "worktree": str(wt), "branch": "b", "pr": 900, "slot": 1,
                     "path": "todos/1-pending-p3-x.md", "triage": {"size": "s"}}
            return {"run_id": "r", "waves": [["g1"]], "groups": {"g1": {"ids": ["1"]}}, "todos": {"1": entry}}

        def result(round_no, **over):
            return {"group": "g1", "ids": ["1"], "findings": [], "blocking": [], "refuted": [], "reviewers_ok": True,
                    "residue": None, "repair": None, "verdict": None, **over}

        run = pr_run()
        items = state.review_args(run, 1, 0, run_file="/runs/r.json")
        base = run["todos"]["1"].get("review_baseline", {})
        check("480: review_args records the round's baseline (HEAD + what `git add -A` would take)",
              base.get("round") == 1 and base.get("head") == sh("rev-parse", "HEAD").strip()
              and list(base.get("files", {})) == ["notes.txt"], base)
        check("480: the PR record carries the exact residue command for the workflow's check",
              items[0]["residue_check"] == f"python3 {state.STATE_PY} residue /runs/r.json g1", items[0])
        check("480: an unchanged worktree has no residue", state.review_residue(run, "g1", 1) == [])

        # AC3: an unchanged worktree repairs normally.
        clean_run = copy.deepcopy(run)
        got = state.ingest_review(clean_run, [result(1, blocking=[{"severity": "high"}], residue=[],
                                                     repair=worker(["1"], tree="T5"),
                                                     verdict=verdict(["1"], before="T5", after="T5"))], 1)
        check("480 AC3: an unchanged worktree still repairs normally", got == {"g1": "repair-staged"}
              and "review_residue" not in clean_run["todos"]["1"], (got, clean_run["todos"]["1"]))

        # Todo 483: notes.txt was untracked when round 1 started (Land commits only the index). The repair
        # stages only what it changed; one that stages notes.txt too would put it in the PR, so it is refused.
        check("483: review_args lists the files that were untracked when the round started",
              items[0]["untracked_before"] == ["notes.txt"], items[0])
        repaired = {"blocking": [{"severity": "high"}], "residue": [], "repair": worker(["1"], tree="T5"),
                    "verdict": verdict(["1"], before="T5", after="T5")}
        (wt / "a.py").write_text("a = 5\n")
        sh("add", "a.py", "notes.txt")  # what `git add -A` would do
        swept = copy.deepcopy(run)
        got = state.ingest_review(swept, [result(1, **repaired)], 1)
        check("483 AC1: a repair that stages a file untracked before round 1 is refused, naming it, so it is "
              "never committed", got == {"g1": "blocked"} and "notes.txt" in swept["todos"]["1"]["reason"]
              and "stage only the paths it changed" in swept["todos"]["1"]["reason"]
              and "tree_id" not in swept["todos"]["1"], (got, swept["todos"]["1"]))
        sh("rm", "-q", "--cached", "notes.txt")
        only = copy.deepcopy(run)
        got = state.ingest_review(only, [result(1, **repaired)], 1)
        check("483: a repair that stages only the paths it changed is kept", got == {"g1": "repair-staged"}
              and only["todos"]["1"]["tree_id"] == "T5", (got, only["todos"]["1"]))
        sh("reset", "-q", "--", "a.py")
        (wt / "a.py").write_text("a = 2\n")
        missing = copy.deepcopy(run)
        got = state.ingest_review(missing, [result(1, blocking=[{"severity": "high"}], repair=worker(["1"], tree="T5"),
                                                   verdict=verdict(["1"], before="T5", after="T5"))], 1)
        check("480: a repair without the workflow's residue check fails closed",
              got == {"g1": "residue"} and missing["todos"]["1"].get("stage") == "pr_open", got)
        check("480: a clean no-repair round-1 ingest is clean",
              state.ingest_review(copy.deepcopy(run), [result(1)], 1) == {"g1": "clean"})

        # AC1: a file a reviewer creates or edits during round 1 stops the round, with the paths named.
        (wt / "probe.py").write_text("MUTANT\n")
        (wt / "scratch").mkdir()
        (wt / "scratch" / "x.py").write_text("probe\n")  # a new directory is named file by file
        (wt / "a.py").write_text("a = 3\n")
        (wt / "notes.txt").write_text("edited by a reviewer\n")
        want = ["a.py", "notes.txt", "probe.py", "scratch/x.py"]
        check("480 AC1: new, edited and already-untracked-then-edited files are all named",
              state.review_residue(run, "g1", 1) == want, state.review_residue(run, "g1", 1))
        runfile = Path(tmp) / "run.json"
        state.save(run, runfile)
        before = runfile.read_bytes()
        out = subprocess.run([sys.executable, state.STATE_PY, "residue", str(runfile), "g1"],
                             capture_output=True, text=True)
        check("480: `state.py residue` prints the paths as JSON and leaves the run file byte-identical",
              out.returncode == 0 and out.stdout.strip() == '{"changed": ["a.py", "notes.txt", "probe.py", "scratch/x.py"]}'
              and runfile.read_bytes() == before, (out.stdout, out.stderr))
        r1 = copy.deepcopy(run)
        got = state.ingest_review(r1, [result(1, blocking=[{"severity": "high"}], reviewers_ok=False,
                                              residue=["probe.py"])], 1)
        check("480 AC1: the workflow's residue report stops the round and the entries name every path",
              got == {"g1": "residue"} and r1["todos"]["1"]["review_residue"] == want
              and r1["todos"]["1"].get("review_round", 0) == 0 and "followups" not in r1["groups"]["g1"],
              r1["todos"]["1"])
        r1b = copy.deepcopy(run)
        got = state.ingest_review(r1b, [result(1, findings=[{"severity": "low", "file": "a.py", "line": 1,
                                                             "summary": "nit", "suggested_fix": ""}])], 1)
        check("480: with no repair, ingest compares in code even when the workflow reported nothing",
              got == {"g1": "residue"} and r1b["todos"]["1"]["review_residue"] == want
              and "followups" not in r1b["groups"]["g1"], r1b["todos"]["1"])
        held = {}
        items, err = expect(lambda: state.review_args(r1, 1, 0, held=held))
        check("480: a rerun keeps the round's baseline and holds the group back while the residue is still there",
              err is None and items == [] and held == {"g1": want} and r1["todos"]["1"]["review_baseline"] == base,
              (err, items, held))
        err = expect(lambda: state.review_args(copy.deepcopy(r1), 1, 0))[1]
        check("480: without `held` to report into, a held group raises rather than vanishing",
              isinstance(err, RuntimeError) and "probe.py" in str(err), err)
        wave = copy.deepcopy(r1)
        wave["waves"] = [["g1", "g2"]]
        wave["groups"]["g2"] = {"ids": ["2"]}
        wave["todos"]["2"] = pr_run()["todos"]["1"] | {"group": "g2", "pr": 901}
        held = {}
        items, err = expect(lambda: state.review_args(wave, 1, 0, held=held))
        check("480: a held group does not stall the rest of its wave",
              err is None and [i["group"] for i in items] == ["g2"] and list(held) == ["g1"], (err, items, held))
        wave_file = Path(tmp) / "wave.json"
        state.save(wave, wave_file)
        out = subprocess.run([sys.executable, state.STATE_PY, "review-args", str(wave_file), "--round", "1",
                              "--wave", "0"], capture_output=True, text=True)
        printed = json.loads(out.stdout or "{}")
        check("480: `review-args` prints the held groups under residue, with exit 0",
              out.returncode == 0 and [p["group"] for p in printed.get("prs", [])] == ["g2"]
              and printed.get("residue") == {"g1": want}, (out.stdout, out.stderr))

        # Put the worktree back: the rerun proceeds on the ORIGINAL baseline, which still holds notes.txt.
        (wt / "probe.py").unlink()
        (wt / "scratch" / "x.py").unlink()
        (wt / "scratch").rmdir()
        (wt / "a.py").write_text("a = 2\n")
        (wt / "notes.txt").write_text("worker artifact\n")
        items, err = expect(lambda: state.review_args(r1, 1, 0))
        check("480: once the paths are restored the rerun proceeds on the same baseline",
              err is None and len(items) == 1 and r1["todos"]["1"]["review_baseline"] == base, err)
        got = state.ingest_review(r1, [result(1)], 1)
        check("480: the rerun's clean ingest clears review_residue",
              got == {"g1": "clean"} and "review_residue" not in r1["todos"]["1"], r1["todos"]["1"])

        # AC2: the same check at the end of round 2, which never repairs.
        sh("update-ref", "refs/remotes/origin/b", "HEAD")  # the PR is pushed (todo 543: round 2 checks it)
        state.review_args(r1, 2, 0)
        check("480: round 2 takes its own baseline", r1["todos"]["1"]["review_baseline"]["round"] == 2)
        sh("commit", "-q", "--allow-empty", "-m", "a reviewer committed")
        r2 = copy.deepcopy(r1)
        got = state.ingest_review(r2, [result(2)], 2)
        check("480 AC2: residue at the end of round 2 stops it; the group is not reviewed",
              got == {"g1": "residue"} and r2["todos"]["1"]["stage"] == "pr_open"
              and any("HEAD moved" in p for p in r2["todos"]["1"]["review_residue"]), r2["todos"]["1"])
        sh("reset", "-q", "--soft", "HEAD~1")
        got = state.ingest_review(r1, [result(2)], 2)
        check("480 AC2: an unchanged worktree at the end of round 2 is clean",
              got == {"g1": "clean"} and r1["todos"]["1"]["stage"] == "reviewed", got)

        stale = pr_run()
        stale["todos"]["1"]["review_baseline"] = {"round": 1, "head": "H", "files": {}}
        check("480: a baseline from another round fails closed",
              state.review_residue(stale, "g1", 2) == ["no round-2 review baseline recorded; review-args takes it"])
        gone = pr_run()
        gone["todos"]["1"].update(worktree=str(Path(tmp) / "nope"), review_baseline=base)
        check("480: a git error is itself residue, never a pass",
              (state.review_residue(gone, "g1", 1) or [""])[0].startswith("residue check failed:"))


def pr_open_run(worktree="/wt/g1"):
    """One todo in one group, its PR open and due for round 1, baseline taken from clean_git."""
    entry = {"stage": "pr_open", "group": "g1", "worktree": worktree, "branch": "b", "pr": 900, "slot": 1,
             "path": "todos/1-pending-p3-x.md", "triage": {"size": "s"}}
    return {"run_id": "r", "waves": [["g1"]], "groups": {"g1": {"ids": ["1"]}}, "todos": {"1": entry}}


def review_result(**over):
    return {"group": "g1", "ids": ["1"], "findings": [], "blocking": [], "refuted": [], "reviewers_ok": True,
            "residue": None, "repair": None, "verdict": None, **over}


def regression_medium_tests():
    """Todo 617: a medium the reviewer flagged as a regression against origin/main blocks in round 2 and is never
    stored as a follow-up; a medium without the flag is a follow-up and the round is clean."""
    def medium(line, regression=None):
        f = {"severity": "medium", "file": "g.py", "line": line, "summary": "main flags it, the PR is quiet",
             "suggested_fix": ""}
        return f if regression is None else {**f, "regression": regression}

    run = pr_open_run()
    check("617: round 1 with only a plain medium is clean", ingest(run, [review_result(findings=[medium(1)])], 1)
          == {"g1": "clean"}, run["todos"]["1"])
    reg = dict(medium(7, True), also=[])
    got = ingest(run, [review_result(findings=[medium(7, True), medium(8, False)], blocking=[reg])], 2)
    entry = run["todos"]["1"]
    followups = run["groups"]["g1"]["followups"]
    check("617 AC2: round 2: a medium regression blocks the group (ingest-review -> blocked)",
          got == {"g1": "blocked"} and entry["stage"] == "blocked"
          and entry["reason"].startswith("1 blocking findings after round 2")
          and entry.get("blocked_by") == "review round 2", (got, entry))
    check("617 AC2: the medium regression is not stored as a follow-up; the unflagged mediums are",
          not any(line.startswith("medium: g.py:7 ") for line in followups)
          and any(line.startswith("medium: g.py:8 ") for line in followups)
          and any(line.startswith("medium: g.py:1 ") for line in followups), followups)
    run = pr_open_run()
    ingest(run, [review_result()], 1)
    got = ingest(run, [review_result(findings=[medium(9)])], 2)
    check("617 AC2: round 2 with only an unflagged medium is clean, the medium a follow-up",
          got == {"g1": "clean"} and run["todos"]["1"]["stage"] == "reviewed"
          and run["groups"]["g1"]["followups"] == ["medium: g.py:9 main flags it, the PR is quiet"], run)
    for round_no in (1, 2):
        run = pr_open_run()
        if round_no == 2:
            ingest(run, [review_result()], 1)
        dismissed = dict(medium(7, True), also=[], refutations=["no", "no"])
        got = ingest(run, [review_result(findings=[medium(7, True)], refuted=[dismissed])], round_no)
        check(f"617 repair: round {round_no}: a medium regression both refuters dismissed is clean, not held",
              got == {"g1": "clean"} and run["todos"]["1"]["stage"] == ("pr_open", "reviewed")[round_no - 1]
              and state._open_criticals(state._group_entries(run, "g1")) == [], (got, run["todos"]["1"]))
        check(f"617 review: round {round_no}: a dismissed medium regression is kept as an ordinary medium follow-up",
              any(line.startswith(f"medium: g.py:7 {state.REFUTED_REGRESSION_TAG} ")
                  for line in run["groups"]["g1"]["followups"]),
              run["groups"]["g1"].get("followups"))
    check("617 repair: a refuted line with no severity label still holds (fail closed); a labelled critical does",
          state._holds("g.py:7 x") and state._holds("critical: g.py:7 x")
          and not state._holds("medium: g.py:7 x") and not state._holds("high: g.py:7 x"))
    check("617 review: a labelled high never holds, even at a negative line or with no file:line",
          not state._holds("high: g.py:-1 x") and not state._holds("high: no location here")
          and state._holds("critical: no location here"))
    check("617: is_blocking is critical, high, or a medium with regression=True only",
          [state.is_blocking(f) for f in ({"severity": "critical"}, {"severity": "high"}, medium(1, True),
                                          medium(1), medium(1, False), {"severity": "low", "regression": True},
                                          medium(1, "yes"))] == [True, True, True, False, False, False, False])


def bookkeeping_tests():
    """Todos 473, 478 and 482: what the run file keeps about a review, and what `finish` may delete."""
    def finding(file, line=2, summary="nit", severity="low"):
        return {"severity": severity, "file": file, "line": line, "summary": summary, "suggested_fix": ""}

    # Todo 478: a reviewer's path in any form (worktree-absolute, the /private/tmp alias, ./) is one follow-up.
    run = pr_open_run(worktree="/tmp/sweep-wt/g1")
    forms = ["a.py", "./a.py", "/tmp/sweep-wt/g1/a.py", "/private/tmp/sweep-wt/g1/a.py"]
    ingest(run, [review_result(findings=[finding(f) for f in forms])], 1)
    check("478: follow-ups are path-normalised (absolute, /private alias and ./ forms are one location)",
          run["groups"]["g1"]["followups"] == ["low: a.py:2 nit"], run["groups"]["g1"])
    run = pr_open_run(worktree="/private/tmp/sweep-wt/g1")
    ingest(run, [review_result(refuted=[dict(finding("/tmp/sweep-wt/g1/b.py", 3, "maybe", "high"), also=["other"],
                                             refutations=["no", "no"])])], 1)
    check("478: a refuted record is path-normalised and keeps its also phrasings",
          run["todos"]["1"]["refuted"] == ["high: b.py:3 maybe | also: other"], run["todos"]["1"]["refuted"])

    # Todo 482: the same file:line dismissed in both rounds is one line, its phrasings merged.
    run = pr_open_run()
    first = dict(finding("c.py", 3, "the cache key drops the user", "high"), also=["keyed per site"],
                 refutations=["no", "no"])
    second = dict(finding("c.py", 3, "cache key ignores the user", "high"), also=["the cache key drops the user"],
                  refutations=["no", "no"])
    ingest(run, [review_result(refuted=[first])], 1)
    ingest(run, [review_result(refuted=[second, dict(finding("c.py", 30, "elsewhere", "high"), also=[],
                                                      refutations=["no", "no"])])], 2)
    check("482 AC2: the same file:line dismissed in both rounds is one refuted line, phrasings merged",
          run["todos"]["1"]["refuted"] == ["high: c.py:3 the cache key drops the user | also: keyed per site | "
                                           "cache key ignores the user", "high: c.py:30 elsewhere"],
          run["todos"]["1"]["refuted"])
    run = pr_open_run()
    crit = dict(finding("d.py", 4, "auth bypass", "critical"), also=[], refutations=["no", "no"])
    ingest(run, [review_result(refuted=[crit, dict(crit, summary="auth skipped", also=["auth bypass"])])], 1)
    check("482: one critical location phrased twice in a round counts once in the hold reason",
          run["todos"]["1"]["refuted"] == ["critical: d.py:4 auth bypass | also: auth skipped"]
          and "1 critical finding(s)" in run["todos"]["1"]["reason"], run["todos"]["1"])

    # Todo 478: the runbook's one rerun per round is counted in the run file, so it survives a resume.
    run = pr_open_run()
    first_rerun = ingest(run, [review_result(reviewers_ok=False)], 1)["g1"]
    counted = copy.deepcopy(run["todos"]["1"].get("review_reruns"))
    second_rerun = ingest(run, [review_result(reviewers_ok=False)], 1)["g1"]
    check("478: the first rerun in a round is a rerun, and the run file counts it",
          first_rerun == "rerun" and counted == {"1": 1}, (first_rerun, counted))
    check("478: the second rerun in the same round blocks the group, naming why",
          second_rerun == "blocked" and run["todos"]["1"]["stage"] == "blocked"
          and "review round 1 was incomplete twice" in run["todos"]["1"]["reason"], run["todos"]["1"])
    run = pr_open_run()
    once = ingest(run, [review_result(reviewers_ok=False)], 1)["g1"]
    ingest(run, [review_result()], 1)
    later = ingest(run, [review_result(reviewers_ok=False)], 2)["g1"]
    check("478: each round has its own rerun (round 1's does not count against round 2)",
          once == "rerun" and later == "rerun" and run["todos"]["1"]["review_reruns"] == {"1": 1, "2": 1},
          run["todos"]["1"])

    # Todo 482 AC3: `finish` keeps the run file while any group is held, since clear-hold needs it.
    with tempfile.TemporaryDirectory() as tmp:
        run = pr_open_run()
        ingest(run, [review_result(refuted=[crit])], 1)
        runfile = Path(tmp) / "run.json"
        state.save(run, runfile)
        out = subprocess.run([sys.executable, state.STATE_PY, "finish", str(runfile)], capture_output=True, text=True)
        check("482 AC3: finish refuses while a group is held, names it, and keeps the run file",
              out.returncode == 1 and "g1 held for the owner" in out.stderr and runfile.exists(),
              (out.returncode, out.stderr))
        run["todos"]["1"].update(reason="round-1 repair failed: no repair")
        state.save(run, runfile)
        out = subprocess.run([sys.executable, state.STATE_PY, "finish", str(runfile)], capture_output=True, text=True)
        check("482: finish still removes the run file when every todo is terminal and none is held",
              out.returncode == 0 and not runfile.exists(), (out.returncode, out.stdout, out.stderr))

    # Todo 647 #2/#3 (owner decision 2026-10-12): state.py, not the model reading the run file, reports the groups a
    # DIRTY recovery annotated kimi_recovery=skipped -- once per group -- and finish prints them before it deletes it.
    with tempfile.TemporaryDirectory() as tmp:
        run = {"run_id": "r", "groups": {"g1": {"ids": ["1", "2"]}, "g2": {"ids": ["3"]}, "g3": {"ids": ["4"]}},
               "todos": {"1": {"stage": "archived", "group": "g1"}, "2": {"stage": "archived", "group": "g1"},
                         "3": {"stage": "archived", "group": "g2"}, "4": {"stage": "blocked", "group": "g3"}}}
        state.annotate(run, "g1", kimi_recovery="skipped")
        state.annotate(run, "g3", kimi_recovery="skipped")
        _, err = expect(lambda: state.annotate(run, "g2", kimi_recovery="skiped"))
        check("647 #2: annotate refuses a kimi_recovery value other than `skipped` (a typo would under-report)",
              "kimi_recovery takes only `skipped`" in str(err) and "kimi_recovery" not in run["todos"]["3"], err)
        check("647 #2/#3: kimi_skipped_groups lists each annotated group once, however many todos it holds",
              state.kimi_skipped_groups(run) == ["g1", "g3"], state.kimi_skipped_groups(run))
        runfile = Path(tmp) / "run.json"
        state.save(run, runfile)
        out = subprocess.run([sys.executable, state.STATE_PY, "kimi-skipped", str(runfile)], capture_output=True,
                             text=True)
        check("647 #2/#3: `state.py kimi-skipped` prints the groups as JSON",
              out.returncode == 0 and json.loads(out.stdout) == ["g1", "g3"], (out.returncode, out.stdout, out.stderr))
        out = subprocess.run([sys.executable, state.STATE_PY, "finish", str(runfile)], capture_output=True, text=True)
        check("647 #2/#3: finish prints the kimi_recovery=skipped groups, then removes the run file",
              out.returncode == 0 and out.stdout.splitlines()[0] == "kimi_recovery=skipped: 2 group(s): g1, g3"
              and "run file removed" in out.stdout and not runfile.exists(), (out.returncode, out.stdout, out.stderr))
        state.save({"run_id": "r", "groups": {}, "todos": {"1": {"stage": "archived", "group": "g1"}}}, runfile)
        out = subprocess.run([sys.executable, state.STATE_PY, "finish", str(runfile)], capture_output=True, text=True)
        check("647 #2/#3: ... and says 0 when no group was annotated",
              out.returncode == 0 and out.stdout.splitlines()[0] == "kimi_recovery=skipped: 0 group(s)", out.stdout)

    # Todo 473: a todo that landed after a blocked attempt still lists that attempt's worktree.
    run = {"todos": {"1": {"stage": "archived", "worktree": "/wt/landed", "previous": [{"worktree": "/wt/blocked"}]},
                     "2": {"stage": "archived", "worktree": "/wt/only"},
                     "3": {"stage": "blocked", "worktree": "/wt/three", "previous": [{"worktree": "/wt/three-a"}]}}}
    check("473 AC1: the wrap-up lists a landed todo's earlier blocked worktree (not its removed own one)",
          state.recorded_worktrees(run) == {"1": ["/wt/blocked"], "3": ["/wt/three", "/wt/three-a"]},
          state.recorded_worktrees(run))


def rename_quoting_test():
    """Todo 477: the rename refusal names the paths as they are, not in git's C-quoted form."""
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "repo"

        def g(*args):
            return subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", *args],
                                  capture_output=True, text=True, check=True).stdout

        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        (repo / ".gitignore").write_text("*.log\n")
        source = 'odd\t"name".txt'
        (repo / source).write_text("tracked\n")
        g("add", ".gitignore", source)
        g("commit", "-q", "-m", "base")
        g("update-ref", "refs/remotes/origin/main", "HEAD")
        g("mv", source, "moved\there.log")
        err = expect(lambda: state._check_worktree("gq", str(repo), None))[1]
        check("477 AC4: the rename message prints the source and destination unquoted",
              isinstance(err, RuntimeError) and 'moved\there.log (renamed from odd\t"name".txt)' in str(err), err)


def reverify_tests():
    """Todo 492, against a real git worktree: an owner re-point and a verify-only reopen keep a blocked
    worker's staged work, and the brief tells the workflow to run only the verifier."""
    todo = ("---\nstatus: pending\nissue_id: \"7\"\n---\n\n# T\n\n## Acceptance Criteria\n\n"
            "- [ ] The code works. Pinned by tests.\n"
            "- [ ] A walkthrough from the owner's point of view: a test account\n"
            "      posts and it shows up.\n\n## Work Log\n")

    def git(*args):
        return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout

    def norm(text):
        return " ".join(state.todofile.CHECKBOX_RE.sub("", text, count=1).split())

    with tempfile.TemporaryDirectory() as tmp:
        repo, wt = Path(tmp) / "repo", Path(tmp) / "wt"
        git("init", "-q", "-b", "main", str(repo))
        (repo / "todos").mkdir()
        (repo / "todos" / "7-pending-p3-x.md").write_text(todo)
        (repo / "todos" / "6-pending-p3-other.md").write_text("---\nstatus: pending\n---\n")
        (repo / ".gitignore").write_text(".sweep-evidence/\n")
        git("-C", str(repo), "add", "-A")
        git("-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init")
        git("-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g1", str(wt))
        (wt / "a.py").write_text("x = 1\n")
        git("-C", str(wt), "add", "a.py")
        evidence = wt / ".sweep-evidence" / "g1"
        evidence.mkdir(parents=True)
        ac = [{"todo": "7", "index": 0, "text": "The code works. Pinned by tests.", "command": "pytest a",
               "evidence_path": ".sweep-evidence/g1/7-ac0.txt", "pass": True, "note": ""},
              {"todo": "7", "index": 1, "text": "A walkthrough from the owner's point of view: a test account "
               "posts and it shows up.", "command": "open the app", "evidence_path": ".sweep-evidence/g1/7-ac1.txt",
               "pass": False, "note": "owner-only"}]
        (evidence / "ac.json").write_text(json.dumps(ac))
        tree = git("-C", str(wt), "write-tree").strip()

        run = ready_run([("7", ["a.py"])], workers=1)
        state.apply_grouping(run)
        first = state.execute_args(run, 0, str(repo))[0]
        blocked = worker(["7"], tree=tree, status="blocked") | {"worktree": str(wt), "blockers": "owner walkthrough"}
        state.ingest_execute(run, [{"group": first["group"], "ids": ["7"], "retried": False, "verdict": None,
                                    "worker": blocked}])
        entry = run["todos"]["7"]
        check("492: a worker blocked on an owner-only criterion leaves its worktree on the entry",
              entry["stage"] == "blocked" and entry["worktree"] == str(wt), entry)

        decision = "walkthrough after deploy (2026-09-28)"

        def repoint(index=1, to="8", said=decision):
            return state.repoint(run, "7", index, to, said, "2026-09-28")

        check("492: a re-point to a todo that does not exist is refused", raises(repoint))
        (wt / "todos" / "8-pending-p2-walkthrough.md").write_text("---\nstatus: pending\n---\n")
        check("492: a re-point to a todo file that is not staged is refused", raises(repoint))
        git("-C", str(wt), "add", "todos/8-pending-p2-walkthrough.md")
        check("492: a re-point without the owner's decision is refused", raises(lambda: repoint(said=" ")))
        check("492: a re-point past the last criterion is refused", raises(lambda: repoint(index=2)))
        check("492: a re-point target that is not a todo number is refused", raises(lambda: repoint(to="../8")))
        check("492: a todo cannot be re-pointed to itself", raises(lambda: repoint(to="7")))
        checked = todo.replace("- [ ] The code works.", "- [x] The code works.")
        (wt / "todos" / "7-pending-p3-x.md").write_text(checked)
        check("492: re-pointing a checked criterion is refused, and leaves the file alone",
              raises(lambda: repoint(index=0)) and (wt / "todos" / "7-pending-p3-x.md").read_text() == checked)
        (wt / "todos" / "7-pending-p3-x.md").write_text(todo)
        good_ac = (evidence / "ac.json").read_text()
        (evidence / "ac.json").write_text(json.dumps(ac[:1]))
        check("492: a re-point refused on ac.json leaves the todo file alone",
              raises(repoint) and (wt / "todos" / "7-pending-p3-x.md").read_text() == todo)
        (evidence / "ac.json").write_text(good_ac)
        marker, err = expect(repoint)
        text = (wt / "todos" / "7-pending-p3-x.md").read_text()
        line = next((ln for ln in text.splitlines() if "walkthrough" in ln), "")
        check("492: the marker lands on the checkbox line, where the archive tripwire reads it",
              err is None and marker == "→ todo 8 (re-pointed 2026-09-28)" and line.startswith("- [ ]")
              and line.endswith(marker) and state.todofile.is_repoint(line), (err, line))
        base_boxes, now_boxes = state.todofile.ac_lines(todo), state.todofile.ac_lines(text)
        check("492: removing the marker gives back the merge-base criterion (verifier step 4)",
              norm(now_boxes[1][2]).replace(" " + (marker or "?"), "") == norm(base_boxes[1][2])
              and norm(now_boxes[0][2]) == norm(base_boxes[0][2]), now_boxes)
        staged = git("-C", str(wt), "diff", "--cached", "--name-only").split()
        unstaged = git("-C", str(wt), "diff", "--name-only").split()
        check("492: the re-point is staged, so the verifier's clean check holds",
              "todos/7-pending-p3-x.md" in staged and not unstaged, (staged, unstaged))
        ac_now = json.loads((evidence / "ac.json").read_text())
        check("492: ac.json's text follows the re-point, so flip-acs still matches the criterion",
              ac_now[1]["text"] == norm(now_boxes[1][2]) and ac_now[1]["pass"] is False and ac_now[0] == ac[0],
              ac_now)
        check("492: ... in the worker's re-point form, so the verifier cannot read it as owner-only",
              (ac_now[1]["command"], ac_now[1]["evidence_path"], ac_now[1]["note"]) == ("", "", "re-pointed"), ac_now)
        flipped, err = expect(lambda: land.flip_acs(wt, "todos/7-pending-p3-x.md", ac_now, [], "r", "2026-09-28"))
        check("492: flip-acs accepts the re-pointed ac.json and leaves the re-point open",
              err is None and flipped == ([], [0, 1])
              and (wt / "todos" / "7-pending-p3-x.md").read_text() == text, err or flipped)
        check("492: the re-point is recorded with the owner's decision",
              entry.get("repoints") == [{"index": 1, "to": "8", "marker": marker, "decision": decision}],
              entry.get("repoints"))
        _, err = expect(repoint)
        check("492: re-pointing the same criterion again changes nothing",
              err is None and (wt / "todos" / "7-pending-p3-x.md").read_text() == text
              and len(entry["repoints"]) == 1, err)
        (wt / "todos" / "9-pending-p2-other.md").write_text("---\nstatus: pending\n---\n")
        git("-C", str(wt), "add", "todos/9-pending-p2-other.md")
        check("492: a criterion already re-pointed elsewhere is refused", raises(lambda: repoint(to="9")))
        # Todo 494 F9: a file staged since the block that is not a re-point target now stops the re-verify,
        # so this check's stray target todo 9 is unstaged again (_reverify_tests_f9 pins the refusal).
        git("-C", str(wt), "rm", "-q", "--cached", "todos/9-pending-p2-other.md")
        (wt / "todos" / "9-pending-p2-other.md").unlink()
        check("492: a re-point to a todo already on the branch is refused (a stale copy of a done todo)",
              raises(lambda: state.repoint(run, "7", 0, "6", decision, "2026-09-28")))
        (wt / "todos" / "12-pending-p2-new.md").write_text("---\nstatus: pending\n---\n")
        git("-C", str(wt), "add", "todos/12-pending-p2-new.md")
        git("-C", str(repo), "checkout", "-q", "-b", "side")
        (repo / "todos" / "archive").mkdir()
        (repo / "todos" / "archive" / "12-completed-p3-old.md").write_text("done\n")
        git("-C", str(repo), "add", "-A")
        git("-C", str(repo), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "side")
        git("-C", str(repo), "update-ref", "refs/remotes/origin/main", "side")
        check("492: a re-point to a number origin/main already used is refused",
              raises(lambda: state.repoint(run, "7", 0, "12", decision, "2026-09-28")))
        git("-C", str(repo), "update-ref", "-d", "refs/remotes/origin/main")
        git("-C", str(wt), "rm", "-q", "--cached", "todos/12-pending-p2-new.md")
        (wt / "todos" / "12-pending-p2-new.md").unlink()

        def judged(how):
            """A one-todo attempt whose tree a verifier already judged, with its work fields and a real dir."""
            one = ready_run([("5", ["b.py"])], workers=1)
            state.apply_grouping(one)
            b = state.execute_args(one, 0, "/m")[0]
            staged = worker(["5"]) | {"worktree": tmp}
            if how == "retry worker":
                state.ingest_execute(one, [{"group": b["group"], "ids": ["5"], "retried": True, "verdict": None,
                                            "worker": staged | {"status": "blocked", "blockers": "owner-only"}}])
            else:
                state.ingest_execute(one, [{"group": b["group"], "ids": ["5"], "retried": False, "worker": staged,
                                            "verdict": verdict(["5"], result="fail")}])
                if how == "owner":
                    state.transition(one, "5", "blocked", reason="retried once already")
            return one

        failed = judged("failed")
        failed["todos"]["5"]["blocked_by"] = "worker"
        check("492: --reverify is refused for a todo that is not blocked, whatever else it carries",
              failed["todos"]["5"]["stage"] == "failed" and raises(lambda: state.reopen_reverify(failed, "5", "r")))
        owner = judged("owner")
        check("492: --reverify is refused for a tree a verifier rejected, blocked afterwards by the owner",
              owner["todos"]["5"]["stage"] == "blocked" and raises(lambda: state.reopen_reverify(owner, "5", "r")))
        retry = judged("retry worker")
        check("492: --reverify is refused when a retry worker blocked (its first tree was judged)",
              retry["todos"]["5"].get("blocked_by") == "retry worker"
              and raises(lambda: state.reopen_reverify(retry, "5", "r")), retry["todos"]["5"])
        gone = copy.deepcopy(run)
        gone["todos"]["7"]["worktree"] = str(Path(tmp) / "nope")
        check("492: --reverify is refused when the worktree is gone",
              raises(lambda: state.reopen_reverify(gone, "7", "r")))
        state.reopen_reverify(run, "7", "owner re-pointed the walkthrough to todo 8")
        check("492: a re-verified reopen keeps the worktree, branch, evidence and re-points",
              entry["stage"] == "ready" and entry.get("reverify") is True and entry.get("worktree") == str(wt)
              and entry.get("branch") == "worktree-g1" and entry.get("ac_file") == ".sweep-evidence/g1/ac.json"
              and len(entry.get("repoints", [])) == 1 and entry["previous"][-1]["worktree"] == str(wt)
              and "group" not in entry, entry)
        state.apply_grouping(run)
        briefs, err = expect(lambda: state.execute_args(run, len(run["waves"]) - 1, str(repo)))
        now_tree = git("-C", str(wt), "write-tree").strip()
        brief = (briefs or [{}])[0]
        check("492: the brief asks to re-verify that worktree at its current tree",
              err is None and now_tree != tree and entry.get("tree_id") == now_tree
              and brief.get("reverify") == {"worktree": str(wt), "branch": "worktree-g1", "tree_id": now_tree,
                                            "ac_file": ".sweep-evidence/g1/ac.json"}, err or brief)
        check("492: the brief lists the re-point for the verifier",
              brief.get("repoints") == {"7": [{"index": 1, "to": "8", "marker": marker}]}, brief.get("repoints"))
        check("492: the reverify mark is spent once briefed",
              "reverify" not in entry and entry["stage"] == "executing", entry)
        check("492: a re-point after execute-args is refused (the brief holds the tree)", raises(repoint))
        rv_worker = {"ids": ["7"], "status": "staged", **brief["reverify"], "files_changed": [], "tests_run": [],
                     "blockers": "", "discoveries": "", "summary": "re-verify"}
        ok = verdict(["7"], before=now_tree, after=now_tree) | {"ac": [
            {"todo": "7", "index": 0, "verified": True, "note": "ok"},
            {"todo": "7", "index": 1, "verified": True, "note": "re-pointed"}]}
        state.ingest_execute(run, [{"group": brief["group"], "ids": ["7"], "retried": False, "worker": rv_worker,
                                    "verdict": ok}])
        check("492: a passing re-verify makes the todo verified", entry["stage"] == "verified", entry)
        path, err = expect(lambda: state.ensure_worktree(run, brief["group"], Path(tmp) / "scratch"))
        check("492: Land's ensure-worktree accepts the re-verified tree", path == str(wt), err)
        check("492: the re-verify brief keeps the first attempt's evidence dir",
              brief.get("evidence_dir") == ".sweep-evidence/g1", brief.get("evidence_dir"))
        state.set_group(run, brief["group"], "pr_open", pr=900)
        items, err = expect(lambda: state.review_args(run, 1, len(run["waves"]) - 1,
                                                      git=lambda repo, *a: "a.py\0" if a[0] == "diff" else ""))
        check("492: review-args gives a repair the re-point and the first attempt's evidence dir",
              err is None and len(items) == 1
              and items[0].get("repoints") == {"7": [{"index": 1, "to": "8", "marker": marker}]}
              and items[0].get("evidence_dir") == ".sweep-evidence/g1", err or items)

        mixed = ready_run([("m1", ["shared.py"]), ("m2", ["shared.py"])], workers=1)
        state.apply_grouping(mixed)
        mixed["todos"]["m1"].update(reverify=True, worktree=str(wt))
        check("492: a re-verified todo grouped with other work is refused, before anything changes",
              raises(lambda: state.execute_args(mixed, 0, "/m"))
              and all(e["stage"] == "ready" for e in mixed["todos"].values()))


def reverify_grouping_tests():
    """Todo 492, PR #885 rounds 1-2: Land commits a worktree's whole index, so only a worktree no other todo
    ever held is re-verified in place; its group and wave are its own, first; and an abandoned re-verify
    leaves no flag behind."""
    def fake_git(repo, *args):
        # Todo 494 F9: execute-args now diffs the blocked tree against the new one; nothing changed here.
        return "" if args[0] == "diff-tree" else "TREE\n"

    def blocked_pair(shared):
        run = ready_run([("7", ["scripts/a.py"]), ("17", ["scripts/a.py"])])
        state.apply_grouping(run)
        brief = state.execute_args(run, 0, "/m")[0]
        state.ingest_execute(run, [{"group": brief["group"], "ids": brief["ids"], "retried": False, "verdict": None,
                                    "worker": worker(brief["ids"], status="blocked")
                                    | {"worktree": shared, "blockers": "owner-only"}}])
        return run

    with tempfile.TemporaryDirectory() as shared:
        run = blocked_pair(shared)
        overwritten = copy.deepcopy(run)
        overwritten["todos"]["17"]["worktree"] = str(Path(shared) / "retry")  # a retry's ingest overwrote it
        check("492: a re-verify of a multi-todo attempt is refused, even once the mate's record moved on",
              raises(lambda: state.reopen_reverify(overwritten, "7", "r"))
              and overwritten["todos"]["7"]["stage"] == "blocked")
        run["groups"][run["todos"]["7"]["group"]]["ids"] = ["7"]  # past the group record: the worktree check
        check("492: a re-verify of a worktree that also holds another todo's work is refused",
              raises(lambda: state.reopen_reverify(run, "7", "r")) and run["todos"]["7"]["stage"] == "blocked")
        state.transition(run, "17", "ready", reason="plain reopen")
        check("492: ... still refused once that todo was reopened the plain way (its work is still staged)",
              run["todos"]["17"]["previous"][-1]["worktree"] == shared
              and raises(lambda: state.reopen_reverify(run, "7", "r")))
        sneaky = blocked_pair(shared)
        sneaky["groups"][sneaky["todos"]["7"]["group"]]["ids"] = ["7"]
        sneaky["todos"]["17"]["worktree"] = str(Path(shared) / "elsewhere")
        state.reopen_reverify(sneaky, "7", "r")
        sneaky["todos"]["17"]["worktree"] = shared
        state.transition(sneaky, "17", "ready", reason="plain reopen")
        state.apply_grouping(sneaky)
        wave7 = next(w for w, gids in enumerate(sneaky["waves"]) if sneaky["todos"]["7"]["group"] in gids)
        check("492: execute-args checks the worktree again before briefing a re-verify",
              raises(lambda: state.execute_args(sneaky, wave7, "/m", git=fake_git))
              and sneaky["todos"]["7"]["stage"] == "ready")

    with tempfile.TemporaryDirectory() as alone:
        run = ready_run([("7", ["scripts/a.py"]), ("8", ["scripts/c.py"]), ("9", ["scripts/b.py"])])
        run["todos"]["8"]["dependencies"] = ["7"]
        for entry in run["todos"].values():
            entry["triage"]["size"] = "xs"  # xs todos in one directory are what grouping bundles
        state.transition(run, "9", "blocked", reason="held back for this test")
        state.apply_grouping(run)
        brief = next(b for b in state.execute_args(run, 0, "/m") if "7" in b["ids"])
        state.ingest_execute(run, [{"group": brief["group"], "ids": ["7"], "retried": False, "verdict": None,
                                    "worker": worker(["7"], status="blocked")
                                    | {"worktree": alone, "blockers": "owner-only"}}])
        wave8 = next(w for w, gids in enumerate(run["waves"]) if run["todos"]["8"].get("group") in gids)
        state.execute_args(run, wave8, "/m")
        check("492: the dependent is blocked with its dependency", run["todos"]["8"]["stage"] == "blocked",
              run["todos"]["8"])
        state.reopen_reverify(run, "7", "owner re-pointed 7")
        state.transition(run, "8", "ready", reason="7 reopened")
        state.transition(run, "9", "ready", reason="back")
        snapshot = copy.deepcopy(run)
        new = state.apply_grouping(run)["waves"]
        g7, g8, g9 = (run["todos"][i]["group"] for i in ("7", "8", "9"))
        check("492: a re-verified todo is its own group, in the first new wave, never bundled",
              new[0] == [g7] and run["groups"][g7]["ids"] == ["7"] and g9 != g7, (new, run["groups"]))
        w7 = run["waves"].index(new[0])
        briefs7, err = expect(lambda: state.execute_args(run, w7, "/m", git=fake_git))
        check("492: the re-verify wave is briefed first", err is None and briefs7[0]["ids"] == ["7"], err)
        state.ingest_execute(run, [{"group": g7, "ids": ["7"], "retried": False,
                                    "worker": worker(["7"], tree="TREE") | {"worktree": alone},
                                    "verdict": verdict(["7"], before="TREE", after="TREE")}])
        w8 = next(w for w, gids in enumerate(run["waves"]) if g8 in gids)
        _, err = expect(lambda: state.execute_args(run, w8, "/m"))
        check("492: its dependent waits for it to merge instead of stalling the run",
              isinstance(err, state.TransitionError) and "not merged" in str(err), err)
        for stage in ("pr_open", "reviewed", "merged"):
            state.set_group(run, g7, stage, **({"pr": 901} if stage == "pr_open" else {}))
        briefs8, err = expect(lambda: state.execute_args(run, w8, "/m"))
        check("492: ... and runs once it has merged", err is None and any("8" in b["ids"] for b in briefs8), err)

        dropped = snapshot
        dropped["todos"]["7"]["repoints"] = [{"index": 0, "to": "8", "marker": "m", "decision": "d"}]
        state.transition(dropped, "7", "blocked", reason="owner changed their mind")
        state.transition(dropped, "7", "ready", reason="redo it with a fresh worker")
        entry = dropped["todos"]["7"]
        check("492: a plain reopen after a re-verify leaves no reverify flag or re-points behind",
              "reverify" not in entry and "worktree" not in entry and "repoints" not in entry, entry)
        for i in ("8", "9"):
            state.transition(dropped, i, "blocked", reason="held back again")
        state.apply_grouping(dropped)
        briefs, err = expect(lambda: state.execute_args(dropped, len(dropped["waves"]) - 1, "/m"))
        check("492: ... so the fresh attempt is briefed for a worker",
              err is None and briefs[0]["ids"] == ["7"] and briefs[0]["reverify"] is None, err or briefs)


def mutant(old, new):
    """state.py with one exact replacement, loaded as its own module (todo 494 F17): a check run on it shows the
    test FAILS once the guard it names is removed. Mirrors `mutate` in test_workflows.js."""
    src = Path(state.STATE_PY).read_text()
    if src.count(old) != 1:
        raise AssertionError(f"mutation anchor not found once: {old!r}")
    mod = types.ModuleType("state_mutant")
    mod.__file__ = state.STATE_PY
    exec(compile(src.replace(old, new), state.STATE_PY, "exec"), mod.__dict__)
    return mod


def both(label, case, old, new):
    """Run `case(state)` (must be True) and `case(mutant)` (must be False): the test pins its guard."""
    real, err = expect(lambda: case(state))
    check(f"{label}", real is True, err or real)
    bad, err = expect(lambda: case(mutant(old, new)))
    check(f"{label} -- and fails with the guard removed", bad is False, err or bad)


SAMPLE_TODO = ("---\nstatus: pending\nissue_id: \"7\"\n---\n\n# T\n\n## Acceptance Criteria\n\n"
               "- [ ] The code works. Pinned by tests.\n"
               "- [ ] A walkthrough from the owner's point of view: a test account\n"
               "      posts and it shows up.\n\n## Work Log\n")


def _g(*args):
    return subprocess.run(["git", "-c", "user.email=t@t", "-c", "user.name=t", *args], check=True,
                          capture_output=True, text=True).stdout


def blocked_world(tmp, ac_extra=()):
    """A repo whose origin/main has todo 7, and a worktree where todo 7's first worker staged a.py and its
    evidence, then blocked on criterion 1 (todo 492's case). Returns (run, repo, wt)."""
    tmp = Path(tmp)
    repo, wt = tmp / "repo", tmp / "wt"
    _g("init", "-q", "-b", "main", str(repo))
    (repo / "todos").mkdir()
    (repo / "todos" / "7-pending-p3-x.md").write_text(SAMPLE_TODO)
    (repo / ".gitignore").write_text(".sweep-evidence/\n")
    _g("-C", str(repo), "add", "-A")
    _g("-C", str(repo), "commit", "-q", "-m", "init")
    _g("-C", str(repo), "update-ref", "refs/remotes/origin/main", "HEAD")
    _g("-C", str(repo), "worktree", "add", "-q", "-b", "worktree-g1", str(wt))
    (wt / "a.py").write_text("x = 1\n")
    _g("-C", str(wt), "add", "a.py")
    (wt / ".sweep-evidence" / "g1").mkdir(parents=True)
    ac = [{"todo": "7", "index": 0, "text": "The code works. Pinned by tests.", "command": "pytest a",
           "evidence_path": ".sweep-evidence/g1/7-ac0.txt", "pass": True, "note": ""},
          {"todo": "7", "index": 1, "text": "A walkthrough from the owner's point of view: a test account posts and "
           "it shows up.", "command": "", "evidence_path": "", "pass": False, "note": "owner-only"}, *ac_extra]
    (wt / ".sweep-evidence" / "g1" / "ac.json").write_text(json.dumps(ac))
    tree = _g("-C", str(wt), "write-tree").strip()
    run = ready_run([("7", ["a.py"])], workers=1)
    state.apply_grouping(run)
    first = state.execute_args(run, 0, str(repo))[0]
    state.ingest_execute(run, [{"group": first["group"], "ids": ["7"], "retried": False, "verdict": None,
                                "worker": worker(["7"], tree=tree, status="blocked")
                                | {"worktree": str(wt), "blockers": "owner walkthrough"}}])
    return run, repo, wt


def add_target(wt, name="8-pending-p2-walkthrough.md"):
    (Path(wt) / "todos" / name).write_text("---\nstatus: pending\n---\n")
    _g("-C", str(wt), "add", f"todos/{name}")


def hardening_494_tests():
    """Todo 494: owner re-points and the verify-only reopen, hardened. Each F17 gap is run against state.py
    and against a copy with its guard removed."""
    decision = "walkthrough after deploy (2026-10-10)"

    # F1: the verifier's step 4 in code.
    base = SAMPLE_TODO
    marker = "→ todo 8 (re-pointed 2026-10-10)"
    first_line = "- [ ] A walkthrough from the owner's point of view: a test account"
    pointed = base.replace(first_line, f"{first_line} {marker}")
    listed = [{"index": 1, "to": "8", "marker": marker}]
    check("494 F1: unchanged criteria pass", state.criteria_problem(base, base) is None)
    check("494 F1: an edited criterion is refused",
          state.criteria_problem(base, base.replace("Pinned by tests.", "Pinned.")) == "criterion 0 was edited")
    check("494 F1: a dropped criterion is refused",
          "2 criteria at the merge-base, 1 now" == state.criteria_problem(
              base, base.replace("- [ ] The code works. Pinned by tests.\n", "")))
    flipped = base.replace("- [ ] The code works.", "- [x] The code works.")
    check("494 F1: a flipped box is refused before Land, and ignored after it",
          state.criteria_problem(base, flipped) == "criterion 0's box changed"
          and state.criteria_problem(base, flipped, ignore_boxes=True) is None)
    check("494 F1: a listed re-point marker is the one allowed change",
          state.criteria_problem(base, pointed, listed) is None)
    check("494 F1: an unlisted re-point marker is an edit (what the archive tripwire cannot tell)",
          state.criteria_problem(base, pointed) == "criterion 1 was edited")
    check("494 F1/F6: the marker twice is an edit",
          state.criteria_problem(base, pointed.replace(marker, f"{marker} {marker}"), listed)
          == "criterion 1 was edited")
    check("494 F1: a listed marker on a different index does not excuse the edit",
          state.criteria_problem(base, pointed, [{**listed[0], "index": 0}]) == "criterion 1 was edited")

    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        check("494 F1: git_criteria reads the merge-base and the worktree file (clean)",
              state.execute_criteria(run, "7", str(wt)) is None)
        (wt / "todos" / "7-pending-p3-x.md").write_text(base.replace("Pinned by tests.", "Pinned."))
        check("494 F1: git_criteria catches an edited criterion in the worktree",
              state.execute_criteria(run, "7", str(wt)) == "criterion 0 was edited")
        check("494 F1: an unreadable merge-base fails closed",
              "could not read" in (state.execute_criteria(run, "7", str(Path(tmp) / "nope")) or ""))
        # The CLI wires the check in: an edited criterion fails the todo at ingest-execute.
        run2 = ready_run([("7", ["a.py"])], workers=1)
        state.apply_grouping(run2)
        b = state.execute_args(run2, 0, str(repo))[0]
        tree = _g("-C", str(wt), "write-tree").strip()
        out = Path(tmp) / "out.json"
        out.write_text(json.dumps({"results": [{"group": b["group"], "ids": ["7"], "retried": False,
                                                "worker": worker(["7"], tree=tree) | {"worktree": str(wt)},
                                                "verdict": verdict(["7"], before=tree, after=tree)}]}))
        runfile = Path(tmp) / "run.json"

        def cli_fails_edit(st):
            state.save(run2, runfile)
            rc = st.main(["ingest-execute", str(runfile), "--output", str(out)])
            entry = state.load(runfile)["todos"]["7"]
            return rc == 0 and entry["stage"] == "failed" and "acceptance criteria were edited" in entry["reason"]
        both("494 F1: ingest-execute (the CLI) fails a todo whose criteria the worker edited", cli_fails_edit,
             "criteria=execute_criteria", "criteria=None")
        (wt / "todos" / "7-pending-p3-x.md").write_text(base)

        # Todo 658: the CLI reads the worker's ac.json, so a criterion its own run did not pass fails at
        # ingest instead of blocking at Land; the external criterion (no command, pass false) does not.
        acp = wt / ".sweep-evidence" / "g1" / "ac.json"
        acp.parent.mkdir(parents=True, exist_ok=True)

        def write_ac(passed):
            acp.write_text(json.dumps([
                {"todo": "7", "index": 0, "text": "The code works. Pinned by tests.", "command": "pytest a",
                 "evidence_path": ".sweep-evidence/g1/7-ac0.txt", "pass": passed},
                {"todo": "7", "index": 1, "text": "A walkthrough", "command": "", "evidence_path": "",
                 "pass": False}]))

        def cli_stage(st, passed):
            write_ac(passed)
            state.save(run2, runfile)
            rc = st.main(["ingest-execute", str(runfile), "--output", str(out)])
            return rc, state.load(runfile)["todos"]["7"]

        def cli_fails_unpassed(st):
            rc, entry = cli_stage(st, False)
            return rc == 0 and entry["stage"] == "failed" and "worker evidence incomplete" in entry["reason"] \
                and "criterion 0" in entry["reason"]
        both("658: ingest-execute (the CLI) fails a todo whose worker's own run did not pass a criterion",
             cli_fails_unpassed, "worker_ac=worker_ac_problem", "worker_ac=None")
        rc, entry = cli_stage(state, True)
        check("658: the same todo with the worker's pass (and an external criterion) is verified",
              rc == 0 and entry["stage"] == "verified", (rc, entry.get("stage"), entry.get("reason")))
        acp.unlink()
        state.save(run2, runfile)
        state.main(["ingest-execute", str(runfile), "--output", str(out)])
        entry = state.load(runfile)["todos"]["7"]
        check("658: a missing ac.json fails closed at ingest",
              entry["stage"] == "failed" and "could not read the worker's ac.json" in entry["reason"],
              (entry.get("stage"), entry.get("reason")))

    # PR #982 round 2: one worktree per group, so one todo's edited criteria fail every todo of the group.
    def group_fails_together(st):
        run_g = ready_run([("1", ["a.py"]), ("2", ["a.py"])], workers=1)
        st.apply_grouping(run_g)
        bg = st.execute_args(run_g, 0, "/m")[0]
        st.ingest_execute(run_g, [{"group": bg["group"], "ids": ["1", "2"], "retried": False,
                                   "worker": worker(["1", "2"]), "verdict": verdict(["1", "2"]) | {"ac": [
                                       {"todo": i, "index": 0, "verified": True, "note": "n"} for i in ("1", "2")]}}],
                          criteria=lambda r, i, w: "criterion 0 was edited" if i == "2" else None)
        t = run_g["todos"]
        return (bg["ids"] == ["1", "2"] and t["1"]["stage"] == t["2"]["stage"] == "failed"
                and all("todo 2: criterion 0 was edited" in t[i]["reason"] for i in ("1", "2")))
    both("PR #982: an edited criterion on one todo fails its group-mates too", group_fails_together,
         "if criteria and trusted", "if False and trusted")

    # Todo 658: the run 2026-10-18-0439 case. The worker ran out of time on the full suite (`pass: false`),
    # the verifier's own run passed every criterion; that group must fail here, not block at Land.
    def entries(passed):
        return [{"todo": i, "index": 0, "command": "pytest", "pass": passed if i == "2" else True}
                for i in ("1", "2")]
    check("658: a criterion the worker ran and did not pass is a problem",
          "todo 2 criterion 0" in (state.unpassed_criterion(worker(["1", "2"]), entries(False)) or ""))
    check("658: every worker pass is no problem", state.unpassed_criterion(worker(["1", "2"]), entries(True)) is None)
    check("658: re-pointed, owner-confirmed and external entries (no command, pass false) are no problem",
          state.unpassed_criterion(worker(["1"]), [{"todo": "1", "index": 0, "command": "", "pass": False,
                                                    "note": "re-pointed"}]) is None)
    check("658: another group's entry is ignored",
          state.unpassed_criterion(worker(["1"]), [{"todo": "9", "index": 0, "command": "x", "pass": False}]) is None)

    def unpassed_fails_group(st):
        run_u = ready_run([("1", ["a.py"]), ("2", ["a.py"])], workers=1)
        st.apply_grouping(run_u)
        bg = st.execute_args(run_u, 0, "/m")[0]
        st.ingest_execute(run_u, [{"group": bg["group"], "ids": ["1", "2"], "retried": False,
                                   "worker": worker(["1", "2"]), "verdict": verdict(["1", "2"]) | {"ac": [
                                       {"todo": i, "index": 0, "verified": True, "note": "my run: exit 0"}
                                       for i in ("1", "2")]}}],
                          worker_ac=lambda w: st.unpassed_criterion(w, entries(False)))
        t = run_u["todos"]
        return (t["1"]["stage"] == t["2"]["stage"] == "failed"
                and all("worker evidence incomplete: todo 2 criterion 0" in t[i]["reason"] for i in ("1", "2")))
    both("658: a verifier-verified criterion the worker did not pass fails the group at ingest", unpassed_fails_group,
         "elif unpassed:", "elif False:")

    # F1 in review: a kept round-1 repair whose criteria changed blocks the group.
    run = pr_open_run()
    res = ingest(run, [review_result(blocking=[{"severity": "high", "file": "a.py", "line": 1, "summary": "b"}],
                                     repair=worker(["1"], tree="T2"), verdict=verdict(["1"], "T2", "T2"),
                                     residue=[])], 1)
    run_e = pr_open_run()
    for _, entry in state._group_entries(run_e, "g1"):
        entry["review_baseline"] = {"round": 1, "head": "H", "files": {}}
    res_e = state.ingest_review(run_e, [review_result(blocking=[{"severity": "high", "file": "a.py", "line": 1,
                                                                 "summary": "b"}],
                                                      repair=worker(["1"], tree="T2"), residue=[],
                                                      verdict=verdict(["1"], "T2", "T2"))], 1,
                                git=clean_git, criteria=lambda r, i, w: "criterion 0 was edited")
    check("494 F1: a round-1 repair that edits a criterion blocks the group (and passes without the check)",
          res == {"g1": "repair-staged"} and res_e == {"g1": "blocked"}
          and "acceptance criteria were edited: todo 1: criterion 0" in run_e["todos"]["1"]["reason"],
          (res, res_e, run_e["todos"]["1"].get("reason")))
    check("494 F1: ingest-review (the CLI) wires review_criteria in",
          "criteria=review_criteria" in Path(state.STATE_PY).read_text())

    # F2 + F11: the failed -> ready edge moves the attempt to `previous`, and --reverify needs attempts == 0.
    run = ready_run([("5", ["b.py"])], workers=1)
    state.apply_grouping(run)
    b = state.execute_args(run, 0, "/m")[0]
    state.ingest_execute(run, [{"group": b["group"], "ids": ["5"], "retried": False, "worker": worker(["5"]),
                                "verdict": verdict(["5"], result="fail")}])
    run["todos"]["5"]["repoints"] = [{"index": 0, "to": "8", "marker": "m", "decision": "d"}]
    state.transition(run, "5", "ready")
    e = run["todos"]["5"]
    check("494 F2/F11: failed -> ready moves the worktree, tree, evidence and re-points to previous",
          not any(k in e for k in ("worktree", "branch", "tree_id", "ac_file", "repoints", "group"))
          and e["previous"][-1]["worktree"] == "/wt/g1" and e["previous"][-1]["repoints"][0]["to"] == "8", e)
    state.apply_grouping(run)
    b2 = state.execute_args(run, len(run["waves"]) - 1, "/m")[0]
    check("494 F2: the fresh attempt's brief lists no stale re-point", b2["repoints"] == {}, b2["repoints"])
    with tempfile.TemporaryDirectory() as tmp:
        def retried_reverify(st):
            # The F11 case: the retry's fresh worker blocks with a real worktree, so only `attempts` tells.
            state.ingest_execute(run_r := copy.deepcopy(run), [{"group": b2["group"], "ids": ["5"], "retried": False,
                                                                "verdict": None, "worker": worker(["5"], status="blocked")
                                                                | {"worktree": tmp, "blockers": "owner-only"}}])
            return raises(lambda: st.reopen_reverify(run_r, "5", "r"), st.TransitionError)
        both("494 F11/F17: --reverify is refused for a retried todo", retried_reverify,
             'if entry.get("attempts", 0) != 0 and any(a.get("tree_id") for a in entry.get("previous", [])):',
             "if False:")

    # A crash lost the execute workflow before any worker ran: the run marks it failed and retries it, so
    # attempts is 1 but no earlier attempt left a tree for a verifier to judge. The retry's first worker then
    # blocks on an owner-only criterion; its work can still be re-verified in place.
    with tempfile.TemporaryDirectory() as tmp:
        run, _, _ = blocked_world(tmp)
        e = run["todos"]["7"]
        e["attempts"] = 1
        e["previous"] = [{"reason": "execute workflow lost", "group": "g0", "slot": 1, "wave": 0,
                          "worktree": "/wt/lost", "branch": "worktree-g0"}]

        def lost_workflow_reverify(st):
            return not raises(lambda: st.reopen_reverify(copy.deepcopy(run), "7", "owner re-pointed"),
                              st.TransitionError)
        both("--reverify is allowed after a retry whose lost attempt left no tree", lost_workflow_reverify,
             'if entry.get("attempts", 0) != 0 and any(a.get("tree_id") for a in entry.get("previous", [])):',
             'if entry.get("attempts", 0) != 0:')

    # F3 / F17: repoint takes a blocked todo, or a ready one only when reopened with --reverify.
    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        add_target(wt)
        plain = copy.deepcopy(run)
        state.transition(plain, "7", "ready", reason="plain reopen")
        plain["todos"]["7"].update({k: run["todos"]["7"][k] for k in state.WORK_FIELDS})  # a stale record

        def plain_ready_refused(st):
            return raises(lambda: st.repoint(copy.deepcopy(plain), "7", 1, "8", decision, "2026-10-10"),
                          st.TransitionError)
        both("494 F3/F17: repoint refuses a plain ready todo (its worktree is not the next attempt's)",
             plain_ready_refused, 'if not (entry["stage"] == "blocked" or (entry["stage"] == "ready" and '
             'entry.get("reverify"))):', 'if entry["stage"] not in {"blocked", "ready"}:')
        again = copy.deepcopy(run)
        state.reopen_reverify(again, "7", "owner said so")
        _, err = expect(lambda: state.repoint(again, "7", 1, "8", decision, "2026-10-10"))
        check("494 F3: repoint accepts a todo reopened with --reverify", err is None, err)
        _g("-C", str(wt), "reset", "-q", "--", "todos/7-pending-p3-x.md")
        (wt / "todos" / "7-pending-p3-x.md").write_text(SAMPLE_TODO)

        # F4: the date is validated.
        for bad in ("2026-13-01", "2026-10-10\n", 'x" ; y', "10/10/2026"):
            check(f"494 F4: --date {bad!r} is refused",
                  raises(lambda: state.repoint(copy.deepcopy(run), "7", 1, "8", decision, bad)))
        # F5: a rerun on a later day keeps the earlier marker.
        first = state.repoint(run, "7", 1, "8", decision, "2026-10-10")

        def rerun_later(st):
            r = copy.deepcopy(run)
            m, err = expect(lambda: st.repoint(r, "7", 1, "8", decision, "2026-10-11"))
            return err is None and m == first and r["todos"]["7"]["repoints"][0]["marker"] == first
        both("494 F5: re-pointing again on a later day keeps the first marker", rerun_later,
             "if m.group(1) == str(to)]", "if m.group(0) == marker.strip()]")

        # F16: a target another todo in the run already uses.
        other = copy.deepcopy(run)
        other["todos"]["9"] = {"stage": "blocked", "path": "todos/9-x.md", "repoints": [],
                               "previous": [{"repoints": [{"index": 0, "to": "12", "marker": "m"}]}]}
        add_target(wt, "12-pending-p2-new.md")
        check("494 F16: a target number another todo in the run uses (even in an earlier attempt) is refused",
              raises(lambda: state.repoint(other, "7", 0, "12", decision, "2026-10-10")))
        _g("-C", str(wt), "rm", "-q", "--cached", "todos/12-pending-p2-new.md")
        (wt / "todos" / "12-pending-p2-new.md").unlink()

        # F17: a non-numeric target that the glob would find.
        add_target(wt, "8a-pending-p2-x.md")

        def letter_target(st):
            return raises(lambda: st.repoint(copy.deepcopy(run), "7", 0, "8a", decision, "2026-10-10"),
                          st.TransitionError)
        both("494 F17: a target like `8a`, with a staged 8a-*.md, is refused by the isdigit guard", letter_target,
             "if not str(to).isdigit() or str(to) == todo_id:", "if str(to) == todo_id:")
        _g("-C", str(wt), "rm", "-q", "--cached", "todos/8a-pending-p2-x.md")
        (wt / "todos" / "8a-pending-p2-x.md").unlink()

        # F17: index bounds (a negative index would re-point the last criterion) and a duplicate ac.json entry.
        def negative_index(st):
            r = copy.deepcopy(run)
            _, err = expect(lambda: st.repoint(r, "7", -1, "8", decision, "2026-10-10"))
            return isinstance(err, st.TransitionError) and "no criterion at index -1" in str(err)
        both("494 F17: repoint's index-bounds check refuses -1, with a TransitionError", negative_index,
             "if not 0 <= index < len(boxes):", "if False:")
        acp = wt / ".sweep-evidence" / "g1" / "ac.json"
        good = acp.read_text()
        acp.write_text(json.dumps(json.loads(good) + [json.loads(good)[0]]))

        def duplicate_entry(st):
            _, err = expect(lambda: st.repoint(copy.deepcopy(run), "7", 0, "8", decision, "2026-10-10"))
            return isinstance(err, st.TransitionError) and "has 2 entries for criterion 0" in str(err)
        both("494 F17: a duplicate ac.json entry is refused by name, not by a crash", duplicate_entry,
             "if len(mine) != 1:", "if not mine:")
        acp.write_text(good)

        # F10: the todo file already moved by Land.
        moved = copy.deepcopy(run)
        moved["todos"]["7"]["path"] = "todos/7-gone.md"
        _, err = expect(lambda: state.repoint(moved, "7", 0, "8", decision, "2026-10-10"))
        check("494 F10: repoint on a todo whose file Land moved names the problem",
              isinstance(err, state.TransitionError) and "has Land already archived it?" in str(err), err)

        # F9: the re-verify tree may differ from the blocked one only in the todo file and the target.
        state.reopen_reverify(run, "7", "owner re-pointed 1")
        state.apply_grouping(run)
        wave = len(run["waves"]) - 1
        (wt / "stray.txt").write_text("scratch\n")
        _g("-C", str(wt), "add", "stray.txt")

        def stray_refused(st):
            r = copy.deepcopy(run)
            _, err = expect(lambda: st.execute_args(r, wave, str(repo)))
            return isinstance(err, st.TransitionError) and "stray.txt" in str(err) and r["todos"]["7"]["stage"] == "ready"
        both("494 F9: execute-args refuses a re-verify whose index gained a stray file since the block",
             stray_refused, "        if stray:\n", "        if False:\n")
        _g("-C", str(wt), "rm", "-q", "--cached", "stray.txt")
        briefs, err = expect(lambda: state.execute_args(copy.deepcopy(run), wave, str(repo)))
        check("494 F9: ... and accepts the todo file and the re-point target", err is None and briefs, err)

        # F13: a vanished worktree is named before git runs; a shared one from execute-args says to block first.
        gone = copy.deepcopy(run)
        gone["todos"]["7"]["worktree"] = str(Path(tmp) / "vanished")
        _, err = expect(lambda: state.execute_args(gone, wave, str(repo)))
        check("494 F13: execute-args names a vanished re-verify worktree and the recovery",
              isinstance(err, state.TransitionError) and "is gone" in str(err)
              and "reopen it without --reverify" in str(err), err)
        shared = copy.deepcopy(run)
        shared["todos"]["6"] = {"stage": "blocked", "worktree": str(wt), "path": "todos/6.md"}
        _, err = expect(lambda: state.execute_args(shared, wave, str(repo)))
        check("494 F13: a shared worktree found at execute-args says to block the todo first",
              isinstance(err, state.TransitionError) and "block it (`set … blocked`), then reopen it" in str(err), err)

        # F17: the CLI's `set --reverify` argument check and the `repoint` subcommand, through state.main.
        runfile = Path(tmp) / "cli.json"
        cli_run, _, _ = run, None, None

        def cli_reverify_check(st):
            blocked = copy.deepcopy(cli_run)
            blocked["todos"]["7"].update(stage="blocked", reason="owner walkthrough", blocked_by="worker")
            blocked["todos"]["7"].pop("reverify", None)
            blocked["todos"]["7"]["previous"] = []
            state.save(blocked, runfile)
            rc = st.main(["set", str(runfile), "7", "blocked", "--reverify", "--field", "reason=x"])
            return rc == 2 and state.load(runfile)["todos"]["7"]["stage"] == "blocked"
        both("494 F17: `set --reverify` through state.main refuses any stage but ready", cli_reverify_check,
             'if args.stage != "ready" or set(fields) != {"reason"}:', "if False:")
    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        add_target(wt)
        runfile = Path(tmp) / "cli.json"
        state.save(run, runfile)
        rc = state.main(["repoint", str(runfile), "7", "--index", "1", "--to", "8", "--decision", decision,
                         "--date", "2026-10-10"])
        saved = state.load(runfile)["todos"]["7"].get("repoints", [])
        check("494 F17: the `repoint` subcommand through state.main records the re-point",
              rc == 0 and saved and saved[0]["marker"] == marker, (rc, saved))
        state.save(run, runfile)
        rc = state.main(["repoint", str(runfile), "7", "--index", "1", "--to", "8", "--decision", decision,
                         "--date", "tomorrow"])
        check("494 F4: ... and refuses a bad --date (exit 2, run file unchanged)",
              rc == 2 and not state.load(runfile)["todos"]["7"].get("repoints"), rc)

    # F1 on the real path: the line `repoint` writes passes the ingest check, before Land and after it.
    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        add_target(wt)
        state.repoint(run, "7", 1, "8", decision, "2026-10-10")
        check("494 F1: a criterion re-pointed by `repoint` passes execute_criteria",
              state.execute_criteria(run, "7", str(wt)) is None, state.execute_criteria(run, "7", str(wt)))
        check("494 F1: ... and without the recorded re-point it is an edit",
              state.execute_criteria({**run, "todos": {"7": {**run["todos"]["7"], "repoints": []}}}, "7", str(wt))
              == "criterion 1 was edited")
        pending = Path(wt, run["todos"]["7"]["path"])
        pending.write_text(pending.read_text().replace("- [ ] The code works.", "- [x] The code works."))
        archived = state.todofile.archived_path(run["todos"]["7"]["path"])
        Path(wt, archived).parent.mkdir(parents=True, exist_ok=True)
        _g("-C", str(wt), "add", run["todos"]["7"]["path"])
        _g("-C", str(wt), "mv", run["todos"]["7"]["path"], archived)
        check("494 F1: after Land flips a box and archives the file, review_criteria still passes it",
              state.review_criteria(run, "7", str(wt)) is None, state.review_criteria(run, "7", str(wt)))

    # F17: missing WORK_FIELDS in reopen_reverify.
    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        run["todos"]["7"].pop("branch")

        def missing_fields(st):
            r = copy.deepcopy(run)
            _, err = expect(lambda: st.reopen_reverify(r, "7", "r"))
            return isinstance(err, st.TransitionError) and "no staged attempt to re-verify (missing branch)" in str(err)
        both("494 F17: reopen_reverify refuses an attempt missing a work field", missing_fields,
             "    if missing:\n", "    if False:\n")

    # F17: busy_lanes=again_lanes[-1] -- a planned todo on the re-verified todo's lane waits a wave.
    def busy_after_reverify(st):
        run = ready_run([("7", ["scripts/a.py"]), ("9", ["scripts/b.py"])], workers=2)
        for i in ("7", "9"):
            run["todos"][i]["source_review"] = "docs/reviews/r.md"  # one lane: a file alone is not a lane
        run["todos"]["7"].update(reverify=True, worktree="/wt/7")
        new = st.apply_grouping(run)["waves"]
        g7, g9 = run["todos"]["7"]["group"], run["todos"]["9"]["group"]
        return new[0] == [g7] and g9 not in new[1] and any(g9 in w for w in new[2:])
    both("494 F17: a planned todo sharing the re-verified todo's lane is not in the wave right after it",
         busy_after_reverify, "busy_lanes=again_lanes[-1] if again else busy", "busy_lanes=busy")

    # F10: a clash with a failed group in the wave before says it never merges by itself.
    run = ready_run([("1", ["x.py"]), ("2", ["y.py"])], workers=1)
    for i in ("1", "2"):
        run["todos"][i]["source_review"] = "docs/reviews/r.md"
    state.apply_grouping(run)
    run["waves"] = [[run["todos"]["1"]["group"]], [run["todos"]["2"]["group"]]]  # as a retry's appended wave can
    b = state.execute_args(run, 0, "/m")[0]
    state.ingest_execute(run, [{"group": b["group"], "ids": b["ids"], "retried": False, "worker": worker(b["ids"]),
                                "verdict": verdict(b["ids"], result="fail")}])
    _, err = expect(lambda: state.execute_args(run, 1, "/m"))
    check("494 F10: a lane clash with a failed group says to retry or block it, not to wait for a merge",
          isinstance(err, state.TransitionError) and "never merges until its todos are retried" in str(err)
          and "wait for that wave" not in str(err), err)

    # F15: evidence_dir comes from ac_file only when it is relative and under .sweep-evidence/.
    cases = {".sweep-evidence/g4/ac.json": ".sweep-evidence/g4", "/abs/.sweep-evidence/g4/ac.json": ".sweep-evidence/g9",
             "ac.json": ".sweep-evidence/g9", "": ".sweep-evidence/g9", ".sweep-evidence/../x/ac.json": ".sweep-evidence/g9",
             ".sweep-evidence/ac.json": ".sweep-evidence/g9"}
    got = {k: state._evidence_dir(k, "g9") for k in cases}
    check("494 F15: _evidence_dir trusts only a relative ac_file under .sweep-evidence/", got == cases, got)
    run = pr_open_run()
    run["todos"]["1"]["ac_file"] = "/Users/x/wt/.sweep-evidence/g1/ac.json"
    items = state.review_args(run, 1, 0, git=lambda repo, *a: "" if a[0] != "rev-parse" else "H\n")
    check("494 F15: review_args gives a repair the group's default dir for an absolute ac_file",
          items[0]["evidence_dir"] == ".sweep-evidence/g1", items[0]["evidence_dir"])


def worktree_528_tests():
    """Todo 528 (owner decision 2026-10-10): execute-args creates each group's worktree, so a worker that
    returns nothing still leaves it in the run file for `state.py worktrees`."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        repo = tmp / "repo"
        _g("init", "-q", "-b", "main", str(repo))
        (repo / ".gitignore").write_text("backend/.env\n.claude/worktrees/\n")
        (repo / ".worktreeinclude").write_text("# copied\nbackend/.env\nREADME.md\n")
        (repo / "README.md").write_text("tracked\n")
        _g("-C", str(repo), "add", "-A")
        _g("-C", str(repo), "commit", "-q", "-m", "init")
        _g("-C", str(repo), "update-ref", "refs/remotes/origin/main", "HEAD")
        (repo / "backend").mkdir()
        (repo / "backend" / ".env").write_text("SECRET_KEY=x\n")
        run = ready_run([("1", ["a.py"]), ("2", ["b.py"])], workers=2)
        run["run_id"] = "r1"
        state.apply_grouping(run)
        runfile = tmp / "run.json"
        state.save(run, runfile)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = state.main(["execute-args", str(runfile), "--wave", "0", "--main-root", str(repo)])
        briefs = json.loads(buf.getvalue() or "{}").get("briefs", [])
        saved = state.load(runfile)
        b = briefs[0] if briefs else {}
        wt = Path(b.get("worktree", tmp / "none"))
        check("528: execute-args creates each group's worktree under <main-root>/.claude/worktrees",
              rc == 0 and len(briefs) == 2 and wt == repo / ".claude" / "worktrees" / f"sweep-r1-{b['group']}"
              and wt.is_dir() and b["branch"] == f"worktree-sweep-r1-{b['group']}", (rc, briefs))
        check("528: ... on a branch cut from origin/main, and records it on every todo before any agent runs",
              _g("-C", str(wt), "rev-parse", "HEAD") == _g("-C", str(repo), "rev-parse", "origin/main")
              and all(saved["todos"][i]["worktree"] == str(wt) and saved["todos"][i]["branch"] == b["branch"]
                      for i in b["ids"]), saved["todos"])
        check("528: ... copying the ignored .worktreeinclude files (not tracked ones), and leaving the tree clean",
              (wt / "backend" / ".env").read_text() == "SECRET_KEY=x\n"
              and _g("-C", str(wt), "status", "--porcelain") == "", _g("-C", str(wt), "status", "--porcelain"))
        again = copy.deepcopy(briefs)
        for x in again:
            x.pop("worktree"), x.pop("branch")
        _, err = expect(lambda: state.add_worktrees(copy.deepcopy(saved), again, repo / ".claude" / "worktrees"))
        check("528: a rerun reuses the worktrees it already made", err is None and again[0]["worktree"] == str(wt), err)
        (wt / "dirty.txt").write_text("x\n")
        _, err = expect(lambda: state.add_worktrees(copy.deepcopy(saved), again, repo / ".claude" / "worktrees"))
        check("528: ... and refuses a path that holds anything else", isinstance(err, RuntimeError)
              and "already exists" in str(err), err)
        (wt / "dirty.txt").unlink()

        # AC2: a worker that returns nothing leaves its worktree in the run file, and `worktrees` lists it.
        dead = {"group": b["group"], "ids": b["ids"], "worktree": b["worktree"], "worker": None, "verdict": None,
                "retried": False}
        other = briefs[1]
        wrong = {"group": other["group"], "ids": other["ids"], "retried": False, "worktree": "/elsewhere",
                 "worker": worker(other["ids"]) | {"worktree": "/elsewhere"}, "verdict": verdict(other["ids"])}
        state.ingest_execute(saved, [dead, wrong])
        listed = state.recorded_worktrees(saved)
        check("528 AC2: a worker: null result fails the todo with its worktree on the entry, and `worktrees` lists it",
              all(saved["todos"][i]["stage"] == "failed" and saved["todos"][i]["worktree"] == str(wt)
                  and listed.get(i) == [str(wt)] for i in b["ids"]), (saved["todos"], listed))
        check("528: a worker that reports a worktree other than the one it was given fails, naming both",
              all(saved["todos"][i]["stage"] == "failed" and "/elsewhere" in saved["todos"][i]["reason"]
                  and other["worktree"] in saved["todos"][i]["reason"] for i in other["ids"]), saved["todos"])
        state.save(saved, runfile)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = state.main(["worktrees", str(runfile)])
        check("528 AC2: ... through the CLI too", rc == 0 and json.loads(buf.getvalue()).get(b["ids"][0]) == [str(wt)],
              buf.getvalue())
        state.transition(saved, b["ids"][0], "ready")
        check("528: after a retry the dead attempt's worktree stays listed (under previous)",
              state.recorded_worktrees(saved).get(b["ids"][0]) == [str(wt)], state.recorded_worktrees(saved))
        _g("-C", str(repo), "worktree", "remove", "--force", str(wt))
        _g("-C", str(repo), "worktree", "remove", "--force", other["worktree"])


def followups_529_tests():
    """Todo 529: follow-ups ranked by severity, merged by file:line, stored once per group, curated per PR."""
    def f(sev, line, summary="s", file="a.py"):
        return {"severity": sev, "file": file, "line": line, "summary": summary, "suggested_fix": ""}

    two = ready_run([("1", ["x.py"]), ("2", ["x.py"])], workers=1)
    state.apply_grouping(two)
    gid = two["waves"][0][0]
    b = state.execute_args(two, 0, "/m")[0]
    state.ingest_execute(two, [{"group": gid, "ids": b["ids"], "worker": worker(b["ids"]), "verdict": verdict(b["ids"])
                                | {"ac": [{"todo": i, "index": 0, "verified": True, "note": ""} for i in b["ids"]]},
                                "retried": False}])
    state.set_group(two, gid, "pr_open", pr=5)
    lows = [f("low", n) for n in range(12)]
    ingest(two, [review_result(group=gid, ids=b["ids"], findings=lows + [f("medium", 40), f("medium", 41)])], 1)
    stored = two["groups"][gid]["followups"]
    check("529 AC1: with more than ten, every medium is kept before any low, and the dropped count is recorded",
          len(stored) == 10 and stored[:2] == ["medium: a.py:40 s", "medium: a.py:41 s"]
          and all(s.startswith("low: ") for s in stored[2:]) and two["groups"][gid]["followups_dropped"] == 4, stored)
    check("529 AC4: a group's findings are stored once for the group, not copied to each todo",
          all("followups" not in two["todos"][i] for i in b["ids"]) and len(b["ids"]) == 2, two["todos"])
    ingest(two, [review_result(group=gid, ids=b["ids"], findings=lows + [f("medium", 3, "worse")])], 2)
    stored = two["groups"][gid]["followups"]
    check("529: round 2's repeat of the same locations does not double-count the dropped ones",
          two["groups"][gid]["followups_dropped"] == 4 and len(two["groups"][gid]["followups_seen"]) == 14,
          two["groups"][gid])
    check("529: a location re-reported more severely takes the higher severity and keeps both phrasings",
          "medium: a.py:3 s | also: worse" in stored, stored)

    run = pr_open_run()
    ingest(run, [review_result(findings=[f("low", 7, "the cache key drops the user"),
                                         f("medium", 7, "cache key ignores the user", file="./a.py")])], 1)
    check("529 AC2: two phrasings of one file:line are stored as one follow-up",
          run["groups"]["g1"]["followups"] == ["medium: a.py:7 the cache key drops the user | also: cache key "
                                               "ignores the user"], run["groups"]["g1"]["followups"])

    # An old run file (per-todo `followups`, no severity) still ingests: moved to the group, ranked last.
    run = pr_open_run()
    run["todos"]["1"]["followups"] = ["old.py:1 legacy nit"]
    ingest(run, [review_result(findings=[f("low", 2)])], 1)
    check("529: a pre-529 run file's per-todo follow-ups move to the group and rank after severities",
          run["groups"]["g1"]["followups"] == ["low: a.py:2 s", "old.py:1 legacy nit"]
          and "followups" not in run["todos"]["1"], run["groups"]["g1"])

    # Curation (item 3): followups-args, ingest-followups, followups-md.
    run = pr_open_run()
    ingest(run, [review_result(findings=[f("low", 2, "nit"), f("medium", 9, "real"), f("low", 30, "fixed")],
                               refuted=[dict(f("high", 3, "maybe"), also=[], refutations=["no", "no"])])], 1)
    ingest(run, [review_result()], 2)
    check("529 repair: a reviewed, unmerged group is not curated yet (origin/main does not have its code)",
          run["todos"]["1"]["stage"] == "reviewed" and state.followups_args(run, "/main") == [], run["todos"]["1"])
    state.set_group(run, "g1", "merged")
    args = state.followups_args(run, "/main")
    check("529 item 3: followups-args lists a merged group with follow-ups, without its refuted lines",
          len(args) == 1 and args[0]["followups"][0] == "medium: a.py:9 real" and "refuted" not in args[0]
          and args[0]["pr"] == 900, args)
    blocked = copy.deepcopy(run)
    blocked["todos"]["1"]["stage"] = "blocked"
    check("529 item 3: a held or blocked group gets no curation (an owner hand-off)",
          state.followups_args(blocked, "/main") == [])
    curated = {"group": "g1", "ids": ["1"], "refuter_ok": True,
               "kept": [{"severity": "medium", "file": "a.py", "line": 9, "summary": "real, merged", "also": ["nit"]},
                        {"severity": "medium", "file": "invented.py", "line": 1, "summary": "made up", "also": []}],
               "dropped": [{"line": "low: a.py:30 fixed", "why": "fixed on main"}]}
    before = copy.deepcopy(run["todos"]["1"]["refuted"])
    state.ingest_followups(run, [curated])
    record = run["groups"]["g1"]
    check("529 item 3: ingest-followups keeps curated items only at locations the review reported",
          record["curated"] == ["medium: a.py:9 real, merged | also: nit"] and record["curation"] == "verified"
          and any("invented.py" in d["line"] for d in record["curation_dropped"]), record)
    check("529 item 3: curation never touches the refuted lines", run["todos"]["1"]["refuted"] == before == [
        "high: a.py:3 maybe"], run["todos"]["1"]["refuted"])
    check("529 item 3: a curated group is not curated again", state.followups_args(run, "/main") == [])
    md = state.followups_md(run, "g1")
    check("529 AC3: the follow-up todo's Findings show each item's severity, and the refuted lines on their own",
          "1. **medium** `a.py:9` real, merged | also: nit" in md and "PR #900" in md
          and "Dismissed by refuters" in md and "- high: a.py:3 maybe" in md, md)
    archived = copy.deepcopy(run)
    archived["groups"]["g1"].pop("curation")
    state.set_group(archived, "g1", "archived")
    check("529 repair: an archived group is curated too", len(state.followups_args(archived, "/main")) == 1)
    dead = pr_open_run()
    ingest(dead, [review_result(findings=[f("low", 2, "nit")])], 1)
    state.ingest_followups(dead, [{"group": "g1", "ids": ["1"], "kept": None, "dropped": [], "refuter_ok": False}])
    md = state.followups_md(dead, "g1")
    check("529 item 3: a dead curator leaves the stored list, marked uncurated, and each item keeps its severity",
          dead["groups"]["g1"]["curation"].startswith("uncurated") and "1. **low** `a.py:2` nit" in md, md)
    with tempfile.TemporaryDirectory() as tmp:
        runfile, out = Path(tmp) / "run.json", Path(tmp) / "f.md"
        state.save(run, runfile)
        rc = state.main(["followups-md", str(runfile), "g1", "--out", str(out)])
        check("529 AC3: the followups-md command writes that text for the follow-up todo",
              rc == 0 and out.read_text() == state.followups_md(run, "g1"))


def fixer_514_tests():
    """Todo 514: the Land fixer gate's text rule and the cases todo 513 left untested, plus a differential
    test against the real pre-commit-hooks when they are installed."""
    def accepted(verified, changes, executable=()):
        with tempfile.TemporaryDirectory() as tmp:
            repo, fx = Path(tmp) / "repo", Path(tmp) / "fx"
            _g("init", "-q", "-b", "main", str(repo))
            _g("-C", str(repo), "commit", "-q", "--allow-empty", "-m", "init")
            _g("-C", str(repo), "worktree", "add", "-q", "-b", "worktree-fx", str(fx))
            for rel, data in verified.items():
                (fx / rel).parent.mkdir(parents=True, exist_ok=True)
                (fx / rel).write_bytes(data)
                if rel in executable:
                    os.chmod(fx / rel, 0o755)
            _g("-C", str(fx), "add", "-A")
            recorded = _g("-C", str(fx), "write-tree").strip()
            for rel, data in changes.items():
                (fx / rel).write_bytes(data)
            _g("-C", str(fx), "add", "-A")
            run_fx = worktree_run("fx1", "gfx", "worktree-fx", worktree=str(fx), tree_id=recorded)
            _, err = expect(lambda: state.ensure_worktree(run_fx, "gfx", Path(tmp) / "scratch"))
            return err is None if err is None or "lost its staged work" in str(err) else err

    check("514 F6: doc.md `text \\t  ` becomes `text  ` (a hard break keeps exactly two spaces)",
          accepted({"doc.md": b"text \t  \n"}, {"doc.md": b"text  \n"}) is True)
    check("514 F6: an uppercase NOTES.MD is markdown too, so its hard break is kept",
          accepted({"NOTES.MD": b"a  \nb \n"}, {"NOTES.MD": b"a  \nb\n"}) is True)
    check("514 F6: ... and a NOTES.MD hard break removed still refuses",
          accepted({"NOTES.MD": b"a  \nb \n"}, {"NOTES.MD": b"a\nb\n"}) is False)
    check("514 F6: a 100755 script losing its trailing space is accepted",
          accepted({"run.sh": b"echo hi \n"}, {"run.sh": b"echo hi\n"}, executable={"run.sh"}) is True)
    check("514 F6: `text   ` left with three spaces in a .md (not the hook's two) still refuses",
          accepted({"doc.md": b"x \ntext   \n"}, {"doc.md": b"x\ntext   \n"}) is False)
    check("514 F3/F4: a file with a \\x01 byte (identify: binary) is refused even for a fixer-shaped edit",
          accepted({"data.txt": b"a\x01b \n"}, {"data.txt": b"a\x01b\n"}) is False)
    check("514 F3/F4: ... and so is a binary extension, whatever the bytes",
          accepted({"logo.svg.png": b"text \n"}, {"logo.svg.png": b"text\n"}) is False)
    check("514 F3/F4: the same edit on a plain text file is still accepted",
          accepted({"data.txt": b"ab \n"}, {"data.txt": b"ab\n"}) is True)
    skill = (Path(state.STATE_PY).parents[2] / ".claude" / "skills" / "completing-todos" / "SKILL.md").read_text()
    step6 = skill.split("## Stage D", 1)[1].split("\n6. ", 1)[1].split("\n7. ", 1)[0]
    check("514 F1: the fixer recovery stages the rewritten paths NUL-separated, never C-quoted",
          "diff --name-only -z | xargs -0 /usr/bin/git -C $WT add --" in step6, step6)
    check("514 F2: ... and says only trailing-whitespace and end-of-file-fixer rewrites pass, naming the others",
          "accepts only `trailing-whitespace` and `end-of-file-fixer`" in step6
          and all(n in step6 for n in ("black", "markdownlint --fix", "mixed-line-ending")), step6)
    sandbox = skill.split("**Sandbox-off steps**", 1)[1].split("\n## ", 1)[0]
    check("528: the runbook runs execute-args with the sandbox off (it creates the worktrees)",
          "Stage B step 1, `execute-args`" in sandbox and "with the sandbox off" in skill.split("## Stage B", 1)[1][:400],
          sandbox)
    follow = skill.split("\n4. Follow-ups:", 1)[1].split("\n5. ", 1)[0]
    check("529: the runbook's follow-ups step runs todo-followups and writes Findings with followups-md",
          all(s in follow for s in ("followups-args", '"todo-followups"', "ingest-followups", "followups-md")), follow)
    check("514 F3: _is_text follows identify's byte rule (ESC, \\t and \\f are text; \\x7f is not)",
          state._is_text("a", b"\x1b[0m\t\f") and not state._is_text("a", b"x\x7f")
          and not state._is_text("a", b"\x00") and state._is_text("a", b"x" * 1024 + b"\x01"))

    # F5: the port against the real hooks (pre-commit-hooks v4.5.0, as .pre-commit-config.yaml pins).
    hooks = _real_fixers()
    if hooks is None:
        print("  SKIP  514 F5: pre_commit_hooks is not importable here (not in CI); the differential test did not run")
        return
    trailing, eof = hooks
    fixtures = {"a.py": b"x = 1  \n\ty \t\n\n\n", "b.md": b"# T\ntext  \nmore   \n\t\n\n", "c.MD": b"a \t  \nb",
                "d.txt": b"a \r\nb\r\n\r\n", "e.txt": b"\n\n\n", "f.txt": b"", "g.txt": b"no newline  ",
                "h.md": b"  \nx\n", "i.txt": b"a\x0b \nb\x0c\n", "j.txt": b"a\rb \r\n"}
    with tempfile.TemporaryDirectory() as tmp:
        diverged = []
        for rel, data in fixtures.items():
            path = Path(tmp) / rel
            path.write_bytes(data)
            with contextlib.redirect_stdout(io.StringIO()):
                trailing.main(["--markdown-linebreak-ext=md", str(path)])
                eof.main([str(path)])
            if path.read_bytes() != state._fixer_output(data, rel):
                diverged.append((rel, path.read_bytes(), state._fixer_output(data, rel)))
        check(f"514 F5: _fixer_output matches the real hooks on {len(fixtures)} fixtures", not diverged, diverged)


def _real_fixers():
    """pre_commit_hooks' two fixer modules, from the environment or pre-commit's own cache, else None."""
    try:
        from pre_commit_hooks import end_of_file_fixer, trailing_whitespace_fixer  # noqa: PLC0415
        return trailing_whitespace_fixer, end_of_file_fixer
    except ImportError:
        pass
    db = Path.home() / ".cache" / "pre-commit" / "db.db"
    if not db.is_file():
        return None
    try:
        with sqlite3.connect(f"file:{db}?mode=ro", uri=True) as conn:
            row = conn.execute("SELECT path FROM repos WHERE repo = ? AND ref = ?",
                               ("https://github.com/pre-commit/pre-commit-hooks", "v4.5.0")).fetchone()
    except sqlite3.Error:
        return None
    if not row or not Path(row[0], "pre_commit_hooks").is_dir():
        return None
    sys.path.insert(0, row[0])
    try:
        from pre_commit_hooks import end_of_file_fixer, trailing_whitespace_fixer  # noqa: PLC0415
    except ImportError:
        return None
    finally:
        sys.path.remove(row[0])
    return trailing_whitespace_fixer, end_of_file_fixer


def hand_round_542_tests():
    """Todo 542: an owner-approved round 3 runs on the saved run file, against a real PR worktree."""
    def blocked_entry(**over):
        return {"stage": "blocked", "group": "g1", "worktree": "/wt/g1", "branch": "b", "pr": 900, "slot": 1,
                "path": "todos/1-pending-p3-x.md", "triage": {"size": "s"}, **over}

    def one(entry):
        return {"run_id": "r", "waves": [["g1"]], "groups": {"g1": {"ids": ["1"]}}, "todos": {"1": entry}}

    def accepts(mod, entry):
        r = one(entry)
        try:
            mod.hand_round(r, "g1", "owner: ok (2026-10-10)", git=clean_git)
        except mod.TransitionError:
            return False
        return r["todos"]["1"]["stage"] == "pr_open"

    guard_by = ('    if any(e["stage"] != "blocked" or e.get("blocked_by") != "review round 2" for _, e in entries):',
                '    if any(e["stage"] != "blocked" for _, e in entries):')
    # Each refusal, with the guard that makes it removed. The case is True when hand_round refuses.
    both("542 AC1: hand_round refuses a group held for the owner",
         lambda m: not accepts(m, blocked_entry(reason=f"{m.HELD}: 1 critical finding(s)", held_round=2)), *guard_by)
    both("542 AC1: hand_round refuses a group a worker blocked",
         lambda m: not accepts(m, blocked_entry(reason="needs key", blocked_by="worker")), *guard_by)
    both("542 AC1: hand_round refuses a group whose round 2 was incomplete twice",
         lambda m: not accepts(m, blocked_entry(reason="review round 2 was incomplete twice (last: rerun, x)")),
         *guard_by)
    both("542 AC1: hand_round refuses a second round 3",
         lambda m: not accepts(m, blocked_entry(reason="1 blocking findings after round 2", hand_round=3,
                                                blocked_by="review round 2")),
         '    if any(e.get("hand_round") for _, e in entries):', '    if False:')
    def retry_drops_marker(m):
        r = one({"stage": "failed", "group": "g1", "attempts": 0, "reason": "x", "hand_round": 3,
                 "triage": {"size": "s"}})
        m.transition(r, "1", "ready", reason="retry")
        return "hand_round" not in r["todos"]["1"] and r["todos"]["1"]["previous"][-1].get("hand_round") == 3

    both("542 review #6: a new attempt does not inherit the old attempt's hand_round marker", retry_drops_marker,
         '"blocked_by", "hand_round", "hand_round_head")', '"blocked_by", "hand_round_head")')
    check("542 AC1: hand_round needs the owner's decision",
          raises(lambda: state.hand_round(one(blocked_entry(blocked_by="review round 2", reason="x")), "g1", "  ")))

    with tempfile.TemporaryDirectory() as tmp:
        wt, rf = Path(tmp) / "wt", os.path.join(tmp, "run.json")
        wt.mkdir()

        def sh(*args):
            return subprocess.run(["git", "-C", str(wt), "-c", "user.email=t@t", "-c", "user.name=t", *args],
                                  check=True, capture_output=True, text=True).stdout

        def cli(*args):
            with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(io.StringIO()):
                rc = state.main(list(args))
            return rc, out.getvalue()

        def output(results):
            path = os.path.join(tmp, f"out-{len(os.listdir(tmp))}.json")
            Path(path).write_text(json.dumps({"results": results}))
            return path

        subprocess.run(["git", "init", "-q", "-b", "main", str(wt)], check=True)
        (wt / "a.py").write_text("a = 1\n")
        (wt / "todos").mkdir()
        (wt / "todos" / "1-pending-p3-x.md").write_text(SAMPLE_TODO)  # review_criteria reads it (todo 543)
        sh("add", "a.py", "todos")
        sh("commit", "-q", "-m", "base")
        sh("update-ref", "refs/remotes/origin/main", "HEAD")
        (wt / "a.py").write_text("a = 2\n")
        (wt / "todos" / "archive").mkdir()
        sh("mv", "todos/1-pending-p3-x.md", "todos/archive/1-completed-p3-x.md")  # Land archives before review
        sh("commit", "-q", "-am", "the PR")
        sh("update-ref", "refs/remotes/origin/b", "HEAD")  # pushed
        run = pr_open_run(str(wt))
        run["todos"]["1"].update(review_round=1, owner_decision="use topics (2026-10-01)")
        state.save(run, rf)
        high = {"severity": "high", "file": "a.py", "line": 1, "summary": "bug", "suggested_fix": ""}

        rc, _ = cli("review-args", rf, "--round", "2", "--wave", "0")
        rc2, _ = cli("ingest-review", rf, "--output", output([review_result(findings=[high], blocking=[high])]),
                     "--round", "2")
        e = state.load(rf)["todos"]["1"]
        check("542: a round-2 block records blocked_by, which hand-round reads",
              (rc, rc2) == (0, 0) and e["stage"] == "blocked" and e["blocked_by"] == "review round 2", e)
        check("542: review-args --round 3 lists no group before hand-round",
              json.loads(cli("review-args", rf, "--round", "3", "--wave", "0")[1])["prs"] == [])

        rc, _ = cli("hand-round", rf, "g1", "--decision", "owner: fix it by hand (2026-10-10)")
        e = state.load(rf)["todos"]["1"]
        check("542 AC1: hand-round moves the group back to pr_open, round 2 done, with the dated decision",
              rc == 0 and e["stage"] == "pr_open" and e["review_round"] == 2 and e["hand_round"] == 3
              and e["reason"] == "" and "blocked_by" not in e
              and e["owner_decision"] == "use topics (2026-10-01); round 3: owner: fix it by hand (2026-10-10)", e)
        check("542 AC1: a second hand-round on the same group is refused",
              cli("hand-round", rf, "g1", "--decision", "again")[0] == 2)

        got = json.loads(cli("review-args", rf, "--round", "3", "--wave", "0")[1])
        check("543 #1: round 3 waits until the owner's repair is committed (HEAD moved since hand-round)",
              got["prs"] == [] and "has not moved" in got["not_ready"].get("g1", ""), got)
        (wt / "a.py").write_text("a = 3\n")  # the owner's repair, committed in the PR worktree
        sh("commit", "-q", "-am", "fix: address review round 2")
        got = json.loads(cli("review-args", rf, "--round", "3", "--wave", "0")[1])
        check("543 #1: round 3 waits until the repair is pushed, and takes no baseline meanwhile",
              got["prs"] == [] and "not pushed" in got["not_ready"].get("g1", "")
              and state.load(rf)["todos"]["1"]["review_baseline"]["round"] == 2, got)
        sh("update-ref", "refs/remotes/origin/b", "HEAD")  # the push
        rc, out = cli("review-args", rf, "--round", "3", "--wave", "0")
        prs = json.loads(out)["prs"]
        base = state.load(rf)["todos"]["1"]["review_baseline"]
        check("542 AC2: review-args --round 3 builds round-3 args with the real run path and a fresh baseline",
              rc == 0 and [p["group"] for p in prs] == ["g1"] and prs[0]["round"] == 3
              and prs[0]["residue_check"] == f"python3 {state.STATE_PY} residue {os.path.realpath(rf)} g1"
              and base["round"] == 3 and base["head"] == sh("rev-parse", "HEAD").strip(), (prs, base))
        check("542: residue reads round 3 for a hand-round group",
              json.loads(cli("residue", rf, "g1")[1]) == {"changed": []})
        check("542: no round 4", raises(lambda: state.review_args(state.load(rf), 4, 0), ValueError))

        blocked_path = os.path.join(tmp, "blocked.json")
        shutil.copy(rf, blocked_path)
        low = {"severity": "low", "file": str(wt / "a.py"), "line": 2, "summary": "nit", "suggested_fix": ""}
        dismissed = {**high, "line": 5, "summary": "maybe", "also": [], "refutations": ["no", "no"]}
        rc, out = cli("ingest-review", rf, "--output", output([review_result(findings=[low], refuted=[dismissed])]),
                      "--round", "3")
        r = state.load(rf)
        e = r["todos"]["1"]
        check("542 AC2: a clean round 3 ends at reviewed", rc == 0 and json.loads(out) == {"g1": "clean"}
              and e["stage"] == "reviewed" and e["review_round"] == 3, (out, e))
        check("542 AC3: round 3's non-blocking findings are stored with the group",
              r["groups"]["g1"]["followups"] == ["low: a.py:2 nit"], r["groups"]["g1"])
        check("542 AC3: round 3's refuted findings are stored with each todo",
              e["refuted"] == ["high: a.py:5 maybe"], e.get("refuted"))
        rc_m, _ = cli("set-group", rf, "g1", "merged")
        rc_a, _ = cli("set-group", rf, "g1", "archived")
        check("542 AC2: after a clean round 3, set-group merged and archived succeed and worktrees drops it",
              (rc_m, rc_a) == (0, 0) and state.load(rf)["todos"]["1"]["stage"] == "archived"
              and json.loads(cli("worktrees", rf)[1]) == {}, (rc_m, rc_a))

        rc, out = cli("ingest-review", blocked_path, "--output",
                      output([review_result(findings=[high], blocking=[high])]), "--round", "3")
        e = state.load(blocked_path)["todos"]["1"]
        check("542 AC2: a blocking round 3 ends blocked for good",
              rc == 0 and json.loads(out) == {"g1": "blocked"} and e["stage"] == "blocked"
              and e["blocked_by"] == "review round 3" and "after round 3" in e["reason"], e)
        check("542 AC2: hand-round refuses a round-3 block (no round 4)",
              cli("hand-round", blocked_path, "g1", "--decision", "owner: once more")[0] == 2)

    plain = pr_open_run()
    plain["todos"]["1"]["review_round"] = 2
    check("542: review_args skips a round-2-done group that has no hand_round",
          state.review_args(plain, 3, 0, git=clean_git) == [])
    check("542: ingest_review refuses round 3 for a group without hand_round",
          raises(lambda: ingest(plain, [review_result()], 3)))
    crit = {"severity": "critical", "file": "d.py", "line": 4, "summary": "x", "suggested_fix": "", "also": [],
            "refutations": ["no", "no"]}
    held = pr_open_run()
    held["todos"]["1"].update(review_round=2, hand_round=3)
    got = ingest(held, [review_result(refuted=[crit])], 3)
    state.clear_hold(held, "g1", "owner: false positive (2026-10-10)")
    check("542: a round-3 critical holds, and clearing it goes to reviewed with round 3 done",
          got == {"g1": "held"} and held["todos"]["1"]["stage"] == "reviewed"
          and held["todos"]["1"]["review_round"] == 3, (got, held["todos"]["1"]))


def todo_543_tests():
    """Todo 543: review-args holds back a PR that is not ready for its round, and ingest-review refuses a
    result from another round. Each guard is pinned by a guard-removed mutant."""
    def git_at(head, remote):
        def git(repo, *args):
            if args[:2] == ("rev-parse", "HEAD"):
                return head + "\n"
            if args[:2] == ("rev-parse", "--verify"):
                return remote + "\n"
            return ""
        return git

    def run_at(review_round, **over):
        r = pr_open_run()
        r["todos"]["1"].update(review_round=review_round, **over)
        return r

    def held_back(m, round_no, head, remote, criteria=None, **over):
        r, nr = run_at(round_no - 1, **over), {}
        items = m.review_args(r, round_no, 0, git=git_at(head, remote), not_ready=nr, criteria=criteria)
        return items == [] and "g1" in nr

    hand = {"hand_round": 3, "hand_round_head": "H1"}
    both("543 #1: round 2 holds back a PR whose HEAD is not pushed",
         lambda m: held_back(m, 2, "H2", "H1"), "    if head != remote:\n", "    if False:\n")
    both("543 #1: round 3 holds back a PR whose HEAD has not moved since hand-round",
         lambda m: held_back(m, 3, "H1", "H1", **hand),
         '    if head == first.get("hand_round_head"):\n', "    if False:\n")
    both("543 #3: round 3 holds back a repair that edited acceptance criteria",
         lambda m: held_back(m, 3, "H2", "H2", criteria=lambda run, i, wt: "criterion 0 reworded", **hand),
         "        if edited:\n            return", "        if False:\n            return")
    ready = run_at(2, **hand)
    check("543: a pushed, committed round-3 repair with untouched criteria is reviewed",
          [i["group"] for i in state.review_args(ready, 3, 0, git=git_at("H2", "H2"), not_ready={},
                                                 criteria=lambda run, i, wt: None)] == ["g1"])
    check("543: without a not_ready dict, a held-back group raises instead of vanishing",
          raises(lambda: state.review_args(run_at(1), 2, 0, git=git_at("H2", "H1")), RuntimeError))
    def stale_refused(m):
        r = run_at(2, review_baseline={"round": 3, "head": "H", "files": {}}, **hand)
        return raises(lambda: m.ingest_review(r, [review_result(round=2)], 3, git=clean_git), m.TransitionError)

    both("543 #2: ingest-review refuses a result from another round", stale_refused,
         '        if result.get("round") not in (None, round_no):', "        if False:")
    check("543 #2: a result without a round (written before todo 543) is still accepted",
          ingest(run_at(2, **hand), [review_result()], 3) == {"g1": "clean"})


def todo_497_tests():
    """Todo 497: the follow-ups of PR #880 (the hold key, stored phrasings, an idempotent incomplete count, the
    owner's release of an incomplete round, messages that point the right way, residue in the counter)."""
    crit = {"severity": "critical", "file": "d.py", "line": 4, "summary": "dismissed in round 1", "suggested_fix": "",
            "also": [], "refutations": ["no", "no"]}

    def cleared_round2(st, refs):
        """Round 1 holds `crit`, the owner clears it, round 2 dismisses `refs`; returns (outcome, run)."""
        run = pr_open_run()
        for _, entry in st._group_entries(run, "g1"):
            entry["review_baseline"] = {"round": 1, "head": "H", "files": {}}
        st.ingest_review(run, [review_result(refuted=[crit])], 1, git=clean_git)
        st.clear_hold(run, "g1", "owner: a false positive (2026-10-10)")
        for _, entry in st._group_entries(run, "g1"):
            entry["review_baseline"] = {"round": 2, "head": "H", "files": {}}
        return st.ingest_review(run, [review_result(refuted=refs)], 2, git=clean_git)["g1"], run

    # F1, failing closed: the round-1 repair moved the cleared critical from line 4 to line 6.
    both("497 F1: a cleared critical the repair moved to another line (same words) does not hold again",
         lambda st: cleared_round2(st, [dict(crit, line=6)])[0] == "clean",
         "        if phrasings and set(phrasings) <= here:\n", "        if False:\n")
    got, run = cleared_round2(state, [dict(crit, line=6, summary="a new bug here")])
    check("497 F1: ... but a moved line with a phrasing the owner never cleared still holds",
          got == "held" and "d.py:6" in run["todos"]["1"]["reason"], (got, run["todos"]["1"].get("reason")))

    # F1, failing open: a different critical at the cleared location joins its line and does not hold, but the
    # refuted comment and any hold or block reason name it.
    def named(st):
        outcome, r = cleared_round2(st, [dict(crit, summary="a different bug")])
        body = st.refuted_comment(r, "g1")
        return outcome == "clean" and "(cleared by the owner; new since the clear: a different bug)" in body
    both("497 F1: a new phrasing at a cleared location is named in the refuted comment", named,
         "        return [p for p in phrasings if p not in cleared[location]]\n", "        return []\n")
    _, run = cleared_round2(state, [dict(crit, summary="a different bug"),
                                    dict(crit, file="e.py", line=1, summary="a fresh critical")])
    check("497 F1: ... and in the reason when the group holds for another critical",
          run["todos"]["1"]["stage"] == "blocked"
          and "a critical the owner cleared gained a phrasing since: critical: d.py:4: a different bug"
          in run["todos"]["1"]["reason"], run["todos"]["1"].get("reason"))

    # F5: a cleared line reads as cleared; a failed repair no longer says the owner can clear it from there.
    _, run = cleared_round2(state, [crit])
    check("497 F5: refuted_comment marks a line the owner already cleared",
          "- critical: d.py:4 dismissed in round 1 (cleared by the owner)\n" in state.refuted_comment(run, "g1"),
          state.refuted_comment(run, "g1"))
    failed = pr_open_run()
    ingest(failed, [review_result(blocking=[{"severity": "high", "file": "a.py", "line": 1, "summary": "bug"}],
                                  refuted=[crit], repair=worker(["1"], status="failed"), residue=[])], 1)
    reason = failed["todos"]["1"]["reason"]
    check("497 F5: a failed round-1 repair's reason no longer says the owner must clear it there",
          "which the owner must clear" not in reason and "at its next review round" in reason, reason)

    # F2: a phrasing that contains " | " is stored as one phrasing and never appended again.
    piped = dict(crit, severity="high", summary="s", also=["a | b"])

    def stable(st):
        kept, phr = [], {}
        once = st._merge_refuted(kept, [piped], phr)
        twice = st._merge_refuted(once, [piped], phr)
        return twice == once == ["high: d.py:4 s | also: a | b"] and phr == {"high: d.py:4": ["s", "a | b"]}
    both("497 F2: a phrasing holding ' | ' is merged once, however often it is reported", stable,
         "        have = _line_phrasings(out[at], phrasings)\n", "        have = _line_phrasings(out[at])\n")
    run = pr_open_run()
    ingest(run, [review_result(refuted=[piped])], 1)
    ingest(run, [review_result(refuted=[piped])], 2)
    check("497 F2: the run file keeps the phrasings as a list beside the unchanged line, across rounds",
          run["todos"]["1"]["refuted"] == ["high: d.py:4 s | also: a | b"]
          and run["todos"]["1"]["refuted_phrasings"] == {"high: d.py:4": ["s", "a | b"]}, run["todos"]["1"])

    # F3: re-ingesting one incomplete output does not count it twice.
    def reingest(st):
        run = pr_open_run()
        for _, entry in st._group_entries(run, "g1"):
            entry["review_baseline"] = {"round": 1, "head": "H", "files": {}}
        out = [review_result(reviewers_ok=False)]
        first = st.ingest_review(run, out, 1, git=clean_git, source="/tmp/task-1.out")["g1"]
        second = st.ingest_review(run, out, 1, git=clean_git, source="/tmp/task-1.out")["g1"]
        e = run["todos"]["1"]
        return first == second == "rerun" and e["stage"] == "pr_open" and e["review_reruns"] == {"1": 1}
    both("497 F3: the same round-1 output ingested twice counts once (todo-resume's re-ingest)", reingest,
         '    if source and source in entries[0][1].get("review_counted", {}).get(key, []):\n',
         "    if False:\n")
    run = pr_open_run()
    for _, entry in state._group_entries(run, "g1"):
        entry["review_baseline"] = {"round": 1, "head": "H", "files": {}}
    for n in (1, 2):
        got = state.ingest_review(run, [review_result(reviewers_ok=False)], 1, git=clean_git, source=f"/tmp/{n}.out")
    check("497 F3: ... while a second, different incomplete output still blocks the group",
          got["g1"] == "blocked" and "incomplete twice" in run["todos"]["1"]["reason"], run["todos"]["1"])
    check("497 F3: the ingest-review CLI passes its output file as the source",
          "source=str(Path(args.output).resolve())" in Path(state.STATE_PY).read_text())

    # F4: the owner releases a group blocked by two incomplete rounds, once per round.
    check("497 F4: release-incomplete needs the owner's decision",
          raises(lambda: state.release_incomplete(copy.deepcopy(run), "g1", " ")))
    state.release_incomplete(run, "g1", "owner: the router flaked twice (2026-10-10)")
    e = run["todos"]["1"]
    # Todo 546 (#993-5) changed the count from 0 to one short of the limit: the release is one more try.
    check("497 F4 / 546 #5: it sends the group back to pr_open with the round before it done, one try left",
          e["stage"] == "pr_open" and e["review_round"] == 0 and e["review_reruns"] == {"1": state.MAX_INCOMPLETE - 1}
          and e["reason"] == "" and "round 1 released: owner: the router flaked" in e["owner_decision"], e)
    check("497 F4: ... and review-args then offers it for that round again",
          [p["group"] for p in state.review_args(run, 1, 0, git=clean_git, held={})] == ["g1"])
    got = state.ingest_review(run, [review_result(reviewers_ok=False)], 1, git=clean_git, source="/tmp/3.out")
    check("497 F4 / 546 #5: a released round that is incomplete once more blocks again, and stays blocked",
          got["g1"] == "blocked" and run["todos"]["1"]["stage"] == "blocked"
          and raises(lambda: state.release_incomplete(run, "g1", "owner: again (2026-10-10)")), run["todos"]["1"])
    other = pr_open_run()
    other["todos"]["1"].update(stage="blocked", reason="2 blocking findings after round 2")
    check("497 F4: it refuses a group blocked for any other reason",
          raises(lambda: state.release_incomplete(other, "g1", "owner: ok (2026-10-10)")))
    with tempfile.TemporaryDirectory() as tmp:
        runfile = Path(tmp) / "run.json"
        blocked = pr_open_run()
        blocked["todos"]["1"].update(stage="blocked", reason="review round 2 was incomplete twice (last: rerun, x)",
                                     review_round=1)
        state.save(blocked, runfile)
        rc = state.main(["release-incomplete", str(runfile), "g1", "--decision", "owner: retry (2026-10-10)"])
        saved = state.load(runfile)["todos"]["1"]
        check("497 F4: the release-incomplete command (round 2: back to pr_open with round 1 done)",
              rc == 0 and saved["stage"] == "pr_open" and saved["review_round"] == 1, (rc, saved))

    # F9: residue counts toward the two-strike counter, and residue then a rerun in one round blocks.
    run = pr_open_run()
    first = ingest(run, [review_result(residue=["stray.txt"])], 1)["g1"]
    check("497 F9: a residue outcome sets review_reruns", first == "residue" and run["todos"]["1"]["review_reruns"] ==
          {"1": 1}, (first, run["todos"]["1"]))
    second = ingest(run, [review_result(reviewers_ok=False)], 1)["g1"]
    check("497 F9: residue then a rerun in one round blocks the group",
          second == "blocked" and "incomplete twice (last: rerun" in run["todos"]["1"]["reason"], run["todos"]["1"])


def todo_541_tests():
    """Todo 541: the follow-ups of PR #982 that live in state.py and scan.py."""
    def f(sev, line, summary="s", file="a.py"):
        return {"severity": sev, "file": file, "line": line, "summary": summary, "suggested_fix": ""}

    # #982-1: an item the curator leaves out is kept as stored, and what curation dropped is listed.
    def merged_run():
        run = pr_open_run()
        ingest(run, [review_result(findings=[f("low", 2, "nit"), f("medium", 9, "real"), f("low", 30, "left out")])], 1)
        ingest(run, [review_result()], 2)
        state.set_group(run, "g1", "merged")
        return run
    curated = {"group": "g1", "ids": ["1"], "refuter_ok": True,
               "kept": [{"severity": "medium", "file": "a.py", "line": 9, "summary": "real", "also": ["nit"]}],
               "dropped": []}

    def omitted(st):
        run = merged_run()
        st.ingest_followups(run, [copy.deepcopy(curated)])
        record = run["groups"]["g1"]
        return ("low: a.py:30 left out" in record["curated"] and "1 item(s) the curator did not return" in
                record["curation"])
    both("541 #982-1: a follow-up the curator did not return is kept as stored, not lost", omitted,
         "        record[\"curated\"] = sorted(dict.fromkeys(kept + uncovered), key=_followup_rank)\n",
         "        record[\"curated\"] = sorted(dict.fromkeys(kept), key=_followup_rank)\n")
    run = merged_run()
    state.ingest_followups(run, [{**curated, "items": [], "kept": [], "dropped": [
        {"line": "medium: a.py:9 real", "why": "fixed on main: gone"}, {"line": "low: a.py:2 nit", "why": "refuted: no"},
        {"line": "low: a.py:30 left out", "why": "refuted: no"}]}])
    md = state.followups_md(run, "g1")
    check("541 #982-1: followups-md lists what curation dropped under its own heading",
          "Dropped by curation" in md and "- medium: a.py:9 real (fixed on main: gone)" in md, md)

    # #982-2: a pre-529 line is keyed by its leading file:line, so curation keeps it and a new finding merges.
    check("541 #982-2: a legacy follow-up line is keyed by its leading file:line",
          state._followup_key("old.py:1 legacy nit") == "old.py:1" and state._followup_key("no location") ==
          "no location", state._followup_key("old.py:1 legacy nit"))
    run = pr_open_run()
    run["todos"]["1"]["followups"] = ["old.py:1 legacy nit"]
    ingest(run, [review_result(findings=[f("low", 1, "new words", file="old.py")])], 1)
    check("541 #982-2: a new finding at a legacy line's location merges with it",
          run["groups"]["g1"]["followups"] == ["low: old.py:1 legacy nit | also: new words"], run["groups"]["g1"])
    run = pr_open_run()
    run["todos"]["1"]["followups"] = ["old.py:1 legacy nit"]
    ingest(run, [review_result()], 1)
    ingest(run, [review_result()], 2)
    state.set_group(run, "g1", "merged")
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "low", "file": "old.py", "line": 1, "summary": "legacy nit", "also": []}]}])
    check("541 #982-2: curation keeps a legacy line at its reported location",
          run["groups"]["g1"]["curated"] == ["low: old.py:1 legacy nit"]
          and not run["groups"]["g1"]["curation_dropped"], run["groups"]["g1"])

    # #982-4: an uncurated group is offered again; a curated one is not.
    run = merged_run()
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "kept": None, "dropped": [], "refuter_ok": False,
                                  "why": "the curator returned nothing"}])
    check("541 #982-4: a group left uncurated (a dead curator) is offered for curation again",
          len(state.followups_args(run, "/main")) == 1, run["groups"]["g1"])
    state.ingest_followups(run, [copy.deepcopy(curated)])
    check("541 #982-4: ... and a curated one is not", state.followups_args(run, "/main") == [])

    # #982-5: the index copy of the todo, which is what ships, is compared too.
    with tempfile.TemporaryDirectory() as tmp:
        run, repo, wt = blocked_world(tmp)
        path = wt / "todos" / "7-pending-p3-x.md"
        path.write_text(SAMPLE_TODO.replace("Pinned by tests.", "Pinned."))
        _g("-C", str(wt), "add", "todos/7-pending-p3-x.md")
        path.write_text(SAMPLE_TODO)
        check("541 #982-5: an edited criterion that is staged but restored on disk is still caught",
              state.execute_criteria(run, "7", str(wt)) == "criterion 0 was edited",
              state.execute_criteria(run, "7", str(wt)))

    # #982-6: ingest-execute reads the criteria in the worktree the group was given.
    seen = []
    run = ready_run([("1", ["a.py"])], workers=1)
    state.apply_grouping(run)
    b = state.execute_args(run, 0, "/m")[0]
    run["todos"]["1"]["worktree"] = "/wt/given"
    state.ingest_execute(run, [{"group": b["group"], "ids": ["1"], "retried": False,
                                "worker": worker(["1"]) | {"worktree": "/wt/given"}, "verdict": verdict(["1"])}],
                         criteria=lambda r, i, w: seen.append(w))
    check("541 #982-6: ingest-execute checks the criteria in the given worktree", seen == ["/wt/given"], seen)
    seen.clear()
    run = pr_open_run()
    ingest_res = state.ingest_review({**run}, [review_result(
        blocking=[{"severity": "high", "file": "a.py", "line": 1, "summary": "b"}], residue=[],
        repair=worker(["1"], tree="T2") | {"worktree": "/somewhere/else"}, verdict=verdict(["1"], "T2", "T2"))], 1,
        git=clean_git, criteria=lambda r, i, w: seen.append(w))
    check("541 #982-6: a round-1 repair's criteria are read in the recorded PR worktree, not the reported one",
          seen == ["/wt/g1"], (seen, ingest_res))

    # #982-7: the real recovery is named, a branch left without its directory is refused, roots are absolute.
    def fake(existing_branch):
        def git(repo, *args):
            if args[:2] == ("rev-parse", "--verify"):
                if existing_branch:
                    return "abc\n"
                raise RuntimeError("no such ref")
            if args[:1] == ("rev-parse",):
                return "other-branch\n"
            return ""
        return git
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "wts"
        (root / "sweep-r-g1").mkdir(parents=True)
        brief = {"group": "g1", "ids": ["1"], "main_root": tmp, "reverify": None}
        run1 = {"run_id": "r", "todos": {"1": {}}}
        _, err = expect(lambda: state.add_worktrees(run1, [dict(brief)], root, git=fake(False)))
        # Todo 546 (#993-3) changed this: the recovery moves the worktree and renames its branch, deleting nothing.
        check("541 #982-7 / 546 #3: a path in the way names a recovery that works and deletes nothing",
              isinstance(err, RuntimeError) and "worktree move" in str(err) and "branch -m" in str(err)
              and "worktree remove" not in str(err) and "branch -D" not in str(err) and "--force" not in str(err), err)
        (root / "sweep-r-g1").rmdir()
        _, err = expect(lambda: state.add_worktrees(run1, [dict(brief)], root, git=fake(True)))
        check("541 #982-7: a branch left behind without its directory is refused before `worktree add -b`",
              isinstance(err, RuntimeError) and "already exists, but" in str(err), err)
        check("546 #3: ... and its recovery prunes and renames the branch, never `branch -D`",
              "worktree prune" in str(err) and "branch -m" in str(err) and "branch -D" not in str(err), err)
        # Todo 551 (#1005 finding 6): a second collision the same day names a free aside, not the first one again.
        today = datetime.date.today().isoformat()
        (root / "sweep-r-g1").mkdir()
        (root / f"sweep-r-g1.aside-{today}").mkdir()
        _, err = expect(lambda: state.add_worktrees(run1, [dict(brief)], root, git=fake(False)))
        check("551 #6: an aside directory already there from today makes the hint name `-2` for the move and the branch",
              f"wts/sweep-r-g1.aside-{today}-2` (if" in str(err) and f"worktree-sweep-r-g1.aside-{today}-2`" in str(err), err)
        (root / "sweep-r-g1").rmdir()
        (root / f"sweep-r-g1.aside-{today}").rmdir()

        def taken_aside(repo, *args):
            if args[:2] == ("rev-parse", "--verify"):
                if args[-1] in ("refs/heads/worktree-sweep-r-g1", f"refs/heads/worktree-sweep-r-g1.aside-{today}"):
                    return "abc\n"
                raise RuntimeError("no such ref")
            return ""
        _, err = expect(lambda: state.add_worktrees(run1, [dict(brief)], root, git=taken_aside))
        check("551 #6: an aside branch already there from today makes the rename name `-2`",
              f"branch -m worktree-sweep-r-g1 worktree-sweep-r-g1.aside-{today}-2`" in str(err), err)
        cwd = os.getcwd()
        os.chdir(tmp)
        try:
            rel = [dict(brief, main_root=".")]
            state.add_worktrees({"run_id": "r", "todos": {"1": {}}}, rel, "wts", git=fake(False))
        finally:
            os.chdir(cwd)
        check("541 #982-7: a relative --main-root and --worktree-root record absolute paths",
              os.path.isabs(rel[0]["worktree"]) and os.path.isabs(rel[0]["main_root"]), rel)

    # Todo 640 #9: a --worktree-root outside .claude/worktrees/ makes worktrees where the git guard never lets a
    # worker stage, so execute-args refuses it before anything runs.
    with tempfile.TemporaryDirectory() as tmp:
        main = Path(tmp) / "repo"
        ok = [main / ".claude" / "worktrees", main / ".claude" / "worktrees" / "sub", Path(tmp) / ".claude" / "worktrees"]
        bad = [Path(tmp) / "wts", Path(tmp) / "other" / ".claude" / "worktrees", main / "worktrees"]
        refused = []
        for root in ok + bad:
            try:
                state.check_worktree_root(root, main)
            except state.TransitionError:
                refused.append(root)
        check("640 #9: a root at or under a .claude/worktrees at or above the main root is accepted, others refused",
              refused == bad, refused)
        pilot = main / ".claude" / "worktrees" / "pilot"
        try:
            state.check_worktree_root(main / ".claude" / "worktrees", pilot)
            pilot_ok = True
        except state.TransitionError:
            pilot_ok = False
        check("640 #9: the pilot layout (main root under REPO/.claude/worktrees) may use REPO's worktrees dir", pilot_ok)
        runfile = Path(tmp) / "run.json"
        state.save({"run_id": "r", "groups": {}, "todos": {}, "waves": []}, runfile)
        before = runfile.read_text()
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = state.main(["execute-args", str(runfile), "--wave", "0", "--main-root", str(main),
                             "--worktree-root", str(Path(tmp) / "wts")])
        check("640 #9: execute-args refuses such a --worktree-root (exit 2, naming the guard) and saves nothing",
              rc == 2 and "worktree of this repository" in err.getvalue() and runfile.read_text() == before,
              (rc, err.getvalue()))
        help_text = io.StringIO()
        with contextlib.redirect_stdout(help_text), contextlib.suppress(SystemExit):
            state.main(["execute-args", "--help"])
        check("640 #9: execute-args --help says where the worktree root must be",
              "guard lets a worker stage only there" in " ".join(help_text.getvalue().split()), help_text.getvalue())

    # #982-10: anchored, negated, `..` and symlinked .worktreeinclude entries never raise, and never copy a link.
    with tempfile.TemporaryDirectory() as tmp:
        main, wt = Path(tmp) / "main", Path(tmp) / "wt"
        (main / "backend").mkdir(parents=True)
        wt.mkdir()
        (main / "backend" / ".env").write_text("K=v\n")
        (Path(tmp) / "outside.txt").write_text("secret\n")
        (main / "link.txt").symlink_to(Path(tmp) / "outside.txt")
        (main / ".worktreeinclude").write_text("/backend/.env\n!backend/x\n../outside.txt\nlink.txt\n")
        _, err = expect(lambda: state._copy_worktreeinclude(str(main), wt, lambda *a: ""))
        check("541 #982-10: an anchored entry is copied; a negation, a `..` and a symlink are skipped, nothing raises",
              err is None and (wt / "backend" / ".env").read_text() == "K=v\n" and not (wt / "link.txt").exists()
              and not (Path(tmp) / "outside.txt").samefile(wt / "backend" / ".env"), err)

    # #982-11: a worker that reports another worktree fails with that path recorded, and `worktrees` lists it.
    run = ready_run([("1", ["a.py"])], workers=1)
    state.apply_grouping(run)
    b = state.execute_args(run, 0, "/m")[0]
    run["todos"]["1"]["worktree"] = "/wt/given"
    state.ingest_execute(run, [{"group": b["group"], "ids": ["1"], "retried": False,
                                "worker": worker(["1"]) | {"worktree": "/wt/stray"}, "verdict": verdict(["1"])}])
    check("541 #982-11: the stray worktree is recorded and listed",
          run["todos"]["1"]["stray_worktree"] == "/wt/stray"
          and state.recorded_worktrees(run)["1"] == ["/wt/given", "/wt/stray"], state.recorded_worktrees(run))

    # #982-12: after Land, only a box Land may flip may change, never back; a recorded marker must stay.
    base = SAMPLE_TODO
    flipped = base.replace("- [ ] The code works.", "- [x] The code works.")
    check("541 #982-12: after Land, a box flipped on a verified index passes and one on an unverified index fails",
          state.criteria_problem(base, flipped, ignore_boxes=True, flippable={0}) is None
          and state.criteria_problem(base, flipped, ignore_boxes=True, flippable={1}) == "criterion 0's box changed")
    check("541 #982-12: ... and a box unchecked after Land fails",
          state.criteria_problem(flipped, base, ignore_boxes=True, flippable={0}) == "criterion 0's box changed")
    marker = "→ todo 8 (re-pointed 2026-10-10)"
    check("541 #982-12: a recorded re-point whose marker was removed is an edit",
          state.criteria_problem(base, base, [{"index": 1, "to": "8", "marker": marker}])
          == "criterion 1 lost its re-point marker")

    # #982-13: a re-verify brief needs the blocked attempt's tree.
    with tempfile.TemporaryDirectory() as tmp:
        entry = {"worktree": tmp, "path": "todos/7.md"}
        check("541 #982-13: _reverify_tree refuses an entry with no tree_id",
              raises(lambda: state._reverify_tree("7", entry, lambda *a: "T\n")))


def todo_492_tests():
    """Todo 492 AC1 (owner decision 2026-10-10): the owner's dated confirmation of an owner-only criterion is
    recorded by `state.py confirm` and briefed to the verifier, in execute and in review."""
    decision = "the prod email arrived (2026-10-10)"
    run = ready_run([("1", ["a.py"])], workers=1)
    check("492 AC1: confirm needs the owner's words and a real date",
          raises(lambda: state.confirm(copy.deepcopy(run), "1", 1, " ", "2026-10-10"))
          and raises(lambda: state.confirm(copy.deepcopy(run), "1", 1, decision, "today")))
    triaged = copy.deepcopy(run)
    triaged["todos"]["1"]["stage"] = "triaged"
    check("492 AC1: confirm refuses a todo Decide has not moved yet (decide writes owner_decision over)",
          raises(lambda: state.confirm(triaged, "1", 1, decision, "2026-10-10")))
    run["todos"]["1"]["owner_decision"] = "ship it (2026-10-09)"
    with tempfile.TemporaryDirectory() as tmp:
        runfile = Path(tmp) / "run.json"
        state.save(run, runfile)
        rc = state.main(["confirm", str(runfile), "1", "--index", "1", "--decision", decision, "--date", "2026-10-10"])
        run = state.load(runfile)
    e = run["todos"]["1"]
    check("492 AC1: the confirm command records a dated record and appends it to owner_decision",
          rc == 0 and e["confirmed"] == [{"index": 1, "date": "2026-10-10", "decision": decision}]
          and e["owner_decision"] == f"ship it (2026-10-09); criterion 1 confirmed by the owner (2026-10-10): {decision}",
          (rc, e))
    state.apply_grouping(run)
    b = state.execute_args(run, 0, "/m")[0]
    check("492 AC1: execute-args briefs the confirmation", b["confirmed"] == {"1": [{"index": 1, "date": "2026-10-10"}]},
          b)
    state.ingest_execute(run, [{"group": b["group"], "ids": ["1"], "retried": False, "worker": worker(["1"]),
                                "verdict": verdict(["1"]) | {"ac": [{"todo": "1", "index": 0, "verified": True,
                                                                     "note": ""}]}}])
    check("492 AC1: confirm refuses a todo already briefed", raises(lambda: state.confirm(run, "1", 0, decision,
                                                                                          "2026-10-10")))
    state.set_group(run, b["group"], "pr_open", pr=5)
    for _, entry in state._group_entries(run, b["group"]):
        entry["slot"] = 1
    prs = state.review_args(run, 1, 0, git=clean_git, held={})
    check("492 AC1: review-args briefs it too", prs and prs[0]["confirmed"] == {"1": [{"index": 1,
                                                                                     "date": "2026-10-10"}]}, prs)
    flipped = SAMPLE_TODO.replace("- [ ] A walkthrough", "- [x] A walkthrough")
    check("492 AC1 / 541 #982-12: after Land, an owner-confirmed box may be ticked though the verifier's list "
          "does not verify it", state.criteria_problem(SAMPLE_TODO, flipped, ignore_boxes=True, flippable={1})
          is None)


def todo_546_tests():
    """Todo 546: the follow-ups of PR #993 that live in state.py (#3 and #5 changed the 541/497 checks above)."""
    def f(sev, line, summary="s", file="a.py"):
        return {"severity": sev, "file": file, "line": line, "summary": summary, "suggested_fix": ""}

    # #4: confirm refuses a blocked todo that already has a PR (it is never re-executed or re-verified).
    run = pr_open_run()
    run["todos"]["1"].update(stage="blocked", reason="2 blocking findings after round 2")
    check("546 #4: confirm refuses a blocked todo with a PR",
          raises(lambda: state.confirm(run, "1", 0, "it works (2026-10-10)", "2026-10-10"))
          and "confirmed" not in run["todos"]["1"], run["todos"]["1"])
    nopr = copy.deepcopy(run)
    nopr["todos"]["1"].pop("pr")
    check("546 #4: ... while a blocked todo without one is still confirmed",
          state.confirm(nopr, "1", 0, "it works (2026-10-10)", "2026-10-10")["index"] == 0)

    # #6 and beyond-the-cap: what ingest-followups counts as accounted for.
    def merged_run(findings):
        r = pr_open_run()
        ingest(r, [review_result(findings=findings)], 1)
        ingest(r, [review_result()], 2)
        state.set_group(r, "g1", "merged")
        return r
    run = merged_run([f("medium", 9, "real"), f("low", 2, "nit")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "kept": [], "dropped": [
        {"line": "medium: a.py:9 real | also: nit", "why": "refuted: wrong"}]}])
    check("546 #6: a duplicate merged into a refuted item does not come back as uncovered",
          run["groups"]["g1"]["curated"] == [] and "did not return" not in run["groups"]["g1"]["curation"],
          run["groups"]["g1"])
    run = merged_run([f("medium", 9, "real"), f("low", 2, "nit")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "high", "file": "a.py", "line": 9, "summary": "real", "also": ["nit"]}]}])
    record = run["groups"]["g1"]
    check("546 (beyond the cap): an item rejected for its severity leaves the stored lines it covered in place",
          record["curated"] == ["medium: a.py:9 real", "low: a.py:2 nit"]
          and any("a.py:9" in d["line"] for d in record["curation_dropped"]), record)
    run = merged_run([f("low", 2, "nit")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "low", "file": "made-up.py", "line": 1, "summary": "invented", "also": ["nit"]}]}])
    check("546 (beyond the cap): an item rejected for its location does not cover a stored phrasing",
          run["groups"]["g1"]["curated"] == ["low: a.py:2 nit"], run["groups"]["g1"])
    # Todo 551 (#1005 finding 3): a drop is held to the same checks as a kept item.
    run = merged_run([f("low", 2, "nit")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "kept": [], "dropped": [
        {"line": "low: made-up.py:1 invented | also: nit", "why": "refuted: wrong"}]}])
    check("551 #3: a drop at a location the review never reported covers nothing; the stored line stays",
          run["groups"]["g1"]["curated"] == ["low: a.py:2 nit"]
          and any("did not report" in d["why"] for d in run["groups"]["g1"]["curation_dropped"]), run["groups"]["g1"])
    run = merged_run([f("medium", 9, "missing test"), f("low", 4, "missing test", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "kept": [], "dropped": [
        {"line": "medium: a.py:9 missing test", "why": "refuted: there is one"}]}])
    check("551 #3: a dropped phrasing does not cover an identical summary in another file the curator left out",
          run["groups"]["g1"]["curated"] == ["low: b.py:4 missing test"], run["groups"]["g1"])
    # Todo 577 #2: a KEPT phrasing covers one stored line too, not every identical one in other files.
    run = merged_run([f("medium", 9, "missing test"), f("low", 4, "missing test", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "medium", "file": "a.py", "line": 9, "summary": "missing test", "also": []}]}])
    check("577 #2: a kept phrasing does not hide an identical stored summary in another file",
          run["groups"]["g1"]["curated"] == ["medium: a.py:9 missing test", "low: b.py:4 missing test"],
          run["groups"]["g1"])
    # Todo 577 #3: ... nor one far away in the same file that nobody merged,
    run = merged_run([f("medium", 9, "missing test"), f("low", 80, "missing test")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "kept": [], "dropped": [
        {"line": "medium: a.py:9 missing test", "why": "refuted: there is one"}]}])
    check("577 #3: a dropped phrasing does not swallow an identical, unmerged summary elsewhere in its file",
          run["groups"]["g1"]["curated"] == ["low: a.py:80 missing test"], run["groups"]["g1"])
    # ... while a duplicate the curator merged from ANOTHER file stays covered, refuted or kept (the 546 rule).
    run = merged_run([f("medium", 9, "real"), f("low", 2, "the same thing in other words", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "kept": [], "dropped": [
        {"line": "medium: a.py:9 real | also: the same thing in other words", "why": "refuted: wrong"}]}])
    check("577 #3: a refuted cross-file merged duplicate stays refuted, not an uncovered follow-up",
          run["groups"]["g1"]["curated"] == [] and "did not return" not in run["groups"]["g1"]["curation"],
          run["groups"]["g1"])
    run = merged_run([f("medium", 9, "real"), f("low", 2, "the same thing in other words", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "medium", "file": "a.py", "line": 9, "summary": "real",
         "also": ["the same thing in other words"]}]}])
    check("577 #3: ... and a kept cross-file merge covers its duplicate the same way",
          run["groups"]["g1"]["curated"] == ["medium: a.py:9 real | also: the same thing in other words"],
          run["groups"]["g1"])
    # Todo 596 #2: the curator lists an identical merged phrasing once per merged item (todo-followups.js), so
    # each stored copy is covered, and the stored line says the phrasing once.
    run = merged_run([f("medium", 9, "missing test"), f("low", 4, "missing test", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "medium", "file": "a.py", "line": 9, "summary": "missing test", "also": ["missing test"]}]}])
    check("596 #2: two identical items merged, the phrasing listed once per item: both covered, said once",
          run["groups"]["g1"]["curated"] == ["medium: a.py:9 missing test"]
          and "did not return" not in run["groups"]["g1"]["curation"], run["groups"]["g1"])
    run = merged_run([f("medium", 9, "real"), f("low", 2, "nit"), f("low", 4, "nit", file="b.py")])
    state.ingest_followups(run, [{"group": "g1", "ids": ["1"], "refuter_ok": True, "dropped": [], "kept": [
        {"severity": "medium", "file": "a.py", "line": 9, "summary": "real", "also": ["nit", "nit"]}]}])
    check("596 #2: ... and so is a phrasing merged twice into one item's `also`",
          run["groups"]["g1"]["curated"] == ["medium: a.py:9 real | also: nit"]
          and "did not return" not in run["groups"]["g1"]["curation"], run["groups"]["g1"])

    # Beyond the cap: a re-verify brief records an absolute --main-root too.
    with tempfile.TemporaryDirectory() as tmp:
        cwd = os.getcwd()
        os.chdir(tmp)
        try:
            run = {"run_id": "r", "todos": {"1": {"main_root": "."}}}
            briefs = [{"group": "g1", "ids": ["1"], "main_root": ".", "reverify": {"tree_id": "T"}}]
            state.add_worktrees(run, briefs, "wts", git=lambda *a: "")
        finally:
            os.chdir(cwd)
        check("546 (beyond the cap): a re-verify brief and its entry get an absolute main_root",
              os.path.isabs(briefs[0]["main_root"]) and os.path.isabs(run["todos"]["1"]["main_root"])
              and "worktree" not in briefs[0], (briefs, run))

    # Beyond the cap, checked and declined: a stray worktree on the retry does not overwrite the first, because
    # the retry (failed -> ready) moves the attempt's fields, stray_worktree included, to `previous`.
    run = ready_run([("1", ["a.py"])], workers=1)
    state.apply_grouping(run)
    b = state.execute_args(run, 0, "/m")[0]
    run["todos"]["1"]["worktree"] = "/wt/given"
    state.ingest_execute(run, [{"group": b["group"], "ids": ["1"], "retried": False,
                                "worker": worker(["1"]) | {"worktree": "/wt/stray1"}, "verdict": verdict(["1"])}])
    state.transition(run, "1", "ready")
    state.apply_grouping(run)
    b = state.execute_args(run, 1, "/m")[0]
    run["todos"]["1"]["worktree"] = "/wt/given2"
    state.ingest_execute(run, [{"group": b["group"], "ids": ["1"], "retried": False,
                                "worker": worker(["1"]) | {"worktree": "/wt/stray2"}, "verdict": verdict(["1"])}])
    listed = state.recorded_worktrees(run).get("1", [])
    check("546 (beyond the cap): both stray worktrees of two attempts are listed",
          "/wt/stray1" in listed and "/wt/stray2" in listed, listed)


def raises(fn, exc=state.TransitionError):
    try:
        fn()
    except exc:
        return True
    return False


def expect(fn):
    """Call fn(), returning (result, None) on success or (None, exc) on any
    exception -- S4: a check that expects fn() to SUCCEED must still print a
    clean FAIL when a regression makes it raise, instead of aborting the
    whole suite with an uncaught traceback."""
    try:
        return fn(), None
    except Exception as exc:  # noqa: BLE001 -- deliberately broad, see docstring
        return None, exc


if __name__ == "__main__":
    sys.exit(main())
