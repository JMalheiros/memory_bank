# Tailwind CSS UI Refactor — All Versions

**Status:** Draft
**Date:** 2026-04-23

## Goal

Replace the hand-written CSS (`app/assets/stylesheets/{v1,v2,v3}.css`) across all
four version namespaces (v1 → v4) with a single Tailwind CSS-driven design.
The result should be a simple, generic, light-themed UI using a sea-blue accent,
visually identical across versions so that version differences stay a
backend-only concern.

## Scope

**In scope**

- Install Tailwind via the `tailwindcss-rails` gem (standalone CLI — no Node).
- Replace `v1.css` / `v2.css` / `v3.css` with Tailwind utilities applied
  directly to the ERB templates.
- Restyle the three-pane chat layout (sidebar, thread, memories panel),
  the composer, messages, tool-call chips, consolidation chips, the memory
  panel (entries + drawer), and per-version layouts.
- Give `v4` its own `layouts/v4.html.erb` and declare
  `layout "v4"` on `V4::ApplicationController`, matching v1–v3.

**Out of scope**

- Backend changes (controllers, agents, services, routes, models).
- Introducing new shared partials or de-duplicating v1/v2/v3 markup beyond the
  reuse that already exists (v4 → v3 partials).
- Dark mode, responsive breakpoints below tablet, icon libraries, animations
  beyond Tailwind defaults.
- Changing existing Stimulus controllers (`chat-form`, `memory-drawer`) or the
  DOM structure they target. `data-controller`, `data-*-target`,
  `data-action`, and id hooks must not change.
- Breaking existing system tests. The four `test/system/v{1..4}/chat_flow_test.rb`
  files assert on semantic class names (`.message`, `.message.user`,
  `.message.assistant`, `.memory-entry`, `.memory-provenance`,
  `.consolidation-chip`). Those class names MUST be preserved as unstyled
  hooks in the new markup — Tailwind utilities are added alongside them,
  not in place of them.

## Build & install

Rails 8 + Propshaft + importmap-rails (no `package.json`). Use `tailwindcss-rails`,
which ships a standalone Tailwind CLI (Go binary) — no Node toolchain required.

1. Add to `Gemfile`: `gem "tailwindcss-rails", "~> 4.0"` (Tailwind CSS v4).
2. Run `bin/rails tailwindcss:install`. This generates:
   - `app/assets/tailwind/application.css` — the source file containing
     `@import "tailwindcss"` plus a `@theme` block where we register the
     `primary` color (Tailwind v4 replaced `tailwind.config.js` with in-CSS
     `@theme` definitions).
   - `Procfile.dev` + `bin/dev` (foreman: web + `tailwindcss:watch`).
   - Adds `assets:precompile` dependency on `tailwindcss:build`, which writes
     the compiled output to `app/assets/builds/tailwind.css`.
3. `app/assets/builds/` must be gitignored (confirm/add).
4. Keep the existing `stylesheet_link_tag` pattern — change each layout from
   `stylesheet_link_tag "v1"` / `"v2"` / `"v3"` to
   `stylesheet_link_tag "tailwind", "data-turbo-track": "reload"`.
5. Delete `app/assets/stylesheets/v1.css`, `v2.css`, `v3.css` after migration.
   Keep `application.css` (Propshaft manifest) but it becomes empty.

## Design tokens

Registered via a `@theme` block in `app/assets/tailwind/application.css` so
templates can use `primary-*` semantically rather than hard-coding `sky-*`.

```css
/* app/assets/tailwind/application.css */
@import "tailwindcss";

@theme {
  --color-primary-50:  #f0f9ff;  /* sky-50  */
  --color-primary-100: #e0f2fe;  /* sky-100 */
  --color-primary-200: #bae6fd;  /* sky-200 */
  --color-primary-300: #7dd3fc;  /* sky-300 */
  --color-primary-500: #0ea5e9;  /* sky-500 */
  --color-primary-600: #0284c7;  /* sky-600  ← brand */
  --color-primary-700: #0369a1;  /* sky-700 */
  --color-primary-900: #0c4a6e;  /* sky-900 */
}
```

Tailwind v4 exposes any `--color-<name>-<shade>` defined in `@theme` as
`bg-<name>-<shade>`, `text-<name>-<shade>`, `border-<name>-<shade>`, etc.,
so every `primary-*` utility referenced in the component sections resolves
automatically.

**Rationale:** Tailwind's `sky` palette is a true sea blue. Aliasing to
`primary` makes future re-skinning a single-file change.

**Typography:** system UI stack (Tailwind default `font-sans`), `text-sm` body,
`text-base` composer, `font-medium` for strong items.

**Neutrals:** `zinc` (text + borders). `bg-white` surfaces, `bg-zinc-50` for
zebra/hover, `border-zinc-200` for dividers, `text-zinc-900` body,
`text-zinc-500` muted.

**Spacing:** `gap-3` / `p-4` as base rhythm. 8 px grid.

**Radius / shadow:** `rounded-lg` for bubbles/cards, `rounded-md` for buttons,
`rounded-full` for chips, `shadow-sm` panels, `shadow-lg` only on the drawer.

## Layout & component styling

The visual target, in one picture:

```
┌─────────────┬────────────────────────────────────┬────────────────────┐
│  sidebar    │            chat thread             │   memories panel   │
│  (chats)    │                                    │   (4 type groups)  │
│             │                                    │                    │
│  [New chat] │  ───  consolidation chip  ───      │   ▸ User           │
│  · Chat A   │                                    │   ▸ Feedback       │
│  · Chat B*  │     ▢ assistant bubble             │   ▾ Project        │
│             │              user bubble ▢         │     • slug-a       │
│             │     ▢ assistant [save_memory→…]    │     • slug-b  (+)  │
│             │                                    │   ▸ Reference      │
│             │  ┌─ composer ─────────────────┐    │                    │
│             │  │ textarea            [Send] │    │                    │
│             │  └────────────────────────────┘    │                    │
└─────────────┴────────────────────────────────────┴────────────────────┘
```

### Shell (per-version layout + root `<main>`)

- `<body class="bg-white text-zinc-900 antialiased">`
- Root grid: `<main class="grid h-screen grid-cols-[260px_1fr_340px] bg-white">`
- Drop the `v1-app` class. Class-name isolation is no longer needed once the
  global CSS files are gone.

### Sidebar — `chats-list` region

- `<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">`
- New-chat button (currently `button_to`): the rendered form/button becomes
  `inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500`
- `<nav>` list: `flex flex-col gap-1 text-sm`
- Chat link: `block rounded-md px-3 py-2 text-zinc-700 hover:bg-zinc-100 truncate`
- Active chat link (existing `.active` class): replace with
  `bg-primary-50 text-primary-700 font-medium` (applied conditionally in ERB
  the same way the old `active` class was).

### Chat thread

- Container: `flex flex-col gap-3 p-6 overflow-y-auto` plus
  `items-stretch` (bubbles align themselves).
- `empty-state` region (index view): `flex items-center justify-center
  text-zinc-500` — replaces `.chat-thread.empty-state`.

### Messages (`_message.html.erb`)

- Wrapper keeps `id="<%= dom_id(message) %>"` (Turbo targets).
- Base: `max-w-[70ch] rounded-lg px-3 py-2 text-sm leading-relaxed`
- Role-conditional classes (set via small ERB helper or inline conditional):
  - `user`: `self-end bg-primary-50 text-primary-900`
  - `assistant`: `self-start bg-zinc-100 text-zinc-900`
  - `system`/others: `self-center text-xs text-zinc-500` (fallback; today only
    user + assistant are rendered, but keep it safe).
- Tool-call chips render below the bubble paragraph, unchanged structurally.

### Tool-call chip (`_tool_call_chip.html.erb`)

- `inline-flex items-center gap-1 rounded-full bg-teal-50 px-2 py-0.5 text-xs
  font-medium text-teal-700 mt-1`
- Teal (not primary) to distinguish "the agent called a tool" from
  "the user/primary action" visually.

### Consolidation chip (v2/v3/v4 `_consolidation_chip.html.erb`)

- Success: `self-center my-2 max-w-[70ch] border-y border-dashed
  border-zinc-200 px-3 py-1 text-center text-xs text-zinc-500`
- Error: swap to `border-red-200 text-red-700`. Use a single inline conditional
  (`event.error ? "…" : "…"`) rather than two classes to avoid class-merge
  weirdness.

### Composer (`_composer.html.erb`)

- Form: `sticky bottom-0 border-t border-zinc-200 bg-white p-4 flex gap-2 items-end`
- Textarea: `flex-1 resize-none rounded-md border border-zinc-300 bg-white
  px-3 py-2 text-sm shadow-sm placeholder:text-zinc-400 focus:border-primary-500
  focus:outline-none focus:ring-1 focus:ring-primary-500`
- Submit: `inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm
  font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2
  focus:ring-primary-500 disabled:opacity-50`

### Memories panel (`memories/_panel.html.erb`)

- `<section class="flex flex-col gap-4 border-l border-zinc-200 p-4
  overflow-y-auto bg-white">` (outer aside already provides the column).
- Each `<details>`: `rounded-md border border-zinc-200`
  - `<summary>`: `cursor-pointer select-none px-3 py-2 text-sm font-medium
    text-zinc-700 hover:bg-zinc-50 rounded-md marker:text-zinc-400`
  - Open content padded with `px-3 pb-3 pt-1 flex flex-col gap-2`
- `+ New` button: `text-sm text-primary-700 hover:text-primary-800
  underline-offset-2 hover:underline self-start`

### Memory entry (`memories/_entry.html.erb`)

- `<article class="cursor-pointer rounded-md border border-zinc-200 bg-white
  px-3 py-2 hover:border-primary-300 hover:bg-primary-50/40
  transition-colors">`
- `<strong>`: `block text-sm font-semibold text-zinc-900`
- Description `<p>`: `mt-1 text-xs text-zinc-600 line-clamp-2`
- Provenance line (v3 adds `.memory-provenance`): `mt-1 text-xs text-zinc-500`
  with `<a class="text-primary-600 hover:underline">`

### Memory drawer (`memories/_drawer.html.erb`)

- Slide-in panel: `fixed inset-y-0 right-0 w-[420px] bg-white shadow-lg
  border-l border-zinc-200 p-6 flex flex-col gap-3 overflow-y-auto z-50`
- `hidden` attribute behavior unchanged (Stimulus toggles it).
- Labels: `text-sm font-medium text-zinc-700`
- Inputs: same input recipe as composer textarea but single-line variant
  (`h-9` for `text_field`, `min-h-[160px]` for `text_area`).
- Buttons row: `flex gap-2 pt-2`
  - Save (primary): primary button recipe above
  - Cancel (secondary): `inline-flex rounded-md border border-zinc-300 bg-white
    px-3 py-2 text-sm text-zinc-700 hover:bg-zinc-50`
  - Delete (destructive): `inline-flex rounded-md px-3 py-2 text-sm
    text-red-700 hover:bg-red-50 ml-auto`

## File-by-file change list

**Add**

- `Gemfile` entry for `tailwindcss-rails`
- `app/assets/tailwind/application.css` — generator output, plus the `@theme`
  block defining the `primary` palette
- `Procfile.dev`, `bin/dev` (generator)
- `app/views/layouts/v4.html.erb` — new file, Tailwind-styled shell mirroring
  v1/v2/v3; `V4::ApplicationController` gets `layout "v4"`.

**Edit (Tailwind class migration only — structure/ids/data-* unchanged)**

- `app/views/layouts/v1.html.erb`, `v2.html.erb`, `v3.html.erb`
- For each of v1/v2/v3/v4:
  - `chats/index.html.erb`, `chats/show.html.erb`
  - `chats/_sidebar.html.erb`, `chats/_composer.html.erb`,
    `chats/_message.html.erb`, `chats/_tool_call_chip.html.erb`
  - `chats/_consolidation_chip.html.erb` (v2, v3; v4 already reuses v3's)
  - `memories/_panel.html.erb`, `memories/_entry.html.erb`,
    `memories/_drawer.html.erb` (v1, v2, v3; v4 reuses v3's)
  - `memories/index.html.erb` (v1, v2, v3)

**Delete**

- `app/assets/stylesheets/v1.css`
- `app/assets/stylesheets/v2.css`
- `app/assets/stylesheets/v3.css`

**Unchanged**

- All controllers, agents, services, jobs, models, tools, routes.
- Stimulus controllers (`chat_form_controller.js`, `memory_drawer_controller.js`).
- Turbo Stream templates (`*.turbo_stream.erb`) — they target ids, not classes.

## Testing approach

- Existing unit/integration tests (`bin/rails test`) must stay green — they
  assert on routes, turbo streams, and DB state, not on CSS classes.
- All four system tests (`test/system/v{1..4}/chat_flow_test.rb`) must stay
  green WITHOUT editing the test files. They assert on `.message.user`,
  `.message.assistant`, `.memory-entry`, `.memory-provenance`, and
  `.consolidation-chip`; those class names stay on the elements as unstyled
  hooks. Tailwind utilities are added alongside.
- Manual smoke per version: open `/v1/chats`, `/v2/chats`, `/v3/chats`,
  `/v4/chats`; create a chat; send a message; watch a consolidation chip
  stream in (v2+); open the memories drawer and save/delete an entry.

## Risks / mitigations

- **Tailwind content scanning misses ERB partials.** The default
  `tailwindcss-rails` config already globs `app/views/**/*.{erb,html}`; verify
  after install and add any missed paths before removing the legacy CSS.
- **Turbo morph + class name churn.** Turbo Streams swap by id, not class, so
  pure class changes are safe. Keep every `id="<%= dom_id(...) %>"` intact.
- **Stimulus regressions.** Drawer + composer hook via `data-controller` /
  `data-*-target`. These must survive verbatim through the migration.
- **`.v1-app` selector leak.** No inline `<style>` blocks or JS query against
  `.v1-app` exist today (verified). Removing it is safe.
- **Build output drift.** Ensure `app/assets/builds/tailwind.css` is committed
  only if the team opts in; otherwise `.gitignore` it and rely on
  `assets:precompile` / `bin/dev`.

## Non-goals / deferred

- No dark mode toggle.
- No mobile layout below ~900 px (the three-column grid collapses poorly, and
  the product is desktop-oriented today).
- No icon set, no avatar images, no message-timestamp formatting changes.
- No consolidation of v1/v2/v3 shared markup into a single versioned partial —
  left as future work once backend layering stabilizes.
