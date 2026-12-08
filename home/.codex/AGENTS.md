# AGENTS.md

- Do not build and test service without my command
- Before each service build or test, state what you intend to run and ask for confirmation. Skip confirmation only if my most recent prompt explicitly requested that build or test.
- Do not regenerate `compile_commands.json` without command
- Do not push or commit without my request. Do all changes locally, If not explicitly requested to push or commit.
- When referring to local files or directories, use Markdown links with absolute paths. For a specific code location, append the 1-based line number to the destination, as in `[cart.cpp](/absolute/path/src/cart.cpp:42)`. For a directory, link directly to its absolute path.
