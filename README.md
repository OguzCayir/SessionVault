# Session Vault

<img src="Resources/icon.png" width="128" alt="Session Vault icon">

A Mac app that keeps my AI chats and lets me read and search them in one place.

Claude Code deletes sessions from your Mac after 30 days unless you change a setting. I found out after losing 61 of
them, so I wrote this. It copies the history somewhere safe, and it can also import chats from Claude on the web and
ChatGPT.

No account, no server, no analytics. The app itself never goes online.

## What it does

- **Archive:** a background job copies Claude Code history to `~/ClaudeHistory`. Every hour by default, you can change
  it in Settings. Nothing is deleted from there unless you do it, and if a file is rewritten the old version is kept
- **Read and search:** full text search, code blocks, tables, images, tool calls and subagents. Very long tool output
  is only searchable up to the first 4000 characters
- **Lost sessions:** Claude Code keeps a log of typed prompts for longer than the sessions, so the prompts of deleted
  sessions still show up. The replies are gone
- **Organise:** projects, stars, renaming, export to Markdown
- **Size and location:** how big each chat is, and where its files are
- **Delete:** to the Trash, from Session Vault only or from Claude Code too. Deleted chats aren't backed up again
- **Resume:** continues a session in Terminal, and puts the file back first if Claude Code deleted it
- **Import:** the official data exports from Claude and ChatGPT
- **Off-site backup:** encrypted with [restic](https://restic.net) into any folder, like iCloud Drive, Google Drive or a
  USB drive

## Install

Needs macOS 14, Python 3 and the Xcode Command Line Tools.

```
./build.sh install
```

Open it and turn on the background backup in Settings. For the off-site backup also run `brew install restic`.

I'd also raise Claude Code's own limit, in `~/.claude/settings.json`:

```
"cleanupPeriodDays": 3650
```

Tests: `./scripts/test.sh`

## Good to know

- The local archive isn't encrypted by the app, so use FileVault. Chats can have passwords and other private things in them
- The off-site backup can't be opened without the recovery key. Save it somewhere that isn't this Mac
- The importers were written from descriptions of the export formats and tested on samples. If a real export doesn't
  work, open an issue, but don't attach your chats
- Only the visible branch of a ChatGPT chat is shown. The original zip is kept too
- Deleting a chat doesn't remove it from off-site backups made earlier, or from an imported zip
- I haven't added Gemini yet
- The app is signed ad-hoc, not notarized

Not made by or connected to Anthropic or OpenAI.

I built this with help from Claude (Anthropic). I came up with the idea, decided what it should do, and tested and reviewed it.

MIT licence.
