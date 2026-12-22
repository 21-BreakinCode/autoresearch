# autoresearch

> Eval-driven improvement, with an eval you test first

Two commands share one loop. /autoresearch:improve tries small changes to code, prompts, or docs. It scores each change alone with a shell command, blind LLM judges, or both. Only a change that raises the score twice stays. If the score has no room to rise, the loop does not start. A local HTML dashboard shows the run. If the eval changes during the run, the loop stops. /autoresearch:improve-agent first designs the eval of an agent or skill. It walks the eval decisions, writes them down, and tests the eval with known-bad versions. Then it runs the same loop.

## Install

```bash
claude plugin install autoresearch@21-cc-plugins
```

## Commands

- **`/autoresearch:improve`**: Iteratively improve any artifact using an edit-eval-keep/discard loop with live dashboard
- **`/autoresearch:improve-agent`**: Improve an agent or skill: design its eval with the eval-design skill, test the eval with known answers, then run the improve loop

---

Part of the [21-cc-plugins](https://github.com/21-BreakinCode/cc-plugins) marketplace.
