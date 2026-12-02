# Verbinal Code — Help & Support

<!-- Source of truth for https://verbinal.com/verbinal-code/support (EN) and its /fr/ mirror — the App Store "Support
     URL", and where the app's Help ▸ Verbinal Code Help goes. On-screen names are written exactly as the app shows
     them; the app is English-only, so the French page keeps them in English. -->

Questions, bug reports and feature requests are welcome.

- **Email:** support@verbinal.com. In the app, **Help ▸ Report an Issue** starts an email that already names your
  version.
- **Privacy:** [Privacy Policy](https://verbinal.com/verbinal-code/privacy) · **Terms:**
  [Terms of Use](https://verbinal.com/verbinal-code/terms)
- **Requirements:** macOS 14 Sonoma or later, on a Mac with Apple silicon.

## Frequently asked questions

### What does Verbinal Code do?

It turns a folder of source code into CodeWorld, an interactive 3D archipelago. Each island is a module, each building
is a file, and the functions are the figures inside, all connected by their dependencies. A built-in editor lets you
read and change the code. Help ▸ What Verbinal Code Can Do… lists every control.

### Do I need git?

No. Any folder of code opens without it. If git is installed, you also get exact repository file lists and the History
timeline. Git comes with Xcode or Apple's Command Line Tools; to install the tools, run `xcode-select --install` in
Terminal.

### How do I open a project?

Choose **File ▸ Open Folder…**, or drag a folder onto the window. If you pick a sub-folder of a git repository, the app
asks once for access to the repository's top folder, where git keeps its data.

### Does it work with very large repositories?

Yes. A large folder first opens a slice of its files; the banner's **Show all** button loads everything. Past 60,000
files, folders become islands, and a structural preview appears within seconds while the rest loads. In a repository
that size, call links are counted per island: open an island to see the calls inside it, and open a large island
again to split it into its sub-folders.

### Where is my data stored? Is it private?

On your Mac only. The app has no internet access, no account and no telemetry. The
[Privacy Policy](https://verbinal.com/verbinal-code/privacy) lists exactly what is stored and where.

### How do I connect an AI coding assistant?

Choose **Help ▸ Connect an AI Agent…**. It walks you through these steps:

1. Turn on **Allow external AI agents** (it is also in Settings ▸ AI Agent).
2. Set up your assistant:
   - **Claude Desktop:** in Settings ▸ MCP Clients, click **Register with Claude Desktop**, grant access to Claude's
     configuration folder when asked, then restart Claude Desktop.
   - **Claude Code:** copy the command shown in Settings ▸ MCP Clients and run it in Terminal.
   - **OpenAI Codex, Cursor, Gemini CLI, Windsurf, VS Code:** copy the snippet shown for your assistant into the
     settings file named next to it.
3. Keep Verbinal Code running. The assistant reaches it only while it is open.

When the assistant starts a session, Verbinal Code asks you to allow it.

### What can an assistant change without asking me?

By default, an assistant can do these without asking:

- arrange the layout and islands;
- add notes, marks and legend entries;
- add new files to the repository;
- remove things an assistant made.

Everything else waits for you in **Pending Changes**, including editing code, overwriting or deleting code, switching
projects and changing Verbinal Code's settings.

Looking around is not a change. During a session, an assistant may do these without approval:

- move the camera;
- switch panels;
- change the view or lighting;
- point at controls;
- put text on your clipboard for you to paste.

Change which changes go ahead in Settings ▸ AI Agent ▸ *What an assistant may do without asking*. What every assistant
is told (your AI Guide) changes only with your approval.

### How do I see what an assistant did?

- **Pending Changes** opens on its own when a change waits for you. The robot in the toolbar shows how many are
  waiting. Each change says which assistant asked, what it would do and why.
- **Session logs:** Settings ▸ AI Agent ▸ **Show Session Logs…** has one log per session: every call, change and
  decision. You can export them as text or JSON Lines. Logs are kept for 10 days.
- **Activity History** in Settings ▸ AI Agent lists recent changes by assistants.
- Things an assistant made (notes, slabs, marks, legend entries) carry a robot badge in their panels.

### How do I stop an assistant?

End its session in Settings ▸ AI Agent ▸ Sessions (or in its session log), or turn off **Allow external AI agents**. Nothing can connect while it is off.

## Troubleshooting

**The project opened, but there is no History.** git was not found, so the folder opened as a plain folder. Install
Xcode or the Command Line Tools (`xcode-select --install`), then open the folder again.

**Some files or folders are missing.** Generated and dependency folders (such as `node_modules` or `build`) and hidden
folders are skipped by default. To show one again, use the toolbar's **Skip Directories** menu or the **Hidden islands**
list in the Slabs panel. A banner also tells you when a large folder is showing only some of its files.

**Callers say “open the island”.** In repositories over 60,000 files, call links exist per island. Expand the island
in the Bases panel and try again.

**My assistant cannot connect.** Check the following:

1. Verbinal Code is running, and **Allow external AI agents** is on.
2. Run **Self-test** in Settings ▸ MCP Clients ▸ Verify. It says what is missing.
3. After registering with Claude Desktop, restart Claude Desktop.
4. If the app warns that **another Verbinal Code is running**, quit the other copy and reconnect the assistant. An
   assistant may reach the other copy instead of this one.

**An assistant says its change did not apply.** It is probably waiting for you in Pending Changes. Apply or reject it
there.
