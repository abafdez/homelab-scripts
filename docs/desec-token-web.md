# deSEC Token Manager (desec-token-web): see, set and test deSEC API token permissions

A single web page for [deSEC](https://desec.io) API tokens. It shows what a token may write, and gives it exactly the permissions and settings you choose: specific records, whole domains or record types, plus IP restrictions and expiry. It then **proves** the result with a live test that uses the token's own secret.

The page is one self-contained file, [`tools/desec-token-web/index.html`](../tools/desec-token-web/index.html): plain HTML and JavaScript, with no framework and no server of its own. Your browser talks to deSEC's API directly, which allows requests from any website. Secrets stay in the page's memory.

There's also a command-line version, for scripts and CI: [desec-token.md](desec-token.md).

## Why

- A new deSEC token can write **every record in every domain** of your account. A machine that only needs to update one record shouldn't hold that.
- deSEC narrows tokens down with *RRset policies*. Its web interface makes them fiddly, and one mistake leaves a token wide open without any visible sign. The classic is forgetting the default deny policy.
- Some token flags aren't limited by policies at all. A token with *Can manage tokens* can simply delete its own policies.

## deSEC's model in short

**RRset policies** (called *rules* on the page). Each one is (domain, name, type) → write allowed or denied, and an empty field means "any".
- A token with **no policies** may write everything.
- Once it has policies, the most specific match decides, in this order: `d/s/t`, `d/s/*`, `d/*/t`, `d/*/*`, `*/s/t`, `*/s/*`, `*/*/t`, `*/*/*`.
- `*/*/*` is the **default rule**. It must exist before any other, and normally denies.
- Wildcard records such as `*.app` are matched literally, not expanded.
- Policies limit **writes only**: every token can read every record.

**Token settings**: where it may be used from (IP addresses or networks), when it expires, and flags for creating and deleting domains, auto policy, and managing tokens. Managing tokens isn't limited by policies, so the page warns whenever it's on.

## Before you start

- An **admin token**: one with *Can manage tokens* and no policies (deSEC → Token Management). A token can't be trusted to restrict itself. The best is a temporary one, deleted afterwards: the page has a button for that.
- The **domains** you want rules for, already in your deSEC account.
- For the test of an existing token, its **secret**. deSEC shows a secret only once, when the token is created, so nothing can read it back: it comes from wherever you saved it. Without it, you can still change the token, just not test it.
- A current browser (Firefox, Chrome, Edge, Safari). The page connects to `desec.io` on port 443 only.

## Opening it

How the page will be published isn't decided yet. For now, use a local copy:

```bash
curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token-web/v2.0.0/tools/desec-token-web/index.html -o desec-token.html
```

Then open `desec-token.html` in your browser. If the browser refuses to connect from a local file, serve it from your own machine instead:

```bash
python3 -m http.server 8000 --bind 127.0.0.1    # in the folder with the file
# open http://127.0.0.1:8000/desec-token.html
```

A local copy is also the safest choice: see [Security](#security).

## Using it

1. **Admin token** (👑 *Current Manager Token*): paste its secret and connect. The page checks it can manage tokens, and lists your tokens and domains.
2. **Token** (🗃️ *Token List*): open one from the list. 👑 marks tokens that can manage tokens, 🔑 regular ones; the list also shows when each was last used, and flags expired ones. Or type a name for a **➕ New token** (above the list): it's created only when you apply. **🗑️ Delete** (on the right of each row) deletes a token in deSEC after asking; whatever uses it stops working. Deleting the admin token you connected with stops the page too.
3. **What it may write**: a table of exactly the rules that will be on the token, most specific first, with the default rule ("everything else") as the last row. What the table shows is what gets applied.
   - Each row has an allow/deny switch and **Remove**. A rule the token has now, if you remove it, stays visible but struck out, with **Keep** to undo.
   - Rules the token doesn't have yet are marked *new*; changed ones *changed*.
   - Below the table, four ways to add rules:
     - **Certificates (ACME DNS-01)**: tick the names that get certificates. The list offers your domains, the host names that already have records, and the names already in the rules (ticked). A domain stands for itself and its wildcard: `example.com` covers certificates for `example.com` and `*.example.com`, because both use the TXT record `_acme-challenge.example.com`. Names that aren't offered, such as internal hosts without a public record, can be typed in.
     - **dynDNS**: tick the names whose address the token may update (their `A` and `AAAA` records).
     - **Custom rule**: any domain, name and type, allow or deny. `*` means any, `@` the domain itself. A deny rule carves an exception out of a wider allow: allow `example.com/*/*` but deny `example.com/@/NS`.
     - **Whole domain**: every record of a domain. That's full control over the zone (website, mail, verification records), meant for tools like Terraform or external-dns, so it needs an extra tick to confirm.
4. **Token settings**, in deSEC's order. The top shows the token's name (its id as a tooltip), when it was created and last used, and whether it's valid (✅) or expired (❌).
   - The flags, as switches and named as in deSEC: ➕ Can create domains, 🪄 Auto policy (needs the default rule to deny), 🗑️ Can delete domains, 🛠️ Can manage tokens. For an existing token, every setting starts as it is now, so applying changes only what you change. *Can manage tokens* gets a warning, in the page and in the review, because rules don't restrict a token that has it.
   - **Usable from**: IP addresses or networks, one per line; empty means anywhere. This is the second lock: a stolen secret is useless from anywhere else.
   - **Expires** (deSEC's *max age*): never, after a number of days plus a time, or on a date. A date becomes the time from the token's creation to that date (from now, for a new token). The line below shows the value sent to deSEC and the date it means.
   - **Expires when unused for**: never, or a number of days plus a time. It counts from the token's last use, so there's no date option.
5. **Apply**: *Review changes* lists every change first, then *Apply these changes* makes them.
   - A **new token's secret** appears once, in a yellow box with a Copy button. Put it in your password manager, or where the token is used, then click *I've saved it*. Until then the box stays, and leaving the page asks first.
   - If applying fails after the new token was created, the box still shows its secret. If it fails before the token had its default rule, the token is deleted again: without that rule it could write everything.
6. **Test with the token's own secret**: proof instead of trust. For every rule, and a random name in every domain, it tries a harmless test record and expects exactly what deSEC's matching says. Records that should be writable are created and deleted again; the others must be refused. Records that already exist are never touched. For a token just created, the secret is filled in for you. The test can write harmless values for `TXT`, `A` and `AAAA`; rules for other types are set, but not tested.

When you're done, **🔥 Delete the admin token** (next to *⛓️‍💥 Disconnect*, in the bar at the top) if it was only for this.

### Layout and session

- The title bar and a breadcrumb stay at the top: 👑 the manager token and its domains › 🗃️ Token List › 🔑 the open token (🎂 created, ⌚ last used). Click *Token List* to go back; the browser's (or mouse's) back button does the same, and forward reopens the token.
- The breadcrumb bar also holds the manager token: its secret field until you connect, then *Disconnect* and *Delete the admin token* on the right. Hovering 👑 shows which secret is connected.
- On screens 1200 px or wider, the token settings and the *Activity* list sit in a column on the right. Otherwise the settings are above Apply, and the activity at the bottom.
- *Activity* lists every request the page sends to deSEC, with its answer. Secrets never appear in it.
- Light or dark follows your system; the 🌓 button forces one or the other until the page is reloaded (nothing is stored).
- Like deSEC's own web interface, the page has a **session timer** (in the title bar). After 15 minutes without activity it forgets the secrets: it reloads the page and says why. *Stay* restarts the timer. It pauses while something runs, and while a new token's secret is on screen.

## Rate limits

deSEC [limits API requests](https://desec.readthedocs.io/en/latest/rate-limits.html) per account. The ones that matter here:

| What | Limit | Used for |
|---|---|---|
| token management | 50/min, 600/h | reading and changing tokens and their rules |
| DNS reads | 10/s, 50/min | listing existing host names (one read per domain, skipped above 10 domains); checking that test records don't exist yet |
| record writes, **per domain** | 2/s, 15/min, 100/h, 300/day | the test |
| everything | 2000/day | |

How the page stays inside them:
- The test creates all records that should be writable in a domain with **one** request, and deletes them with one. Writes are paced 0.6 s apart.
- When deSEC answers "too many requests", the page shows a countdown and waits as long as deSEC asks, then retries (up to 5 times). If deSEC asks for more than 5 minutes, it stops and says how long. Applying again later continues where it stopped.

## Security

- **The page can't send your secrets anywhere but deSEC.** Its Content-Security-Policy allows connections only to `desec.io`, and only its own script may run: the script is pinned by its sha256 hash, so injected or altered scripts don't run. (Connections to `127.0.0.1` and `localhost` are allowed too, for the offline test.)
- **Secrets stay in memory.** Nothing is written to storage, cookies or the address bar. Reloading or closing the tab, *Disconnect*, or the session timer forgets them.
- Everything that comes from deSEC (token names, domains) is shown as text, never interpreted as HTML.
- **Trust the copy you use.** Whoever can change the page can change what it does with your secrets, CSP included. A local copy you downloaded once and keep is the safest; a copy served from somewhere you don't control is only as safe as that place.
- The admin token is the powerful one: use a temporary token, and delete it when done.
- Browser extensions with access to all pages can read what you type into any page, this one included.

## Testing (development)

Only for working on the page. [`tools/desec-token-web/test/web.test.mjs`](../tools/desec-token-web/test/web.test.mjs) runs the page's logic in Node 18+ against `test/mock_desec.py`, a small fake of the deSEC API (needs `python3`). Nothing touches the real deSEC.

```bash
node tools/desec-token-web/test/web.test.mjs
```

After editing the page's script, update the hash in its Content-Security-Policy, or the browser refuses to run it (the test fails too):

```bash
node tools/desec-token-web/test/web.test.mjs --fix
```

To click through the page against the mock, start it and add `?api=` to the address. The page shows a red TEST MODE bar, and only accepts `127.0.0.1` or `localhost` there. The fake admin secret is in `mock_desec.py`.

```bash
python3 tools/desec-token-web/test/mock_desec.py 8099 &
python3 -m http.server 8098 --bind 127.0.0.1 --directory tools/desec-token-web
# open http://127.0.0.1:8098/index.html?api=http://127.0.0.1:8099/api/v1
```

API reference: [tokens and policies](https://desec.readthedocs.io/en/latest/auth/tokens.html), [endpoints](https://desec.readthedocs.io/en/latest/endpoint-reference.html), [rate limits](https://desec.readthedocs.io/en/latest/rate-limits.html).
