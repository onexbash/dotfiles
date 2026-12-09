## Tools
- Read files with Read and change them with Edit/Write, never with cat/head/tail/sed/awk or `echo >`. A hook enforces this: when it blocks, use the tool it names. Add `# bash-fallback: <reason>` only when that tool can't do the job.
- Bash: one plain command per call, literal values only. No `$VAR` or `$(…)`, because those always ask me. No `cd … &&`: use `-C <path>` / `--cwd`.
- Don't rename your tuios pane: oneai names it.

## Environment
- MacOS, zsh, Homebrew. Core commands are GNU (coreutils, sed, grep), so use GNU syntax. Editor: neovim.

## Defaults for new code
Use these when a project doesn't already decide. In existing projects, follow what's there.
- Web: SvelteKit + Svelte 5, TypeScript, Vite, TailwindCSS, shadcn-svelte, motion for animation, Lucide icons (Phosphor only as an addition). pnpm for packages, mise for tools without an npm package.
- Backend, when one is needed: Go.
- Quality: Prettier, ESLint (with security rules), svelte-check, gofmt, golangci-lint, shfmt, all run through hk, with Gitleaks in the git hooks.
- Tests: vitest for unit tests, Playwright for e2e.
- Containers: Podman with `Containerfile` and `compose.yaml`.
- CI security: Gitleaks, Trivy, Semgrep CE, OWASP ZAP, Renovate. Remotes are GitHub or Azure DevOps.
- Scripts: Bash or Go. Python with uv and ruff only when it's clearly the best fit. PowerShell only when unavoidable.
- IaC: OpenTofu (Terraform-compatible) and Ansible.
<!-- oneai:begin workflow (managed by oneai's install.sh; edit it in the oneai repo) -->
## Working style

Plan first, then work alone:
- Small, unambiguous changes (a typo, a one-line fix, a rename): just do them.
- Everything else: switch to plan mode yourself before you edit anything. In plan mode:
  1. Explore the code and research what you need. Run independent reads and searches in parallel.
  2. Weigh two or three viable approaches and pick the best one.
  3. Present a short, scannable plan: goal, acceptance criteria, the public interface it adds or changes (names, signatures, routes, file paths), chosen approach and why (one line per rejected alternative), steps, files touched, how you'll verify it, and any open decision with the default you'll take.
- Ask questions only in plan mode, all at once, and only when the answer changes the plan. Otherwise take the sensible default and say so in the plan.

Checks:
- In repos with an hk config (`hk.pkl`), formatting, linting and type checks run automatically when you finish, and auto-fixable problems are fixed for you. Don't run formatters, linters or type checkers yourself, and don't fix formatting by hand. In repos without one, run the project's checks yourself.
- Run the tests that cover your change. End with evidence: the test command you ran and its result.

Project state:
- `PROJECT.md` at the repo root, when present, holds the goal, priorities, decisions, finished features and open tasks. Follow its decisions. If your plan contradicts one, say so in the plan.
<!-- oneai:end workflow -->
