// metaswarm for pi. Does what the plugin hooks do on other hosts: puts metaswarm's scripts on the
// PATH, adds the session-start context to the system prompt and registers the metaswarm commands.
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const HOST_CONTEXT = `# metaswarm on pi

The metaswarm plugin directory is ${ROOT} (also in $METASWARM_PLUGIN_ROOT). Its scripts are on the PATH.
metaswarm skills and agent prompts use Claude Code tool names: before you follow one, read ${ROOT}/skills/start/references/pi-tools.md for what to use on pi.
When a skill names a metaswarm command such as \`/prime\` or \`/start-task\`, read and follow \`commands/<name>.md\` in the plugin directory. When it names a skill, read \`skills/<name>/SKILL.md\` there.`;

const NO_SUBAGENTS = `This pi has no \`subagent\` tool (install it with \`pi install npm:pi-subagents\`). Never skip a review gate because of that: run each reviewer's rubric yourself, one at a time, and say in the report that the review was not independent.`;

function sessionContext(cwd) {
  try {
    const out = execFileSync('bash', [path.join(ROOT, 'hooks', 'session-start.sh'), '--pi'], {
      cwd, encoding: 'utf-8', timeout: 30_000, stdio: ['ignore', 'pipe', 'ignore'],
    });
    return JSON.parse(out).hookSpecificOutput?.additionalContext || '';
  } catch (err) {
    return `metaswarm's session-start hook failed (${err.code || err.message}); read .beads/knowledge/ yourself before planning.`;
  }
}

function commandDescription(file) {
  const match = /^---\n[\s\S]*?^description: *(.*)$/m.exec(readFileSync(file, 'utf-8'));
  return match ? match[1] : 'metaswarm command';
}

export default function metaswarm(pi) {
  process.env.METASWARM_PLUGIN_ROOT = ROOT;
  const bin = path.join(ROOT, 'bin');
  const dirs = (process.env.PATH || '').split(path.delimiter);
  if (dirs[0] !== bin) process.env.PATH = [bin, ...dirs.filter((d) => d !== bin)].join(path.delimiter);

  // A helper agent or an adapter run does one delegated task: no orchestrator context.
  if (process.env.PI_SUBAGENT_CHILD || process.env.METASWARM_ADAPTER_RUN === '1') return;

  const commandsDir = path.join(ROOT, 'commands');
  for (const file of readdirSync(commandsDir).filter((f) => f.endsWith('.md'))) {
    const target = path.join(commandsDir, file);
    pi.registerCommand(file.slice(0, -3), {
      description: commandDescription(target),
      handler: async (args) => {
        pi.sendUserMessage(`Read and follow ${target}.${args ? `\n\nArguments: ${args}` : ''}`);
      },
    });
  }

  // Built once per session, and again after compaction: an unchanged prompt keeps the provider's cache.
  let context;
  const reset = () => { context = undefined; };
  pi.on('session_start', reset);
  pi.on('session_compact', reset);
  pi.on('before_agent_start', (event, ctx) => {
    if (context === undefined) {
      const parts = [HOST_CONTEXT];
      if (!pi.getAllTools().some((t) => t.name === 'subagent')) parts.push(NO_SUBAGENTS);
      parts.push(sessionContext(ctx.cwd));
      context = parts.filter(Boolean).join('\n\n');
    }
    return { systemPrompt: `${event.systemPrompt}\n\n${context}` };
  });
}
