# Soundcheck architecture

**Status:** Sections 1 through 12 describe the current implementation. Section 13 lists [ideas under consideration](#13-under-consideration), including disk caching and autofix. Sections 14 and 15 explain the risks and design decisions behind the implementation.

## 1. Summary

Soundcheck checks contracts between Elixir callbacks, HEEx templates and JavaScript hooks. A file alone rarely tells the whole story. For example, a button in a shared template can send `save` to two different LiveViews, only one of which handles it. Soundcheck builds a project graph so checks can follow each render path.

### Goals

1. Find cross-file mistakes before a LiveView process crashes. Examples include an event with no receiver, an async result without a callback and a missing assign on the disconnected render.
2. Run the same checks under Credo and a standalone Mix task. Keep the rule, its defaults and its explanation together.
3. Distinguish a missing fact from evidence that something is absent. For example, a handler set without a matching clause means less if a mount hook can intercept the event.
4. Keep source checks useful without a compiled application. Use compiled metadata where source alone would miss macro-generated code.

### Boundaries

- Soundcheck performs static analysis. It neither observes runtime traffic nor starts an editor server. Editors can run it through Credo.
- It tracks keys, names and selected patterns. It does not infer arbitrary Elixir types, execute templates or interpret JavaScript applications.
- Security checks look for specific LiveView mistakes. They cannot establish that a lookup is authorized, that a policy runs or that a route is safe.
- The analyzer reports findings and suggestions. It does not change application source. The installer, report output and baseline writer have separate, explicit write paths.

See the [README](../README.md) for supported versions, installation and the complete [command options](../README.md#command-options). Module names below omit the `Soundcheck.` prefix unless the full name helps distinguish a module from a dependency.

## 2. Architecture overview

### Data flow

```text
Credo.SourceFile cache                         Mix project globs
         |                                             |
Credo.BuildGraphTask.inputs/2                 Graph.Input.load/1
         |                                             |
         +------------- Graph.Input -------------------+
                             |
                         Graph.build/2  <--- embedded files and JS roots
                             |
                 source facts and lookup indexes
                             |
        Graph.Current.get/1  or  Graph.Linker.link/2
                             |                ^
                    Graph + Graph.Links   compiled modules
                             |           and source analyses
                             v
                     Rule.run/4 per check
                             |
      normalization and strict mode (params from Rule.Config)
                             |
     Reporting: suppressions, baseline, explicit excluded_paths
                             |
                 +-----------+------------+
                 |                        |
           Credo issues           text, JSON or SARIF
                                  or baseline rewrite
```

### Credo

The [Credo plugin](../lib/soundcheck.ex) starts the Soundcheck application and registers the default checks. It puts `Credo.BuildGraphTask` first in the `:run_analysis` group for `suggest` and `diff`. The task streams valid source files from Credo's cache into `Graph.Current.prepare/2` and records counts in the `soundcheck.graph` execution assign. Credo can then run checks concurrently. Each check analyzes the project once in `run_on_all_source_files/3`, even if Credo only wants issues for a subset of files.

Applications normally declare `runtime: false`. Loading the plugin does not start its supervision tree, so `Soundcheck.init/1` calls `Application.ensure_all_started/1`. `Soundcheck.Application` supervises `Cache` and `Once`. The build task receives the plugin module as an option so it can ask Credo for plugin parameters without a compile-time dependency back to the plugin.

### Standalone task

The [Mix task](../lib/mix/tasks/soundcheck.ex) compiles the host project first. With `--no-compile`, Mix still puts the existing build on the code path. The task reads the selected Credo configuration and resolves it with the command line into a [Plan](../lib/soundcheck/plan.ex): the checks, their parameters, the links they need, the source roots and the baseline files. `--all` and `--only` override check selection but keep the configured parameters. The task keeps argument parsing, error messages and IO; [Runner](../lib/soundcheck/runner.ex) executes the plan, and `Runner.run/1` still accepts the keyword options it always did. `Runner` parses Elixir files, builds and links the graph, runs the checks and sorts findings by file, position and rule ID.

`Runner.Result` keeps four separate outputs: diagnostics, graph counts, unparsable Elixir files and unreadable HEEx or JavaScript files. This distinction matters even for an empty report. A CI job must be able to tell whether a clean run examined all its inputs. Section 9 covers exit status and writes.

### One event through the pipeline

Consider an application with a local function component:

```elixir
attr :event, :string, required: true
def action(assigns), do: ~H"<button phx-click={@event}>Save</button>"

def render(assigns), do: ~H|<.action event="sav" />|
def handle_event("save", _params, socket), do: {:noreply, socket}
```

1. The module index associates each sigil with its enclosing function. The parser preserves the span of `"sav"` at the call site.
2. The render index connects `<.action>` to `action/1`. `Events.expand/3` follows `@event` back to the caller instead of treating the component attr as a socket assign.
3. The button has no target. The enclosing LiveView receives the click. The expanded `handle_event/3` head accepts `"save"`.
4. With no other matching handler or relevant hook, SC0101 reports `"sav"` at the caller and suggests `"save"`. The edit remains up to the developer.

If another caller passes `"save"`, that call site succeeds. Caching a single answer for `action/1` would lose this distinction.

## 3. Package and module layout

**Decision:** one Hex package, `soundcheck`. Each rule lives in one native module that owns its metadata, params, explanation and analysis, independent of Credo. The package generates a thin Credo check per rule from the rule catalog, so a rule still has exactly one source of truth. The package carries no NIFs.

```
lib/
  soundcheck.ex                          # Credo plugin: init/1, default config
  mix/tasks/
    soundcheck.ex                        # mix soundcheck: text, JSON, SARIF, baseline
    soundcheck.install.ex                # Igniter installer
  soundcheck/
    application.ex                       # starts Soundcheck.Cache and Soundcheck.Once
    cache.ex                             # run cache: ETS table, persistent terms for shared values
    once.ex                              # compute-once-per-key with waiters
    config.ex                            # reads settings from .credo.exs
    rules.ex                             # rule catalog: selection, config recognition, selectors, README table
    name_filter.ex                       # exact and regex matches for names
    path_filter.ex                       # path segments and regexes
    suppression.ex                       # soundcheck:disable comments (Elixir, HEEx, JS)
    baseline.ex                          # fingerprints of accepted findings
    reporting.ex                         # suppression, baseline, excluded_paths, in that order
    rule/config.ex                       # a check's params: defaults, config, strict override
    plan.ex                              # what a mix soundcheck run does, resolved once
    runner.ex                            # drives the engine for mix soundcheck

    route.ex                             # live route metadata and mount hook type
    span.ex                              # %Span{file, start: {l, c}, stop: {l, c}}
    line_index.ex                        # byte offset -> {line, column}
    columns.ex                           # normalize parser columns to codepoints
    diagnostic.ex                        # %Diagnostic{} multi-span
    rule.ex                              # Soundcheck.Rule behaviour and `use Soundcheck.Rule`

    elixir/
      sigils.ex                          # finds ~H, computes body offset maps
      module_index.ex                    # defmodule, use, function clauses
      names.ex                           # module names from defmodule
      scope.ex                           # lexical alias scope and expansion
      phoenix/
        kind.ex                          # module kind suggested by use calls
        component.ex                     # attr and slot declarations
        embed_templates.ex               # literal embed_templates calls
        router.ex                        # live routes and live_session hooks
        hook.ex                          # on_mount hook references
    heex/
      lexer.ex                           # error-tolerant HEEx lexer
      parser.ex                          # tree builder
      node.ex                            # node structs
      template.ex                        # %Template{}: one .heex file or ~H sigil
      offset_map.ex                      # body offset -> file {line, col}
      expr.ex                            # re-parses embedded expressions
      reads.ex                           # @assign reads
      walker.ex                          # element and expression traversal
      keyword_attrs.ex                   # Phoenix.HTML helper attributes
    js/
      lexer.ex                           # JS/TS lexer (strings, templates, comments, regex)
      tokens.ex                          # matched brackets and comma-separated arguments
      extractor.ex                       # hooks, pushEvent*, handleEvent, LiveSocket
      object_names.ex                    # file-local hook names, bindings and spreads
    beam/
      debug_info.ex                      # :beam_lib + :elixir_v1 backend
      introspect.ex                      # __components__/0, __info__/1, routes
    graph.ex                             # builds the per-run graph, query API
    graph/
      input.ex                           # one parsed Elixir source
      templates.ex                       # embedded and colocated HEEx files and their owners
      js.ex                              # JavaScript and TypeScript discovery and extraction
      load.ex                            # ordered parallel reads and unreadable paths
      link.ex                            # adds the links the run's checks need
      current.ex                         # holds the run's graph
      stored_link.ex                     # references before link resolution
      render_index.ex                    # stored and resolved component call sites
      route_hooks.ex                     # session mount hooks grouped by LiveView
      live_hosts.ex                      # host data and queries for routed views
    analysis/
      events.ex                          # event forwarding, receivers and handler checks
      events/emitter.ex                  # HEEx event attributes and JS.push expressions
      events/targets.ex                  # explicit targets and forwarded target attrs
      render_reach.ex                    # rendering LiveViews and guards along each path
      handlers.ex                        # callback clauses from compiled modules
      attach_hooks.ex                    # attach_hook calls reachable per lifecycle stage
      hooks.ex                           # JS hook registry, usages, pushed events
      components.ex                      # call site -> definition
      live_modules.ex                    # source modules paired with compiled forms
      live_hosts.ex                      # infers possible hosts from compiled code
      guards.ex                          # conditions around template elements
      connected.ex                       # branch outcomes by mount context
      assigns.ex                         # assign keys callbacks set (abstract interpretation)
      assign_use.ex                      # assign writes and reads per module
      component_assigns.ex               # keys a function component assigns
      streams.ex                         # stream reads and containers
      socket_names.ex                    # stream and upload definitions and uses
      mount_hooks.ex                     # on_mount hooks before the first render
      navigation.ex                      # push_patch / navigate targets
      routes.ex                          # paths matched to router routes
      calls.ex                           # calls in function bodies and the functions they reach
      anchors.ex                         # Credo anchor for template findings
      suggest.ex                         # edit-distance suggestions
    output/
      text.ex                            # multi-span terminal rendering
      sarif.ex
      json.ex
      encoder.ex                         # JSON layout shared with SARIF
      docs.ex                            # versioned HexDocs links
    credo/
      adapter.ex                         # `use Soundcheck.Credo.Adapter`: Credo check for one rule
      checks.ex                          # generates Soundcheck.Check.<Category>.<Name> per rule
      build_graph_task.ex                # Credo.Execution.Task, prepended to :run_analysis
      clear_cache_task.ex                # appended to :halt_execution

    rules/
      helpers.ex                         # queries several rules share
      events/unhandled_event.ex          # Soundcheck.Rules.Events.UnhandledEvent (SC0101)
      events/unhandled_async_result.ex
      assigns/  templates/  streams/  components/  security/  mount/
      callbacks/  navigation/  forms/  accessibility/  hooks/  meta/
      ...                                # one module per rule, grouped by domain (section 7)
```

### Key behaviours

[`Soundcheck.Rules`](../lib/soundcheck/rules.ex) is the one rule catalog. Rule selection, `.credo.exs` recognition, suppression selectors, report metadata, the generated Credo checks and the README table all read it. Each domain directory under [rules/](../lib/soundcheck/rules) has its own ID family (section 7). The first two digits after `SC` identify the family and the last two identify the rule within it. A rule's Credo category is metadata, not its location.

Each rule module calls `use Soundcheck.Rule` with its metadata and supplies `analyze/3`. To add a rule, write the module, add it to the catalog and regenerate the README table with `mix lint.readme_checks --write`. Its explanation reaches `mix credo explain` and HexDocs through the generated Credo check.

`use Soundcheck.Rule` requires `:id`, `:name`, `:category`, `:base_priority`, `:confidence`, `:tier`, `:default`, `:summary` and `explanations: [check: ...]`. It validates link names against `Graph.Links.all/0` and the category against Credo's categories at compile time, adds the shared `excluded_paths` and `strict` params, and appends the confidence and tier to the explanation. `:tier_note` can explain a mixed rule: SC1201 can see a missing attribute in source but needs compiled code to confirm the module kind. `:name` is the short name suppressions accept and SARIF reports, such as `UnhandledEvent`.

The analysis interface in [rule.ex](../lib/soundcheck/rule.ex) is small:

```elixir
@callback id() :: String.t()
@callback name() :: String.t()
@callback category() :: category()
@callback base_priority() :: atom() | integer()
@callback confidence() :: confidence()
@callback tier() :: tier()
@callback default?() :: boolean()
@callback summary() :: String.t()
@callback needs() :: [Soundcheck.Graph.Links.link()]
@callback param_defaults() :: keyword()
@callback explanations() :: [check: String.t(), params: keyword(String.t())]
@callback analyze(Soundcheck.Graph.t(), Soundcheck.Graph.Links.t(), params :: keyword()) ::
            [Soundcheck.Diagnostic.t()]
```

#### Credo adapters

Credo integration lives under `Soundcheck.Credo`. [`Credo.Checks`](../lib/soundcheck/credo/checks.ex) defines one module per catalog rule, named `Soundcheck.Check.<Category>.<Name>` by `Rules.credo_check/1`. Users configure these names in `.credo.exs`, and each module's HexDocs page documents its rule. Every generated module calls `use Soundcheck.Credo.Adapter, rule: rule`, which injects `use Credo.Check` with the rule's id, category, priority, params and explanations, and overrides `run_on_all_source_files/3`, which Credo calls once per check and run:

```elixir
def run_on_all_source_files(exec, source_files, params) do
  Soundcheck.Credo.Adapter.run_on_all(__MODULE__, exec, source_files, params)
end
```

`run_on_all/4` does four things:

1. It computes the rule's diagnostics for the whole project.
2. It resolves the rule's params with `Rule.Config.resolve/3`, and `Reporting.report/2` drops diagnostics that are suppressed, present in the baseline or in `excluded_paths`. `Rule.run/4` has already dropped unverifiable ones outside strict mode.
3. It keeps the diagnostics anchored in `source_files`, which Credo has narrowed to the files the check covers, plus the anchorless JavaScript ones.
4. It converts each diagnostic to a `Credo.Issue` with `format_issue/3` and appends the issues to the exec.

The generated `run/2` supports callers that hold a single `Credo.SourceFile`, including tests. It returns that file's anchored issues. Only the whole-project adapter has a place to append issues for JavaScript files with no Elixir anchor.

The standalone task never touches the adapters: `Plan` selects native rules from the catalog and `Runner` calls `Rule.run/4` on them.

#### Dependency direction

The [Reach policy](../.reach.exs) makes these dependency choices explicit. For example, graph accessors expose links without depending on the analyses that construct them. `Graph.Linker` can depend on both. Rules and the catalog cannot call Credo; only the plugin and `Soundcheck.Credo.*` can.

The catalog names every rule, so a rule that called the catalog would form a dependency cycle. SC0001 needs every known selector, so `Rule.Config.resolve/3`, which both entry points use and which sits above the rules, adds them to its params as `:rule_selectors`. The catalog calls rules only at runtime, so the generated Credo checks are its only compile-time dependents.

## 4. Front end

### 4.1 Elixir source

`Graph.Input` contains `file`, `source` and `ast`. Credo supplies the source and AST from its cache. The standalone loader expands globs, deduplicates by expanded path, keeps the first spelling of a path, sorts the paths and parses in parallel. Both paths retain columns and token metadata. The raw source matters for positions that the AST alone cannot reconstruct.

`Elixir.ModuleIndex` records modules, aliases, function clauses, component declarations and template references. The source tree preserves the spelling and positions that macro expansion can lose. `Elixir.Sigils` locates inline `~H` templates.

`ModuleIndex` walks modules and reads each function head once. `Elixir.Scope` follows aliases. The `Elixir.Phoenix.*` modules interpret framework declarations. For example, `Component` attaches pending `attr` and `slot` declarations to the next function whose head the index can read. A dynamic head leaves those declarations pending.

Checks read the results from the flat `ModuleIndex.Entry`. The [Reach policy](../.reach.exs) restricts calls to `Component`, `Kind`, `Router` and `Hook` within the frontend. `Graph.Templates` also uses the `EmbedTemplates` struct when discovering template files.

`Scope` walks statements in lexical order. It uses `Macro.Env` to follow aliases, including `alias Base.{A, B}`, `require Module, as: Name` and nested modules. For example, `alias MyAppWeb.Core` makes `Core.Sub` refer to `MyAppWeb.Core.Sub`. Resolve a remote call in the **caller's** environment. A second module can use the same short name for something else.

`Scope` offers two expansions:

- `Scope.expand_at/2` reads the environment at one statement. The index uses it for `use`, `import` and `on_mount`, so `alias A.Hooks`, `on_mount Hooks.Auth`, `alias B.Hooks` records `A.Hooks.Auth`. Router hooks inside nested blocks use the environment of the enclosing top-level statement.
- `Scope.expand/2` reads a module's final alias map, `Entry.aliases`. Checks use it for ASTs inside function bodies. It sees the last alias for each name and ignores aliases defined inside functions.

| Source construct | Information retained | Why checks need it |
|---|---|---|
| `defmodule` and `use` | Name, file, span, uses and inferred kind | Find candidate views, components and routers before compilation |
| `def` and `defp` | Clauses by name and arity, arguments, body and positions | Match handler heads, inspect helpers and anchor diagnostics |
| `attr` and `slot` | Pending declarations in source order attached to the next definition | Compare a function component's interface with its reads |
| `embed_templates` | Literal patterns, root and suffix | Find template files and the functions they define |
| Router blocks and `live` | Literal paths including enclosing scope prefixes | Point back from a compiled route to its source declaration |
| `on_mount` and session options | Hook reference, argument and module span | Check a hook call at its declaration |

`use Phoenix.LiveView` and `use MyAppWeb, :live_view` are source clues. A custom wrapper can obscure a module's kind. Semantic checks can consult the generated `__live__/0` rather than assuming that every source match denotes a compiled LiveView.

`Analysis.Calls` distinguishes the spelling of a call from its expanded module name. For example, `alias MyApp.Repo, as: DB` lets a check match `MyApp.Repo.all` and still underline `DB.all`. Resolving a helper also has to account for the implicit first argument in a pipe, imports and definitions with default arguments. An exact arity takes precedence over a longer head with defaults.

### 4.2 HEEx

#### Inputs and ownership

For `embed_templates`, the graph resolves the pattern relative to the caller's directory or the specified root. The basename without extensions and the optional suffix give the function name. A LiveView or LiveComponent without `render/1` can also use a colocated file such as `album_live.html.heex`. If several modules embed the same file, the graph parses it once and keeps a template for each distinct owner. Each owner has its own assigns and handlers.

The innermost enclosing module and function determine a sigil's owner when the index can name them. The graph does not scan every `.heex` under the project. A file outside the discovered embeds and colocation convention contributes no facts. In particular, passing an Elixir glob does not turn that glob into a template search path.

#### Node model

The following sketch shows the fields checks read. The [node definitions](../lib/soundcheck/heex/node.ex) also specify the types and enforce required fields.

```elixir
defmodule Soundcheck.Heex.Node do
  # Every node carries a span in absolute file coordinates.
  defmodule Element,   do: defstruct [:tag, :kind, :span, :open_span, attrs: [], children: [], close: :normal]
  #   kind: :html | :local_component | :remote_component | :slot
  #   close: :normal | :self | :void | :missing        (:missing only from error recovery)
  defmodule Attr,      do: defstruct [:name, :value, :span, :name_span]
  #   value: {:string, binary, delimiter, value_span}
  #        | {:expr, Macro.t() | {:error, term}, source :: binary, expr_span}
  #        | nil                                          (bare attribute)
  #   name: binary | :root                                ({@rest}, name_span nil)
  defmodule Text,      do: defstruct [:value, :span]
  defmodule BodyExpr,  do: defstruct [:ast, :source, :span]          # {expr}
  defmodule Eex,       do: defstruct [:ast, :source, :span, :marker] # <%= %> / <% %>
  defmodule EexBlock,  do: defstruct [:head, :clauses, :span, :marker, close: :normal]
  defmodule EexBlock.Head, do: defstruct [:ast, :source, :span]
  defmodule EexBlock.Clause, do: defstruct [:source, :ast, :span, :children]
  defmodule Comment,   do: defstruct [:value, :span, :kind]          # :html | :eex
  defmodule Error,     do: defstruct [:message, :span]               # in Template.errors
end

defmodule Soundcheck.Heex.Template do
  defstruct [
    :id,            # {file, start_position}
    :file,
    :origin,        # :sigil | :file
    :owner,         # {module, fun} | nil
    :root,          # [Node.t()]
    errors: []      # [Node.Error.t()]
  ]
end
```

Special attributes (`:for`, `:if`, `:let`, `:key`) stay ordinary attributes. Their expression AST already holds the generator, condition, or pattern, so analyses read them from `Attr.value` without a second representation.

The first EEx clause uses the block head. A later clause can carry a pattern such as `{:ok, user} ->`. `Heex.Reads` can therefore see reads in conditions and clause heads as well as in child nodes. A failed expression parse leaves its source and span available.

`Heex.KeywordAttrs` handles a second spelling of event and hook attributes. For example, `{link("Reload", to: "#", phx_click: "reload")}` contributes a synthetic anchor with `phx-click`. A spread expression can likewise contain a list with `phx_*` keys. These elements span the call or enclosing expression. Checks that need them request them explicitly; they are not extra children in the parsed tree.

#### Algorithm

1. **Lex.** `Heex.Lexer` scans text, opening and closing tags, attributes, comments, body expressions and EEx markers. Token offsets count bytes, with an exclusive stop. A named attribute carries separate name and value bounds.
   - Balance braces even inside strings, skipping escaped `\{` and `\}`. For example, LiveView stops at the first `}` in `{"}"}`. A scanner that understands Elixir strings here would disagree with LiveView.
   - `<script>` and `<style>` bodies are raw text, but EEx tags inside them still become expressions, because LiveView runs `EEx.tokenize/2` before its HTML tokenizer.
   - `phx-no-curly-interpolation` treats `{` as text until the element depth returns to zero. The depth counter includes void tags ending in `>` and handles raw script and style bodies separately.
   - EEx expressions are grouped into blocks the way EEx does: an expression ending in `do` or `fn ... ->` opens a block, `else`/`catch`/`rescue`/`after` or a clause ending in `->` continues it, and `end` closes it.
2. **Parse.** A stack-based tree builder runs with recovery, recording an `Error` in `Template.errors` each time:
   - An element still open at end of input, at an outer closing tag, or at an EEx clause boundary closes with `close: :missing`.
   - A closing tag that matches no open element (within the current EEx clause) is dropped.
   - An EEx middle or end expression outside a block is dropped; a block still open at end of input closes with `close: :missing`.
   - An unterminated `{` expression or `<%` tag ends lexing at that point; the nodes before it stay intact.
3. **Parse embedded Elixir.** `Heex.Parser` calls `Code.string_to_quoted/2` with `columns: true` and `token_metadata: true` from line 1, column 1. It normalizes columns and remaps AST metadata, including nested positions. Giving the parser the final column directly would shift continuation lines incorrectly on Elixir 1.18.
4. **Complete EEx heads.** The parser supplies the closing code when parsing an opening expression. `for x <- @xs do` needs `end`; `Enum.map(@xs, fn x ->` needs `end)`. It removes the arrow from middle clause heads before parsing them separately. Readers skip expressions that still do not parse.

**Recovery example.** In `<section><span>text</section>`, the closing tag matches the outer frame. The parser marks the span element's close as `:missing` and closes the section normally. A tree with `Template.errors` can still support checks on other elements. This differs from failing to read a template at all, which makes the run incomplete.

#### Span mapping for `~H`

The AST records the sigil's starting position and the indentation removed from the body. For example, a heredoc starting on line 3 with four spaces of indentation produces:

```elixir
{:sigil_H, [delimiter: ~s("""), line: 3, column: 5],
 [{:<<>>, [indentation: 4, line: 3, column: 5], ["hello\n"]}, []]}
```

`Soundcheck.Heex.OffsetMap` maps a body position (line and codepoint column within the template string) to file coordinates:

| Sigil form | Body starts at | Line `k` of the body (0-based) |
|---|---|---|
| Heredoc (`"""`, `'''`) | line `meta[:line] + 1` | file line `start + k`; columns shifted by `indentation` (LiveView's tokenizer uses `column_offset = indentation + 1`) |
| Other delimiters | line `meta[:line]`, column immediately after `~H` and the delimiter | only the first line gets the prefix shift; later lines start at column 1 |

For the heredoc above, body position `{1, 3}` maps to `{4, 7}`. Stripping indentation changes every line, while removing a backslash before an escaped closing delimiter changes only later columns on that line. The offset map finds those escapes in the raw source. File templates use an identity map.

An offset in bytes is not a column. `LineIndex` finds the last line start at or before an offset. `Columns` probes how the installed Elixir parser counts multi-codepoint graphemes. Soundcheck normalizes spans to one-based Unicode codepoint columns and exclusive stops, which also determines the SARIF column kind.

#### Version adaptation

LiveView's tokenizer and parser are private. Soundcheck uses its own parser at runtime. The differential test in section 11 checks behavior against the installed LiveView parser without making that parser a dependency of the linter.

### 4.3 JavaScript hooks

The graph scans `.js`, `.ts` and `.mjs` files once across overlapping roots. It skips `vendor` and `node_modules` directories **below** each root, so an explicit root inside `vendor` still works.

`JS.Lexer` and `JS.Extractor` recognize object literals, bindings, imports, exports, `LiveSocket` options and event calls. This narrow parser keeps linting independent of Node and native grammars. `Analysis.Hooks` connects registrations to template uses, follows relative imports one level and expands colocated names such as `.Chart` in the owning module. A registration it cannot resolve can leave the registry open: absence from the known names alone cannot prove that a hook is missing.

#### Per-file facts

The extractor identifies object literals by the byte offset of the opening brace. The same integer in another file denotes a different object. A simplified view of `JS.Extractor.Facts`:

```elixir
defmodule Soundcheck.JS.Extractor.Facts do
  defstruct file: nil,
            objects: %{},          # brace byte offset => %Object{entries, range, span}
            bindings: %{},         # name => ref           const Hooks = {...}
            member_assigns: [],    # {target, key, ref}    Hooks.Chart = ...; Hooks["Chart"] = ...
            object_assigns: [],    # {target, [ref]}       Object.assign(Hooks, ...)
            imports: %{},          # local => {source, :default | :namespace | name}
            exports: %{},          # :default | name => ref
            exports_open: false,   # e.g. export * from another module
            live_sockets: [],      # %LiveSocket{hooks: ref | {:options, ref} | nil, span}
            pushes: [],            # %{kind: :push_event | :push_event_to, event, target, offset, span}
            handles: [],           # %{event, offset, span}            this.handleEvent("e", ...)
            window_listeners: []   # %{event, span}                    window.addEventListener("phx:e", ...)
end

# ref: {:object, id} | {:ident, name} | {:options, binding_or_other} | :other
# entry:  {:key, name, ref} | {:spread, ref} | {:method, name} | :computed
# event:  {:literal, s} | :dynamic          target: :view | :self_el | {:selector, s} | :dynamic
```

1. **Tokenize.** `JS.Lexer` skips comments and whitespace and recognizes identifiers, punctuation, numbers, strings, templates and regexes. A slash after a token that ends an expression suggests division. A template with substitutions counts as dynamic even though the scanner balances nested braces and strings. TypeScript annotations pass through as tokens. The graph does not scan JSX or TSX.
2. **Collect.** The recognizers try each token as a possible start, including tokens inside other constructs. They record bindings, imports, exports, `Object.assign`, member writes such as `Hooks.Chart = Chart` and `new LiveSocket(...)`, including a qualified constructor or separate options variable.
3. **Resolve names.** `ObjectNames.registry/1` follows local objects and spreads. `{:import, source, name}` asks `Analysis.Hooks` to resolve an import. A computed key or unreadable spread can leave the set open without discarding the keys already known. A relative namespace import contributes the file's named exports.
4. **Locate calls.** `Extractor.events_in/2` compares call offsets with object ranges. It can associate calls with an object without executing the method. A call on `this`, a local alias of `this` or a field such as `this.hook` can count. A call outside the object can still reveal a literal event name without establishing which element receives it.
5. **Collect listeners.** `this.handleEvent("reload", ...)` and `window.addEventListener("phx:reload", ...)` both supply evidence for a server `push_event` named `"reload"`. The window listener stores the name without the `phx:` prefix.

#### Worked example: a partly known registry

```javascript
import Chart from "./chart"
import extras from "external-hooks"

const Hooks = {Chart, ...extras}
new LiveSocket("/live", Socket, {hooks: Hooks})
```

`Chart` is a known registration. The package import can add other names. Without more information, SC1001 can only call a missing `Table` unverifiable. The `external_hooks` parameter lets a project supply the missing names; a nonempty list tells this check to treat the supplemented registry as complete when it found a socket.

For colocated hooks, the `phoenix-colocated/<app>` import connects the registry with `<script :type={ColocatedHook} name=".Chart">` definitions. A template owned by `SalesLive` uses `phx-hook=".Chart"` to reference `SalesLive.Chart`. The extractor anchors positions within a colocated script at the defining script tag. A script with `runtime` registers itself in the page, so it needs no import; LiveView wraps its body in generated code, so the events it pushes stay unknown. A separate JS file has its own source coordinates.

### 4.4 Compiled modules (semantic tier)

Syntactic checks use source facts. Semantic checks also need the compiled project. `Beam.DebugInfo` reads macro-expanded definitions from BEAM debug information, including handlers that `use` injects. Source heads alone cannot establish that no such handler exists. SC0000 reports missing LiveView or problems loading LiveView modules and reading their debug info. Checks that need unavailable facts can skip the affected module while source checks continue.

#### Expanded AST

`Beam.DebugInfo` loads the module, retrieves the object code with `:code.get_object_code/1` and asks the backend to decode the debug chunk. The successful path has these shapes:

```elixir
{:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} =
  :beam_lib.chunks(binary, [:debug_info])

{:ok, %{definitions: definitions, file: file}} =
  backend.debug_info(:elixir_v1, module, data, [])
```

A definition contains `{name, arity}`, its kind, metadata and a list of `{metadata, args, guards, body}` clauses. The compiled module exposes code absent from the source file, but the compiler also changes the shapes that checks must recognize.

| Source | Expanded form or consequence |
|---|---|
| `"row-" <> id` in a head | A bitstring pattern with a literal prefix and binary tail |
| `when event in ["save", "publish"]` | Comparisons with `:erlang."=:="` combined through `:erlang.orelse` |
| `start_async(socket, :load, fun)` | `Phoenix.LiveView.Async.start_async/4`; the macro can lose the call column |
| `send(self(), :tick)` | `:erlang.send/2` and `:erlang.self/0` |
| `Process.send_after/3` | Elixir versions can retain the call or inline `:erlang.send_after` with the time first |
| `<.button>` | Compiled component calls can name an imported function that the caller's source never names explicitly |

`Analysis.LiveModules` can recover a missing sender column from the source call on the same line. The expanded `render/1` body helps identify component captures, but the HEEx tree still supplies nesting, attributes and spans. Erlang documents `:debug_info_v1`; the Elixir backend payload is private.

#### Introspection

`Beam.Introspect` probes compiled modules for LiveView kinds, mount hooks, components and routes. It checks the shapes of private metadata before returning it. For example, `components/1` accepts a proper list of attrs where each attr has an atom `name` and keyword `opts`. Malformed attrs yield `{:error, :unexpected_shape}`. A module without `__components__/0` yields `{:error, :no_components}`.

| Probe | Success | Absent capability |
|---|---|---|
| `live/1` via `__live__/0` | View kind with module mount hooks, or component kind without them | `:not_live` |
| `components/1` via `__components__/0` | Function map with declaration metadata | `:no_components` |
| `live_routes/1` via `__routes__/0` | Live routes with path, verb, view, action, session and mount hooks | `:not_a_router` |
| `functions/1` via `__info__(:functions)` | Set of exported name/arity pairs | An unloadable module yields `:not_loadable` |

For components, the decoder checks atom function names, `:def` or `:defp`, a list of slots and each attr. It walks the attr list down to `[]`: an improper tail must yield an error rather than an exception from `Enum`. It does not type-check caller values. The guard analysis uses validated declarations for defaults. SC0203 and SC0204 instead read source declarations and work without compilation.

For routes, the decoder reads the `phoenix_live_view` metadata tuple with the view, action, options and session map. A route outside a session can look like an explicit `:default` session without hooks. Navigation compares session names; hook checks inspect the hook list. These facts cannot establish which controller plugs protected the initial HTTP request.

## 5. Semantic graph

`Graph.Input` pairs each Elixir file's source with its syntax tree. [Graph.build/2](../lib/soundcheck/graph.ex) collects facts in parallel and builds a struct with indexes by module name, template owner and owning module. The source pass needs no compiled LiveView modules.

### 5.1 Nodes and indexes

The graph is an immutable struct. It has no generic node table or global edge IDs. The lists preserve traversal order. Maps provide direct access for the queries checks repeat inside loops.

```elixir
%Soundcheck.Graph{
  modules: modules,
  templates: templates,
  js: js,
  unreadable: unreadable_heex ++ unreadable_js,
  modules_by_name: modules_by_name,
  templates_by_owner: templates_by_owner,
  templates_by_module: templates_by_module
}
```

| Query | Index or traversal | Important edge case |
|---|---|---|
| `Graph.module(graph, name)` | `modules_by_name` | Skip unnamed entries. Keep the first definition when names repeat. |
| `Graph.clauses(graph)` | Module entries and their clauses | Returns the owning entry alongside each clause. |
| `Graph.templates_of(graph, module, fun)` | `templates_by_owner` | A function can contain several sigils or embed a file. |
| `Graph.templates_of(graph, module)` | `templates_by_module` | Includes all functions of that owner in graph order. |
| `Graph.summary(graph)` | Lengths of the three fact lists | Counts templates by owner, not unique paths. |

### 5.2 Links between files

Each check declares its shared links in `needs:`. [Graph.Linker](../lib/soundcheck/graph/linker.ex) computes only the requested links into a [Graph.Links](../lib/soundcheck/graph/links.ex) struct, which `analyze/3` receives beside the graph. The graph holds source facts only and never changes after `Graph.build/2`. Each link reads the graph alone, never another link, so links compute in any order:

| Link | What checks look up |
|---|---|
| `:live_modules` | Indexed modules paired with their compiled LiveView or LiveComponent kind |
| `:routes` | Live routes and their session metadata, plus mount hooks grouped by LiveView |
| `:render_index` | Which templates call a component and where |
| `:js_helpers` | Elixir helpers that build LiveView JS commands without `JS.push` |
| `:live_hosts` | Routed LiveViews that may host another module's navigation |

For example, SC0101 asks for `[:routes, :render_index, :js_helpers]`. Routes supply session hooks that may intercept the event. The render index connects a template with callers. The helper set prevents a client-only JS command from looking like a dynamic server event. Other relationships, such as whether a particular handler matches, depend on the query and the check's parameters. Checks compute them rather than storing one edge per possible finding.

`Graph.Links.routes/1` and `Graph.Links.route_hooks/1` read the same link. The linker loads a list of `Soundcheck.Route` structs and groups their mount hooks by LiveView module in a `Graph.RouteHooks` struct. Both accessors share one router scan.

### 5.3 Storage

`Soundcheck.Cache` owns a named ETS table for results such as per-module facts. ETS copies a value on read. To avoid copying the entire project into each Credo task, `Once.run_shared/2` shares the graph and stored links through `:persistent_term`. The table tracks the keys to erase on clear.

Publishing a persistent term or sending a task result can copy every referenced template. `Linker.compute/2` therefore returns a stored form that uses identifiers for large graph entries. `Linker.resolve/3` replaces them with the graph's own terms in the reader. The stored form lives only in `Once` storage and task results; `Graph.Links` holds resolved values only.

`Graph.RenderIndex` has `sites` and `delegators`. A callee key distinguishes `{:function, module, fun}` from `{:live_component, module}`. A stored call site identifies the caller module and function, the template's position among that owner's templates, and the element position. The resolved form holds `{template, element}`. Two identical-looking buttons in one template still have distinct positions.

`live_modules` likewise stores kinds before resolving them to `{entry, kind}` pairs. Routes, JS helper names and hosts need no such substitution, so their stored and resolved forms are the same term.

### 5.4 Build algorithm

1. Stream or parse the selected Elixir inputs. Run `ModuleIndex.modules/3` per input and concatenate the entries in input order.
2. Collect inline templates and discover file templates. Group the latter by path for parsing, then retain distinct owners. The final list puts inline templates before file templates.
3. Discover JS files under the configured roots, deduplicate overlapping paths and extract facts. Keep failed reads separate from successfully parsed files with empty results.
4. Build lookup maps. The graph is complete at this point; links live outside it.
5. Compute the selected links into a `Graph.Links` and resolve stored references against this same graph. Never reuse positional references against a different ordering of the templates.

`Runner` computes the union of the selected checks' needs in parallel before analysis. Under Credo, `Graph.Current.get/1` computes each link when a check first asks for it. A link no check requested stays `:not_linked` in `Graph.Links`. Its accessor raises on that value so a missing dependency fails visibly instead of looking like an empty result.

### 5.5 Caching and invalidation

`Soundcheck.Once` coordinates concurrent misses by key. The first caller computes the value in its own process. Other callers for that key wait, while unrelated computations proceed. A failed computation leaves no cached result and a waiter can retry. If the Credo build task never ran, `Graph.Current` can discover sources from the default globs. Without the cache services, checks recompute results and the missing table triggers a hint once per VM.

The plugin clears the cache at initialization and again at Credo's `:halt_execution`. The standalone task clears it before analysis. **Soundcheck keeps no analysis cache on disk.** A baseline stores accepted findings, never reusable analysis results.

On a cache hit, a reader goes directly to ETS or a persistent term. On a miss, the server coordinates claims. It monitors the claimant so a Credo task that exits before releasing a key cannot strand its waiters. A reverse map from monitor reference to key lets the server handle `:DOWN` without searching every claim.

The application must control the lifetime of shared results. Starting a cache on the first miss without the plugin would leave no reliable way to clear it in a long-lived VM. Recomputing is slower but prevents an editor from seeing a previous run's graph. A caller using `Runner.run/1` directly in the same VM must also account for the cache lifetime; the Mix task performs the reset, not `Runner`.

## 6. Analysis engines

### 6.1 Event contracts

For SC0101, `Analysis.Events` finds event attributes and `JS.push` calls. `Analysis.Components` uses expanded calls to identify imported function components. An untargeted click goes to the rendering LiveView, even inside a LiveComponent. `@myself` in a LiveComponent targets that component. Inside a function component, the caller supplies the attr, so the analysis follows forwarded names and targets through call sites. A CSS selector, even a literal ID, does not establish a receiver.

#### 6.1.1 Emitter extraction

`Events.Emitter.from_template/2` walks the template and collects an `Emitter` for each push it recognizes. The `via` field identifies the attribute. The span identifies the expression or literal, and `value` holds a push's value AST when present. The recognized families are:

- `phx-click`, `phx-click-away`, `phx-submit` and `phx-change`;
- focus, blur, keydown and keyup, including their window variants;
- `phx-viewport-top` and `phx-viewport-bottom`;
- `phx-mounted`, `phx-connected` and `phx-remove` on HTML elements, for the `JS.push` calls they hold. LiveView runs these attributes as commands, so a plain string there is not an event. `phx-disconnected` is left out because a push fails without a connection;
- `phx-auto-recover`, unless `"ignore"`, on a form with an `id` and `phx-change`. LiveView recovers no other form.

The difference between a JS command and a server event matters. `JS.hide(to: "#dialog")` needs no callback. `JS.hide() |> JS.push("dismiss")` does. A push's explicit `target:` takes precedence over `phx-target` on the element. A helper known to build only client commands needs no server handler either.

| Expression | Event information |
|---|---|
| `phx-click="save"` or `phx-click={"save"}` | `{:literal, "save"}` |
| `phx-click={JS.push("save", value: %{id: @id})}` | Literal name, with a map for SC0108 to inspect |
| `phx-click={JS.push("save", @opts)}` | Literal name, with an unknown target and value |
| `phx-click={@action}` without a target | Candidate for `{:forward, :action}` expansion |
| `phx-click={event_name(@row)}` with no known helper | Dynamic name |

`Events.expand/3` follows an untargeted event attr through up to three levels of function component calls. It can replace a read with a literal from the caller. Target forwarding has its own limit of four levels. The two limits bound different walks. A known event name does not imply a known receiver.

`Events.sites/1` streams expanded template events for SC0101 and SC0102. `Hooks.push_emitters/1` pairs JavaScript pushes with their hook usages and flags unresolved usages. Each check decides how to handle uncertainty. For example, SC0102 stops looking for unused handlers when an unresolved usage could hide a push.

#### 6.1.2 Target resolution

| Target on the emitting element | Where to look |
|---|---|
| Absent in a LiveView render | The LiveView itself |
| Absent in a LiveComponent render | The parent LiveViews, through the render index |
| `@myself` in a LiveComponent render | That LiveComponent |
| `@myself` in a LiveView render | Unverifiable: `:myself_outside_component` |
| `@target` or `@myself` in a function component | The value of the corresponding attr at each call site |
| Selector such as `"#post-12"` or `".row"` | Unverifiable: `:css_selector` |
| Arbitrary target expression | Unverifiable: `:dynamic_target` |
| Hook `pushEvent` | The owning LiveView |
| Hook `pushEventTo(this.el, ...)` | The enclosing live module; a function component may have several roots |

Consider a LiveComponent `Row` with a function component `remove_button`:

```heex
<.remove_button target={@myself} />
```

```heex
<button phx-click="remove" phx-target={@target}>Remove</button>
```

`@target` resolves to `@myself` in `Row`, so `Row.handle_event/3` must accept `"remove"`. Delete `phx-target` from the button and the same name goes to the parent LiveView. A function component has no mailbox or callback set of its own.

**Conditional rendering.** `Analysis.Guards` tests conditions around the emitter against known caller values, including literal defaults from component metadata. A false condition removes the path. A condition such as `@user.role == :admin` may depend on data the graph cannot see. If one receiver handles the event and only uncertain paths reach those that lack it, SC0101 can report `:guarded` rather than a definite mismatch.

**Missing paths.** An empty set of known callers cannot establish that a component drops events. A library component can have callers outside the project. `:no_render_path` preserves that distinction. An unloadable owner also differs from a loaded module with no matching clause.

#### 6.1.3 Handler matching

`Analysis.Handlers` compares the message with callback patterns, including literal event names, prefixes and catchalls. A missing clause alone does not prove a crash: a lifecycle hook can intercept the message. `Analysis.AttachHooks` scans the module and its live-session mount hooks and follows calls and captures into project helpers. SC0703 uses the same scan for `:handle_params`.

- `AttachHooks.Summary` records a function's direct hook stages and callees. A nonliteral stage counts as `:any`.
- `AttachHooks.Reach` combines stages across reachable functions and records whether the walk reached an unreadable project module. Mutually recursive functions share the result for their cycle.
- `Handlers.HandlerSet` pairs callback patterns with the reasons the set may be incomplete. A relevant hook or unreadable hook code can make a missing match unverifiable. A closed set with no match supports a resolved finding.

| Pattern in a callback head | What it can accept |
|---|---|
| `"save"` | That event only |
| `"row-" <> rest` | Any name with the `row-` prefix |
| `event` with `when event in ["save", "publish"]` | Members of the recognized literal list |
| `:loaded` | That atom |
| `{:loaded, data}` | A two-element tuple tagged `:loaded` |
| Unconstrained variable | Any message |

These patterns answer whether a name or message shape can match. They do not prove that every guard and every payload will succeed. A separate check can reject a click with the right event name and the wrong keys.

**Hook reachability.** Suppose `mount/3` calls `install/1`, which calls `register/1`. The latter can call `install/1` again and also attaches a `:handle_event` hook. A depth-first search that returns an empty result at the back edge and caches a partial answer can give different results depending on which helper it visits first.

1. Collect direct stages and project callees in `Summary` values. Treat a stage expression whose value is unknown as potentially any stage.
2. Use Tarjan's algorithm to find strongly connected components of the call graph. In the example, `install/1` and `register/1` belong to the same component.
3. Union direct stages with stages reachable outside the component. Propagate the unreadable flag as well. Every member now has the same `Reach`.
4. Cache completed answers. Waiting on a computation for each recursive edge would allow two concurrent callers to wait on one another.

The hook in the example opens `:handle_event`. By itself it says nothing about `:handle_info`. This is why the walk records stages instead of a single boolean for the whole module.

**Combining answers.** An unreadable receiver prevents a complete comparison. Among readable receivers, a missing match in an open handler set can yield `:open_handlers`. A missing match on a definite path in a closed set can support a resolved finding. A known match does not require proving that no additional clauses exist.

`Analysis.Suggest.closest/2` considers concrete names for suggestions. It compares graphemes and counts an adjacent transposition as one edit. The cutoff is `max(1, div(String.length(name), 4))`. A length difference beyond that cutoff rules a candidate out before the distance calculation. Higher Jaro similarity breaks ties. A prefix pattern is evidence of acceptance, not a replacement name.

#### 6.1.4 Dead handlers

SC0102 reverses the question. To show that nothing sends `"archive"`, the check must account for every possible emitter. It examines literal event heads only. One unknown event name **anywhere in the project** disables this check, even if it lives outside the module under inspection. This includes a dynamic JavaScript push or a hook soundcheck cannot resolve.

The two checks need different evidence. SC0101 needs an actual emitter and its receiver. SC0102 spares a handler on a possible use: `<.modal on_cancel={JS.push("close")}>` does not show where `close` goes, so SC0101 stays silent about it unless `Events.expand/3` traces the attribute, and SC0102 spares every `close` handler. `Emitter.possible_events/2` collects such names from template expressions. An event with a known name and an unknown receiver, such as a CSS selector target, spares its name too. The check also spares a name that appears elsewhere as an Elixir string or as a literal JavaScript push. This deliberately misses some dead code. SC0101 can still flag a known bad click in the same run because it asks about that one click.

#### 6.1.5 Form fields and click payloads

SC0105 compares nested map patterns with form fields from source:

```heex
<.form for={@form} phx-submit="save">
  <.input field={@form[:email]} />
</.form>
```

```elixir
def handle_event("save", %{"user" => %{"name" => name}}, socket)
```

1. Recover the form name from evidence such as `to_form(data, as: :user)` or a schema struct in the changeset.
2. Collect fields from accesses such as `@form[:email]`, the binding introduced by `:let` and literal names such as `user[email]`.
3. Combine the fields from matching forms for the event and form name. If a matching form can supply unknown fields, the comparison cannot prove absence.
4. Compare with the required nested keys. With just this complete form, `"name"` is missing. If another matching form sends `user[name]`, the union includes it.

SC0108 instead resolves the receiver of `phx-click` or `phx-click-away`. When a function component forwards the event name, SC0108 resolves each caller separately and reports at the call site. It combines `phx-value-*` and the value property of the original element with any literal `JS.push` value map and configured `metadata_keys`. HTML lowercases attribute names: `phx-value-postId` contributes `"postid"`. The check looks for a missing key that **every** matching clause requires. An attribute spread, an unknown push map or an intercepting hook can invalidate that inference.

#### 6.1.6 Async pairs and process messages

| Check | Sender | Receiver |
|---|---|---|
| SC0103 | Hook `pushEvent` or `pushEventTo` | The live module determined from the hook's use and target |
| SC0104 | `start_async` with a known task name | `handle_async/3` in the starting module |
| SC0106 | Server `push_event` | A hook listener or `phx:` window listener in JavaScript |
| SC0107 | `send`, `Process.send` or `Process.send_after` to `self()` | `handle_info/2` in the LiveView process |

`assign_async` supplies its own result handling. SC0104 does not require an application callback for it. `start_async` leaves the result to the application. A clause matching the task name can accept a result even when a different clause would reject it.

A LiveComponent executes in the parent's process. An event targeted at the component goes to its `handle_event/3`, but `send(self(), {:saved, row})` from that callback goes to the parent. SC0107 checks the known parent views and compares the tuple tag and arity. It does not need to know the value of `row`.

### 6.2 Assign dataflow

`Analysis.Assigns` interprets callback source separately for disconnected and connected mounts. It tracks keys a path may set and keys it must set. When both branches can render, a key belongs to `may` if either branch sets it and to `must` if both do. A redirect can remove a path from the first render. An unknown transformation of the socket opens the result because it could add any key.

#### State and joins

`Assigns.Result` also tracks which variable names refer to the socket. This lets a later call through a different local name affect the same analysis. The state records keys, not their values. Assigning `nil` establishes a key just as assigning a loaded record does.

| Branch A | Branch B | Result after the conditional |
|---|---|---|
| Assign `:user` | Assign `:user` | `:user` in both `may` and `must` |
| Assign `:user` | Return the socket | `:user` in `may` only |
| Assign `:user` | Redirect away | Only the assigning path can render |
| Redirect away | Navigate away | No rendering path |
| Assign `:user` | Unknown socket transformation | Open result |

For two rendering branches, `Result.join/2` unions `may` and the socket names, intersects `must`, and keeps `open?` if either input was open. The interpreter drops halted alternatives when joining paths that can still render. A result with every path halted has no first render to check.

#### Contexts and transfer functions

`Analysis.Connected` evaluates a condition separately for HTTP and the websocket. Negation flips the result. A compound condition need not be fully known: `connected?(socket) and enabled?()` is false on HTTP even when `enabled?()` is opaque. On the websocket the interpreter must consider both outcomes.

`Connected.prune/2` removes the code one run cannot reach, for SC0501 (unreachable when disconnected) and SC0502 (reachable in both runs). It follows `if`, `unless`, `case`, `cond`, `with`, comprehension filters and short-circuit operators, and variables that hold a `connected?/1` result until something rebinds them. The assign interpreter uses only the condition part: it still joins every `case`, `cond` and `with` branch.

| Expression | Effect on the tracked state |
|---|---|
| `assign`, `assign_new`, `update`, `assign_async` | Record keys from literal arguments |
| `stream` or `allow_upload` | Record `:streams` or `:uploads` |
| The socket argument of any of these, as in `assign(defaults(socket), :b, 2)` | Evaluated first, with the effects in this table |
| `put_flash`, `push_event`, `start_async` | Preserve tracked keys |
| `redirect` or `push_navigate` | Mark this path halted |
| `then` on the socket | Evaluate the callback once |
| Supported collection calls receiving the socket | Allow zero iterations as well as execution of the callback |
| Unknown call or callback receiving the socket, such as `Enum.reduce(xs, socket, &put/2)` | Open the result |

A closure passed to `assign_new` may never execute. A closure passed to `assign_async` runs later. Walking every nested function as if it ran during mount would treat their writes as guarantees for the first render.

#### Template reads

`Heex.Reads` extracts assign uses from expression ASTs. For `@user.name`, the assign key is `:user`. The `name` access says something about the value, which the key analysis does not attempt to prove. SC0206 makes a narrower inference for known `assign_async` results: the assign holds a wrapper with fields such as `result`, not the loaded struct itself.

SC0201 takes unconditional reads. A use in a slot, conditional element or EEx branch need not run on the first render. Ignoring that use does not prove the guard protects it. For example, an unrelated `@show_details` flag can still expose a missing `@details` at runtime. SC0202 therefore reports a key whose every read is conditional as unverifiable (`guarded`) instead of claiming a crash.

#### Findings

```elixir
def mount(_params, _session, socket) do
  socket = assign(socket, :title, "Stats")

  if connected?(socket) do
    {:ok, assign(socket, :count, count())}
  else
    {:ok, socket}
  end
end
```

| Context | `may` | `must` |
|---|---|---|
| Disconnected | `:title` | `:title` |
| Connected | `:title`, `:count` | `:title`, `:count` |

SC0202 looks for reads in the connected `may` set but outside the disconnected `may` set. Here `@count` qualifies. An unconditional `@subtitle` is missing in both contexts, so it belongs to SC0201 instead. SC0201 expects a key in `must` in both contexts, except for connected-only keys, configured assumptions and other known pre-render writes.

Both checks account for possible writes in `handle_params/3` and `on_mount`. Open parameter handling or unreadable hooks can make a finding unverifiable. If the mount analysis itself cannot rule out writes on the path in question, the checks can skip it altogether. Strict mode can reveal an unverifiable finding; it cannot recover one that a check never produced.

This distinguishes a read that can fail on some paths (SC0201) from one that depends on the connected mount (SC0202). Function components have a different contract. SC0203 and SC0204 compare template reads with source `attr` and `slot` declarations, accounting for keys the body assigns. For example, `attr :icon, :string` allows omission, but `@icon` still raises if no one supplies a value or default.

SC0205 asks a different question: does any template, layout or callback read an assigned key? A read after a click can answer yes even though that click comes too late to initialize the first render. `ignore_assigns` covers conventions such as layout keys consumed outside the analyzed code.

### 6.3 Change tracking and streams

`Heex.Walker` lets checks distinguish the surrounding element, a generator and a read in a child. Three superficially similar expressions have different consequences:

- `{format(assigns)}` passes the whole map. SC0301 warns about losing change tracking.
- `{assigns.title}` reads one field. SC0302 recommends `@title`.
- `<% total = sum(@items) %>{total}` binds a local in the template. SC0303 distinguishes that binding from a variable introduced by a comprehension.

For streams, the structure LiveView needs spans several elements:

```heex
<ul id="posts" phx-update="stream">
  <li :for={{dom_id, post} <- @streams.posts} id={dom_id}>{post.title}</li>
</ul>
```

`Analysis.Streams` connects the generator to its container and child. Removing the update mode breaks the parent contract (SC1101). A mode the source does not fix, such as `phx-update={@mode}` or a spread that may set it, is unknown rather than missing. Removing the child ID breaks the identity contract (SC1102). Enumerating the stream in `Enum.map` instead of a comprehension raises a different concern (SC1103).

`Analysis.SocketNames` pairs literal definitions and uses by name. The existence of `@streams` alone says nothing about `@streams.posts`. SC1106 checks the latter against stream definitions. SC0804 applies the same distinction to uploads. Neither establishes the execution order of every definition and use.

SC1104 and SC1105 make lower-confidence recommendations. Growing a list one item at a time suggests a stream. Replacing the entire list and only rendering it once suggests a temporary assign. A later callback that reads the list changes the tradeoff: resetting it after render would remove state that the application uses.

### 6.4 Security checks

The opt-in security checks answer narrow questions. SC0401 looks for client-param lookups in callback clauses without a recognizable scope or authorization check. SC0402 looks for authentication mount hooks on live routes. A clean report does not establish that the application enforces authorization.

#### Client parameters (SC0401)

```elixir
def handle_event("delete", %{"id" => id}, socket) do
  post = MyApp.Repo.get!(Post, id)
  MyApp.Repo.delete!(post)
  {:noreply, socket}
end
```

The event name does not imply permission to delete the record. The client controls `id`. The check looks for a lookup by client input in the same callback clause, including recognized context functions. The defaults recognize names such as `Blog.get_post!` in project modules and Repo modules ending in `.Repo`.

Reading a configured scope assign or calling a recognized authorizer can silence the finding. This is a clause-level heuristic. It cannot prove that the check covers the specific record, that it runs before the write or that a helper enforces the policy. Conversely, a context function may enforce a policy internally without giving the caller any visible evidence.

#### Authentication hooks (SC0402)

An HTTP plug alone cannot establish what happens on a connected mount. SC0402 inspects the session and the destination LiveView. With `auth_hooks: :auto`, names containing `Auth` supply the convention once a route uses such a hook. Projects can name the modules explicitly and exempt `public_paths`.

The hook must be able to halt the mount. An `on_mount` clause that only loads the current user and always returns `{:cont, socket}` differs from one that redirects unauthenticated visitors and returns `{:halt, socket}`. Even the latter says nothing about access to a particular record.

### 6.5 Lifecycle and process health

| Boundary | Checks | Why it matters |
|---|---|---|
| Mount | SC0501, SC0502 | A subscription belongs on the connected path. Synchronous database or HTTP work can run twice. |
| Hook declaration | SC0503 | A loaded module can export `on_mount/4` yet have no clause for this argument. |
| Mailbox | SC0601 | A subscription can deliver messages even if no source call sends them directly. |
| Callback execution | SC0602, SC0603 | Blocking delays other messages. A failed tagged match can crash the process. |
| Component boundary | SC0604, SC0605 | A LiveComponent has different callbacks and receives updates by identity. |
| Render calls | SC1201, SC1202, SC1203 | Module kind, required attributes and instance IDs determine whether the child can mount. |

SC0601 needs evidence of a callback, while SC0107 asks whether a particular message can match. Defining `handle_info(:tick, socket)` satisfies the former and still leaves `:refresh` unhandled. Similarly, SC1201 can verify that an ID exists while SC1203 finds that every iteration reuses it.

### 6.6 Navigation

`Analysis.Navigation` finds destinations in callback and template expressions. `Analysis.Routes` compares known path segments with live routes. A dynamic segment in a verified route such as `~p"/posts/#{id}"` allows several concrete URLs. The analysis need not know the record ID to identify the view.

- SC0701 checks server-side `push_patch`. A patch to a foreign view can raise. A client-side link can fall back to navigation, so it does not receive this finding.
- SC0702 compares sessions for `push_navigate`, `<.link navigate>` and `JS.navigate`. Crossing a session boundary works but reloads the page.
- SC0703 checks whether the LiveView patched by `push_patch`, `<.link patch>` or `JS.patch` defines `handle_params/3`.

**Hosts.** A routed LiveView runs another LiveView's code when it delegates its callbacks (`socket.assigns.page.handle_event(event, params, socket)`) or nests it (`live_render(@socket, Child)`; a nested LiveView forwards its patch to the root process). `Analysis.LiveHosts.infer/1` builds the `:live_hosts` link. The resulting `Graph.LiveHosts` struct records a routed LiveView as a host of every module its macro-expanded function bodies name, as the receiver of a remote call or as a bare atom. Only direct references count.

A host selected through configuration can escape detection. Conversely, a simple utility call can make an unrelated view look like a host. The checks use this evidence conservatively:

| Evidence for a server patch | SC0701 consequence |
|---|---|
| The destination renders the caller | A same-view patch is possible |
| A destination host names the caller, which has no route of its own | Stay silent |
| A destination host names the caller, which also has a route | `:hosted_live_view`: validity depends on the root |
| No route renders the caller and no known host explains the destination | `:unrouted_live_view` |
| The destination's debug info is unavailable and it could host the caller | `:unreadable_host` |
| The caller has its own route and the known destination is foreign | A resolved finding when no host explains the patch |

For SC0703, a matching host route can support a resolved finding when none of the LiveViews rendering a matching route defines `handle_params/3`. Changing which of those roots runs the code would not help.

### 6.7 Forms, accessibility and hooks

SC0801 checks what backs the form, SC0802 checks the rate of change events and SC0803 checks recovery after a reconnect. Giving a form an ID alone cannot restore input if it has no `phx-change` event. Conversely, debounce changes timing without supplying the missing form identity.

SC0901 examines the element that receives a click. A `div` with `phx-click` can have a valid server handler and still lack keyboard support. The check recognizes a role and keyboard interaction. It cannot test focus order or screen-reader behavior.

Hook checks answer three independent questions:

1. Does the socket register the name (SC1001)? Distinguish a closed registry, an open registry and no known socket.
2. Does a template use a registered name (SC1002)? A dynamic hook name can hide a use.
3. Does the HTML element have an ID (SC1003)? A spread may supply it. A component call may generate an ID internally.

## 7. Rule catalog

### 7.1 Reading the catalog

The [generated table](../README.md#checks) lists each rule's Credo check, category, default, tier, confidence and summary. The [catalog](../lib/soundcheck/rules.ex) determines membership. The following groups describe which parts of the architecture the rules exercise; they match the domain directories under [rules/](../lib/soundcheck/rules).

| IDs | Contract | Main inputs |
|---|---|---|
| SC0000–SC0001 | Analysis prerequisites and suppressions | Compiled modules, source comments, known rule IDs |
| SC0101–SC0108 | Events and messages | Emitters, call sites, handler sets, hooks, payload keys |
| SC0201–SC0206 | Assigns | Callback paths, template reads, component declarations |
| SC0301–SC0304 | Templates | Assign reads, variable bindings and calls in expressions |
| SC0401–SC0402 | Scope and authentication | Callback clauses, live routes and mount hooks |
| SC0501–SC0503 | Mount lifecycle | Connection state, calls and hook arguments |
| SC0601–SC0605 | Process and component callbacks | Subscriptions, sends, matches and module kinds |
| SC0701–SC0703 | Navigation | Paths, live sessions, possible hosts and exports |
| SC0801–SC0804 | Forms and uploads | Form ancestry, fields and socket names |
| SC0901 | Keyboard access | Interactive tags and attributes |
| SC1001–SC1003 | Hook wiring | JS registry, hook uses and element IDs |
| SC1101–SC1106 | Streams | Stream names, list updates, comprehensions and DOM IDs |
| SC1201–SC1203 | Components | Module kinds, render calls, loops and IDs |

Tier describes the evidence a check needs. Confidence describes how often its inference should hold. Resolution describes a particular finding. A high-confidence semantic check can produce an unverifiable result, and a low-confidence syntactic suggestion can count toward a nonzero exit status.

### 7.2 Must-fire and near-miss examples

Each pair assumes the named check runs, the graph includes the relevant callers, and no suppression or baseline hides the result. A near miss concerns only that check. For example, a catchall prevents an unhandled-event finding even when it ignores every event.

**SC0000 Configuration**
- Fires: a LiveView module in the graph loads without readable debug info.
- Near miss: LiveView and the indexed live modules load with debug info.

**SC0001 InvalidSuppression**
- Fires: `# soundcheck:disable-next-line SC999`.
- Near miss: `# soundcheck:disable-next-line SC0101 -- external widget`.

**SC0101 UnhandledEvent**
- Fires: `<button phx-click="sav">` in `PostLive.Index`, which defines `handle_event("save", _, s)`. Message suggests `"save"`.
- Near miss: the same button with `phx-target={@myself}` inside `PostLive.FormComponent`, which handles `"sav"`.

**SC0102 UnusedEventHandler**
- Fires: a literal `"archive"` handler with no other reference to the name in a project where every emitter resolves.
- Near miss: any template in the project has an unresolved `phx-click={@action}`.

**SC0103 UnhandledHookEvent**
- Fires: hook `Chart` calls `this.pushEvent("zoom", {})`; `<div id="c" phx-hook="Chart">` is rendered only by `StatsLive`, which has no `"zoom"` clause.
- Near miss: `this.pushEventTo(this.el, "zoom")` with the element inside a LiveComponent that handles `"zoom"`.

**SC0104 UnhandledAsyncResult**
- Fires: `start_async(socket, :load_stats, fn -> ... end)` with only `handle_async(:load_users, ...)` defined.
- Near miss: `handle_async(name, result, socket)` with a variable name, a catch-all.

**SC0105 FormFieldMismatch**
- Fires: `handle_event("save", %{"user" => %{"email" => e, "name" => n}}, s)` on a form whose resolved fields are `user[email]` only.
- Near miss: a pattern that requires `"_target"` on a `phx-change` handler.

**SC0106 UnhandledServerPushEvent**
- Fires: `push_event(socket, "highlite", %{})` while hooks handle only `"highlight"` and no `phx:highlite` listener exists.
- Near miss: `window.addEventListener("phx:highlite", ...)` in `app.js`.

**SC0107 UnhandledInfoMessage**
- Fires: `Process.send_after(self(), :tick, 1000)` and no `handle_info(:tick, s)` clause.
- Near miss: `handle_info(msg, s)` catch-all present.

**SC0108 EventPayloadMismatch**
- Fires: `<button phx-click="delete">` when every `"delete"` clause requires `"id"`.
- Near miss: add `phx-value-id={post.id}`.

**SC0201 PossiblyUnsetAssign**
- Fires: the template reads `@stats` unguarded; `@stats` is assigned only in `handle_event("refresh", ...)`.
- Near miss: `mount/3` sets `:stats` on every rendering path.

**SC0202 AssignSetOnlyWhenConnected**
- Fires: `if connected?(socket), do: assign(socket, :user, load()), else: socket`, while the template reads `@user`.
- Near miss: the else branch assigns `user: nil`.

**SC0203 UndeclaredComponentAttr**
- Fires: a component with `attr :title, :string` whose template reads `@subtitle`.
- Near miss: the body calls `assigns = assign(assigns, :subtitle, "x")` before `~H`.

**SC0204 OptionalAttrWithoutDefault**
- Fires: `attr :icon, :string` (not required, no default) and the template reads `@icon`.
- Near miss: the template reads `:if={assigns[:icon]}`, or the attr declares `default: nil`.

**SC0205 UnreadAssign**
- Fires: `assign(socket, :page_size, 20)`, never read anywhere.
- Near miss: read via `socket.assigns.page_size` in `handle_event`.

**SC0206 AsyncAssignFieldRead**
- Fires: `@org.name` after `assign_async(socket, :org, fun)`.
- Near miss: `@org.result` reads the wrapper's result field.

**SC0301 BareAssignsInTemplate**
- Fires: `{format_title(assigns)}` in a template.
- Near miss: `{format_title(@title)}`.

**SC0302 AssignsDotAccess**
- Fires: `{assigns.title}` in a template.
- Near miss: `assigns.title` in a function body outside `~H`.

**SC0303 TemplateBoundVariable**
- Fires: `<% total = Enum.sum(@items) %>` followed by `{total}`.
- Near miss: `:for={item <- @items}` binding `item`.

**SC1101 StreamContainerWithoutPhxUpdate**
- Fires: `<ul id="posts"><li :for={{id, p} <- @streams.posts} id={id}>`.
- Near miss: the `<ul>` has `phx-update="stream"`.

**SC1102 StreamChildWithoutId**
- Fires: `<li :for={{_id, p} <- @streams.posts}>` inside a `phx-update="stream"` container.
- Near miss: `<li :for={{id, p} <- @streams.posts} id={id}>`.

**SC1103 StreamConsumedOutsideFor**
- Fires: `{length(@streams.posts)}`.
- Near miss: `:for={{id, p} <- @streams.posts}`.

**SC1104 StreamCandidate**
- Fires: `update(socket, :messages, &(&1 ++ [msg]))` in `handle_info`, with `:for={m <- @messages}`.
- Near miss: `assign(socket, :messages, list_messages())`, a full replacement.

**SC1105 TemporaryAssignCandidate**
- Fires: `assign(s, :log_lines, fetch())` in every writer, rendered once in a `:for`, never read elsewhere.
- Near miss: `handle_event/3` also reads `socket.assigns.log_lines`.

**SC0304 ExpensiveCallInTemplate**
- Fires: `{MyApp.Repo.aggregate(Post, :count)}` in a template.
- Near miss: `{@post_count}`.

**SC1106 UndefinedStream**
- Fires: `@streams.posts` in a module that only initializes `:comments`.
- Near miss: the module also calls `stream(socket, :posts, posts)`.

**SC1201 InvalidLiveComponent**
- Fires: `<.live_component module={Row} />` without an ID.
- Near miss: `<.live_component module={Row} id={@row.id} />` with `Row` a LiveComponent.

**SC1202 InvalidLiveRender**
- Fires: `live_render(@socket, ChildLive)` without an ID.
- Near miss: `live_render(@socket, ChildLive, id: "child")` with a LiveView module.

**SC1203 LiteralLiveComponentIdInLoop**
- Fires: `<.live_component :for={row <- @rows} module={Row} id="row" />`.
- Near miss: `id={row.id}`.

**SC0401 UnscopedLookupByClientParam**
- Fires: `MyApp.Repo.get!(Post, id)` using an event parameter in a clause that never checks scope.
- Near miss: `Blog.get_post!(socket.assigns.current_scope, id)`.

**SC0402 LiveRouteWithoutAuthHook**
- Fires: with `auth_hooks: [MyAppWeb.UserAuth]`, neither the settings view nor its session runs an auth hook.
- Near miss: the session runs `MyAppWeb.UserAuth` with an argument whose clause can halt the mount.

**SC0501 UnguardedSubscribe**
- Fires: `Phoenix.PubSub.subscribe(MyApp.PubSub, "posts")` directly in `mount/3`.
- Near miss: the call inside `if connected?(socket) do ... end`.

**SC0502 ExpensiveMountWork**
- Fires: `MyApp.Repo.all(Post)` directly in `mount/3` on both paths.
- Near miss: the query runs inside the function given to `assign_async`.

**SC0503 UndefinedMountHook**
- Fires: `on_mount {Auth, :admin}` when `Auth.on_mount/4` only accepts `:user`.
- Near miss: the module also accepts `:admin`.

**SC0601 SubscribedWithoutHandleInfo**
- Fires: a LiveView subscribes in `mount` and defines no `handle_info/2`.
- Near miss: it defines any `handle_info/2`.

**SC0602 BlockingCallInHandler**
- Fires: `Process.sleep(500)` in `handle_event`.
- Near miss: `Process.send_after(self(), :retry, 500)`.

**SC0603 CrashingMatchInCallback**
- Fires: `{:ok, post} = Blog.update_post(post, params)` inside `handle_event/3`.
- Near miss: a `case` handles both success and error.

**SC0604 LiveViewCallbackInComponent**
- Fires: `handle_info/2` in a LiveComponent.
- Near miss: the parent LiveView implements the callback.

**SC0605 InvalidSendUpdate**
- Fires: `send_update(Row, status: :ready)` without an ID.
- Near miss: `send_update(Row, id: row.id, status: :ready)` with `Row` a LiveComponent.

**SC0701 PatchToForeignLiveView**
- Fires: `push_patch(socket, to: ~p"/users/#{id}")` from `PostLive.Index`, where `/users/:id` routes to `UserLive.Show`.
- Near miss: `push_patch(socket, to: ~p"/posts/#{id}/edit")`, which routes to `PostLive.Index :edit`.
- Near miss: `push_patch(socket, to: ~p"/contacts")` from `ContactsLive`, where `/contacts` routes to `ContactsPageLive` and that LiveView names `ContactsLive` and runs its callbacks.
- Unverifiable: `push_patch(socket, to: ~p"/users")` from `ContactsLive`, which no live route renders, where `/users` routes to `UserLive.Index`.

**SC0702 NavigateAcrossLiveSession**
- Fires: `<.link navigate={~p"/admin"}>` from `:default` to `:admin` session.
- Near miss: `navigate` within the same session.

**SC0703 PatchWithoutHandleParams**
- Fires: a patch back to the current routed view with no `handle_params/3`.
- Near miss: that view exports `handle_params/3`.

**SC0801 FormForChangeset**
- Fires: `<.form for={@changeset}>`.
- Near miss: `<.form for={@form}>` with `assign(s, :form, to_form(cs))`.

**SC0802 ChangeWithoutDebounce**
- Fires: `<.input field={@form[:q]} type="search">` in a `phx-change` form with no debounce.
- Near miss: `phx-debounce="300"` on the input.

**SC0803 FormWithoutRecovery**
- Fires: `<form phx-submit="save">` without an ID or a change event.
- Near miss: `<form id="edit" phx-submit="save" phx-change="validate">`.
- `phx-auto-recover="restore"` replaces neither attribute.

**SC0804 UndefinedUpload**
- Fires: `@uploads.avatar` in a module that allows only `:cover`.
- Near miss: it also calls `allow_upload(socket, :avatar, accept: ~w(.png))`.

**SC0901 ClickOnNonInteractiveElement**
- Fires: `<div phx-click="open">`.
- Near miss: `<div phx-click="open" role="button" tabindex="0" phx-keydown="open" phx-key="Enter">`.

**SC1001 UndefinedHook**
- Fires: `phx-hook="InfiniteScrol"` while the LiveSocket registers `{InfiniteScroll}`, a closed set. The message suggests `"InfiniteScroll"`.
- Near miss: the registration spreads an unresolved `...ExternalHooks`, so the set is open and the finding is unverifiable.

**SC1002 UnusedHook**
- Fires: `Hooks.Legacy = {...}` registered, never referenced.
- Near miss: a template contains `phx-hook={@hook_name}`.

**SC1003 HookWithoutId**
- Fires: `<div phx-hook="Chart"></div>`.
- Near miss: `<div id="chart" phx-hook="Chart"></div>`.

### 7.3 Where framework checks stop

Phoenix can warn about missing required attrs and unknown attrs or slots at a literal call site. SC0203 and SC0204 look in the other direction: does the function body read something the declaration does not guarantee? An optional attr without a default can pass call-site validation and still raise inside the component.

LiveView also diagnoses invalid `phx-update` values and some uses of caller variables. Soundcheck focuses on the relationship between the container and the stream generator, and on variables bound inside templates. SC1003 explicitly checks hook IDs, but skips spreads and component calls. It does not trace a hook through arbitrary `{@rest}` forwarding.

## 8. Configuration

`Config.read/2` evaluates `.credo.exs` and selects the configuration named `default` unless the caller supplies another name. This is executable project code. The baseline reader deliberately handles its `.exs` file differently (section 9.6).

### 8.1 Plugin parameters and source scope

The plugin entry in `.credo.exs` can define project roots, for example:

```elixir
%{
  name: "default",
  plugins: [{Soundcheck, [paths: ["src/**/*.ex"], js_paths: ["assets/vendor/hooks"]]}]
}
```

| Input | `mix credo` | `mix soundcheck` |
|---|---|---|
| Elixir | Credo's `files`, minus `graph_excluded_paths` (test directories by default) | Repeated `--path` globs replace `paths`. The defaults are `{lib,web}/**/*.ex` and `apps/*/{lib,web}/**/*.ex`. |
| JavaScript | `js_paths`, default `["assets/js"]` | Repeated `--js-path` directories replace `js_paths`, with the same default. |
| HEEx | Inline sigils and files the indexed modules reference | Same discovery rules as Credo |

The standalone task rejects `paths: []`, any explicit Elixir glob that matches nothing and any explicit JS root without a matching regular file. The defaults need not all exist. `js_paths: []` turns off directory scanning. Unknown options, stray arguments and missing explicitly requested configurations also stop the task.

A check's `excluded_paths` hides issues without removing input. Under Credo it defaults to the test directories. `mix soundcheck` defaults it to `[]` and honors only an explicit setting in `.credo.exs`, because explicit `--path` globs and custom roots under `test/` report there. Regexes and relative string entries match the reported file (the anchor's, or the primary file for JavaScript-only findings) relative to the working directory, whether a glob or JavaScript root named it relatively or absolutely; an absolute string entry matches the absolute path. Relative entries never see the absolute path, so `"test"` cannot hide every file of a project checked out under a `test` directory. `graph_excluded_paths` stays Credo-only: the standalone scope comes from `paths`. By contrast, `graph_excluded_paths` keeps files out of the graph entirely. For example, a test LiveView that renders a shared component can change the list of event receivers even if the check hides all issues in that test file.

Consider an umbrella with a shared component in `apps/ui/lib`, views in `apps/shop/lib` and a socket under `apps/shop/assets/js`. The default Elixir globs cover both apps. The default JS root does not cover the nested socket. Set `js_paths: ["apps/shop/assets/js"]` in the plugin entry. Both entry points can now see that registry, including during baseline generation.

The same distinction applies to custom Elixir layouts. For `src` alongside `lib`, configure both roots under `paths` for the standalone task and include both in Credo's `files`. Replacing a default glob means taking responsibility for every root it used to cover.

### 8.2 Per-check parameters

```elixir
%{
  configs: [
    %{
      name: "default",
      plugins: [{Soundcheck, [js_paths: ["assets/js", "assets/admin"]]}],
      checks: %{
        extra: [
          {Soundcheck.Check.Warning.UnhandledEvent,
           [ignore_events: [~r/^analytics-/], strict: true]},
          {Soundcheck.Check.Warning.EventPayloadMismatch, [metadata_keys: ["pageX"]]}
        ]
      }
    }
  ]
}
```

`Config` recognizes a list of checks or the `enabled`, `extra` and `disabled` groups. It maps each entry that names a rule's Credo check to the rule through `Rules.from_credo_check/1` and ignores other checks. `Plan` adds explicitly enabled rules to the default set and removes disabled ones. A `{Check, false}` entry disables the check. It supplies no parameter overrides if a CLI option later selects that check.

| Standalone invocation | Selection |
|---|---|
| `mix soundcheck` | Defaults with configuration changes |
| `mix soundcheck --all` | All registered checks, including disabled ones |
| `mix soundcheck --only SC0101,SC0108` | Exactly those IDs, even with `--all` |
| `mix soundcheck --config-name ci` | Defaults with changes from the named configuration |

Selection and parameter resolution are independent. With the configuration above, `--only SC0101` still ignores analytics events and includes unverifiable SC0101 findings. It need not compute links for unrelated checks. Credo can separately filter by category, priority and file.

### 8.3 Differences between the entry points

Both entry points resolve a check's params with `Rule.Config.resolve/3` and filter findings with `Reporting.report/2`. They differ on purpose in the following:

| Concern | `mix credo` | `mix soundcheck` |
|---|---|---|
| Check selection | Credo's config, `--checks`, `--ignore`, categories, priorities | `Plan`: defaults with config changes, `--all`, `--only` |
| Strict mode | Each check's `strict`; Credo's `--strict` only changes Credo's priority filter | `--strict` enables it for every check; without it each check keeps its setting |
| Elixir scope | Credo's `files`, minus `graph_excluded_paths` | `paths` or `--path`; `graph_excluded_paths` does not apply |
| Default `excluded_paths` | `[~r"/test/", "test"]` | `[]` |
| Report narrowing | Issues only for the files Credo hands the check (`files`, `mix credo PATH`, `diff`) | Every finding in the analyzed scope |
| Output | One issue per finding at its anchor; JavaScript-only findings without a line | Every location, in text, JSON or SARIF |
| Baseline | Reads `.soundcheck_baseline.exs` | Chooses, skips or writes the file |
| Skipped files | Credo handles Elixir files that do not parse; unreadable HEEx and JavaScript go unreported | Named, with exit status 2 |

A baseline matches in both only when the two Elixir scopes agree. `test/integration/parity_test.exs` checks that, with aligned scopes, both report the same findings with the same fingerprints.

### 8.4 How parameters affect the analysis

The [parameter reference](../README.md#check-specific-parameters) gives the defaults. The point at which a parameter acts determines what an override can change:

| Parameter family | Examples | Effect |
|---|---|---|
| Match names | `ignore_events`, `ignore_assigns`, `ignore_sessions` | Exempt names from one check |
| Supply missing facts | `metadata_keys`, `assume_set`, `implicit_assigns`, `external_hooks` | Account for conventions outside the source graph |
| Identify project APIs | `subscribe_functions`, `expensive_modules`, `blocking_functions` | Classify calls by module or function |
| Recognize policy | `repo_modules`, `lookup_functions`, `scope_assigns`, `authorizers`, `auth_hooks`, `public_paths` | Define which operations and guards the security checks recognize |
| Classify HTML | `input_types`, `non_interactive_tags` | Change which elements a check examines |
| Filter output | `excluded_paths`, `strict` | Control reporting; SC0001 also uses strictness to require a reason |

String path exclusions match whole segments or file paths. `"test"` matches `test/views.ex` but not `contest/views.ex`. Regexes see the filename. A check-specific name filter operates on names instead: `~r/^analytics-/` matches an event prefix regardless of where the event occurs.

## 9. Diagnostics and output

### 9.1 Internal diagnostic

The [diagnostic](../lib/soundcheck/diagnostic.ex) carries evidence independently of the output format:

```elixir
%Soundcheck.Diagnostic{
  rule: Soundcheck.Rules.Events.UnhandledEvent,
  id: "SC0101",
  message: message,
  primary: event_span,
  anchor: owner_span,
  related: [{receiver_span, "Receiving LiveView"}],
  resolution: :resolved,
  confidence: :high,
  suggestion: ~s(Did you mean "save"?),
  fingerprint: nil
}
```

`Diagnostic.new/4` takes the rule ID and confidence from the check. The anchor defaults to the primary span. The constructor rejects unknown fields and invalid reasons in `{:unverifiable, reason}`. The reason is part of the public output: a typo would otherwise look like a new case to consumers.

`Diagnostic.normalize/1` orders by anchor, removes duplicates ignoring the anchor and sorts by primary location. Two embeddings of a file can produce the same defect with different anchors. The lowest anchor wins. If the message or related locations differ, those findings are still distinct.

`Rule.run/4` normalizes diagnostics and hides unverifiable findings unless the check enables `strict` or the standalone task receives `--strict`. Credo's own `--strict` controls Credo's reporting. It does not set Soundcheck's check parameter.

### 9.2 Credo issue format

Credo expects one issue location. The adapter anchors file-template findings in Elixir and includes the template location in the message. For JavaScript-only findings without an anchor, it uses the JS filename and puts the position in the message so Credo never tries to read a line it did not parse. The standalone [renderers](../lib/soundcheck/output) can show primary and related locations directly in text, JSON or SARIF.

| Primary | Credo projection |
|---|---|
| Inline sigil | Usually the exact line and column in the Elixir file |
| File template | The owner's Elixir anchor, with the actual template position at the front of the message |
| Anchorless JS | Relative JS filename, no line or column, primary position in the message |

The adapter buckets by expanded anchor filename so absolute graph paths can meet relative Credo paths. It uses one of the supplied source files to create `IssueMeta` for unanchored issues, then replaces the filename. With no source files there is no metadata to build from, and `run_on_all/4` returns immediately.

`Credo.Check.format_issue/3` receives the exact position and a no-trigger sentinel to prevent column inference. The adapter replaces the sentinel with `nil` for formatters that stringify the trigger. It appends the rule ID in parentheses and preserves the full diagnostic in `issue.meta[:soundcheck]`.

### 9.3 Standalone rendering and exit status

The text renderer reads each referenced file once to display source around the primary and related spans. For example:

```text
SC0101 warning: `phx-click="sav"` has no matching `handle_event/3` clause in `MyAppWeb.PostLive`.
  --> lib/my_app_web/live/post_live.ex:14:23
   |
14 |     <button phx-click="sav">Save</button>
   |                       ^^^
   = help: Did you mean "save"?
```

Styled output uses ANSI colors and a terminal hyperlink from the rule ID to HexDocs. `--output FILE` and `NO_COLOR` turn off automatic styling. `--color` and `--no-color` override the choice.

`--format json` produces an array. Each object contains `id`, `check`, `message`, `suggestion`, `confidence`, `resolution`, `location` and `related`. Each location has `file`, `line`, `column`, `end_line` and `end_column`. Related locations add a label. Resolution strings include the reason, for example `"unverifiable: css_selector"`.

For a normal report, `mix soundcheck` names skipped files and uses these exit codes, in order of precedence:

| Status | Condition |
|---|---|
| 2 | The run skipped unparsable Elixir or unreadable Elixir, template or JavaScript files, even if it also found issues. |
| 1 | At least one reported finding is not unverifiable. |
| 0 | No findings remain, or all reported findings are unverifiable. |

A consumer that reads only the JSON array can miss an incomplete run. Check the process status too. An expression the HEEx parser recovered from is different from an unreadable file. The former can contribute useful partial facts without appearing in the skipped-file list.

### 9.4 SARIF

`--format sarif` emits SARIF 2.1.0 with one run. `Output.Encoder` supplies indentation for both structured formats and delegates string escaping and scalar encoding to Elixir's `JSON` module.

| SARIF field | Source |
|---|---|
| `tool.driver.rules` | Selected checks, including those with no findings |
| `fullDescription`, `helpUri` | Credo explanation and check documentation URL |
| Rule `properties` | Confidence and tier |
| `columnKind` | `unicodeCodePoints` |
| `locations` | Primary span in its actual file |
| `relatedLocations` | Labeled spans numbered from 1 |
| `level` | `note` for unverifiable findings, `warning` otherwise |
| Result `properties` | Confidence and resolution |

The message includes any suggestion. The renderer does not export baseline fingerprints, executable fixes or code flows. A related location connects evidence to the finding without claiming to describe a runtime trace.

### 9.5 Suppression comments

`Reporting.report/2` applies `soundcheck:disable-line`, `disable-next-line` and `disable-file` at the primary or anchor location before comparing fingerprints. A fingerprint includes the rule ID, relative file, message and ordinal among identical findings in that file. Inserting unrelated lines leaves it unchanged. Suppressing one identical finding can change the others' ordinals, which is why suppression comes first.

```elixir
# soundcheck:disable-next-line SC0107 -- the parent application installs a handler
```

```heex
<%!-- soundcheck:disable-next-line UnhandledEvent -- external widget --%>
<div phx-click="external-event"></div>
```

```javascript
// soundcheck:disable-file SC1002 -- hooks for another application
```

Selectors accept an ID, a family such as `SC01xx` or the short check name. Each `x` matches one digit. Spaces or commas separate multiple selectors. SC0001 catches missing or unknown selectors and uses `Soundcheck.Rules.former_ids/0` to suggest replacements for former IDs and wildcards. Strict mode also requires a reason. Under Credo, `Once` shares the parsed directives for a file across checks.

### 9.6 Baseline

The baseline represents accepted debt. Every run still analyzes the files. A missing baseline means no accepted findings. A malformed baseline raises rather than silently hiding or reintroducing issues.

1. Order remaining findings by primary file and position.
2. Count earlier occurrences of the same `{id, relative_file, message}`. The first ordinal is zero.
3. Join the ID, relative path, message and decimal ordinal with NUL bytes. Hash with SHA-256 and keep the first 16 lowercase hexadecimal characters.
4. Compare fingerprints with the loaded set, or serialize unique sorted `{id, relative_file, fingerprint}` tuples when writing.

`Reporting.report/2` fingerprints every finding after suppression and before `excluded_paths` hides any. The writer records the visible findings with those fingerprints, so an exclusion never shifts the ordinals of the findings that stay, and Credo, which fingerprints the same way, matches them.

Suppose a file has two identical warnings at lines 10 and 30. Moving both down five lines preserves ordinals 0 and 1. Removing the first leaves the second with ordinal 0. Changing the message or moving the file changes the hash input even if the line stays the same.

`--write-baseline` refuses **both `--path` and `--js-path`**, even if an override happens to cover the whole project. Configure `paths` and `js_paths` in `.credo.exs` for a nonstandard project. Omitting a caller or hook can change findings in files that remain. For the same reason, skipped files abort a write and leave the old baseline intact.

The writer analyzes without filtering against the old baseline. It replaces entries for the checks that ran and keeps entries for other checks, so `--only` can refresh a subset of rules. `Baseline` reads the sorted tuples in `.soundcheck_baseline.exs` without evaluating the file. `--baseline` selects another file and `--no-baseline` bypasses filtering.

For example, `mix soundcheck --only SC0101 --write-baseline` can remove stale SC0101 entries while preserving SC0202. `mix soundcheck --path 'lib/live/**/*.ex' --write-baseline` cannot do the same safely: the glob may have left out the router or a shared component. A successful write exits with status 0 even when it records findings.

## 10. Installation and developer experience

### 10.1 Igniter installer

`Mix.Tasks.Soundcheck.Install` exists when Igniter is available. `mix igniter.install soundcheck` adds the dependency for development and test with `runtime: false`, creates or updates `.credo.exs` and adds a lint alias if none exists.

The installer navigates literal configuration syntax. If it cannot navigate `configs`, it warns and shows how to add the plugin manually. Evaluating an expression to read the resulting config and safely rewriting that expression are different problems. The standalone reader can accept a configuration the installer cannot edit.

### 10.2 Mix alias

```elixir
defp aliases do
  [lint: ["compile", "credo --strict"]]
end
```

The host project owns compilation. Credo can run against an old build, so the alias compiles before linting. The installer leaves an existing `lint` alias alone. Check its order when integrating Soundcheck. `mix soundcheck` already requests compilation unless given `--no-compile`.

### 10.3 Per-rule documentation

Each check keeps its explanation beside its implementation. `mix credo explain <file>:<line>` uses that explanation. SARIF reuses it for the rule description. The README generator uses the shorter summary, so changing only the detailed example need not change the table.

When extending a check, update the failing example and a neighboring case that should remain silent. If the change introduces a new reason for uncertainty, update the allowed reasons in `Diagnostic` and check how each renderer exposes it.

### 10.4 Usage rules

[usage-rules.md](../usage-rules.md) gives coding assistants the project setup, compile order and conventions for using Soundcheck in a host application. It does not configure a run. The plugin entry and check parameters in the host's Credo file do that.

## 11. Testing strategy

`mix test` exercises source parsing, compiled fixtures, checks and the entry points. The [HEEx differential test](../test/soundcheck/heex/differential_test.exs) compares normalized trees with LiveView's private parser. It compares positions for files and heredocs, and structure alone for single-line sigils. Set `SOUNDCHECK_DIFF_PATHS` to colon-separated directories to include other applications. CI runs the suite on Elixir 1.18 and 1.20. `mix lint` also checks that the README table matches the registered checks.

### 11.1 Parser agreement

The differential test asks whether the two parsers agree on valid inputs. Recovery tests ask what Soundcheck can retain from invalid ones. Requiring agreement on invalid input would force the linter to give up as early as the compiler.

```sh
mix test test/soundcheck/heex
SOUNDCHECK_DIFF_PATHS=../shop/lib:../admin/lib mix test test/soundcheck/heex/differential_test.exs
```

When investigating a mismatch, first compare the normalized node kinds, order and text. Then check whether a position differs in file mode, heredoc mode or both. A mismatch confined to heredocs points toward indentation or raw delimiter mapping. A mismatch after a non-ASCII character can distinguish byte counting from column counting.

### 11.2 Source and compiled fixtures

The [test support directory](../test/support) includes fixtures and helpers for checks and HEEx. Mix compiles test support in the test environment. This matters for the BEAM reader: an AST passed directly to a check cannot exercise the backend or show how a macro expands.

| Change | Useful control |
|---|---|
| Handler expansion | A clause injected by `use` alongside a literal source clause |
| Hook traversal | A mutually recursive helper pair reached from either direction |
| Component metadata | A missing export, valid attrs, malformed entries and an improper list tail |
| Render index | Two callers of one component with different targets |
| Assign analysis | A redirect on one branch versus returning the socket unchanged |
| Baseline | Two identical findings with only the first suppressed |

### 11.3 Entry points and shared state

The [plugin integration test](../test/integration/plugin_test.exs) exercises Credo's pipeline. [Mix task tests](../test/mix) cover the standalone interface. The two paths meet at `Rule`, but a test of `analyze/3` alone cannot catch a missing JS filename, a stale cache, or a baseline write that accepted a partial graph.

The [Once tests](../test/soundcheck/once_test.exs) cover coordination apart from analysis. The important distinction is between waiting on the same key and making progress on a different one. A cache that serializes every computation can produce correct answers and still defeat Credo's parallelism.

### 11.4 Repository checks

```sh
mix test --cover
mix lint
```

The repository's own lint alias in [mix.exs](../mix.exs) differs from the minimal alias the installer offers host applications. Keep the generated catalog in sync when adding or moving a check. Test the adapter as well as the rule when changing shared reporting behavior.

## 12. Performance and measurement

The [local benchmarks](../bench/README.md) compile a generated LiveView application. `task bench` measures the runner, individual stages, checks and Credo. The warm runner keeps in-memory BEAM results between iterations in the same VM. It does not measure reuse across CLI invocations. CI enforces no benchmark budget.

### 12.1 What the jobs measure

| Group | Timed work | Interpretation |
|---|---|---|
| `e2e` | `Runner.run/1` with every check | Cold clears the Soundcheck cache. Warm can reuse BEAM facts. Both rebuild source facts. |
| `stages` | Individual stages such as parsing, indexing and extraction | Isolates the cost of a front-end change |
| `checks` | One `analyze/3` on a prebuilt graph and links | Excludes graph construction and adapter work |
| `credo` | In-process Credo with Soundcheck checks and no built-in checks | Includes plugin overhead. Without Credo strict mode, low-priority checks can drop out. |

The generated sizes contain 20, 100 and 400 LiveViews. The generator seeds each size and introduces violations so checks exercise their diagnostic paths. A corpus fingerprint prevents comparison with different inputs. Adding a check still changes the amount of work in the all-check run.

### 12.2 Comparing revisions

```sh
task bench -- --save main
# Switch to the revision under test, keeping the job and size filters the same.
task bench -- --compare main
```

Record the Elixir and OTP versions and scheduler count. Graph building uses parallel tasks, so changing the number of schedulers can change the result. Benchee's calling-process memory figures omit work done by spawned tasks. The Credo job runs in another process, so those figures cannot describe its memory use.

Cold here means only that Soundcheck cleared its own entries. The VM already loaded modules and the operating system may have cached files. Neither timing measures starting Mix, compiling the application or reading a persistent analysis cache.

### 12.3 Where sharing pays off

- Indexing a module once avoids repeated scans for each template call. Grouping embeds by path avoids parsing the same bytes for each owner.
- A link has a construction cost even if a check never uses it. `needs` keeps a syntactic run from paying for every semantic query.
- Storing the graph once matters when many Credo tasks read it. Using compact call-site references also matters when the same template appears many times inside a link.
- Handler scans can dominate when many emitters point at one module. Memoizing the expanded facts and completed reachability answers separates the cost of reading the module from the number of callers.

## 13. Under consideration

These ideas have no release commitment:

- Disk caching could reuse source facts by content hash and compiled facts by module digest. A `--no-cache` option could bypass it. Today `mix soundcheck` rejects `--no-cache` as an unknown option.
- Autofix could use diagnostic spans to propose edits and validate them by parsing again. Soundcheck currently offers suggestions only. Neither `--fix` nor `--unsafe-fixes` exists.
- Interprocedural taint analysis could follow client input through helpers to database calls. SC0401 currently checks individual clauses.

### 13.1 Reuse across runs

A disk cache would need to distinguish reusable per-file facts from relationships that depend on the rest of the project. For example, changing a router can change the applicable mount hooks without changing a single template. Reusing an unchanged template tree could be valid while reusing its old receiver analysis would be wrong.

Any proposal would need to handle deleted files, changes to parser or compiler versions, stale BEAMs and changes to configured roots. A useful comparison would time separate CLI invocations against the same checkout and verify that removing a caller produces the same diagnostics as a fresh run. The warm benchmark in section 12 cannot answer that question.

### 13.2 Source edits

An editing design would need to distinguish a spelling suggestion from a behavior-preserving change. Renaming `"sav"` to `"save"` could invoke a different handler. Adding a debounce changes timing. Neither follows safely from the existence of a finding.

Possible safeguards include translating inline HEEx spans back to raw source, rejecting overlapping edits, preserving comments, parsing the changed files and rerunning the affected checks. See Q8 for the alternatives. These are design constraints, not capabilities of the current renderers.

### 13.3 Following client input through helpers

An extended SC0401 could describe which arguments of a helper reach a lookup and which carry scope. It would have to handle recursion, external code and different arguments at different call sites. Seeing a scoped call once cannot justify treating all calls to that helper as scoped.

## 14. Risks and mitigations

| Risk | Current mitigation | Remaining limit |
|---|---|---|
| Private parser changes | Independent parser, differential tests and recovery cases | The fixture corpus cannot cover every grammar change. |
| Private metadata changes | Validate shapes at introspection boundaries | An unsupported shape can remove evidence from a check. |
| Missing or stale build | Compile first, report unavailable live modules with SC0000 | An old but readable BEAM can disagree with current source. |
| Incomplete input | Validate explicit roots and reject baseline writes on skipped files | A valid glob can still omit part of the application. |
| Dynamic event wiring | Track explicit reasons for uncertainty | Strict mode cannot recover checks that skip open inputs entirely. |
| Hidden authorization | Keep policy checks opt-in and configurable | Recognizing a scope access cannot establish enforcement. |
| Stale shared state | Clear at execution boundaries and monitor claimants | A direct long-lived caller must manage the run boundary. |
| Repeated graph copies | Share immutable data and resolve stored references locally | Publishing and erasing large persistent terms still costs VM work. |
| Baseline churn | Ignore line numbers and count repeated messages | Renames, message changes and ordinal changes can alter fingerprints. |

## 15. Decisions log

### Q1. Shared graph under Credo's execution model

**Choice:** build source facts before Credo starts check tasks. Publish one graph, compute links on demand and share smaller per-module results. Run a project-wide check once through `run_on_all_source_files/3`. Credo has already selected eligible files at this point. The adapter projects the results back to those files.

**Alternatives:**

- Storing the graph itself in ETS copies it into each reader. Earlier measurements on the benchmark corpus put in-process Credo at 1.17 to 1.58 times the runtime with that arrangement. Those figures motivated the switch; they are historical observations, not a performance target.
- A graph server would serialize queries and copy the replies. The current server coordinates misses while callers compute unrelated values concurrently.
- Running the analysis from each `run/2` would require deduplicating whole-rule work and maintaining buckets across calls. Credo's whole-project callback already supplies the right boundary.
- Putting everything in execution assigns would leave callers of `run/2` without a way to retrieve the graph. The execution carries a summary instead.

### Q2. HEEx parser strategy

**Choice:** own an error-tolerant parser and compare it with LiveView in tests. The linter needs locations inside attributes, source for expressions that failed to parse and access to siblings after an error.

LiveView's private tokenizer moved from `Phoenix.LiveView.Tokenizer` in 1.1 to `Phoenix.LiveView.TagEngine.Tokenizer` in 1.2. Depending on it directly would couple the linter to private names and fail-fast behavior. Vendoring it would still require maintaining recovery and synchronizing syntax changes. Compiled `render/1` provides useful captures but cannot recreate the original markup and spans.

### Q3. Multi-location diagnostics in Credo

**Choice:** preserve one diagnostic and project one Credo issue. Prefer an Elixir anchor when available. Keep the primary location in the message when the files differ. Use the JS filename without a line for a purely JS finding.

Giving Credo a line in a file it never parsed can break verbose source lookup. Emitting separate issues for the sender and receiver would count one defect twice and distort `credo diff`. Dropping file-template findings would remove the very cross-file contracts that justify the graph. Standalone output keeps all related spans without those constraints.

### Q4. `debug_info` reliability

**Choice:** use expanded definitions for callback patterns. Source remains useful for positions and syntax, but it cannot prove that no macro injected another clause. When debug info is missing, the affected check must handle the lack of evidence rather than trusting an incomplete list of source heads.

Projects can disable debug info with `elixirc_options: [debug_info: false]` or `@compile {:debug_info, false}`. A chunk may still exist but carry no usable definitions. The decoder checks the backend result. Checking only that the module loads or the chunk exists would miss this case.

A compiler tracer would require the project to recompile under Soundcheck's control. It would also report calls without supplying every clause pattern. Reading existing object code supports the normal compile-then-lint workflow and `--no-compile`.

### Q5. Event target resolution

**Choice:** resolve the event name and target along render paths. Separate the evidence for reaching a receiver from the evidence for a missing callback. A definite receiver can still have an open handler set. A closed handler set says nothing about whether a guarded button renders.

Matching a selector to a single literal ID in source is tempting. A loop may render that ID several times, a component may forward it and JavaScript may change the DOM. Treating a selector as a parent-view target would report valid component events as missing. Section 6.1.2 describes the narrower cases Soundcheck resolves.

### Q6. Version support

Supported versions: Elixir 1.18 or later, Phoenix 1.7 and 1.8, LiveView 1.1 and 1.2, and Credo 1.7.

The linter runs in the host VM. Elixir 1.18 supplies `JSON`, so the renderers need no separate JSON dependency. `Elixir.Scope` uses the alias operations in `Macro.Env`. Phoenix and LiveView come from the host application; Soundcheck uses LiveView as a test dependency in this repository.

The implementation probes capabilities and validates returned data. A version string alone cannot tell whether a particular module exports `__components__/0`, whether its attrs have the expected shape or whether the compiler retained debug information. The supported versions describe the intended host range, not a promise that CI exercises every combination.

### Q7. Incremental analysis for the LSP

**Choice:** editors can use Credo's existing integrations. Soundcheck has no language server and rebuilds source facts for each run. The cache in section 5.5 avoids repeating work within that run.

Tracking every read, maintaining concurrent graph generations and selectively relinking callers would add invalidation rules for each analysis. The current command and plugin do not need per-keystroke updates. Reusing parsed facts across invocations is a separate question under consideration in section 13.1.

### Q8. Autofix mechanism

**Current decision:** report suggestions and leave the edit to the developer. A span identifies where the evidence lies. It does not guarantee that replacing those bytes is correct. In particular, a forwarded event can have a definition in one file and several independent callers elsewhere.

**Alternatives under consideration:** an explicit standalone editing pass could use syntax-aware patches for Elixir and source ranges for HEEx. A change inside `~H` would need the offset mapping in section 4.2. Applying a batch would require conflict handling and validation against the project's parser and formatter. A second analysis could then check whether the edit introduced a new finding.

Automatically changing event names during `mix format` would give formatting an unexpected effect on application behavior. Plain string replacement could also touch comments or unrelated handlers. Neither approach follows from the current diagnostic model. Credo issues and SARIF results carry suggestions as text only.
