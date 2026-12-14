# Development Environment

> Moved from [`AGENTS.md`](../../AGENTS.md) → *Development Environment* word for word (#1737).
> Read this when asked to run or launch an app.

When the user asks to run or launch an app, first check the environment for required dependencies and report blockers immediately rather than attempting extensive debugging. At minimum, verify:

1. **Required runtimes** — Node.js, Go, Python, etc. as specified by `package.json`, `go.mod`, or equivalent
2. **System dependencies** — display server (for Electron/GUI apps), Homebrew, sudo availability
3. **Available ports** — check for conflicts on common dev ports (3000, 5173, 8080)
4. **Package installation** — run `npm install`, `go mod download`, etc. before attempting to build or run

If a dependency cannot be resolved, report the specific blocker and a workaround immediately — do not spend time debugging environment issues repeatedly.
