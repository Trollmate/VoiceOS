# GitHub setup for VoiceOS

Everything here has already been done on this Mac except the two steps marked
**you**. The repository is intended to be private.

## The SSH key

A new key was generated for GitHub only:

- Private key: `~/.ssh/id_ed25519_github`
- Public key: `~/.ssh/id_ed25519_github.pub`
- Type: ed25519
- Passphrase: none

It has been added to the SSH agent and stored in the macOS keychain, and
`~/.ssh/config` now points `github.com` at it with `IdentitiesOnly yes`, so no
other key is ever offered to GitHub.

**No passphrase is a deliberate trade-off.** It means anyone with access to your
unlocked Mac can push to your repositories as you. With FileVault on and the
Mac locked when you leave it, that is the normal arrangement for a development
machine. If you would rather have one, run
`ssh-keygen -p -f ~/.ssh/id_ed25519_github` and set it; the keychain will
remember it after the first use.

### Step 1 — you: add the public key to GitHub

Copy it:

```bash
pbcopy < ~/.ssh/id_ed25519_github.pub
```

Then paste it at <https://github.com/settings/keys> under **New SSH key**, as an
**Authentication key**. Give it a name that says which machine it is, so you can
revoke it on its own later.

Check it worked:

```bash
ssh -T git@github.com
```

A greeting with your username means the key is live. The first connection asks
you to confirm GitHub's fingerprint — that is expected.

## Step 2 — you: sign the CLI in

The GitHub CLI creates the private repository and pushes in one command, but it
needs its own sign-in first, which is interactive and cannot be scripted:

```bash
gh auth login --git-protocol ssh --hostname github.com --web
```

Choose **SSH** and **GitHub.com** if asked, and let it use the key above.

## Step 3 — create the private repository and push

From the project folder:

```bash
cd ~/Documents/Claude/VoiceOS && gh repo create VoiceOS --private --source=. --remote=origin --push
```

That creates it private, adds `origin`, and pushes `master`. Nothing is public at
any point.

If you would rather not use the CLI, create an empty private repository on the
website and then:

```bash
cd ~/Documents/Claude/VoiceOS && git remote add origin git@github.com:<your-username>/VoiceOS.git && git push -u origin master
```

## Giving someone else access

Three ways, from narrowest to widest:

- **Deploy key** — one repository, and read-only unless you tick write access.
  Best for a build server or a one-off handover. They generate a key, send you
  the `.pub`, you add it under the repository's **Settings → Deploy keys**.
- **Collaborator** — a person, with an account, who can push. Repository
  **Settings → Collaborators**.
- **Fine-grained personal access token** — for scripts and CI. Scope it to the
  single repository and give it the least it needs. Tokens expire; set a date.

Never commit a token or a private key. If one is ever pushed by accident, treat
it as compromised and revoke it rather than deleting the commit — the commit
stays in every clone.

## What is in the repository, and what is not

Committed: the macOS app under `App/`, the shared Rust core under `core/`, the
Windows app under `win/`, the experimental `mac-next/`, the installer scripts
under `packaging/win/`, and the documentation.

Deliberately not committed, because it is large and reproducible: the Rust
`target/` directories, the installer staging folders, `whisper.cpp`, the speech
models under `models/`, and the built `.app` bundles. Roughly 8 GB between them.

## One thing to decide before you share it

The built-in snippets in `core/src/config.rs` and
`App/Sources/VoiceOS/TextProcessing.swift` contain your six real email
addresses. That is harmless in a private repository you alone can read, but
anyone you add as a collaborator, and anyone you hand the source to, gets them.
If that matters, move them out into a local settings file that is listed in
`.gitignore`, and ship the defaults empty.
