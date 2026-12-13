# Bootstrap with Bitwarden Password Manager

Install Python 3.9+, Go Task (tested with 3.45.4), the Bitwarden Password
Manager CLI (bw), and the existing infrastructure tools. Keep the vault
reachable independently of both clusters. Runtime SOPS files still need
their existing AWS KMS access.

## Migrate locally before switching branches

1. Back up the current configuration securely. If your only copy is in
   homelab.sops.env on #107, recover it privately from that branch before
   switching. Removing files from the branch tip does not erase Git history.
2. Preserve the ignored .envrc connection setup, including any CLI profile,
   vault item IDs, AWS profile or tool paths needed on this machine.
   Run `task secrets:inventory` from the root. This reports simple assignment
   names only. Review dynamic assignments and sourced files manually.
3. Create two Secure Notes named `homelab-secrets` and `homelab-values`.
   Use `task secrets:keys` for the accepted names in each. Copy provisioning
   assignments into the corresponding note in the vault UI. Use literal
   KEY=value lines, no export, quotes or expansion. Use absolute paths for
   file references. Multiline values are unsupported. Blank lines and
   lines starting with # are ignored. Do not paste note contents into chat.
4. Optionally pin the item UUIDs with BW_HOMELAB_SECRETS_ID and
   BW_HOMELAB_VALUES_ID in .envrc. Otherwise use unique exact names.
   Sign in with `task secrets:login` if needed. Run `task secrets:check`.
   After validation remove migrated assignments from .envrc and other
   dotenv sources. Keep connection settings local. Re-approve reviewed
   changes with `direnv allow` and start a clean shell.
5. Run `task bootstrap` only when ready to apply infrastructure changes.
   This aliases deploy-kubernetes and includes automatic OpenTofu applies.
   For a single cluster use `task secrets:run -- kubernetes:provision-mlops`
   or `task secrets:run -- kubernetes:provision-application`. The corresponding
   destroy targets and destroy-kubernetes are destructive.

The loader syncs on every run. It locks a session it opens before starting
the child. A supplied BW_SESSION stays under your control. Avoid exporting it
in .envrc. The loader strips BW_* variables and direnv metadata from the child.
It preserves unrelated environment variables, so use a trusted checkout and
a clean shell. Protect Terraform state separately.

Check validates the full deployment scope. Other allowed keys (for example
N8N_API_KEY) can be stored without being passed to provisioning. See SCOPES
in scripts/secrets/loader.py. Extend both contract and scope for new consumers.

## Claude Code

Claude Code Bash calls may skip interactive direnv hooks. From the repository
root use `direnv exec . task secrets:keys` for an offline check or
`direnv exec . task secrets:check` when interactive unlock is available.
Use an operator terminal for unlock if prompting is unavailable. Review and
authorize .envrc yourself first. Never automatically allow project files.
Avoid writing vault contents or a session key to CLAUDE_ENV_FILE. A global
SessionStart hook is optional and unnecessary for these explicit commands.

[direnv guidance for Claude Code](https://github.com/direnv/direnv/wiki/Claude-Code)

Run offline tests with `python3 -m unittest discover -s scripts/secrets`.
