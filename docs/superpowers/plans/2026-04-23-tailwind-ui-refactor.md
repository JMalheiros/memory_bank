# Tailwind UI Refactor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the hand-written CSS for v1–v4 with a unified, light-themed, sea-blue Tailwind CSS v4 design applied inline to ERB templates, without breaking existing Stimulus/Turbo hooks or the four system tests.

**Architecture:** Install `tailwindcss-rails ~> 4.0` (standalone CLI, no Node). Register a `primary` color palette aliased to Tailwind's `sky` via an `@theme` block in `app/assets/tailwind/application.css`. Edit every view/partial to apply Tailwind utility classes while preserving the semantic class hooks that system tests and Stimulus controllers depend on. Delete `v1.css/v2.css/v3.css`. Add a `v4.html.erb` layout to match v1–v3. Versions are visually identical; differences stay backend-only.

**Tech Stack:** Rails 8.1 · Propshaft · importmap-rails · Stimulus · Turbo · Tailwind CSS v4 (via `tailwindcss-rails`).

---

## Preservation rules (read before every task)

These hooks MUST survive the refactor verbatim, because tests and JS depend on them:

- **Classes referenced by system tests** (do NOT drop, even if they carry no styles):
  - `message`, `message.user`, `message.assistant` (v{1..4}/chats/_message.html.erb)
  - `memory-entry` (v{1..3}/memories/_entry.html.erb; v4 reuses v3's)
  - `memory-provenance` (v3/memories/_entry.html.erb)
  - `consolidation-chip` (v{2..3}/chats/_consolidation_chip.html.erb; v4 reuses v3's)
- **Stimulus wiring** (keep verbatim):
  - `data-controller="chat-form"`, `data-chat-form-target="textarea"`
  - `data-controller="memory-drawer"`,
    `data-memory-drawer-target="{drawer,form,typeField,slugField,descField,bodyField}"`,
    `data-action="click->memory-drawer#open"`, `data-action="memory-drawer#openNew"`,
    `data-action="memory-drawer#close"`, `data-action="memory-drawer#deleteEntry"`
  - `data-type`, `data-slug`, `data-description`, `data-body` attributes on memory entries
- **Turbo targets** (keep verbatim):
  - `id="<%= dom_id(@chat) %>"` on elements that turbo streams target, and
    `id="messages"`, `id="chat-thread"`, `id="memories-panel"` wrappers.
  - `id="<%= dom_id(message) %>"` on each message.
  - `id="<%= dom_id(event) %>"` on each consolidation chip.

**Class hook pattern:** The easiest way to apply Tailwind while keeping a legacy
class hook is to put both into one string: `class="message user <tailwind utilities>"`.
The tests only check that `.message.user` matches — extra classes are fine.

---

## Task 1: Install Tailwind CSS v4

**Files:**
- Modify: `Gemfile`
- Modify: `Gemfile.lock` (bundler regenerates)
- Create: `app/assets/tailwind/application.css` (generator output; will be replaced in Task 2)
- Create: `Procfile.dev` (generator output)
- Create: `bin/dev` (generator output)
- Modify: `.gitignore`

- [ ] **Step 1: Add the gem**

Edit `Gemfile`. Immediately after the `gem "propshaft"` line, add:

```ruby
# Tailwind CSS, via the standalone CLI (no Node toolchain).
gem "tailwindcss-rails", "~> 4.0"
```

- [ ] **Step 2: Install the gem**

Run: `bundle install`
Expected: "Bundle complete!". `Gemfile.lock` now contains `tailwindcss-rails`.

- [ ] **Step 3: Run the Rails installer**

Run: `bin/rails tailwindcss:install`
Expected output includes lines like `create  app/assets/tailwind/application.css`, `create  Procfile.dev`, `create  bin/dev`. It will also modify `app/views/layouts/application.html.erb` to add `stylesheet_link_tag "tailwind"` — we accept that change (revert any other layout edits the generator might make; the generator typically only touches `application.html.erb`).

- [ ] **Step 4: Ignore the build output**

Edit `.gitignore`. At the bottom of the file, append:

```
# Compiled Tailwind CSS (rebuilt by `bin/dev` and `assets:precompile`).
/app/assets/builds/*
!/app/assets/builds/.keep
```

Then create the `.keep`:

```bash
mkdir -p app/assets/builds
touch app/assets/builds/.keep
```

- [ ] **Step 5: Verify the build runs**

Run: `bin/rails tailwindcss:build`
Expected: no errors; `app/assets/builds/tailwind.css` exists and is non-empty.

Run: `ls -la app/assets/builds/`
Expected: `tailwind.css` present.

- [ ] **Step 6: Verify the existing test suite still passes**

Run: `bin/rails test`
Expected: 0 failures, 0 errors. (The install should not affect behavior yet.)

- [ ] **Step 7: Commit**

```bash
git add Gemfile Gemfile.lock .gitignore app/assets/tailwind app/assets/builds Procfile.dev bin/dev app/views/layouts/application.html.erb
git commit -m "chore(ui): install tailwindcss-rails v4

Adds tailwindcss-rails gem (standalone CLI, no Node), Procfile.dev/bin/dev,
and a build output directory. Subsequent commits migrate per-version styles."
```

---

## Task 2: Define the `primary` (sea-blue) theme

**Files:**
- Modify: `app/assets/tailwind/application.css`

- [ ] **Step 1: Replace the generator's application.css with our theme**

Write the full contents of `app/assets/tailwind/application.css` as:

```css
@import "tailwindcss";

/*
 * Memory Bank design tokens — sea-blue primary aliased to Tailwind's `sky`.
 * Exposed automatically as bg-primary-*, text-primary-*, border-primary-*, etc.
 */
@theme {
  --color-primary-50:  #f0f9ff;
  --color-primary-100: #e0f2fe;
  --color-primary-200: #bae6fd;
  --color-primary-300: #7dd3fc;
  --color-primary-500: #0ea5e9;
  --color-primary-600: #0284c7;
  --color-primary-700: #0369a1;
  --color-primary-800: #075985;
  --color-primary-900: #0c4a6e;
}
```

- [ ] **Step 2: Rebuild and verify the palette is compiled**

Run: `bin/rails tailwindcss:build`
Expected: no errors.

Run: `grep -c 'primary-600' app/assets/builds/tailwind.css || true`
Expected: the grep is only useful if a utility is already used; at this point the output may be 0. That's fine — we'll verify compilation properly in Task 3 once a template consumes a `primary-*` utility.

- [ ] **Step 3: Commit**

```bash
git add app/assets/tailwind/application.css
git commit -m "feat(ui): register sea-blue \`primary\` palette via @theme"
```

---

## Task 3: Migrate v1 layout to Tailwind

**Files:**
- Modify: `app/views/layouts/v1.html.erb`

- [ ] **Step 1: Replace the v1 layout body**

Rewrite `app/views/layouts/v1.html.erb` in full:

```erb
<!DOCTYPE html>
<html class="h-full">
  <head>
    <title>Memory Bank · V1</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "tailwind", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body class="h-full bg-white text-zinc-900 antialiased">
    <main class="grid h-screen grid-cols-[260px_1fr_340px] bg-white">
      <%= yield %>
    </main>
  </body>
</html>
```

- [ ] **Step 2: Boot the server and eyeball v1**

Run (in a separate terminal or background): `bin/dev`
Then in a browser: open `http://localhost:3000/v1/chats`.
Expected: three-column grid with a white background. Contents look unstyled inside the columns — that's expected until the partials are migrated. No console errors. Stop `bin/dev` after checking.

- [ ] **Step 3: Verify v1 system test still passes**

Run: `bin/rails test test/system/v1/chat_flow_test.rb`
Expected: 1 run, 0 failures, 0 errors.

- [ ] **Step 4: Commit**

```bash
git add app/views/layouts/v1.html.erb
git commit -m "refactor(v1): migrate layout shell to tailwind"
```

---

## Task 4: Migrate v1 chat views (sidebar, composer, message, tool-call chip)

**Files:**
- Modify: `app/views/v1/chats/_sidebar.html.erb`
- Modify: `app/views/v1/chats/_composer.html.erb`
- Modify: `app/views/v1/chats/_message.html.erb`
- Modify: `app/views/v1/chats/_tool_call_chip.html.erb`
- Modify: `app/views/v1/chats/index.html.erb`
- Modify: `app/views/v1/chats/show.html.erb`

- [ ] **Step 1: Rewrite the sidebar**

Replace `app/views/v1/chats/_sidebar.html.erb` with:

```erb
<nav aria-label="Chats" class="flex flex-col gap-1 text-sm">
  <% chats.each do |chat| %>
    <% active = current_chat&.id == chat.id %>
    <%= link_to (chat.title.presence || "Untitled"),
                v1_chat_path(chat),
                class: [
                  "block rounded-md px-3 py-2 truncate",
                  (active ? "bg-primary-50 text-primary-700 font-medium" : "text-zinc-700 hover:bg-zinc-100"),
                  ("active" if active)
                ].compact.join(" ") %>
  <% end %>
</nav>
```

- [ ] **Step 2: Rewrite the composer**

Replace `app/views/v1/chats/_composer.html.erb` with:

```erb
<%= form_with url: v1_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" },
              class: "composer sticky bottom-0 border-t border-zinc-200 bg-white p-4 flex gap-2 items-end" do |f| %>
  <%= f.text_area :content,
        placeholder: "Message",
        rows: 2,
        data: { "chat-form-target": "textarea" },
        class: "flex-1 resize-none rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm placeholder:text-zinc-400 focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
  <%= f.submit "Send",
        class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500 disabled:opacity-50" %>
<% end %>
```

- [ ] **Step 3: Rewrite the message partial**

Replace `app/views/v1/chats/_message.html.erb` with:

```erb
<%
  role_classes = case message.role.to_s
                 when "user"      then "self-end bg-primary-50 text-primary-900"
                 when "assistant" then "self-start bg-zinc-100 text-zinc-900"
                 else                  "self-center text-xs text-zinc-500"
                 end
%>
<div class="message <%= message.role %> max-w-[70ch] rounded-lg px-3 py-2 text-sm leading-relaxed <%= role_classes %>"
     id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v1/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

- [ ] **Step 4: Rewrite the tool-call chip**

Replace `app/views/v1/chats/_tool_call_chip.html.erb` with:

```erb
<span class="tool-call-chip inline-flex items-center gap-1 rounded-full bg-teal-50 px-2 py-0.5 text-xs font-medium text-teal-700 mt-1">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    &rarr; <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

- [ ] **Step 5: Rewrite the chats/index view**

Replace `app/views/v1/chats/index.html.erb` with:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v1_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "sidebar", chats: @chats, current_chat: nil %>
</section>

<section class="flex flex-col gap-3 p-6 items-center justify-center text-zinc-500">
  <p>Pick a chat or start a new one.</p>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <em class="text-sm text-zinc-500">No chat selected.</em>
</aside>
```

- [ ] **Step 6: Rewrite the chats/show view**

Replace `app/views/v1/chats/show.html.erb` with:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v1_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "sidebar", chats: @chats, current_chat: @chat %>
</section>

<section id="chat-thread" class="flex flex-col gap-3 p-6 overflow-y-auto">
  <%= turbo_stream_from dom_id(@chat) %>
  <div id="messages" class="flex flex-col gap-3">
    <%= render partial: "message", collection: @messages, as: :message %>
  </div>
  <%= render "composer", chat: @chat %>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <%= render "v1/memories/panel", memories: @memories %>
</aside>
```

Note: `form: { class: "contents" }` passes CSS classes to the `<form>` wrapper that `button_to` generates (Rails' supported API — see `ActionView::Helpers::UrlHelper#button_to`). The `class:` option styles the inner `<button>`. `contents` makes the form wrapper disappear in the layout flow so the button sits directly in the flex/grid.

- [ ] **Step 7: Run v1 system test**

Run: `bin/rails test test/system/v1/chat_flow_test.rb`
Expected: 1 run, 0 failures, 0 errors. The test asserts on `.message.user`, `.message.assistant`, and `.memory-entry`; the first two are preserved in Step 3, and `.memory-entry` is unchanged until Task 5.

- [ ] **Step 8: Commit**

```bash
git add app/views/v1/chats
git commit -m "refactor(v1): migrate chat views to tailwind

Sidebar, composer, message bubbles, tool-call chip, and index/show
shells now use tailwind utilities. Preserves .message.{user,assistant}
class hooks for system tests and turbo/stimulus data-* hooks verbatim."
```

---

## Task 5: Migrate v1 memory views (panel, entry, drawer, index)

**Files:**
- Modify: `app/views/v1/memories/_panel.html.erb`
- Modify: `app/views/v1/memories/_entry.html.erb`
- Modify: `app/views/v1/memories/_drawer.html.erb`
- Modify: `app/views/v1/memories/index.html.erb`

- [ ] **Step 1: Rewrite the memories panel**

Replace `app/views/v1/memories/_panel.html.erb` with:

```erb
<section id="memories-panel" data-controller="memory-drawer" class="flex flex-col gap-3">
  <% V1::MemoryStore::TYPES.each do |type| %>
    <details open class="rounded-md border border-zinc-200">
      <summary class="cursor-pointer select-none px-3 py-2 text-sm font-medium text-zinc-700 hover:bg-zinc-50 rounded-md marker:text-zinc-400">
        <strong class="font-semibold"><%= type.to_s.capitalize %></strong>
      </summary>
      <div class="px-3 pb-3 pt-1 flex flex-col gap-2">
        <% Array(memories[type]).each do |entry| %>
          <%= render "v1/memories/entry", type: type, entry: entry %>
        <% end %>
        <button type="button"
                data-action="memory-drawer#openNew"
                data-type="<%= type %>"
                class="self-start text-sm text-primary-700 hover:text-primary-800 hover:underline underline-offset-2">
          + New
        </button>
      </div>
    </details>
  <% end %>
  <%= render "v1/memories/drawer", type: nil, entry: nil %>
</section>
```

Note: moved `drawer` outside the per-type `<details>` loop. The drawer is a singleton — Stimulus only needs one per controller. Previously it rendered once per type (4 drawers, only one Stimulus target set wired). This also cleans up a pre-existing quirk that was harmless but confusing.

- [ ] **Step 2: Rewrite the memory entry**

Replace `app/views/v1/memories/_entry.html.erb` with:

```erb
<article class="memory-entry cursor-pointer rounded-md border border-zinc-200 bg-white px-3 py-2 hover:border-primary-300 hover:bg-primary-50/40 transition-colors"
         data-action="click->memory-drawer#open"
         data-type="<%= type %>"
         data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>"
         data-body="<%= entry.body %>">
  <strong class="block text-sm font-semibold text-zinc-900"><%= entry.slug %></strong>
  <p class="mt-1 text-xs text-zinc-600 line-clamp-2"><%= entry.description %></p>
</article>
```

- [ ] **Step 3: Rewrite the drawer**

Replace `app/views/v1/memories/_drawer.html.erb` with:

```erb
<aside hidden
       data-memory-drawer-target="drawer"
       class="fixed inset-y-0 right-0 w-[420px] bg-white shadow-lg border-l border-zinc-200 p-6 flex flex-col gap-3 overflow-y-auto z-50">
  <%= form_with url: v1_memories_path, method: :post,
                data: { memory_drawer_target: "form" },
                class: "flex flex-col gap-3" do |f| %>
    <%= f.hidden_field :type, data: { memory_drawer_target: "typeField" } %>

    <div class="flex flex-col gap-1">
      <%= f.label :slug, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :slug,
            data: { memory_drawer_target: "slugField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :description, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :description,
            data: { memory_drawer_target: "descField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :body, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_area :body,
            data: { memory_drawer_target: "bodyField" },
            class: "min-h-[160px] rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex gap-2 pt-2">
      <%= f.submit "Save",
            class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
      <button type="button"
              data-action="memory-drawer#close"
              class="inline-flex items-center rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm text-zinc-700 hover:bg-zinc-50">
        Cancel
      </button>
      <button type="button"
              data-action="memory-drawer#deleteEntry"
              class="ml-auto inline-flex items-center rounded-md px-3 py-2 text-sm text-red-700 hover:bg-red-50">
        Delete
      </button>
    </div>
  <% end %>
</aside>
```

- [ ] **Step 4: Rewrite the memories/index view**

Replace `app/views/v1/memories/index.html.erb` with:

```erb
<section class="border-r border-zinc-200 p-4">
  <em class="text-sm text-zinc-500">Memories</em>
</section>
<section class="p-6 overflow-y-auto">
  <%= render "v1/memories/panel", memories: @memories %>
</section>
<aside class="border-l border-zinc-200"></aside>
```

- [ ] **Step 5: Run v1 system test**

Run: `bin/rails test test/system/v1/chat_flow_test.rb`
Expected: 1 run, 0 failures, 0 errors. The test still asserts `.memory-entry` (preserved in Step 2).

- [ ] **Step 6: Manually smoke-test the memory drawer**

Run (if not already running): `bin/dev`
In a browser:
1. Visit `http://localhost:3000/v1/memories`.
2. Click `+ New` under one of the type groups → drawer slides in from the right.
3. Fill slug/description/body, click Save → page reloads or turbo-streams the new entry into the panel.
4. Click an existing entry → drawer opens pre-filled for editing. Click Cancel → drawer hides. Click Delete → entry removes.

Expected: all four interactions work without console errors.

- [ ] **Step 7: Commit**

```bash
git add app/views/v1/memories
git commit -m "refactor(v1): migrate memory panel/entry/drawer to tailwind

Preserves .memory-entry class hook used by system tests and all
data-memory-drawer-target/data-action hooks used by the Stimulus
controller. Consolidates the drawer to a single instance per panel
(previously rendered once per type)."
```

---

## Task 6: Migrate v2 layout and chat views

**Files:**
- Modify: `app/views/layouts/v2.html.erb`
- Modify: `app/views/v2/chats/_sidebar.html.erb`
- Modify: `app/views/v2/chats/_composer.html.erb`
- Modify: `app/views/v2/chats/_message.html.erb`
- Modify: `app/views/v2/chats/_tool_call_chip.html.erb`
- Modify: `app/views/v2/chats/_consolidation_chip.html.erb`
- Modify: `app/views/v2/chats/index.html.erb`
- Modify: `app/views/v2/chats/show.html.erb`

- [ ] **Step 1: Replace the v2 layout**

Rewrite `app/views/layouts/v2.html.erb`:

```erb
<!DOCTYPE html>
<html class="h-full">
  <head>
    <title>Memory Bank · V2</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "tailwind", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body class="h-full bg-white text-zinc-900 antialiased">
    <main class="grid h-screen grid-cols-[260px_1fr_340px] bg-white">
      <%= yield %>
    </main>
  </body>
</html>
```

- [ ] **Step 2: Rewrite v2 sidebar**

Replace `app/views/v2/chats/_sidebar.html.erb` with (identical to v1, but `v2_chat_path`):

```erb
<nav aria-label="Chats" class="flex flex-col gap-1 text-sm">
  <% chats.each do |chat| %>
    <% active = current_chat&.id == chat.id %>
    <%= link_to (chat.title.presence || "Untitled"),
                v2_chat_path(chat),
                class: [
                  "block rounded-md px-3 py-2 truncate",
                  (active ? "bg-primary-50 text-primary-700 font-medium" : "text-zinc-700 hover:bg-zinc-100"),
                  ("active" if active)
                ].compact.join(" ") %>
  <% end %>
</nav>
```

- [ ] **Step 3: Rewrite v2 composer**

Replace `app/views/v2/chats/_composer.html.erb` with (identical to v1, `v2_chat_messages_path`):

```erb
<%= form_with url: v2_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" },
              class: "composer sticky bottom-0 border-t border-zinc-200 bg-white p-4 flex gap-2 items-end" do |f| %>
  <%= f.text_area :content,
        placeholder: "Message",
        rows: 2,
        data: { "chat-form-target": "textarea" },
        class: "flex-1 resize-none rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm placeholder:text-zinc-400 focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
  <%= f.submit "Send",
        class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500 disabled:opacity-50" %>
<% end %>
```

- [ ] **Step 4: Rewrite v2 message partial**

Replace `app/views/v2/chats/_message.html.erb` with (identical to v1 but renders v2's tool_call_chip):

```erb
<%
  role_classes = case message.role.to_s
                 when "user"      then "self-end bg-primary-50 text-primary-900"
                 when "assistant" then "self-start bg-zinc-100 text-zinc-900"
                 else                  "self-center text-xs text-zinc-500"
                 end
%>
<div class="message <%= message.role %> max-w-[70ch] rounded-lg px-3 py-2 text-sm leading-relaxed <%= role_classes %>"
     id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v2/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

- [ ] **Step 5: Rewrite v2 tool-call chip**

Replace `app/views/v2/chats/_tool_call_chip.html.erb` with:

```erb
<span class="tool-call-chip inline-flex items-center gap-1 rounded-full bg-teal-50 px-2 py-0.5 text-xs font-medium text-teal-700 mt-1">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    &rarr; <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

- [ ] **Step 6: Rewrite v2 consolidation chip**

Replace `app/views/v2/chats/_consolidation_chip.html.erb` with:

```erb
<%
  chip_classes = if event.error
                   "border-red-200 text-red-700"
                 else
                   "border-zinc-200 text-zinc-500"
                 end
%>
<div class="consolidation-chip<%= " error" if event.error %> self-center my-2 max-w-[70ch] border-y border-dashed px-3 py-1 text-center text-xs <%= chip_classes %>"
     id="<%= dom_id(event) %>"
     title="<%= event.summary_operations.map { |o| "#{o['op']} #{o['type']}/#{o['slug']}" }.join("\n") %>">
  <% if event.error %>
    &mdash; Memory consolidation failed at message <%= event.user_message_count %> &mdash;
  <% else %>
    &mdash; Memory consolidated at message <%= event.user_message_count %> &mdash;
    <%= event.saves_count %> added &middot; <%= event.updates_count %> updated &middot; <%= event.deletes_count %> removed
  <% end %>
</div>
```

- [ ] **Step 7: Rewrite v2 chats/index view**

Replace `app/views/v2/chats/index.html.erb` with:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v2_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "sidebar", chats: @chats, current_chat: nil %>
</section>

<section class="flex flex-col gap-3 p-6 items-center justify-center text-zinc-500">
  <p>Pick a chat or start a new one.</p>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <em class="text-sm text-zinc-500">No chat selected.</em>
</aside>
```

- [ ] **Step 8: Rewrite v2 chats/show view**

Replace `app/views/v2/chats/show.html.erb` with:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v2_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "sidebar", chats: @chats, current_chat: @chat %>
</section>

<section id="chat-thread" class="flex flex-col gap-3 p-6 overflow-y-auto">
  <%= turbo_stream_from "chat_#{@chat.id}" %>
  <div id="messages" class="flex flex-col gap-3">
    <% @timeline.each do |item| %>
      <% case item
         when Message %>
           <%= render "v2/chats/message", message: item %>
         <% when ConsolidationEvent %>
           <%= render "v2/chats/consolidation_chip", event: item %>
      <% end %>
    <% end %>
  </div>
  <%= render "composer", chat: @chat %>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <%= render "v2/memories/panel", memories: @memories %>
</aside>
```

- [ ] **Step 9: Run v2 system test**

Run: `bin/rails test test/system/v2/chat_flow_test.rb`
Expected: 1 run, 0 failures, 0 errors. `.message.user`, `.message.assistant`, `.consolidation-chip`, `.memory-entry` all still match.

- [ ] **Step 10: Commit**

```bash
git add app/views/layouts/v2.html.erb app/views/v2/chats
git commit -m "refactor(v2): migrate layout + chat views to tailwind

Preserves .message.{user,assistant} and .consolidation-chip class
hooks for the v2 system test."
```

---

## Task 7: Migrate v2 memory views

**Files:**
- Modify: `app/views/v2/memories/_panel.html.erb`
- Modify: `app/views/v2/memories/_entry.html.erb`
- Modify: `app/views/v2/memories/_drawer.html.erb`
- Modify: `app/views/v2/memories/index.html.erb`

- [ ] **Step 1: Read the current v2 memories panel to check for deltas from v1**

Run: `diff app/views/v1/memories/_panel.html.erb app/views/v2/memories/_panel.html.erb`
Expected: the v2 version differs only by namespace references (e.g. `V2::MemoryStore::TYPES` and `v2/memories/entry`).

If the diff is small, proceed to rewrite. If there's a meaningful behavioral difference, apply the same styling while preserving that difference.

- [ ] **Step 2: Rewrite the v2 memories panel**

Replace `app/views/v2/memories/_panel.html.erb` with:

```erb
<section id="memories-panel" data-controller="memory-drawer" data-memory-drawer-base-url-value="/v2/memories" class="flex flex-col gap-3">
  <% V2::MemoryStore::TYPES.each do |type| %>
    <details open class="rounded-md border border-zinc-200">
      <summary class="cursor-pointer select-none px-3 py-2 text-sm font-medium text-zinc-700 hover:bg-zinc-50 rounded-md marker:text-zinc-400">
        <strong class="font-semibold"><%= type.to_s.capitalize %></strong>
      </summary>
      <div class="px-3 pb-3 pt-1 flex flex-col gap-2">
        <% Array(memories[type]).each do |entry| %>
          <%= render "v2/memories/entry", type: type, entry: entry %>
        <% end %>
        <button type="button"
                data-action="memory-drawer#openNew"
                data-type="<%= type %>"
                class="self-start text-sm text-primary-700 hover:text-primary-800 hover:underline underline-offset-2">
          + New
        </button>
      </div>
    </details>
  <% end %>
  <%= render "v2/memories/drawer", type: nil, entry: nil %>
</section>
```

Note: Added `data-memory-drawer-base-url-value="/v2/memories"`. The Stimulus controller defaults `baseUrlValue` to `/v1/memories`; without this, the drawer's Delete button in v2 would call the v1 endpoint. This fix was latent in the prior markup (panel wasn't setting the value) but is needed now. If the v2 test doesn't exercise Delete, this is pure hardening — do NOT claim this fixes a behavior that was already broken in any test; flag it in the commit message.

- [ ] **Step 3: Rewrite v2 memories entry**

Replace `app/views/v2/memories/_entry.html.erb` with:

```erb
<article class="memory-entry cursor-pointer rounded-md border border-zinc-200 bg-white px-3 py-2 hover:border-primary-300 hover:bg-primary-50/40 transition-colors"
         data-action="click->memory-drawer#open"
         data-type="<%= type %>"
         data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>"
         data-body="<%= entry.body %>">
  <strong class="block text-sm font-semibold text-zinc-900"><%= entry.slug %></strong>
  <p class="mt-1 text-xs text-zinc-600 line-clamp-2"><%= entry.description %></p>
</article>
```

- [ ] **Step 4: Rewrite v2 drawer**

Replace `app/views/v2/memories/_drawer.html.erb` with the same recipe as v1 but pointing at `v2_memories_path`:

```erb
<aside hidden
       data-memory-drawer-target="drawer"
       class="fixed inset-y-0 right-0 w-[420px] bg-white shadow-lg border-l border-zinc-200 p-6 flex flex-col gap-3 overflow-y-auto z-50">
  <%= form_with url: v2_memories_path, method: :post,
                data: { memory_drawer_target: "form" },
                class: "flex flex-col gap-3" do |f| %>
    <%= f.hidden_field :type, data: { memory_drawer_target: "typeField" } %>

    <div class="flex flex-col gap-1">
      <%= f.label :slug, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :slug,
            data: { memory_drawer_target: "slugField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :description, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :description,
            data: { memory_drawer_target: "descField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :body, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_area :body,
            data: { memory_drawer_target: "bodyField" },
            class: "min-h-[160px] rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex gap-2 pt-2">
      <%= f.submit "Save",
            class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
      <button type="button"
              data-action="memory-drawer#close"
              class="inline-flex items-center rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm text-zinc-700 hover:bg-zinc-50">
        Cancel
      </button>
      <button type="button"
              data-action="memory-drawer#deleteEntry"
              class="ml-auto inline-flex items-center rounded-md px-3 py-2 text-sm text-red-700 hover:bg-red-50">
        Delete
      </button>
    </div>
  <% end %>
</aside>
```

- [ ] **Step 5: Rewrite v2 memories/index view**

Replace `app/views/v2/memories/index.html.erb` with:

```erb
<section class="border-r border-zinc-200 p-4">
  <em class="text-sm text-zinc-500">Memories</em>
</section>
<section class="p-6 overflow-y-auto">
  <%= render "v2/memories/panel", memories: @memories %>
</section>
<aside class="border-l border-zinc-200"></aside>
```

- [ ] **Step 6: Run v2 system test again**

Run: `bin/rails test test/system/v2/chat_flow_test.rb`
Expected: 1 run, 0 failures, 0 errors.

- [ ] **Step 7: Commit**

```bash
git add app/views/v2/memories
git commit -m "refactor(v2): migrate memory panel/entry/drawer to tailwind

Preserves .memory-entry hook. Wires data-memory-drawer-base-url-value
to /v2/memories so the drawer's Delete button targets v2 (previously
defaulted to v1 — latent; no test exercises delete under v2)."
```

---

## Task 8: Migrate v3 layout and chat views

**Files:**
- Modify: `app/views/layouts/v3.html.erb`
- Modify: `app/views/v3/chats/_sidebar.html.erb`
- Modify: `app/views/v3/chats/_composer.html.erb`
- Modify: `app/views/v3/chats/_message.html.erb`
- Modify: `app/views/v3/chats/_tool_call_chip.html.erb`
- Modify: `app/views/v3/chats/_consolidation_chip.html.erb`
- Modify: `app/views/v3/chats/index.html.erb`
- Modify: `app/views/v3/chats/show.html.erb`

- [ ] **Step 1: Replace the v3 layout**

Rewrite `app/views/layouts/v3.html.erb`:

```erb
<!DOCTYPE html>
<html class="h-full">
  <head>
    <title>Memory Bank · V3</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "tailwind", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body class="h-full bg-white text-zinc-900 antialiased">
    <main class="grid h-screen grid-cols-[260px_1fr_340px] bg-white">
      <%= yield %>
    </main>
  </body>
</html>
```

- [ ] **Step 2: Rewrite v3 sidebar**

Replace `app/views/v3/chats/_sidebar.html.erb`:

```erb
<nav aria-label="Chats" class="flex flex-col gap-1 text-sm">
  <% chats.each do |chat| %>
    <% active = current_chat&.id == chat.id %>
    <%= link_to (chat.title.presence || "Untitled"),
                v3_chat_path(chat),
                class: [
                  "block rounded-md px-3 py-2 truncate",
                  (active ? "bg-primary-50 text-primary-700 font-medium" : "text-zinc-700 hover:bg-zinc-100"),
                  ("active" if active)
                ].compact.join(" ") %>
  <% end %>
</nav>
```

- [ ] **Step 3: Rewrite v3 composer**

Replace `app/views/v3/chats/_composer.html.erb`:

```erb
<%= form_with url: v3_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" },
              class: "composer sticky bottom-0 border-t border-zinc-200 bg-white p-4 flex gap-2 items-end" do |f| %>
  <%= f.text_area :content,
        placeholder: "Message",
        rows: 2,
        data: { "chat-form-target": "textarea" },
        class: "flex-1 resize-none rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm placeholder:text-zinc-400 focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
  <%= f.submit "Send",
        class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500 disabled:opacity-50" %>
<% end %>
```

- [ ] **Step 4: Rewrite v3 message partial**

Replace `app/views/v3/chats/_message.html.erb`:

```erb
<%
  role_classes = case message.role.to_s
                 when "user"      then "self-end bg-primary-50 text-primary-900"
                 when "assistant" then "self-start bg-zinc-100 text-zinc-900"
                 else                  "self-center text-xs text-zinc-500"
                 end
%>
<div class="message <%= message.role %> max-w-[70ch] rounded-lg px-3 py-2 text-sm leading-relaxed <%= role_classes %>"
     id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v3/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

- [ ] **Step 5: Rewrite v3 tool-call chip**

Replace `app/views/v3/chats/_tool_call_chip.html.erb`:

```erb
<span class="tool-call-chip inline-flex items-center gap-1 rounded-full bg-teal-50 px-2 py-0.5 text-xs font-medium text-teal-700 mt-1">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    &rarr; <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

- [ ] **Step 6: Rewrite v3 consolidation chip**

Replace `app/views/v3/chats/_consolidation_chip.html.erb`:

```erb
<%
  chip_classes = if event.error
                   "border-red-200 text-red-700"
                 else
                   "border-zinc-200 text-zinc-500"
                 end
%>
<div class="consolidation-chip<%= " error" if event.error %> self-center my-2 max-w-[70ch] border-y border-dashed px-3 py-1 text-center text-xs <%= chip_classes %>"
     id="<%= dom_id(event) %>"
     title="<%= event.summary_operations.to_json %>">
  <% if event.error %>
    &mdash; Memory consolidation failed at message <%= event.user_message_count %>:
    <%= event.error %> &mdash;
  <% else %>
    &mdash; Memory consolidated at message <%= event.user_message_count %> &mdash;
    <%= event.saves_count %> added &middot; <%= event.updates_count %> updated &middot; <%= event.deletes_count %> removed
  <% end %>
</div>
```

- [ ] **Step 7: Rewrite v3 chats/index view**

Replace `app/views/v3/chats/index.html.erb`:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v3_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "v3/chats/sidebar", chats: @chats, current_chat: nil %>
</section>

<section class="flex flex-col gap-3 p-6 items-center justify-center text-zinc-500">
  <p>Pick a chat or start a new one.</p>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <em class="text-sm text-zinc-500">No chat selected.</em>
</aside>
```

- [ ] **Step 8: Rewrite v3 chats/show view**

Replace `app/views/v3/chats/show.html.erb`:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v3_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "v3/chats/sidebar", chats: @chats, current_chat: @chat %>
</section>

<section id="chat-thread" class="flex flex-col gap-3 p-6 overflow-y-auto">
  <%= turbo_stream_from dom_id(@chat) %>
  <div id="messages" class="flex flex-col gap-3">
    <% @timeline.each do |item| %>
      <% if item.is_a?(ConsolidationEvent) %>
        <%= render "v3/chats/consolidation_chip", event: item %>
      <% else %>
        <%= render "v3/chats/message", message: item %>
      <% end %>
    <% end %>
  </div>
  <%= render "v3/chats/composer", chat: @chat %>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <%= render "v3/memories/panel", memories: @memories %>
</aside>
```

- [ ] **Step 9: Run v3 system test**

Run: `bin/rails test test/system/v3/chat_flow_test.rb`
Expected: 2 runs, 0 failures, 0 errors. Asserts on `.message.user`, `.message.assistant`, `.memory-entry`, `.memory-provenance`, `.consolidation-chip` — all four survive.

- [ ] **Step 10: Commit**

```bash
git add app/views/layouts/v3.html.erb app/views/v3/chats
git commit -m "refactor(v3): migrate layout + chat views to tailwind

Preserves .message.{user,assistant}, .consolidation-chip, and
.memory-entry/.memory-provenance hooks used by the v3 system test."
```

---

## Task 9: Migrate v3 memory views

**Files:**
- Modify: `app/views/v3/memories/_panel.html.erb`
- Modify: `app/views/v3/memories/_entry.html.erb`
- Modify: `app/views/v3/memories/_drawer.html.erb`
- Modify: `app/views/v3/memories/index.html.erb`

- [ ] **Step 1: Rewrite v3 memories panel**

Replace `app/views/v3/memories/_panel.html.erb`:

```erb
<section id="memories-panel" data-controller="memory-drawer" data-memory-drawer-base-url-value="/v3/memories" class="flex flex-col gap-3">
  <% Memory::TYPES.each do |type| %>
    <details open class="rounded-md border border-zinc-200">
      <summary class="cursor-pointer select-none px-3 py-2 text-sm font-medium text-zinc-700 hover:bg-zinc-50 rounded-md marker:text-zinc-400">
        <strong class="font-semibold"><%= type.capitalize %></strong>
      </summary>
      <div class="px-3 pb-3 pt-1 flex flex-col gap-2">
        <% Array(memories[type.to_sym]).each do |entry| %>
          <%= render "v3/memories/entry", type: type, entry: entry %>
        <% end %>
        <button type="button"
                data-action="memory-drawer#openNew"
                data-type="<%= type %>"
                class="self-start text-sm text-primary-700 hover:text-primary-800 hover:underline underline-offset-2">
          + New
        </button>
      </div>
    </details>
  <% end %>
  <%= render "v3/memories/drawer", type: nil, entry: nil %>
</section>
```

- [ ] **Step 2: Rewrite v3 memories entry (keep `.memory-provenance`)**

Replace `app/views/v3/memories/_entry.html.erb`:

```erb
<article class="memory-entry cursor-pointer rounded-md border border-zinc-200 bg-white px-3 py-2 hover:border-primary-300 hover:bg-primary-50/40 transition-colors"
         data-action="click->memory-drawer#open"
         data-type="<%= type %>"
         data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>"
         data-body="<%= entry.body %>">
  <strong class="block text-sm font-semibold text-zinc-900"><%= entry.slug %></strong>
  <p class="mt-1 text-xs text-zinc-600 line-clamp-2"><%= entry.description %></p>
  <div class="memory-provenance mt-1 text-xs text-zinc-500"><%= memory_provenance_label(entry) %></div>
</article>
```

- [ ] **Step 3: Rewrite v3 drawer**

Replace `app/views/v3/memories/_drawer.html.erb` (identical to v2 but `v3_memories_path`):

```erb
<aside hidden
       data-memory-drawer-target="drawer"
       class="fixed inset-y-0 right-0 w-[420px] bg-white shadow-lg border-l border-zinc-200 p-6 flex flex-col gap-3 overflow-y-auto z-50">
  <%= form_with url: v3_memories_path, method: :post,
                data: { memory_drawer_target: "form" },
                class: "flex flex-col gap-3" do |f| %>
    <%= f.hidden_field :type, data: { memory_drawer_target: "typeField" } %>

    <div class="flex flex-col gap-1">
      <%= f.label :slug, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :slug,
            data: { memory_drawer_target: "slugField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :description, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_field :description,
            data: { memory_drawer_target: "descField" },
            class: "h-9 rounded-md border border-zinc-300 bg-white px-3 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex flex-col gap-1">
      <%= f.label :body, class: "text-sm font-medium text-zinc-700" %>
      <%= f.text_area :body,
            data: { memory_drawer_target: "bodyField" },
            class: "min-h-[160px] rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
    </div>

    <div class="flex gap-2 pt-2">
      <%= f.submit "Save",
            class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
      <button type="button"
              data-action="memory-drawer#close"
              class="inline-flex items-center rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm text-zinc-700 hover:bg-zinc-50">
        Cancel
      </button>
      <button type="button"
              data-action="memory-drawer#deleteEntry"
              class="ml-auto inline-flex items-center rounded-md px-3 py-2 text-sm text-red-700 hover:bg-red-50">
        Delete
      </button>
    </div>
  <% end %>
</aside>
```

- [ ] **Step 4: Rewrite v3 memories/index view**

Replace `app/views/v3/memories/index.html.erb`:

```erb
<section class="border-r border-zinc-200 p-4">
  <em class="text-sm text-zinc-500">Memories</em>
</section>
<section class="p-6 overflow-y-auto">
  <%= render "v3/memories/panel", memories: @memories %>
</section>
<aside class="border-l border-zinc-200"></aside>
```

- [ ] **Step 5: Re-run v3 system test**

Run: `bin/rails test test/system/v3/chat_flow_test.rb`
Expected: 2 runs, 0 failures, 0 errors.

- [ ] **Step 6: Commit**

```bash
git add app/views/v3/memories
git commit -m "refactor(v3): migrate memory panel/entry/drawer to tailwind

Preserves .memory-entry and .memory-provenance hooks. Wires
data-memory-drawer-base-url-value=/v3/memories on the panel so Delete
targets the correct namespace."
```

---

## Task 10: Add v4 layout and migrate v4 chat views

**Files:**
- Create: `app/views/layouts/v4.html.erb`
- Modify: `app/controllers/v4/application_controller.rb`
- Modify: `app/views/v4/chats/_sidebar.html.erb`
- Modify: `app/views/v4/chats/_composer.html.erb`
- Modify: `app/views/v4/chats/_message.html.erb`
- Modify: `app/views/v4/chats/index.html.erb`
- Modify: `app/views/v4/chats/show.html.erb`

- [ ] **Step 1: Create the v4 layout**

Create `app/views/layouts/v4.html.erb`:

```erb
<!DOCTYPE html>
<html class="h-full">
  <head>
    <title>Memory Bank · V4</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "tailwind", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body class="h-full bg-white text-zinc-900 antialiased">
    <main class="grid h-screen grid-cols-[260px_1fr_340px] bg-white">
      <%= yield %>
    </main>
  </body>
</html>
```

- [ ] **Step 2: Declare the layout on V4::ApplicationController**

Open `app/controllers/v4/application_controller.rb`. Read its current contents first:

Run: `cat app/controllers/v4/application_controller.rb`
Expected shape (from v1/v2/v3 precedent):

```ruby
module V4
  class ApplicationController < ::ApplicationController
    # ...
  end
end
```

Add `layout "v4"` as the first line inside the class body, matching v1/v2/v3. Use Edit to insert a single line. Example replacement (adjust to exact existing file contents):

```ruby
module V4
  class ApplicationController < ::ApplicationController
    layout "v4"
  end
end
```

- [ ] **Step 3: Rewrite v4 sidebar**

Replace `app/views/v4/chats/_sidebar.html.erb`:

```erb
<nav aria-label="Chats" class="flex flex-col gap-1 text-sm">
  <% chats.each do |chat| %>
    <% active = current_chat&.id == chat.id %>
    <%= link_to (chat.title.presence || "Untitled"),
                v4_chat_path(chat),
                class: [
                  "block rounded-md px-3 py-2 truncate",
                  (active ? "bg-primary-50 text-primary-700 font-medium" : "text-zinc-700 hover:bg-zinc-100"),
                  ("active" if active)
                ].compact.join(" ") %>
  <% end %>
</nav>
```

- [ ] **Step 4: Rewrite v4 composer**

Replace `app/views/v4/chats/_composer.html.erb`:

```erb
<%= form_with url: v4_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" },
              class: "composer sticky bottom-0 border-t border-zinc-200 bg-white p-4 flex gap-2 items-end" do |f| %>
  <%= f.text_area :content,
        placeholder: "Message",
        rows: 2,
        data: { "chat-form-target": "textarea" },
        class: "flex-1 resize-none rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm placeholder:text-zinc-400 focus:border-primary-500 focus:outline-none focus:ring-1 focus:ring-primary-500" %>
  <%= f.submit "Send",
        class: "inline-flex items-center rounded-md bg-primary-600 px-4 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500 disabled:opacity-50" %>
<% end %>
```

- [ ] **Step 5: Rewrite v4 message partial (renders v3 tool_call_chip — unchanged)**

Replace `app/views/v4/chats/_message.html.erb`:

```erb
<%
  role_classes = case message.role.to_s
                 when "user"      then "self-end bg-primary-50 text-primary-900"
                 when "assistant" then "self-start bg-zinc-100 text-zinc-900"
                 else                  "self-center text-xs text-zinc-500"
                 end
%>
<div class="message <%= message.role %> max-w-[70ch] rounded-lg px-3 py-2 text-sm leading-relaxed <%= role_classes %>"
     id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v3/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

- [ ] **Step 6: Rewrite v4 chats/index view**

Replace `app/views/v4/chats/index.html.erb`:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v4_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "v4/chats/sidebar", chats: @chats, current_chat: nil %>
</section>

<section class="flex flex-col gap-3 p-6 items-center justify-center text-zinc-500">
  <p>Pick a chat or start a new one.</p>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <em class="text-sm text-zinc-500">No chat selected.</em>
</aside>
```

- [ ] **Step 7: Rewrite v4 chats/show view**

Replace `app/views/v4/chats/show.html.erb`:

```erb
<section class="flex flex-col gap-2 border-r border-zinc-200 p-4 overflow-y-auto">
  <%= button_to "New chat", v4_chats_path, method: :post,
        form: { class: "contents" },
        class: "inline-flex items-center justify-center rounded-md bg-primary-600 px-3 py-2 text-sm font-medium text-white hover:bg-primary-700 focus:outline-none focus:ring-2 focus:ring-primary-500" %>
  <%= render "v4/chats/sidebar", chats: @chats, current_chat: @chat %>
</section>

<section id="chat-thread" class="flex flex-col gap-3 p-6 overflow-y-auto">
  <%= turbo_stream_from dom_id(@chat) %>
  <div id="messages" class="flex flex-col gap-3">
    <% @timeline.each do |item| %>
      <% if item.is_a?(ConsolidationEvent) %>
        <%= render "v3/chats/consolidation_chip", event: item %>
      <% else %>
        <%= render "v4/chats/message", message: item %>
      <% end %>
    <% end %>
  </div>
  <%= render "v4/chats/composer", chat: @chat %>
</section>

<aside id="memories-panel" class="flex flex-col gap-4 border-l border-zinc-200 p-4 overflow-y-auto bg-white">
  <%= render "v3/memories/panel", memories: @memories %>
</aside>
```

- [ ] **Step 8: Run v4 system test**

Run: `bin/rails test test/system/v4/chat_flow_test.rb`
Expected: 3 runs, 0 failures, 0 errors.

- [ ] **Step 9: Commit**

```bash
git add app/views/layouts/v4.html.erb app/controllers/v4/application_controller.rb app/views/v4/chats
git commit -m "feat(v4): add v4 layout and migrate chat views to tailwind

V4 now declares \`layout \"v4\"\` (previously fell back to the empty
application layout). Chat views adopt the same tailwind recipes as v1–v3.
Reuses v3's tool_call_chip, consolidation_chip, and memories/panel."
```

---

## Task 11: Remove legacy stylesheets and run the full suite

**Files:**
- Delete: `app/assets/stylesheets/v1.css`
- Delete: `app/assets/stylesheets/v2.css`
- Delete: `app/assets/stylesheets/v3.css`

- [ ] **Step 1: Grep for any remaining references**

Run: `grep -rn 'stylesheet_link_tag.*"v1"\|stylesheet_link_tag.*"v2"\|stylesheet_link_tag.*"v3"' app/views`
Expected: no matches.

Run: `grep -rn '\.v1-app\b' app/views app/javascript app/controllers app/helpers`
Expected: no matches.

If either grep returns matches, address them (most likely leftover layout references) before proceeding.

- [ ] **Step 2: Delete the files**

Run: `rm app/assets/stylesheets/v1.css app/assets/stylesheets/v2.css app/assets/stylesheets/v3.css`

- [ ] **Step 3: Rebuild Tailwind and verify no orphan references broke anything**

Run: `bin/rails tailwindcss:build`
Expected: no errors.

- [ ] **Step 4: Run the full test suite**

Run: `bin/rails test`
Expected: 0 failures, 0 errors.

Run: `bin/rails test:system`
Expected: 0 failures, 0 errors across all four `v{1..4}/chat_flow_test.rb` files.

- [ ] **Step 5: Manual smoke test of every version**

Run: `bin/dev`

In a browser, for each of `/v1/chats`, `/v2/chats`, `/v3/chats`, `/v4/chats`:
1. Confirm three-column light layout with sea-blue accents.
2. Click "New chat" → chat opens; active chat is highlighted in the sidebar.
3. Type a message → bubbles appear with user/assistant alignment.
4. For v2/v3/v4: send 15 messages (or trigger via dev credentials), confirm consolidation chip appears.
5. For v1/v2/v3: click `+ New` in any memory type group → drawer slides in from the right; save, cancel, and delete all work.
6. Open DevTools → Console; confirm no errors on any page.

Stop `bin/dev` after verification.

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "refactor(ui): delete legacy v1/v2/v3 stylesheets

All pages now render through tailwind. The .v1-app/.chats-list/.chat-thread
grid classes are replaced by utility classes in each layout; the semantic
hooks .message/.memory-entry/.memory-provenance/.consolidation-chip
remain in templates for system tests and Stimulus."
```

---

## Task 12: Final polish — sanity checks

**Files:** none modified; read-only verification.

- [ ] **Step 1: Grep for dead code**

Run: `grep -rn 'v1-app\|chats-list\|memories-panel\|chat-thread\|composer' app/assets/stylesheets app/javascript app/helpers`
Expected: no matches except id-based references that remain intentional (e.g., `#memories-panel` id hook on the wrapper aside — that's an id, not a class, and is fine).

Run: `ls app/assets/stylesheets/`
Expected: only `application.css` (empty manifest).

- [ ] **Step 2: Ensure Tailwind compiled output scans all ERB**

Run: `bin/rails tailwindcss:build`
Then: `grep -c 'bg-primary-600\|text-primary-700\|bg-zinc-100' app/assets/builds/tailwind.css`
Expected: non-zero for each. (Tailwind v4 scans `app/views/**/*.{erb,html}` by default; this just confirms the content detection works for the templates we touched.)

- [ ] **Step 3: Final commit (if any housekeeping changes)**

If Step 1/2 surfaced no changes, skip this step — nothing to commit.

---

## Post-plan verification checklist

After Task 12, the following MUST all be true:

- [ ] `bin/rails test` green
- [ ] `bin/rails test:system` green (all four v{1..4}/chat_flow_test.rb)
- [ ] `app/assets/stylesheets/v1.css`, `v2.css`, `v3.css` are gone
- [ ] `app/views/layouts/v4.html.erb` exists and is referenced via `layout "v4"` in `V4::ApplicationController`
- [ ] Manual smoke of `/v1/chats`, `/v2/chats`, `/v3/chats`, `/v4/chats` shows identical light + sea-blue UI with no console errors
- [ ] Memory drawer opens/saves/deletes on v1, v2, v3
- [ ] `.message`, `.message.user`, `.message.assistant`, `.memory-entry`, `.memory-provenance`, `.consolidation-chip` class names still present in DOM (grep verifies; alternatively `Inspect Element` in the browser)
