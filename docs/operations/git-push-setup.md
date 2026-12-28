# Git Push Setup (new laptop)

Configure `git push` for the two repos on a fresh Fedora laptop. Pushes are done
**from the host**, not from the `devbox-agent` container (the container has no
SSH key; it shares the same working tree via bind mount). Recommended method:
SSH key. Optional: HTTPS token or `gh` CLI.

| Repo | GitHub | Push branches |
|---|---|---|
| `labpc` | `adm-recens/labpc` (`~/labpc`) | `master` |
| `farmer-erp` | `adm-recens/farmer-erp` (`~/Projects/farmer-erp`) | `main`, `build/v1` |

Account: GitHub user `adm-recens`. Never commit private keys or tokens.

---

## Option A — SSH key (recommended)

### 1. Prereqs
```bash
git --version && ssh -V
```
Ensure you can reach `github.com` (HTTPS + SSH).

### 2. Generate a key for THIS laptop (one key per machine)
```bash
ssh-keygen -t ed25519 -C "admin@recens.in"      # default: ~/.ssh/id_ed25519
chmod 600 ~/.ssh/id_ed25519
chmod 644 ~/.ssh/id_ed25519.pub
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/id_ed25519                        # prompts for the passphrase
ssh-add -l                                       # key listed
```
Use a passphrase. One key per laptop is fine (GitHub allows many keys).

### 3. Add the PUBLIC key to GitHub
```bash
cat ~/.ssh/id_ed25519.pub
```
GitHub → **Settings → SSH and GPG keys → New SSH key** → paste the public key
→ Title = laptop name. (Public key only; never the private key.)

### 4. Test authentication
```bash
ssh -T git@github.com
# -> "Hi adm-recens! You've successfully authenticated, but GitHub does not provide shell access."
```
If port 22 is blocked, use SSH over 443:
```bash
ssh -T -p 443 git@ssh.github.com
# then add to ~/.ssh/config:
# Host github.com
#   HostName ssh.github.com
#   Port 443
#   User git
```

### 5. Point both repos at SSH remotes
```bash
git -C ~/labpc remote set-url origin git@github.com:adm-recens/labpc.git
git -C ~/Projects/farmer-erp remote set-url origin git@github.com:adm-recens/farmer-erp.git
git -C ~/labpc remote -v
git -C ~/Projects/farmer-erp remote -v
```

### 6. Push + verify
```bash
git -C ~/labpc push origin master
git -C ~/Projects/farmer-erp push origin main
git -C ~/Projects/farmer-erp push origin build/v1

git -C ~/labpc status -sb
git -C ~/labpc log --oneline origin/master..master          # empty == in sync
git -C ~/Projects/farmer-erp log --oneline origin/main..main # empty == in sync
```

---

## Option B — HTTPS token or GitHub CLI

### B1. `gh` CLI (easiest)
```bash
sudo dnf install gh
gh auth login            # GitHub.com -> HTTPS -> browser or paste token
git -C ~/labpc push origin master
```
`gh` configures a credential helper; no manual token handling.

### B2. HTTPS personal access token (PAT)
Create a fine-grained PAT with **Contents: Read and write** on the repos, then:
```bash
git config --global credential.helper 'cache --timeout=3600'
git -C ~/labpc remote set-url origin https://github.com/adm-recens/labpc.git
git -C ~/labpc push origin master       # username: adm-recens, password: <PAT>
```
Avoid `credential.helper store` on shared machines (writes the token to
`~/.git-credentials` plaintext). The cached helper expires.

---

## Host vs devbox-agent

- Do pushes on the **Fedora host**. The `devbox-agent` container mounts the same
  repos (`/workspace`, `/projects`) but has no key; `git push` there fails with
  `Permission denied (publickey)`.
- Do **not** copy your private key into the container. Commit locally (agent or
  host); push from the host.

---

## Per-repo notes

- `labpc` remote was HTTPS historically; this doc switches it to SSH.
- `farmer-erp` remote is SSH; the app owner keeps `main` and `build/v1`.
- Commit signing (GPG) is optional and separate from push auth; add a signing
  key under GitHub → SSH and GPG keys only if you want verified commits.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Permission denied (publickey)` | key not added to GitHub, wrong account, or agent (no key) | run on host; `ssh -T git@github.com`; confirm key on `adm-recens` |
| `Could not read from remote repository` | remote still HTTPS/principal wrong | `git remote -v`; `set-url` to `git@github.com:adm-recens/<repo>.git` |
| `ssh: connect to host github.com port 22: Connection refused` | SSH blocked | use `ssh.github.com:443` (see A.4) |
| push rejected non-fast-forward | local branch behind/ahead unexpectedly | `git fetch origin && git status -sb`; do not force-push |
| agent `git push` fails | container lacks SSH key | push from host (never copy key into container) |
| `Host key verification failed` | stale/unknown GitHub host key | `ssh-keyscan github.com >> ~/.ssh/known_hosts` (or accept prompt) |
| lost laptop | key compromised | GitHub → SSH keys → delete that key; generate a new one |

## Security checklist

- Public key on GitHub only; private key stays `~/.ssh/id_ed25519` (mode 600).
- Passphrase on the key + `ssh-add`; `ssh-add -l` to confirm.
- Never commit `.env`, keys, or tokens; `.gitignore` covers `.env`.
- Revoke a laptop’s key when the machine is retired/lost.
- On shared machines avoid `credential.helper store`.
