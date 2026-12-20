# Connect an account

How `hotpl8 setup` and `hotpl8 add` connect a Claude or Codex account through its existing native sign-in, with no account folders, slot numbers or JSON to edit.

Run `hotpl8 setup` for your first account, or `hotpl8 add` for another. An agent can do the same work through the [JSON interface](agent-api.md#connect-an-account). No account directories, slot numbers, configuration edits, or manual refreshes are required.

HotPl8 checks the selected provider's native sign-ins. One available account connects automatically. If several accounts are available, choose one. If the provider tools are missing, setup offers to install the required tools for your user. If there is no usable sign-in, complete the provider's browser login. HotPl8 captures the native account, prevents duplicate enrollment, reads usage, and opens the account view.

```powershell
hotpl8 add -Provider claude
hotpl8 add -Provider codex
```

Running `hotpl8 setup -Provider codex` again with an account already connected first offers to use the [last of its allowance](capacity.md#the-last-of-an-allowance), while that is still to choose. No sign-in is needed for that; answer `y` to the next question to connect or sign in as well.

If you have neither account, choose a provider and use its official account flow, or finish later. HotPl8 does not purchase a subscription. One account provides the full monitoring experience. A new installation starts with automatic account switching and [automatic continue](plans/automatic-continue.md) on and warming off. Interactive setup asks whether to turn warming on; only `y` does. Existing installations retain their settings.

## What you actually have to do

| Starting point | Your work |
|---|---|
| One usable native account | Start setup. |
| Several native accounts | Choose the account. |
| No native sign-in | Complete provider sign-in. |
| A Claude account needs sign-in or its sign-in ends soon | Run `hotpl8 renew` and sign in as that account. |
| Missing provider tools | Allow their installation, then sign in if needed. |
| Both providers | Add each; an agent can manage both operations. |
| Provider temporarily unavailable | Finish later; the native sign-in is retained. |

## Signing in

For Claude, setup opens the sign-in page in your default browser. Sign in there and setup finishes by itself: the page hands the sign-in back to the `claude` login waiting on this computer. Setup also prints a second link for another browser or device. After you sign in through that one, the page shows a code. Copy all of it, paste it into setup and press Enter, or give it to the agent running setup. The pasted code stays visible so you can check it. Pasting the page's address works too. Setup checks the code's shape first, so a partial copy is refused before it reaches Claude. The code goes once to the waiting `claude` login and is never saved. It is useless without that login. Claude's own browser launch is caught instead of run: from the background setup process its tab would open behind your other windows. HotPl8 sets `BROWSER` to a small script in its private folder that writes the link Claude would open to a file there, checks that the link is a Claude sign-in page that returns to `localhost`, and opens it from your terminal. The script and the file are deleted when the login ends. If no link is caught, the code link is the only one, as before. If Claude rejects the code (for example, one from an earlier sign-in page), setup says so and prints a new link. If the page says a paid plan is required, that account has no Claude subscription and no code will appear; cancel setup or sign in with another account.

Signing in to an account that needs sign-in repairs it in place. Setup reports "Signed in again" and refreshes its usage. It does not report the account as a duplicate.

Native authentication can require account selection, consent, MFA, or an organization's approval. Those provider steps cannot be bypassed by HotPl8. Never send passwords or tokens to an agent; the one-time code from Claude's fallback page is the only value setup accepts. Native tools own the credentials; HotPl8 stores references and private operation progress.

## Sign in again when a Claude sign-in ends

A Claude sign-in ends about a month after it was made, and using the account does not move that date ([operations](operations.md#optional-windows-tray) says how HotPl8 reads it). A week ahead, the dashboard, tray and status line say so and name `hotpl8 renew`.

```powershell
hotpl8 renew          # each Claude account whose sign-in ends within 7 days or needs sign-in
hotpl8 renew -All     # every Claude account
hotpl8 renew -Slot 2  # one account
```

HotPl8 names each account before opening Claude's sign-in page. Choose that account in your browser. If the account or organization differs, HotPl8 stops that renewal before saving it to claude-swap. Retry the named slot using a different browser profile. Renewal never enrolls another account or restores a parked one.

Run the command separately on each computer. If your terminal redirects input, add `-Interactive` when you're there to complete the browser sign-in. HotPl8 shows the new end date when available.

For the active account, `renew` checks `claude auth status --json` and uses the reported end date only when the account and organization match. This can show a date even when macOS Keychain hides it from the collector. If Claude Code can't confirm the date, a renewal warning labels any saved date as unconfirmed. The check leaves the saved usage reading and switching rules alone.

If Claude Swap asks for sign-in while Claude Code still works, check `/usage` in Claude Code. A working report can mean the saved copy is out of date. If Claude Code asks you to sign in or your sign-in is due, run `/login` there. HotPl8 skips the browser for this account because the next switch would overwrite a separate renewal with Claude Code's live sign-in.

An agent renews one slot at a time using `begin` with `provider: "claude"`, `renew: true` and a `candidateId` such as `claude-2` ([JSON interface](agent-api.md#connect-an-account)).

## Close, retry, or cancel

Close setup whenever you need to. `hotpl8 setup` resumes unfinished first-account setup; `hotpl8 add` resumes an unfinished addition. A completed native sign-in is checked before opening another login. The terminal retries temporary failures, and the agent interface provides a polling interval and explicit next actions.

A connected account whose usage is unavailable remains enrolled. Ordinary collection respects provider backoff and later updates its usage. Setup reports enrollment separately from a fresh observation; it never calls an unread account ready. A duplicate account reuses existing membership instead of adding capacity. If the browser keeps choosing that account, open the next login link in another browser profile or a guest window; an agent can handle opening that window. An unverifiable existing identity can hold enrollment pending until comparison is possible.

Canceling stops further onboarding work and cancels the pending native login when supported. It never logs out an existing account or deletes provider credentials. A policy change committed before cancellation remains enrolled. Use ordinary account controls for an intentional removal.

## Isolation and delivery

New sign-ins use dedicated native directories under the installation's private state. Codex app-server performs browser or device-code login. Claude performs native subscription login; claude-swap captures it without switching the active profile or logging out. Existing sign-ins are reused in their current locations.

The finite onboarding worker is shipped with the application and starts from that same release. Native sign-in has a fifteen-minute budget; reads, downloads, and installers have separate timeouts. Operation state and installed integration tools live outside application code and survive an update or rollback. A stopped worker becomes resumable after a short startup grace period. No always-running onboarding service is installed.

Dependency setup pins Codex 0.155.1, Claude Code 2.1.281, and claude-swap 0.26.0. It reuses existing tools when available. Downloaded native binaries are checked against publisher release checksums; Claude also passes platform signature verification. The optional Python environment belongs to the Claude adapter and is installed by uv. HotPl8's provider actions remain subject to the existing policy.

The [installation guide](install.md) describes the ordinary collector schedule and the separate opt-in main delivery channel. Provider login alone does not change the policy's switching or warming settings and does not enable routing or T3 integration.
