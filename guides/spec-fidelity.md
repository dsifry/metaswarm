# Spec Fidelity

Tests written from the same understanding as the code prove that the code matches that understanding. They do not prove that the understanding matches the spec. These six rules put independent checks between the two. They apply when a task has a written spec, issue or brief that describes behaviour.

Keep them proportional: a spec with no conflict and no named output costs one careful read, one saved copy, its examples kept as tests, and one clean run, nothing more.

## 1. Settle contradictions with evidence

A spec contradicts itself when two statements, or a statement and an example, cannot both hold as written. Do not settle it with the first reading that explains the example you noticed.

1. Quote every statement and example that touches the behaviour, with its section, including the error rules, the stopping conditions, headings and example titles. Search the whole spec for them: a table that leaves out a statement can pick the wrong reading.
2. Write the plausible readings, at least two. Include one that keeps the stated order and wording as literally as possible.
   For a rule about order, priority or fallback, a reading states three things: what the result is, which steps run, and when processing stops. Two readings with the same result can still differ on whether a step that does not decide the result is run, checked or able to fail.
3. Make a table: one row per quoted statement or example, one column per reading, each cell "fits" or "breaks".
4. Find an input for which the readings give different results. If no realistic input does, the choice is technical: pick one and move on.
5. Prefer the reading that breaks the fewest statements. Examples are evidence, not an override: an example often fits several readings.
6. If readings tie, prefer the one that reports bad input over the one that hides it.

The result is a requirement choice (see Signal fields in `guides/delivery-scope.md`). When a user can answer, ask, with the table's outcome as the recommendation. When nobody can answer, take the recommendation. Either way, record the quoted conflict, the readings and the distinguishing input, and turn that input into a test.

## 2. Review blind first

A reviewer who is told how the author read the spec tends to check the code against that reading.

- **Orchestrator:** give the reviewer the spec verbatim, the DoD items and the diff command. Leave out the author's interpretation, its reasons and any "this is intentional" note. Answers the user confirmed are not interpretation: pass them.
- **Reviewer:** before opening the diff, code or tests, read the spec and write down the expected behaviour: the result for each rule, what happens on each kind of bad input, and any contradictions you see, with your own reading under rule 1. Then compare the code with your list.
- A difference between your list and the code is a finding even when the code's comments or tests explain it. Give the spec quote and an input that shows the difference.

### When author and reviewer disagree

A difference about what the spec means is not settled by the author, and the reviewer's reading is not right by default either.

1. If a user can answer, ask (see Decision requests in `guides/delivery-scope.md`).
2. Otherwise get one third reading from a fresh reviewer. Its brief holds only the spec, verbatim, and a neutral question about the behaviour. It does not say that there is a disagreement, and it leaves out both readings, the code and the diff. Ask for the rule 1 table.
3. Merge the three tables: every statement anyone quoted, against every reading anyone proposed. Take the reading that breaks the fewest statements, then rule 1 step 6 for a tie. This is not a vote.
4. Record the merged table with the decision, and mention the disagreement in the final report.

Do this once per disagreement, and only when the readings differ for a realistic input.

### When another round is worth it

A fresh reviewer can always find one more unusual case, so rounds need a reason.

- A finding about behaviour that quotes the statement or example that the program breaks, with an input of a kind the spec describes and the result you saw, is `blocker: yes`: divergence from the written spec is at least major, with the quote in `protects`. A crash, lost data or a regression on such an input counts too. When two statements conflict, a quote of the one that rule 1 sets aside does not by itself make a blocker: report the contradiction (rule 1).
- Quoting the spec is one way to block, never a precondition for blocking: any other critical or major finding with `protects` still blocks under the finding contract in `guides/delivery-scope.md`.
- The finding contract decides first: a finding it makes a blocker stays one, even for input nobody asked for. Other findings are follow-ups: input nobody asked for, style, and wording the spec does not fix. Fix it now if it is small, with a test that fails first. That fix does not call for another review.
- Run another round only after fixing a blocker. The new reviewer still works blind, from the whole spec.

## 3. Use the spec's vocabulary

The spec's terms are the ones users search for and other programs match on.

- In errors, logs, output fields and help text, name things as the spec names them: its term for the condition, the field and the kind of value. Do not swap in a synonym.
- Say what is wrong, where, and with which value, in those terms.
- When a later spec names a condition that the program already reports, update the older message to match, unless a spec fixed its exact text.

**Check the real messages before you finish.** Write this table, one row for each condition the spec says is an error, invalid, required or not allowed, headings and example titles included:

| Condition, quoted from the spec | The spec's word for it | Message printed, copied from a real run |
|---|---|---|

Trigger each one; do not fill in the last column from the code. The word in the second column, or a plain form of it, must appear in the third. Correct each row where it does not. The reviewer makes the same table from the spec and the program, not from yours.

The message names the condition in those words. A flag, field or function name does not replace them: a user who reads "`--max-age` is absent" has not been told that the maximum age must be positive.

Do not guess at wording the spec does not contain.

## 4. Run the finished program from a clean copy

Tests run inside the project, with its tooling and configuration. Users do not.

1. Export the candidate tree to an empty directory: HEAD plus the files that will be committed, exactly as they will be committed, new, changed and deleted files included, ignored files and every other file left out. In orchestrated execution the files that will be committed are the work unit's file scope; otherwise they are the files you will commit. Install only the declared dependencies. Run it from the project root with `<files to commit>` filled in. It uses a temporary index and leaves the real index alone, and on a failure it removes its temporary directories:

   ```bash
   ( set -o pipefail; FILES=(<files to commit>) && IDX_DIR= && OUT= && DONE= &&
     trap '[ -z "$IDX_DIR" ] || rm -rf "${IDX_DIR:?}"; [ -n "$DONE" ] || [ -z "$OUT" ] || rm -rf "${OUT:?}"' EXIT &&
     { [ "${#FILES[@]}" -gt 0 ] || { echo "no files to commit: list them in FILES" >&2; false; }; } &&
     IDX_DIR="$(mktemp -d)" && OUT="$(mktemp -d)" &&
     GIT_INDEX_FILE="$IDX_DIR/index" git read-tree HEAD &&
     { git diff -z --no-renames --name-only HEAD -- "${FILES[@]}" &&
       git ls-files -z --others --exclude-standard -- "${FILES[@]}"; } |
       GIT_INDEX_FILE="$IDX_DIR/index" git update-index -z --add --remove --stdin &&
     TREE="$(GIT_INDEX_FILE="$IDX_DIR/index" git write-tree)" && git archive "$TREE" | tar -x -C "$OUT" &&
     DONE=1 && echo "clean copy: $OUT" )
   ```

2. Run the program from that copy, exactly as it will be committed. Delete nothing from the copy first: a file you remove is a file you have not tested. Cover one success for each kind of input, and one failure when the program has a failure case; record it when none applies.
3. Use the documented command, and each other way that the project's files offer to install and run it. When a manifest or lock file is present, the tool that reads it must also be able to install the dependencies and start the program.
4. Read stdout and stderr in full, and check the exit code. A warning that is not the program's own is a defect to trace.
5. Then make a second copy without the files that the workflow added (test, coverage, lint and agent configuration) and run the same commands. Both copies must print and do the same. If they differ, move the file, complete it or remove it.

**Do not create a package manifest to hold tool settings.** A file such as `pyproject.toml`, `package.json` or `Cargo.toml` tells other tools that the directory is a package. One that declares no package or dependencies can change how those tools install and run the program. When the project has no manifest, put each tool's settings in its own settings file, for example `pytest.ini` and `.coveragerc`. When the project has one, adding settings to it is fine. When the deliverable needs one, declare the package and its dependencies in full.

## 5. Let ambiguity decide the review

Size measures how much code changes, not how likely it is to be the wrong code. A one-file change to an ambiguous spec needs a second reader more than a ten-file rename does.

A task gets at least one blind review (rule 2) when any of these holds, however small it is:

- the spec contradicts itself in a way that changes the result for a realistic input; or
- you chose between two readings that a user would notice.

Such a task can keep the simple flow otherwise: this adds one reviewer, not the full gates.

## 6. Hold on to every spec and example

A spec's rules say what its author wants, and its examples are the only behaviour the author has already checked. The next spec usually shows only what is new, and may arrive without the earlier ones.

**Save the spec itself.** Before you write code, save the spec word for word in the project and commit it with the work: where the project already keeps specs, otherwise `docs/specs/<number>-<short name>.md`, numbered in the order they arrived. If it is already a file in the repository, or a link that later sessions can open, note where it is instead of copying it. Leave out passwords, keys and personal data, and mark where. If the user or the project says that the spec must not be stored there, do not store it.

**Read the saved specs before a change.** They still apply, all of them:

1. For each behaviour that you touch, quote what the earlier specs state about it (order, limits, defaults, formats, errors), and put those quotes in the rule 1 table next to the new ones.
2. A stated rule stands until a later spec states a change. An example alone does not repeal a stated rule: if a new example does not fit one, keep the rule and report the difference, with both quotes. The test for that example then checks everything except the part that the rule decides.
3. If the program has behaviour from an earlier spec that was not saved, say that the earlier spec is missing. Treat what the code does on purpose and its tests check as a stated rule.

**Keep the examples.** Turn each example into a test: the input exactly as written, with every field, including those marked unused, optional or ignored, and the full expected output. Do not shorten the input to the part you are working on. Where the spec elides output, test what it shows.

**Keep old input working.** When a later spec changes the program:

1. Run the kept examples, unedited, before you change any of them.
2. An example that now fails is a regression unless the new spec clearly says that this input or output changes. A new field or a new form does not by itself make the old form an error. Quote the statement that does.
   A field that the new spec calls required is such a statement: input that leaves it out is an error from then on, so test that it is rejected. It says nothing about values: an old value in that field stays valid unless the spec rules it out.
3. Never edit or delete a kept example to make it pass without that quote. Report each one that you change, with the quote.
4. If the new spec is silent on the old form, keep accepting it, with the meaning it had.

**Match the output shown.** Before you finish, write this table, one row for each field of each kind of output (record, event, response, file) that the examples and tables show:

| Output | Field | Cases the spec shows it in | Seen in a real run of each case |
|---|---|---|---|

Fill in the last column from what the program printed. Print a field in every case that the spec shows it in, including when its value is zero or empty. The reviewer makes the same table from the spec and the program. "May include" describes a field; an example that includes it settles that case.

**Cross features with variants.** When the spec offers a feature for several variants (languages, file types, formats, modes), test each feature with each variant, not each once. Compare the whole result, including where a match or a value starts and ends, with what the input asked for: nothing missing and nothing extra. If the feature cannot work for a variant, treat it as a contradiction (rule 1), not as an error to report to the user.
