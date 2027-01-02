#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const ROOT = path.resolve(__dirname, '..');

// Mapping: authoritative source -> co-located destinations
// Rubrics co-located into skill directories that reference them
const RUBRIC_SYNC = [
  {
    src: 'rubrics/plan-review-rubric-adversarial.md',
    dests: [
      'skills/plan-review-gate/rubrics/plan-review-rubric-adversarial.md',
      'skills/start/rubrics/plan-review-rubric-adversarial.md'
    ]
  },
  {
    src: 'rubrics/adversarial-review-rubric.md',
    dests: [
      'skills/orchestrated-execution/rubrics/adversarial-review-rubric.md',
      'skills/start/rubrics/adversarial-review-rubric.md'
    ]
  },
  {
    src: 'rubrics/external-tool-review-rubric.md',
    dests: ['skills/external-tools/rubrics/external-tool-review-rubric.md']
  },
  {
    src: 'rubrics/security-implementation-rubric.md',
    dests: [
      'skills/orchestrated-execution/rubrics/security-implementation-rubric.md',
      'skills/external-tools/rubrics/security-implementation-rubric.md',
      'skills/start/rubrics/security-implementation-rubric.md'
    ]
  },
  {
    src: 'rubrics/deep-research-rubric.md',
    dests: [
      'skills/brainstorming-extension/rubrics/deep-research-rubric.md',
      'skills/start/rubrics/deep-research-rubric.md'
    ]
  },
  {
    src: 'rubrics/security-review-rubric.md',
    dests: ['skills/start/rubrics/security-review-rubric.md']
  },
  {
    src: 'rubrics/plan-review-rubric.md',
    dests: ['skills/start/rubrics/plan-review-rubric.md']
  },
  {
    src: 'rubrics/code-review-rubric.md',
    dests: ['skills/start/rubrics/code-review-rubric.md']
  },
  {
    src: 'rubrics/ux-review-rubric.md',
    dests: [
      'skills/design-review-gate/rubrics/ux-review-rubric.md',
      'skills/start/rubrics/ux-review-rubric.md'
    ]
  },
];

// Guides co-located into skill directories that reference them
const GUIDE_SYNC = [
  {
    src: 'guides/agent-coordination.md',
    dests: [
      'skills/orchestrated-execution/guides/agent-coordination.md',
      'skills/design-review-gate/guides/agent-coordination.md',
      'skills/pr-shepherd/guides/agent-coordination.md',
      'skills/start/guides/agent-coordination.md'
    ]
  },
  {
    src: 'guides/coder-selection.md',
    dests: [
      'skills/orchestrated-execution/guides/coder-selection.md',
      'skills/design-review-gate/guides/coder-selection.md',
      'skills/pr-shepherd/guides/coder-selection.md',
      'skills/start/guides/coder-selection.md'
    ]
  },
  {
    src: 'guides/research-selection.md',
    dests: [
      'skills/brainstorming-extension/guides/research-selection.md',
      'skills/orchestrated-execution/guides/research-selection.md',
      'skills/design-review-gate/guides/research-selection.md',
      'skills/pr-shepherd/guides/research-selection.md',
      'skills/plan-review-gate/guides/research-selection.md',
      'skills/start/guides/research-selection.md'
    ]
  },
  {
    src: 'guides/delivery-scope.md',
    dests: [
      'skills/orchestrated-execution/guides/delivery-scope.md',
      'skills/plan-review-gate/guides/delivery-scope.md',
      'skills/design-review-gate/guides/delivery-scope.md',
      'skills/brainstorming-extension/guides/delivery-scope.md',
      'skills/pr-shepherd/guides/delivery-scope.md',
      'skills/start/guides/delivery-scope.md',
      'skills/external-tools/guides/delivery-scope.md'
    ]
  },
  {
    src: 'guides/spec-fidelity.md',
    dests: [
      'skills/orchestrated-execution/guides/spec-fidelity.md',
      'skills/start/guides/spec-fidelity.md'
    ]
  },
  {
    src: 'guides/workflow-enforcement.md',
    dests: [
      'skills/brainstorming-extension/guides/workflow-enforcement.md',
      'skills/design-review-gate/guides/workflow-enforcement.md',
      'skills/plan-review-gate/guides/workflow-enforcement.md',
      'skills/start/guides/workflow-enforcement.md',
      'skills/orchestrated-execution/guides/workflow-enforcement.md'
    ]
  },
];

// Dynamic sync: entire directories into skills/setup/
// A file-system check failed for a reason other than "path is missing".
// Keeps the path, the original error code and the original error as `cause`.
class FileCheckError extends Error {
  constructor(filePath, cause) {
    super(`${filePath}: ${cause.message}`, { cause });
    this.name = 'FileCheckError';
    this.path = filePath;
    this.code = cause.code;
  }
}

// stat that treats only a missing path (ENOENT/ENOTDIR, including a broken symlink's
// target) as absence (null); any other fs error is raised as a FileCheckError.
function statOrNull(p, fsImpl = fs) {
  try {
    return fsImpl.statSync(p);
  } catch (err) {
    if (err.code === 'ENOENT' || err.code === 'ENOTDIR') return null;
    throw new FileCheckError(p, err);
  }
}

function isRegularFile(p, fsImpl = fs) {
  const st = statOrNull(p, fsImpl);
  return st !== null && st.isFile();
}

function buildDirSync(srcDir, destDir, exclude = []) {
  const srcPath = path.join(ROOT, srcDir);
  if (!fs.existsSync(srcPath)) return [];
  return fs.readdirSync(srcPath)
    .filter(f => !exclude.includes(f))
    .filter(f => isRegularFile(path.join(srcPath, f)))
    .map(f => ({
      src: `${srcDir}/${f}`,
      dests: [`${destDir}/${f}`]
    }));
}

// Project commands: unprefixed /commands in this repo load from .claude/commands/
// (the plugin's are /metaswarm:*), so commands/ is mirrored there to dogfood the
// working tree (issue #61). Excluded: status.md would shadow Claude Code's built-in
// /status; metaswarm-setup/-update-version are npm-era legacy commands.
const COMMAND_MIRROR = {
  src: 'commands',
  dest: '.claude/commands',
  exclude: ['status.md', 'metaswarm-setup.md', 'metaswarm-update-version.md'],
};

// Orphaned command mirrors (#64): a .md file in the mirror folder with no source in
// commands/ and not on the exclusion list (e.g. left behind by a rename or delete).
// Root, mirror settings and fs are parameters so tests can point it at a fixture.
// A broken symlink counts as an orphan; a source must be a regular file.
function findOrphanedCommandMirrors(root = ROOT, mirror = COMMAND_MIRROR, fsImpl = fs) {
  const destPath = path.join(root, mirror.dest);
  if (statOrNull(destPath, fsImpl) === null) return [];
  const isFile = p => isRegularFile(p, fsImpl);
  return fsImpl.readdirSync(destPath)
    .filter(f => f.endsWith('.md'))
    .filter(f => !mirror.exclude.includes(f))
    .filter(f => {
      const full = path.join(destPath, f);
      return isFile(full) || fsImpl.lstatSync(full).isSymbolicLink();
    })
    .filter(f => !isFile(path.join(root, mirror.src, f)))
    .map(f => `${mirror.dest}/${f}`);
}

const SYNC_MAP = [
  ...RUBRIC_SYNC,
  ...GUIDE_SYNC,
  ...buildDirSync('templates', 'skills/setup/templates'),
  ...buildDirSync('knowledge', 'skills/setup/knowledge'),
  ...buildDirSync('bin', 'skills/setup/bin'),
  ...buildDirSync('scripts', 'skills/setup/scripts'),
  ...buildDirSync(COMMAND_MIRROR.src, COMMAND_MIRROR.dest, COMMAND_MIRROR.exclude),
];

function hashFile(filepath) {
  const content = fs.readFileSync(filepath, 'utf-8')
    .replace(/\r\n/g, '\n')     // LF normalize
    .replace(/[ \t]+$/gm, '');  // strip trailing whitespace
  return crypto.createHash('sha256').update(content).digest('hex');
}

// --- TOML command generation ---
// Generate Gemini TOML commands from Claude markdown commands

const TOML_COMMAND_MAP = {
  'start-task': {
    description: 'Begin tracked work on a task with complexity assessment',
    prompt: 'Follow the metaswarm /start-task command: read `commands/start-task.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to begin tracked work.\n\nArguments provided by the user: {{args}}\n\nIts workflow: Pre-Task Checklist, Task Assessment, route to Simple or Complex flow.\n\nThis is the Gemini CLI: pass --host gemini to metaswarm-host.sh and every adapter.'
  },
  'prime': {
    description: 'Load relevant knowledge from the BEADS knowledge base before starting work',
    prompt: 'Follow the metaswarm /prime command: read `commands/prime.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to prime their context with relevant knowledge.\n\nArguments provided by the user: {{args}}\n\nLoad metaswarm knowledge-base facts from .beads/knowledge/*.jsonl (skip # comment lines, then filter with jq): match the keyword against each fact and its tags, the file against its affected files, and the work type against its fact type.'
  },
  'review-design': {
    description: 'Trigger the parallel design review gate with 6 specialist reviewers',
    prompt: 'Invoke the metaswarm design-review-gate skill. The user wants to run the design review gate.\n\nArguments provided by the user: {{args}}\n\nSpawn 6 review perspectives (PM, Architect, Designer, Security, UX Reviewer, CTO) to review the design. All must approve.\n\nThis is the Gemini CLI: pass --host gemini to metaswarm-host.sh and every adapter.'
  },
  'self-reflect': {
    description: 'Extract learnings from PR comments and session into the knowledge base',
    prompt: 'Follow the metaswarm /self-reflect command: read `commands/self-reflect.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to capture learnings.\n\nArguments provided by the user: {{args}}\n\nFollow the 9-step reflection process: fetch PR comments, extract learnings, filter quality, get user approval, store to knowledge base, then the required instruction review (propose changes to CLAUDE.md, agent and skill prompts and metaswarm itself; ask as one decision request; commit what is approved with the knowledge base updates).'
  },
  'handoff': {
    description: "Analyze the session and write a self-contained handoff doc for a fresh agent — outputs a single 'Read XXX.md and do YYY.' sentence",
    prompt: 'Invoke the metaswarm handoff skill. The user wants a session handoff so a fresh agent can resume the work with zero context loss.\n\nArguments / focus hints provided by the user: {{args}}\n\nFollow the handoff workflow: reconstruct the objective and Definition of Done; load persisted state (if bd is installed, `bd prime` for bd context; then read .beads/plans/active-plan.md and .beads/context/*.md; then /prime for knowledge); establish current status and the real working-tree state (git status, recent commits, uncommitted/unpushed changes); identify all required reading (specs, designs, plans, code file:line anchors, tests) with why each matters; write a self-contained document to docs/handoffs/handoff-<YYYY-MM-DD-HHmm>.md; then emit exactly one closing sentence: `Read docs/handoffs/handoff-<...>.md and do <concrete next action>.`'
  },
  'pr-shepherd': {
    description: 'Monitor a PR through CI, review comments, and merge',
    prompt: 'Invoke the metaswarm pr-shepherd skill. The user wants to shepherd a PR to merge.\n\nArguments provided by the user: {{args}}\n\nMonitor CI status, handle review comments, resolve threads, report when ready to merge.'
  },
  'brainstorm': {
    description: 'Refine an idea through collaborative brainstorming before implementation',
    prompt: 'Follow the metaswarm /brainstorm command: read `commands/brainstorm.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to brainstorm and refine an idea.\n\nArguments provided by the user: {{args}}\n\nRun the brainstorming workflow. IMPORTANT: If brainstorming writes and commits a project-sized design doc (see the metaswarm plugin\'s guides/workflow-enforcement.md), STOP and run the design review gate before proceeding to planning. Quick tasks, chat-only designs and short design docs for small changes skip the gate.'
  },
  'setup': {
    description: 'Interactive guided setup — detects project, configures metaswarm',
    prompt: 'Invoke the metaswarm setup skill: read `skills/setup/SKILL.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to set up metaswarm for their project.\n\nArguments provided by the user: {{args}}\n\nDetect language, framework, test runner, linter, and CI system. Ask targeted questions. Create instruction files, coverage config, and command shims.'
  },
  'update': {
    description: 'Update metaswarm to the latest version',
    prompt: 'On Gemini CLI, update the extension with `gemini extensions update metaswarm`. Then follow the metaswarm /update command for the project steps: read `commands/update.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/). Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. Skip its Claude plugin-update steps. The user wants to update metaswarm.\n\nArguments provided by the user: {{args}}\n\nCheck for new versions, show changelog, and update all component files while preserving customizations.'
  },
  'status': {
    description: 'Run diagnostic checks on your metaswarm installation',
    prompt: 'Invoke the metaswarm status skill: read `skills/status/SKILL.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to check their installation status.\n\nArguments provided by the user: {{args}}\n\nRun the platform-aware diagnostic checks: plugin version, project setup, platform install state, command shims where applicable, legacy install, BEADS, bd CLI, gtg CLI, external tools, coverage thresholds, Node.js.'
  },
  'handle-pr-comments': {
    description: 'Handle PR review comments with the full resolution workflow',
    prompt: 'Invoke the metaswarm handling-pr-comments skill. The user wants to address PR review comments.\n\nArguments provided by the user: {{args}}\n\nFetch inline comments and review bodies, handle "outside diff range" comments, resolve threads, iterate until all comments are addressed.'
  },
  'create-issue': {
    description: 'Create a well-structured GitHub Issue with TDD plan and acceptance criteria',
    prompt: 'Invoke the metaswarm create-issue skill. The user wants to create a GitHub issue.\n\nArguments provided by the user: {{args}}\n\nCreate a comprehensive issue with TDD plans, acceptance criteria, and agent instructions.'
  },
  'external-tools-health': {
    description: 'Check status of external AI tools (Codex, Antigravity, Claude)',
    prompt: 'Follow the metaswarm /external-tools-health command: read `commands/external-tools-health.md` in the metaswarm extension directory (usually ~/.gemini/extensions/metaswarm/) and carry out its steps. Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension. The user wants to check external tool availability.\n\nArguments provided by the user: {{args}}\n\nCheck that Codex, Antigravity and Claude are installed, authenticated, and responsive.\n\nThis is the Gemini CLI: pass --host gemini to metaswarm-host.sh and every adapter.'
  },
};

function generateTomlContent(name, def) {
  // Description is a basic string — escape backslashes and quotes
  const escapedDesc = def.description.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  // Prompt uses multiline basic string (""") — single quotes don't need escaping
  const escapedPrompt = def.prompt.replace(/\\/g, '\\\\');
  return `description = "${escapedDesc}"\nprompt = """${escapedPrompt}\n"""\n`;
}

function syncTomlCommands() {
  const tomlDir = path.join(ROOT, 'commands', 'metaswarm');
  fs.mkdirSync(tomlDir, { recursive: true });
  let synced = 0;

  for (const [name, def] of Object.entries(TOML_COMMAND_MAP)) {
    const tomlPath = path.join(tomlDir, `${name}.toml`);
    const content = generateTomlContent(name, def);
    fs.writeFileSync(tomlPath, content);
    synced++;
  }
  return synced;
}

function checkTomlCommands() {
  const tomlDir = path.join(ROOT, 'commands', 'metaswarm');
  let issues = 0;

  for (const [name, def] of Object.entries(TOML_COMMAND_MAP)) {
    const tomlPath = path.join(tomlDir, `${name}.toml`);
    if (!fs.existsSync(tomlPath)) {
      console.error(`MISSING: commands/metaswarm/${name}.toml`);
      issues++;
    } else {
      const content = fs.readFileSync(tomlPath, 'utf-8');
      const expected = generateTomlContent(name, def);
      if (content !== expected) {
        console.error(`DRIFT: commands/metaswarm/${name}.toml content mismatch`);
        issues++;
      }
    }
  }
  return issues;
}

// --- Antigravity (agy) generated agents ---

// agy loads agents from antigravity/agents/ (registered by root agents.json). Source agents/*.md carry
// Claude model names agy skips, so each role is regenerated as metaswarm-<role> with an agy model.
const ANTIGRAVITY_AGENTS_DIR = 'antigravity/agents';
const ANTIGRAVITY_MODEL_MAP = { opus: 'pro', fable: 'pro', sonnet: 'inherit', haiku: 'flash', inherit: 'inherit' };
const ANTIGRAVITY_ROLE_OVERRIDES = {
  'mechanical-coder': 'flash',
  'citation-checker': 'flash',
  'design-reviewer': 'pro',
  'plan-reviewer': 'pro',
  'adversarial-reviewer': 'pro',
  'debugger': 'pro',
  'security-coder': 'pro',
  'supercoder': 'pro',
};
// tests/external-tools/fixtures/agy/runtime-findings.json readonly_agent_tools and writer_agent_tools (the
// suite pins these copies to the findings). An agent without tools: gets agy's default set (search_web, no
// write tool, no run_command), so every generated agent lists tools: explicitly.
const ANTIGRAVITY_READONLY_TOOLS = ['read_file', 'run_command'];
const ANTIGRAVITY_WRITER_TOOLS = [
  'read_file', 'write_to_file', 'replace_file_content', 'multi_replace_file_content',
  'run_command', 'invoke_subagent', 'finish',
];

// The research roles' instructions require web research. agy's names for Claude Code's WebSearch and
// WebFetch are search_web and read_url_content (both in the findings' tool registry); browser_* stays out.
const ANTIGRAVITY_RESEARCH_ROLES = new Set(['deep-researcher', 'deep-researcher-second']);
const ANTIGRAVITY_RESEARCH_TOOLS = [...ANTIGRAVITY_READONLY_TOOLS, 'search_web', 'read_url_content'];

function frontmatterField(lines, key) {
  const prefix = `${key}:`;
  const line = lines.find((l) => l.startsWith(prefix));
  return line === undefined ? undefined : line.slice(prefix.length).trim();
}

const ANTIGRAVITY_PLUGIN_DIR_HINT = {
  locate: 'Use the plugin directory from "Finding the plugin directory" in the always-on rule (agy\'s own install: `~/.gemini/config/plugins/metaswarm`, else the `path` from `agy plugin list --json`), not `command -v` or another host\'s plugin variable,',
  found: 'the plugin root is agy\'s own install, `~/.gemini/config/plugins/metaswarm`, else the `path` from `agy plugin list --json` (see "Finding the plugin directory" in the always-on rule; not `command -v` or another host\'s plugin variable)',
};

function buildAntigravityAgents(root = ROOT, fsImpl = fs) {
  const srcDir = path.join(root, 'agents');
  const out = [];
  for (const file of fsImpl.readdirSync(srcDir).filter((f) => f.endsWith('.md')).sort()) {
    const role = file.slice(0, -3);
    const raw = fsImpl.readFileSync(path.join(srcDir, file), 'utf-8');
    const match = /^---\n([\s\S]*?)\n---\n([\s\S]*)$/.exec(raw);
    if (!match) throw new FileCheckError(`agents/${file}`, new Error('missing frontmatter'));
    const lines = match[1].split('\n');
    const sourceModel = frontmatterField(lines, 'model');
    const model = ANTIGRAVITY_ROLE_OVERRIDES[role] || ANTIGRAVITY_MODEL_MAP[sourceModel];
    if (!model) throw new FileCheckError(`agents/${file}`, new Error(`no agy model for "${sourceModel}"`));
    const head = [
      '---',
      `name: metaswarm-${role}`,
      `description: ${frontmatterField(lines, 'description')}`,
      `model: ${model}`,
    ];
    let tools = ANTIGRAVITY_WRITER_TOOLS;
    if (frontmatterField(lines, 'disallowedTools') !== undefined) {
      tools = ANTIGRAVITY_RESEARCH_ROLES.has(role) ? ANTIGRAVITY_RESEARCH_TOOLS : ANTIGRAVITY_READONLY_TOOLS;
    }
    head.push('tools:', ...tools.map((t) => `  - ${t}`));
    head.push('---', `<!-- Generated by lib/sync-resources.js from agents/${file}. Do not edit; run node lib/sync-resources.js --sync. -->`);
    // agy resolves its own plugin install, never PATH or CLAUDE_PLUGIN_ROOT (another host's older copy can win there).
    const body = match[2]
      .replace(/Locate it with `dirname "\$\(dirname "\$\(command -v metaswarm-agents\.sh\)"\)"` \(or use `\$CLAUDE_PLUGIN_ROOT` if set\)/g, ANTIGRAVITY_PLUGIN_DIR_HINT.locate)
      .replace(/the plugin root is found with `dirname "\$\(dirname "\$\(command -v metaswarm-agents\.sh\)"\)"`, or `\$CLAUDE_PLUGIN_ROOT` if set/g, ANTIGRAVITY_PLUGIN_DIR_HINT.found);
    out.push({ path: `${ANTIGRAVITY_AGENTS_DIR}/metaswarm-${role}.md`, content: `${head.join('\n')}\n${body}` });
  }
  return out;
}

function checkAntigravityAgents(root = ROOT, fsImpl = fs) {
  let issues = 0;
  const expected = buildAntigravityAgents(root, fsImpl);
  const known = new Set(expected.map((e) => path.basename(e.path)));
  for (const { path: rel, content } of expected) {
    const abs = path.join(root, rel);
    if (!fsImpl.existsSync(abs)) {
      console.error(`MISSING: ${rel}`);
      issues++;
    } else if (fsImpl.readFileSync(abs, 'utf-8') !== content) {
      console.error(`DRIFT: ${rel} content mismatch`);
      issues++;
    }
  }
  const dir = path.join(root, ANTIGRAVITY_AGENTS_DIR);
  const present = fsImpl.existsSync(dir) ? fsImpl.readdirSync(dir) : [];
  for (const f of present.filter((n) => !known.has(n))) {
    console.error(`ORPHAN: ${ANTIGRAVITY_AGENTS_DIR}/${f} has no source in agents/ (--sync removes it)`);
    issues++;
  }
  return issues;
}

function syncAntigravityAgents(root = ROOT, fsImpl = fs) {
  const expected = buildAntigravityAgents(root, fsImpl);
  const known = new Set(expected.map((e) => path.basename(e.path)));
  const dir = path.join(root, ANTIGRAVITY_AGENTS_DIR);
  fsImpl.mkdirSync(dir, { recursive: true });
  for (const f of fsImpl.readdirSync(dir).filter((n) => !known.has(n))) {
    fsImpl.unlinkSync(path.join(dir, f));
    console.log(`Removed orphan: ${ANTIGRAVITY_AGENTS_DIR}/${f}`);
  }
  for (const { path: rel, content } of expected) fsImpl.writeFileSync(path.join(root, rel), content);
  return expected.length;
}

// --- pi generated agents ---

// pi-subagents loads agents from pi/agents/ (package.json pi.subagents.agents). No model: is written, so an
// agent uses the session's model. completionGuard is off for the read-only roles: they have bash, and
// pi-subagents would otherwise expect them to change files. acceptance is none: pi-subagents would
// otherwise ask for its own report format on top of metaswarm's.
const PI_AGENTS_DIR = 'pi/agents';
const PI_READONLY_TOOLS = ['read', 'bash', 'grep', 'find', 'ls'];
const PI_WRITER_TOOLS = ['read', 'write', 'edit', 'bash', 'grep', 'find', 'ls', 'subagent'];
const PI_RESEARCH_TOOLS = [...PI_READONLY_TOOLS, 'web_search', 'fetch_content', 'get_search_content'];

function buildPiAgents(root = ROOT, fsImpl = fs) {
  const srcDir = path.join(root, 'agents');
  return fsImpl.readdirSync(srcDir).filter((f) => f.endsWith('.md')).sort().map((file) => {
    const role = file.slice(0, -3);
    const match = /^---\n([\s\S]*?)\n---\n([\s\S]*)$/.exec(fsImpl.readFileSync(path.join(srcDir, file), 'utf-8'));
    if (!match) throw new FileCheckError(`agents/${file}`, new Error('missing frontmatter'));
    const lines = match[1].split('\n');
    const readOnly = frontmatterField(lines, 'disallowedTools') !== undefined;
    let tools = PI_WRITER_TOOLS;
    if (readOnly) tools = ANTIGRAVITY_RESEARCH_ROLES.has(role) ? PI_RESEARCH_TOOLS : PI_READONLY_TOOLS;
    const head = [
      '---',
      `name: metaswarm-${role}`,
      `description: ${frontmatterField(lines, 'description')}`,
      `tools: ${tools.join(', ')}`,
      'systemPromptMode: append',
      'inheritProjectContext: true',
      'defaultContext: fresh',
      'acceptance: { level: "none", reason: "the metaswarm role file sets the output format" }',
      ...(readOnly ? ['completionGuard: false'] : []),
      '---',
      `<!-- Generated by lib/sync-resources.js from agents/${file}. Do not edit; run node lib/sync-resources.js --sync. -->`,
    ];
    return { path: `${PI_AGENTS_DIR}/metaswarm-${role}.md`, content: `${head.join('\n')}\n${match[2]}` };
  });
}

function checkPiAgents(root = ROOT) {
  let issues = 0;
  const expected = buildPiAgents(root);
  const known = new Set(expected.map((e) => path.basename(e.path)));
  for (const { path: rel, content } of expected) {
    const abs = path.join(root, rel);
    if (fs.existsSync(abs) && fs.readFileSync(abs, 'utf-8') === content) continue;
    console.error(`${fs.existsSync(abs) ? 'DRIFT' : 'MISSING'}: ${rel}`);
    issues++;
  }
  const dir = path.join(root, PI_AGENTS_DIR);
  for (const f of (fs.existsSync(dir) ? fs.readdirSync(dir) : []).filter((n) => !known.has(n))) {
    console.error(`ORPHAN: ${PI_AGENTS_DIR}/${f} has no source in agents/ (--sync removes it)`);
    issues++;
  }
  return issues;
}

function syncPiAgents(root = ROOT) {
  const expected = buildPiAgents(root);
  const known = new Set(expected.map((e) => path.basename(e.path)));
  const dir = path.join(root, PI_AGENTS_DIR);
  fs.mkdirSync(dir, { recursive: true });
  for (const f of fs.readdirSync(dir).filter((n) => !known.has(n))) {
    fs.unlinkSync(path.join(dir, f));
    console.log(`Removed orphan: ${PI_AGENTS_DIR}/${f}`);
  }
  for (const { path: rel, content } of expected) fs.writeFileSync(path.join(root, rel), content);
  return expected.length;
}

// --- Antigravity (agy) always-on rule and wrapper skills ---

const ANTIGRAVITY_RULE_PATH = 'antigravity/rules/metaswarm.md';
const ANTIGRAVITY_SKILLS_DIR = 'antigravity/skills';
const ANTIGRAVITY_HOOK_SENTENCE = 'The standalone beads plugin (matching your bd version, bd ≥ 1.0.4) runs `bd prime` automatically on SessionStart and PreCompact.';
const ANTIGRAVITY_HOOK_REPLACEMENT = 'On Antigravity, run `bd prime` yourself at the start of a session and again after compaction.';

// The 9 commands with no same-named skill. agy has no slash commands, so each becomes a wrapper skill that
// points at commands/<name>.md in the installed plugin.
const ANTIGRAVITY_WRAPPER_MAP = {
  'brainstorm': { description: 'Refine an idea into a design with brainstorming, then run the design review gate for project-sized designs' },
  'external-tools-health': { description: 'Check the status of external AI tools (Codex, Antigravity, Claude) and their configuration' },
  'handle-pr-comments': { description: 'Handle PR review comments: verify each finding, fix or reply, and resolve the threads' },
  'prime': { description: 'Load relevant knowledge base facts into context before starting work' },
  'review-design': { description: 'Trigger the parallel design review gate with 6 specialist reviewers' },
  'start-task': { description: 'Begin tracked work on a task with complexity assessment' },
  'update': { description: 'Check for and apply metaswarm updates, then regenerate the project\'s phase agents' },
  'metaswarm-setup': { description: 'Deprecated alias for the setup skill', deprecatedFor: 'the metaswarm `setup` skill (/setup)' },
  'metaswarm-update-version': { description: 'Deprecated alias for the update skill', deprecatedFor: 'the `update` skill (/update)' },
};

// Text of the section that starts at the line `heading` and runs to the next heading of the same or a
// shallower level (or the end of the file). Throws when the heading is absent.
function extractSection(text, heading, relPath) {
  const lines = text.split('\n');
  const start = lines.findIndex((l) => l.startsWith(heading));
  if (start === -1) throw new FileCheckError(relPath, new Error(`missing heading "${heading}"`));
  const level = /^#+/.exec(lines[start])[0].length;
  let end = lines.length;
  for (let i = start + 1; i < lines.length; i++) {
    const m = /^(#+) /.exec(lines[i]);
    if (m && m[1].length <= level) { end = i; break; }
  }
  return lines.slice(start, end).join('\n').replace(/\s+$/, '');
}

function buildAntigravityRule(root = ROOT, fsImpl = fs) {
  const read = (rel) => {
    try { return fsImpl.readFileSync(path.join(root, rel), 'utf-8'); } catch (err) { throw new FileCheckError(rel, err); }
  };
  const head = read('templates/antigravity-rule-head.md').replace(/\s+$/, '');
  const enforcement = extractSection(read('templates/AGENTS.md'), '## Workflow Enforcement (MANDATORY)', 'templates/AGENTS.md');
  let recovery = extractSection(read('templates/CLAUDE.md'), '### Context Recovery', 'templates/CLAUDE.md');
  if (!recovery.includes(ANTIGRAVITY_HOOK_SENTENCE)) {
    throw new FileCheckError('templates/CLAUDE.md', new Error('Context Recovery no longer contains the hook sentence to replace'));
  }
  recovery = recovery.replace(ANTIGRAVITY_HOOK_SENTENCE, ANTIGRAVITY_HOOK_REPLACEMENT);
  const content = `---\ntrigger: always_on\n---\n${head}\n\n${enforcement}\n\n${recovery}\n`;
  return { path: ANTIGRAVITY_RULE_PATH, content };
}

function buildAntigravityWrappers() {
  return Object.entries(ANTIGRAVITY_WRAPPER_MAP).map(([name, def]) => {
    const lines = [
      '---',
      `name: ${name}`,
      `description: ${def.description}`,
      '---',
      `<!-- Generated by lib/sync-resources.js (ANTIGRAVITY_WRAPPER_MAP). Do not edit; run node lib/sync-resources.js --sync. -->`,
      '',
      `# ${name}`,
      '',
    ];
    if (def.deprecatedFor) lines.push(`Deprecated alias: use ${def.deprecatedFor} instead. It runs the same steps.`, '');
    lines.push(
      `Read and follow \`commands/${name}.md\` in the metaswarm plugin directory (\`~/.gemini/config/plugins/metaswarm/\`; if that is missing, take the \`path\` of the plugin named \`metaswarm\` from \`agy plugin list --json\`). Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/, and where a snippet says \`command -v metaswarm-<x>.sh\`, use \`"$PLUGIN_ROOT/bin/<that script>"\` instead: the PATH agy inherits can hold another host's older copy (see Finding the plugin directory in the always-on metaswarm rule).`,
      '',
      'This is Antigravity: pass --host antigravity to metaswarm-host.sh and every adapter, and read `skills/start/references/antigravity-tools.md` for the tool names.',
      '',
    );
    return { path: `${ANTIGRAVITY_SKILLS_DIR}/${name}/SKILL.md`, content: lines.join('\n') };
  });
}

function checkAntigravityRule(root = ROOT, fsImpl = fs) {
  const { path: rel, content } = buildAntigravityRule(root, fsImpl);
  const abs = path.join(root, rel);
  if (!fsImpl.existsSync(abs)) { console.error(`MISSING: ${rel}`); return 1; }
  if (fsImpl.readFileSync(abs, 'utf-8') !== content) { console.error(`DRIFT: ${rel} content mismatch`); return 1; }
  return 0;
}

function checkAntigravityWrappers(root = ROOT, fsImpl = fs) {
  let issues = 0;
  const expected = buildAntigravityWrappers();
  const known = new Set(expected.map((e) => path.basename(path.dirname(e.path))));
  for (const { path: rel, content } of expected) {
    const abs = path.join(root, rel);
    if (!fsImpl.existsSync(abs)) {
      console.error(`MISSING: ${rel}`);
      issues++;
    } else if (fsImpl.readFileSync(abs, 'utf-8') !== content) {
      console.error(`DRIFT: ${rel} content mismatch`);
      issues++;
    }
  }
  const dir = path.join(root, ANTIGRAVITY_SKILLS_DIR);
  const present = fsImpl.existsSync(dir) ? fsImpl.readdirSync(dir) : [];
  for (const f of present.filter((n) => !known.has(n))) {
    console.error(`ORPHAN: ${ANTIGRAVITY_SKILLS_DIR}/${f} has no entry in ANTIGRAVITY_WRAPPER_MAP (--sync removes it)`);
    issues++;
  }
  return issues;
}

function syncAntigravityRule(root = ROOT, fsImpl = fs) {
  const { path: rel, content } = buildAntigravityRule(root, fsImpl);
  fsImpl.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
  fsImpl.writeFileSync(path.join(root, rel), content);
  return 1;
}

function syncAntigravityWrappers(root = ROOT, fsImpl = fs) {
  const expected = buildAntigravityWrappers();
  const known = new Set(expected.map((e) => path.basename(path.dirname(e.path))));
  const dir = path.join(root, ANTIGRAVITY_SKILLS_DIR);
  fsImpl.mkdirSync(dir, { recursive: true });
  for (const f of fsImpl.readdirSync(dir).filter((n) => !known.has(n))) {
    fsImpl.rmSync(path.join(dir, f), { recursive: true, force: true });
    console.log(`Removed orphan: ${ANTIGRAVITY_SKILLS_DIR}/${f}`);
  }
  for (const { path: rel, content } of expected) {
    fsImpl.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
    fsImpl.writeFileSync(path.join(root, rel), content);
  }
  return expected.length;
}

// --- Cross-platform validation ---

function validateManifests() {
  let issues = 0;
  const pkgPath = path.join(ROOT, 'package.json');
  const claudePluginPath = path.join(ROOT, '.claude-plugin', 'plugin.json');
  const codexPluginPath = path.join(ROOT, '.codex-plugin', 'plugin.json');
  const geminiPath = path.join(ROOT, 'gemini-extension.json');
  const codexMarketplacePath = path.join(ROOT, '.agents', 'plugins', 'marketplace.json');

  const versions = {};
  const manifests = [
    ['package.json', pkgPath],
    ['.claude-plugin/plugin.json', claudePluginPath],
    ['.codex-plugin/plugin.json', codexPluginPath],
    ['gemini-extension.json', geminiPath],
    ['.antigravity-plugin/plugin.json', path.join(ROOT, '.antigravity-plugin', 'plugin.json')],
  ];

  for (const [label, filePath] of manifests) {
    if (!fs.existsSync(filePath)) continue;
    try {
      versions[label] = JSON.parse(fs.readFileSync(filePath, 'utf-8')).version;
    } catch (e) {
      console.error(`MALFORMED: ${label} — ${e.message}`);
      issues++;
    }
  }

  const uniqueVersions = [...new Set(Object.values(versions))];
  if (uniqueVersions.length > 1) {
    console.error('VERSION MISMATCH across manifests:');
    for (const [file, ver] of Object.entries(versions)) {
      console.error(`  ${file}: ${ver}`);
    }
    issues++;
  }

  if (!fs.existsSync(codexPluginPath)) {
    console.error('MISSING: .codex-plugin/plugin.json');
    issues++;
  } else {
    try {
      const codexPlugin = JSON.parse(fs.readFileSync(codexPluginPath, 'utf-8'));
      if (codexPlugin.name !== 'metaswarm') {
        console.error(`INVALID: .codex-plugin/plugin.json name must be "metaswarm" (found ${JSON.stringify(codexPlugin.name)})`);
        issues++;
      }
      if (codexPlugin.skills !== './skills/') {
        console.error(`INVALID: .codex-plugin/plugin.json skills must be "./skills/" (found ${JSON.stringify(codexPlugin.skills)})`);
        issues++;
      }
    } catch (e) {
      // Already reported by manifest parsing above; keep this guard local.
    }
  }

  if (!fs.existsSync(codexMarketplacePath)) {
    console.error('MISSING: .agents/plugins/marketplace.json');
    issues++;
  } else {
    try {
      const marketplace = JSON.parse(fs.readFileSync(codexMarketplacePath, 'utf-8'));
      const entry = Array.isArray(marketplace.plugins)
        ? marketplace.plugins.find(plugin => plugin && plugin.name === 'metaswarm')
        : null;
      if (!entry) {
        console.error('INVALID: .agents/plugins/marketplace.json must include a metaswarm plugin entry');
        issues++;
      } else {
        if (!entry.source || entry.source.source !== 'url' || entry.source.url !== 'https://github.com/dsifry/metaswarm.git') {
          console.error('INVALID: metaswarm Codex marketplace source must point at the metaswarm repository root URL');
          issues++;
        }
        const allowedInstallation = new Set(['NOT_AVAILABLE', 'AVAILABLE', 'INSTALLED_BY_DEFAULT']);
        const allowedAuthentication = new Set(['ON_INSTALL', 'ON_USE']);
        const allowedCategories = new Set(['Coding', 'Productivity', 'Engineering']);
        if (!entry.policy || !allowedInstallation.has(entry.policy.installation)) {
          console.error(`INVALID: metaswarm Codex marketplace policy.installation must be one of ${[...allowedInstallation].join(', ')}`);
          issues++;
        }
        if (!entry.policy || !allowedAuthentication.has(entry.policy.authentication)) {
          console.error(`INVALID: metaswarm Codex marketplace policy.authentication must be one of ${[...allowedAuthentication].join(', ')}`);
          issues++;
        }
        if (typeof entry.category !== 'string' || !allowedCategories.has(entry.category)) {
          console.error(`INVALID: metaswarm Codex marketplace category must be one of ${[...allowedCategories].join(', ')}`);
          issues++;
        }
      }
    } catch (e) {
      console.error(`MALFORMED: .agents/plugins/marketplace.json — ${e.message}`);
      issues++;
    }
  }

  // Check template files exist
  const requiredTemplates = ['AGENTS.md', 'AGENTS-append.md', 'GEMINI.md', 'GEMINI-append.md', 'CLAUDE.md', 'CLAUDE-append.md'];
  for (const tmpl of requiredTemplates) {
    const tmplPath = path.join(ROOT, 'templates', tmpl);
    if (!fs.existsSync(tmplPath)) {
      console.error(`MISSING: templates/${tmpl}`);
      issues++;
    }
  }

  // Check root instruction files exist
  const rootFiles = ['AGENTS.md', 'GEMINI.md', 'gemini-extension.json'];
  for (const f of rootFiles) {
    if (!fs.existsSync(path.join(ROOT, f))) {
      console.error(`MISSING: ${f} (root)`);
      issues++;
    }
  }

  return issues;
}

// --- Main operations ---

function check() {
  let drifted = 0;

  // Check co-located resource sync
  for (const { src, dests } of SYNC_MAP) {
    const srcPath = path.join(ROOT, src);
    if (!fs.existsSync(srcPath)) continue;
    const srcHash = hashFile(srcPath);
    for (const dest of dests) {
      const destPath = path.join(ROOT, dest);
      if (!fs.existsSync(destPath)) {
        console.error(`MISSING: ${dest} (source: ${src})`);
        drifted++;
      } else {
        const destHash = hashFile(destPath);
        if (srcHash !== destHash) {
          console.error(`DRIFT: ${dest} differs from ${src}`);
          drifted++;
        }
      }
    }
  }

  // Check for orphaned command mirrors
  for (const orphan of findOrphanedCommandMirrors()) {
    console.error(`ORPHAN: ${orphan} has no source in ${COMMAND_MIRROR.src}/ (--sync removes it)`);
    drifted++;
  }

  // Check TOML commands
  drifted += checkTomlCommands();

  // Check generated agy agents
  drifted += checkAntigravityAgents();

  // Check generated pi agents
  drifted += checkPiAgents();

  // Check generated agy rule and wrapper skills
  drifted += checkAntigravityRule();
  drifted += checkAntigravityWrappers();

  // Check cross-platform manifests
  drifted += validateManifests();

  if (drifted > 0) {
    console.error(`\n${drifted} issue(s) found.`);
    console.error('For drift/missing/orphan issues, run: node lib/sync-resources.js --sync');
    console.error('For version mismatches or malformed files, fix the source files manually.');
    process.exit(1);
  }
  console.log('All resources are in sync.');
}

function sync() {
  let synced = 0;

  // Sync co-located resources
  for (const { src, dests } of SYNC_MAP) {
    const srcPath = path.join(ROOT, src);
    if (!fs.existsSync(srcPath)) continue;
    for (const dest of dests) {
      const destPath = path.join(ROOT, dest);
      fs.mkdirSync(path.dirname(destPath), { recursive: true });
      fs.copyFileSync(srcPath, destPath);
      synced++;
    }
  }

  // Remove orphaned command mirrors
  for (const orphan of findOrphanedCommandMirrors()) {
    fs.unlinkSync(path.join(ROOT, orphan));
    console.log(`Removed orphan: ${orphan}`);
  }

  // Sync TOML commands
  const tomlSynced = syncTomlCommands();
  synced += tomlSynced;

  // Sync generated agy agents
  synced += syncAntigravityAgents();

  // Sync generated pi agents
  synced += syncPiAgents();

  // Sync generated agy rule and wrapper skills
  synced += syncAntigravityRule();
  synced += syncAntigravityWrappers();

  console.log(`Synced ${synced} file(s) (including ${tomlSynced} TOML commands).`);
}

module.exports = { findOrphanedCommandMirrors, COMMAND_MIRROR, FileCheckError, buildAntigravityAgents,
  buildAntigravityRule, buildAntigravityWrappers, checkAntigravityRule, checkAntigravityWrappers };

if (require.main === module) {
  const mode = process.argv[2];
  if (mode === '--check') {
    check();
  } else if (mode === '--sync') {
    sync();
  } else {
    console.log('Usage: node lib/sync-resources.js [--check|--sync]');
    console.log('  --check   Verify co-located copies, TOML commands, and manifests are in sync');
    console.log('  --sync    Copy from authoritative sources and regenerate TOML commands');
    process.exit(1);
  }
}
