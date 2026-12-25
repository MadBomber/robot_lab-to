# Settings Reference

Every `robot_lab-to` setting, its default, and what it controls. Every setting is
a `RobotLab::To.run` keyword argument; settings with a bundled default can also be
supplied via a config file or an `ROBOT_LAB_TO_*` environment variable, and those
with a **CLI** line via a flag (see [the cascade](index.md#the-cascade)). Settings
marked CLI-only have no config-file or environment-variable form.

## Model & provider

### `provider`

- **Default:** `openai`
- **CLI:** `--provider NAME`

The LLM provider, passed through to RobotLab / RubyLLM. Use `anthropic`,
`openai`, etc. For **local LM Studio models**, set this to `lms` (the
ruby_llm-providers-lms gem is a `robot_lab` dependency and is loaded on
demand) — see
[LM Studio Setup](../local-models/lm-studio.md).

### `model`

- **Default:** `gpt-5.5`
- **CLI:** `--model MODEL`

The model identifier for the chosen provider (e.g. `claude-sonnet-4-6`,
`gpt-5.5`, `qwen4-35b-a3b-mlx`).

### `stream`

- **Default:** `true`
- **CLI:** `--no-stream` to disable

Whether to stream the model response. Streaming enables per-chunk token
accounting and mid-iteration token-budget enforcement. With streaming off,
tokens are accounted from each iteration's result instead. See
[LM Studio Setup](../local-models/lm-studio.md).

## Loop control

### `max_iterations`

- **Default:** *(unset — no limit)*
- **CLI:** `--max-iterations N`

Stop after `N` iterations. CLI-only; strongly recommended for unattended runs.

### `max_tokens`

- **Default:** *(unset — no limit)*
- **CLI:** `--max-tokens N`

Stop once cumulative input+output tokens reach `N`. CLI-only.

### `max_consecutive_failures`

- **Default:** `3`
- **CLI:** `--max-consecutive-failures N`

Abort after `N` consecutive failed iterations. Resets to zero on each successful,
committed iteration. The primary safety net against a run going nowhere.

### `max_verify_repairs`

- **Default:** `2`
- **CLI:** `--max-verify-repairs N`

When the robot claims success but `verify_command` fails, the orchestrator hands
the failure output back to the **same** robot — its chat and working tree intact —
and lets it fix the code, re-verifying after each attempt, up to `N` times before
rolling the iteration back. Nothing commits until the gate is green, so the git
history stays clean; a near-miss just isn't discarded. Set to `0` to roll back
immediately on the first verify failure. See [Verification Gate](../concepts/verification.md).

### `stop_when`

- **Default:** *(unset)*
- **CLI:** `--stop-when "<condition>"`

A natural-language condition the robot evaluates after each successful iteration.
When the robot judges it met, the run stops. CLI-only. See
[Stop Conditions](../concepts/stop-conditions.md).

### `max_submit_nudges`

- **Default:** `1`

How many times to re-prompt a robot that finished without calling
`submit_iteration_result`. Recovers the "thinks but doesn't act" case before
counting the iteration as a failure.

### `max_retries`

- **Default:** `2`

How many consecutive *errors* (exceptions, e.g. transient API failures) to retry
before aborting. Retries use an interruptible exponential backoff
(`60 × 2ⁿ⁻¹` seconds: 60, 120, 240, …).

### `max_tool_rounds`

- **Default:** `100`

Passed to the robot — the maximum number of tool-call rounds within a single
iteration before RobotLab's circuit breaker stops it.

## Verification

### `verify_command`

- **Default:** *(unset — no verification)*
- **CLI:** `--verify-command "CMD"`

A command that must exit `0` before a robot's claimed success is committed.
CLI-only. See [Verification Gate](../concepts/verification.md).

### `verify_timeout`

- **Default:** `600` (seconds)
- **CLI:** `--verify-timeout SECONDS`

Maximum time `verify_command` may run before its whole process group is stopped
and the gate fails. The group gets SIGTERM, then SIGKILL 2 seconds later if
anything is still running. Output printed before the timeout is kept. `0` means
no limit. The same limit applies to `eval_measure`, where a timeout means no score
rather than a failed gate. See
[How it runs](../concepts/verification.md#how-it-runs).

## Evals (scoring)

CLI-only (no YAML default) unless noted. See [Evals](../concepts/evals.md) for
the full behavioral model.

### `eval`

- **Default:** *(unset — `Evals::Code` if `verify_command`/`eval_measure`/
  `eval_target` is set, else the unscored `Evals::Null`)*
- **CLI:** `--eval code|null|prose`

Selects the scoring strategy. Via the Ruby API, `eval:` also accepts an instance
responding to `#score`, a proc, or a `Symbol` registered with
`RobotLab::To.register_eval` — the CLI flag itself only resolves the three named
strings.

### `eval_measure`

- **Default:** *(unset)*
- **CLI:** `--measure CMD`

A command that prints a number to stdout (higher = better) — the descent signal
for `Evals::Code`. Setting this alone (without `verify_command`) still selects
`Evals::Code`, not `Evals::Null`. The first number on stdout is the score, whatever
the exit status; stderr is not searched. A command that prints no number, cannot be
started, or is stopped at `verify_timeout` has no score: it is not an improvement and
does not meet `eval_target`. See
[Evals](../concepts/evals.md#evalscode-measured-descent).

### `eval_target`

- **Default:** *(unset)*
- **CLI:** `--target FLOAT`

Stop the run once `eval_measure`'s value reaches this (`Evals::Code`).

### `eval_spec`

- **Default:** *(unset)*
- **CLI:** `--spec PATH`

The spec/outline artifact `Evals::Prose`'s judge measures the draft against.
Automatically added to `Evals::Prose#protected_paths` — locked from robot edits
by `GraderLock`.

### `eval_floor`

- **Default:** *(unset)*
- **CLI:** `--floor CMD`

An optional mechanizable check (e.g. link validation, outline coverage) that
must pass before `Evals::Prose` calls the judge at all. A failing floor is
scored `:worse` without spending a judge call.

### `eval_judge_model`

- **Default:** *(unset — falls back to `model`)*
- **CLI:** `--judge-model MODEL`

The model used for `Evals::Prose`'s pairwise judge. Defaults to the doer's own
`model`; set this to use a different (often cheaper, or deliberately more
skeptical) model for the judge role.

### `stop_on_plateau`

- **Default:** *(unset — off)*
- **CLI:** `--stop-on-plateau N`

Stop after `N` consecutive iterations with no committed improvement. The
primary terminator for `Evals::Prose`, which never sets a measurable target. See
[Stop Conditions](../concepts/stop-conditions.md#plateau-no-improvement).

### `require_improvement`

- **Default:** `true` (CLI/Ruby-only hardcoded default; not in `defaults.yml`)
- **CLI:** `--[no-]require-improvement`

When true, a gate-passing iteration that doesn't beat the parent commit's score
is rolled back rather than committed. `--no-require-improvement` restores
"commit any gate-passing success."

### `protect_paths`

- **Default:** `[]`
- **CLI:** `--protect-path GLOB` (repeatable)

Extra grader files (globs) locked from robot writes/edits/bash, on top of
whatever the configured eval's `#protected_paths` already locks. Always
enforced via `Guards::GraderLock` when the resolved set is non-empty —
independent of `local_guards`.

## Local models

### `local_guards`

- **Default:** `false`
- **CLI:** `--local-guards`

Attach the built-in file tools (`read`, `write`, `edit`, `bash`) and the
small-model guardrail hooks. Designed for local models that need a more
constrained, forgiving tool surface. See [Local Models](../local-models/index.md).

### `write_guard`

- **Default:** `true` (Ruby-only — no CLI flag)
- **Ruby:** `RobotLab::To.run(..., write_guard: false)`

When `local_guards` is on, `write_guard: false` drops `Guards::WriteGuard` from
the installed set (`Guards.install(..., except: [Guards::WriteGuard])`), letting
the robot freely overwrite a file it is iteratively refining — WriteGuard
otherwise refuses `write` on a file that already exists and redirects to `edit`,
which is unhelpful for a robot rewriting a whole prose draft each pass. See
[Guardrails](../local-models/guardrails.md).

## Decisions (human-in-the-loop)

### `decisions_enabled`

- **Default:** `true`
- **CLI:** `--no-decisions` to disable

Give the robot the `request_decision` tool so it can escalate a choice it should
not make alone as a decision file under `runs/<run_id>/decisions/`.

### `decision_mode`

- **Default:** `wait`
- **CLI:** `--decision-mode wait|exit`

What a pending **blocking** decision does to the loop: `wait` polls the decision
file until it is resolved; `exit` stops the run so it can be continued later with
`robot-to --resume <run_id>`.

### `decision_wait_poll`

- **Default:** `30` (seconds)
- **CLI:** `--decision-poll SECONDS`

Seconds between polls of the decision files in `wait` mode.

### `decision_timeout`

- **Default:** *(unset — wait indefinitely)*
- **CLI:** `--decision-timeout SECONDS`

Maximum seconds to wait on a blocking decision in `wait` mode before the run
stops with `awaiting human decision (timed out after Ns)`.

## Git & output

### `commit_format`

- **Default:** `default`
- **CLI:** `--commit-format default|conventional`

How commit messages are formatted:

=== "default"

    `robot-to <iteration>: <summary>`

=== "conventional"

    `chore: <summary>` — the submitted result carries no `type`/`scope`, so the
    type is always `chore`. Follows [Conventional Commits](https://www.conventionalcommits.org/).

### `run_dir`

- **Default:** `.robot_lab_to`
- **CLI:** `--run-dir PATH`

Where run state (`runs/<run_id>/`) is written. Added to `.git/info/exclude`
automatically.

### `debug`

- **Default:** `false`
- **CLI:** `--debug`

Keep verbose RubyLLM/RobotLab provider logging enabled. The JSONL event log is
written regardless.

---

See the [CLI Reference](cli.md) for the command-line form of every option.
