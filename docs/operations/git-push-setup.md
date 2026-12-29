# Git push setup

Configure `git push` on the LabPC host — **never** from `devbox-agent`:
the container has no SSH key and the `*git push*` bash permission is denied.
Push from the host, commit locally from either.

The recommended path is the interactive helper, run near the end of `./install.sh`
or standalone:

```bash
./tools/git-setup.sh init    # guided SSH + GPG + push guard
./tools/git-setup.sh check   # read-only readiness report
./tools/git-setup.sh push    # review, confirm, push
```

## SSH key (manual)

```bash
ssh-keygen -t ed25519 -a 100 -C "$(id -un)@$(hostname)"
eval "$(ssh-agent -s)"; ssh-add ~/.ssh/id_ed25519
cat ~/.ssh/id_ed25519.pub
```

Add the public key at **https://github.com/settings/ssh/new** (type:
Authentication key). Then:

```bash
ssh -T git@github.com     # expect "Hi <you>! …" (exit 1 is normal)
git -C ~/labpc remote set-url origin git@github.com:<owner>/<repo>.git
```

If SSH port 22 is blocked, use `ssh.github.com:443` (see `~/.ssh/config`).

## GPG signing

Use the **same email verified on GitHub**.

```bash
gpg --quick-generate-key "Your Name <your-github-email>" ed25519 sign 2y
gpg --list-secret-keys --keyid-format=long
KEYID=ABCD1234EF567890
gpg --armor --export "$KEYID"   # paste at https://github.com/settings/gpg/new
```

Configure globally on the host (not repo-local, so the agent stays keyless):

```bash
git config --global user.name "Your Name"
git config --global user.email "your-github-email"
git config --global user.signingkey "$KEYID"
git config --global commit.gpgsign true
git config --global tag.gpgsign true
echo 'export GPG_TTY=$(tty)' >> ~/.bashrc
```

Test in a throwaway repo:

```bash
tmp=$(mktemp -d)
git -C "$tmp" init -q && git -C "$tmp" commit --allow-empty -S -m "signed test"
git -C "$tmp" log --show-signature -1 && rm -rf "$tmp"
```

## Push guard

The `.githooks/pre-push` hook blocks raw `git push`. To push you must either
use the wrapper (`tools/git-setup.sh push`) or set `LABPC_PUSH_CONFIRM=1`.
The hook is enabled by `init` via `git config core.hooksPath .githooks`.

## HTTPS token or `gh` (alternative)

```bash
git config --global credential.helper 'cache --timeout=3600'
git remote set-url origin https://github.com/<owner>/<repo>.git
```

Or `gh auth login`. Avoid `credential.helper store` on shared machines.

## Host vs devbox-agent

- Push on the host. The agent has no SSH/GPG keys and `*git push*` is denied
  via the opencode permission config and AGENTS principle.
- Do not copy private keys into the container.
- Commit locally in either place; sign on the host; push from the host.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Permission denied (publickey)` | key not added or agent has no key | `ssh -T git@github.com` on the host |
| `Could not read from remote repository` | wrong remote/principal | check `git remote -v` |
| SSH port 22 refused | outbound SSH blocked | use `ssh.github.com:443` |
| `push blocked by LabPC` | pre-push hook active | `tools/git-setup.sh push` or `LABPC_PUSH_CONFIRM=1 git push` |
| `gpg: signing failed: Inappropriate ioctl` | GPG_TTY missing | `export GPG_TTY=$(tty)`; add to `~/.bashrc` |
| GitHub shows "Unverified" | email/key mismatch | key email must match a verified GitHub email |
| non-fast-forward push | local behind | `git fetch && git status -sb`; do not force-push |

## Checklist

- Public key on GitHub only; private key mode 0600.
- GPG key email matches a verified GitHub address.
- Use a passphrase and `ssh-add` / GPG pinentry.
- `commit.gpgsign=true` and `user.signingkey` set globally on the host.
- Never commit `.env`, keys, or tokens.
- Revoke keys when a machine is retired.
