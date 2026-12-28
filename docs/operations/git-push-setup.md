# Git push setup

Configure `git push` on the LabPC host. Push from the host, not from
`devbox-agent`: the container has no SSH key and shares the host working tree
through bind mounts.

Replace `<owner>` and `<repo>` with your GitHub/GitLab account and repository.

## Option A — SSH key (recommended)

```bash
ssh-keygen -t ed25519 -C "$(id -un)@$(hostname)"
chmod 600 ~/.ssh/id_ed25519
chmod 644 ~/.ssh/id_ed25519.pub
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/id_ed25519
ssh-add -l
```

Add the public key (`cat ~/.ssh/id_ed25519.pub`) to your Git host under
**Settings → SSH keys**. Never copy the private key.

```bash
ssh -T git@github.com
git -C ~/labpc remote set-url origin git@github.com:<owner>/<repo>.git
git -C ~/labpc push origin master
```

If SSH port 22 is blocked, use port 443:

```bash
ssh -T -p 443 git@ssh.github.com
# ~/.ssh/config
# Host github.com
#   HostName ssh.github.com
#   Port 443
#   User git
```

## Option B — HTTPS token or `gh`

Use a fine-grained token with repository contents read/write:

```bash
git config --global credential.helper 'cache --timeout=3600'
git -C ~/labpc remote set-url origin https://github.com/<owner>/<repo>.git
git -C ~/labpc push origin master
```

Or log in with the GitHub CLI from your distro package manager:

```bash
gh auth login
```

Avoid `credential.helper store` on shared machines; it writes the token to
`~/.git-credentials` in plaintext.

## Host vs devbox-agent

- Push on the host. The agent mounts the same repositories but has no key.
- Do not copy private keys into the container.
- Commit locally in either place; push from the host.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Permission denied (publickey)` | key not added or agent has no key | run `ssh -T git@github.com` on the host |
| `Could not read from remote repository` | wrong remote/principal | check `git remote -v`; set the SSH URL |
| SSH port 22 refused | outbound SSH blocked | use `ssh.github.com:443` |
| non-fast-forward push | local branch behind | `git fetch && git status -sb`; do not force-push |
| agent push fails | container lacks key | push from the host |
| host key verification failed | unknown GitHub key | verify and add the host key |

## Checklist

- Public key on the Git host only; private key mode 0600.
- Use a passphrase and `ssh-add`.
- Never commit `.env`, keys, or tokens.
- Revoke the key when a machine is retired or lost.
