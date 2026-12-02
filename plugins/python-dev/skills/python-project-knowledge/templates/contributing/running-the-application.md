# Snippet: CONTRIBUTING.md, Running the Application (application)

Take the commands from the entry point named in `[project.scripts]`: one line
per subcommand a developer needs, the main one first.

````markdown
## Running the Application

```bash
# Run the application from the sources
uv run [--env-file .env] [command] [subcommand] [options]

# List the commands and options
uv run [command] --help

# Stop the application
# Press Ctrl+C to exit
```

[OPTIONAL: where the application reads its configuration from, and which sample
file to copy, e.g. "The application reads `config.toml`; copy
`config.example.toml` to start from."]
````

**Omit `--env-file .env` if the application reads no environment template.**
