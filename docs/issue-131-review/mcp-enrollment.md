# Task-root tool state

The Codex worktree attachment, CodeGraph index, TokenSave index, Serena project, and GPT Repo MCP approved-root registry are separate states. The checks below record what each tool reported for this review.

The exact canonical task-root path is recorded in the candidate-bound `mcp-enrollment-evidence.json` supplied with the direct review attachment. This committed note keeps the local home-directory path out of the PR.

| System | Observed state | What the evidence establishes |
| --- | --- | --- |
| Codex worktree attachment | The task worktree is attached to this chat on `codex/issue-131-media-library-experience-specification`. | The candidate files are available through the attached worktree. This does not establish GPT Repo MCP root registration. |
| CodeGraph | A read-only `codegraph_explore` query named the exact attached task root as `projectPath` and returned indexed symbols from three files. | CodeGraph can read its index for the task root. This is separate from TokenSave, Serena, and GPT Repo MCP. |
| TokenSave | `tokensave_status` queried with the exact attached task root returned that root, branch `codex/issue-131-media-library-experience-specification`, and `read_only=true`. | TokenSave has a read-only index for the task root. The earlier default status query was rooted at the primary checkout and did not describe this worktree. |
| Serena | `get_current_config` reported active project `media-vault` and a ready language server, but did not report the active project's filesystem path. | The project name is known; activation of this exact worktree is not established by this output. No project activation was changed for this evidence pass. |
| GPT Repo MCP approved roots | `repo_list_roots` included the primary `media-vault` checkout and other worktrees, but not the exact Issue #131 task root. | This is the current approved-root list. It does not establish whether the task root was registered previously. No repository root was added or removed. |
| GPT Repo Codebase Memory | `repo_code_index` status for `media-vault` returned `provider_unavailable` and `CODEBASE_MEMORY_NOT_CONFIGURED`. | Codebase Memory is not configured. This is distinct from the GPT Repo MCP approved-root registry. |

## Disposition

Use the attached task worktree and its existing CodeGraph and TokenSave indexes for candidate inspection. The available evidence supports no claim that the exact task root has, or has never had, a GPT Repo MCP registration. No MCP server configuration, root registry, or server lifecycle was changed to expose this package.
