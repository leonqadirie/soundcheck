[
  layers: [
    plugin: "Soundcheck",
    registry: "Soundcheck.Checks",
    config: "Soundcheck.Config",
    application: "Soundcheck.Application",
    cache: ["Soundcheck.Cache", "Soundcheck.Once"],
    orchestration: [
      "Soundcheck.Credo.*",
      "Soundcheck.Check",
      "Soundcheck.Rule",
      "Soundcheck.Rule.Config"
    ],
    graph: [
      "Soundcheck.Graph",
      "Soundcheck.Graph.Input",
      "Soundcheck.Graph.JS",
      "Soundcheck.Graph.LiveHosts",
      "Soundcheck.Graph.Load",
      "Soundcheck.Graph.RenderIndex",
      "Soundcheck.Graph.RouteHooks",
      "Soundcheck.Graph.Links",
      "Soundcheck.Graph.Templates"
    ],
    linker: ["Soundcheck.Graph.Linker", "Soundcheck.Graph.Current"],
    runner: ["Soundcheck.Runner", "Soundcheck.Runner.*", "Soundcheck.Plan"],
    output: "Soundcheck.Output.*",
    checks: "Soundcheck.Check.*",
    filters: [
      "Soundcheck.PathFilter",
      "Soundcheck.NameFilter",
      "Soundcheck.Suppression",
      "Soundcheck.Suppression.*",
      "Soundcheck.Baseline",
      "Soundcheck.Reporting"
    ],
    model: [
      "Soundcheck.Route",
      "Soundcheck.Span",
      "Soundcheck.LineIndex",
      "Soundcheck.Columns",
      "Soundcheck.Diagnostic"
    ],
    heex: "Soundcheck.Heex.*",
    elixir_front: "Soundcheck.Elixir.*",
    beam: "Soundcheck.Beam.*",
    js: "Soundcheck.JS.*",
    analysis: "Soundcheck.Analysis.*",
    mix_tasks: "Mix.Tasks.*"
  ],
  calls: [
    forbidden: [
      # Keep private API probes in the Beam layer so callers can rely on its
      # shape checks.
      {"Soundcheck.*",
       [
         "Code.ensure_loaded*",
         "Code.ensure_compiled*",
         ":code.get_object_code",
         ":beam_lib.*"
       ], except: ["Soundcheck.Beam.*"]},
      # Only the config reader evaluates project source: Credo treats
      # `.credo.exs` as executable configuration.
      {"Soundcheck.*", ["Code.eval_*", "Code.compile_*", "Code.require_file"],
       except: ["Soundcheck.Config"]},
      # Creating atoms from arbitrary input can exhaust the atom table. The
      # graph mirrors `embed_templates`: compilation creates the same
      # function names, one per embedded template and suffix.
      {"Soundcheck.*",
       [
         "String.to_atom",
         "List.to_atom",
         ":erlang.binary_to_atom",
         ":erlang.list_to_atom"
       ], except: ["Soundcheck.Graph.Templates"]},
      # Route link construction through Graph.Linker so checks never read
      # stored identifiers in place of graph entries.
      {"Soundcheck.*",
       [
         "Soundcheck.Graph.Linker.compute",
         "Soundcheck.Graph.Linker.resolve",
         "Soundcheck.Graph.Linker.resolve_into"
       ], except: ["Soundcheck.Graph.Linker", "Soundcheck.Graph.Current"]},
      {"Soundcheck.*",
       [
         "Soundcheck.Analysis.Components.render_index",
         "Soundcheck.Analysis.Components.resolve_index",
         "Soundcheck.Analysis.LiveModules.kinds",
         "Soundcheck.Analysis.LiveModules.entries"
       ], except: ["Soundcheck.Graph.Linker"]},
      {"Soundcheck.*", ["System.cmd", "System.shell", "Port.open", ":os.cmd"]},
      # Keep shared run state in the cache. Only the cache may manage ETS
      # and persistent terms.
      {"Soundcheck.*",
       [":ets.*", ":persistent_term.*", "Process.put", "Process.get", "Process.delete"],
       except: ["Soundcheck.Cache", "Soundcheck.Once"]},
      # Checks return diagnostics. Keep Credo calls in the integration
      # layer.
      {"Soundcheck.*", ["Credo.*"],
       except: ["Soundcheck", "Soundcheck.Check", "Soundcheck.Credo.*"]}
    ]
  ],
  boundaries: [
    # Give checks and analyses parsed facts so they need no lexer or parser
    # internals.
    internal: [
      "Soundcheck.Heex.Lexer",
      "Soundcheck.Heex.Expr",
      "Soundcheck.Heex.Parser",
      "Soundcheck.Heex.OffsetMap",
      "Soundcheck.JS.Lexer",
      "Soundcheck.JS.Tokens",
      "Soundcheck.Elixir.Names",
      "Soundcheck.Elixir.Sigils",
      # Checks read Phoenix declarations from ModuleIndex entries, not by
      # re-running the extractors. Scope and EmbedTemplates stay public:
      # checks expand aliases and Graph.Templates matches the struct.
      "Soundcheck.Elixir.Phoenix.Component",
      "Soundcheck.Elixir.Phoenix.Hook",
      "Soundcheck.Elixir.Phoenix.Kind",
      "Soundcheck.Elixir.Phoenix.Router"
    ],
    internal_callers: [
      {"Soundcheck.Heex.Lexer", ["Soundcheck.Heex.Parser"]},
      {"Soundcheck.Heex.Expr", ["Soundcheck.Heex.Parser"]},
      # Reach can attribute functions after a nested `defmodule` to that
      # module. Include Facts, Entry and Sigil alongside their parents.
      {"Soundcheck.Heex.Parser",
       ["Soundcheck.Elixir.Sigils", "Soundcheck.Elixir.Sigils.*", "Soundcheck.Graph.Templates"]},
      {"Soundcheck.Heex.OffsetMap",
       [
         "Soundcheck.Heex.Parser",
         "Soundcheck.Heex.Expr",
         "Soundcheck.Elixir.Sigils",
         "Soundcheck.Elixir.Sigils.*"
       ]},
      {"Soundcheck.JS.Lexer",
       ["Soundcheck.JS.Extractor", "Soundcheck.JS.Extractor.*", "Soundcheck.JS.Tokens"]},
      {"Soundcheck.JS.Tokens", ["Soundcheck.JS.Extractor", "Soundcheck.JS.Extractor.*"]},
      {"Soundcheck.Elixir.Names",
       [
         "Soundcheck.Elixir.ModuleIndex",
         "Soundcheck.Elixir.ModuleIndex.*",
         "Soundcheck.Elixir.Sigils",
         "Soundcheck.Elixir.Sigils.*"
       ]},
      {"Soundcheck.Elixir.Sigils",
       ["Soundcheck.Elixir.ModuleIndex", "Soundcheck.Elixir.ModuleIndex.*"]},
      {"Soundcheck.Elixir.Phoenix.Component",
       ["Soundcheck.Elixir.ModuleIndex", "Soundcheck.Elixir.ModuleIndex.*"]},
      {"Soundcheck.Elixir.Phoenix.Hook",
       [
         "Soundcheck.Elixir.ModuleIndex",
         "Soundcheck.Elixir.ModuleIndex.*",
         "Soundcheck.Elixir.Phoenix.Router",
         "Soundcheck.Elixir.Phoenix.Router.*"
       ]},
      {"Soundcheck.Elixir.Phoenix.Kind",
       ["Soundcheck.Elixir.ModuleIndex", "Soundcheck.Elixir.ModuleIndex.*"]},
      {"Soundcheck.Elixir.Phoenix.Router",
       ["Soundcheck.Elixir.ModuleIndex", "Soundcheck.Elixir.ModuleIndex.*"]}
    ]
  ],
  deps: [
    # Reach allows calls within a layer and only the cross-layer calls
    # below. It ignores `use` and module names in lists, such as supervisor
    # children, check registrations and Credo tasks.
    mode: :allowlist,
    allowed: [
      plugin: [:cache, :registry],
      registry: [],
      config: [],
      runner: [:graph, :linker, :model, :registry, :filters, :orchestration, :config],
      output: [:model],
      graph: [:cache, :elixir_front, :heex, :js, :model],
      linker: [:graph, :analysis, :cache],
      checks: [:graph, :heex, :model, :filters, :analysis, :beam, :elixir_front],
      analysis: [:cache, :beam, :graph, :elixir_front, :heex, :js, :model],
      application: [],
      cache: [],
      orchestration: [:cache, :graph, :linker, :filters, :model],
      filters: [:model],
      model: [],
      heex: [:model],
      elixir_front: [:heex, :model],
      beam: [:cache, :model],
      js: [:model],
      mix_tasks: [:cache, :runner, :output, :model, :registry, :filters, :config]
    ]
  ],
  effects: [
    # A new effect requires an explicit policy change. `:read` includes
    # compiled module probes and source excerpts for text reports.
    by_layer: [
      plugin: [:pure, :unknown],
      application: [:pure, :io],
      cache: [:pure, :unknown, :exception, :read, :write, :io, :send, :receive],
      # `use Soundcheck.Check` rejects missing options at compile time.
      orchestration: [:pure, :unknown, :exception],
      # Graph.Links accessors raise when a check reads an undeclared link.
      graph: [:pure, :unknown, :read, :exception],
      linker: [:pure, :unknown, :read],
      # The registry calls each check's `default?/0` dynamically.
      registry: [:pure, :unknown],
      config: [:pure, :unknown, :read],
      runner: [:pure, :unknown, :read],
      output: [:pure, :unknown, :read],
      checks: [:pure, :unknown, :exception],
      analysis: [:pure, :unknown, :exception],
      filters: [:pure, :unknown, :exception, :read],
      # Diagnostic.new/4 rejects unknown reasons for unverifiable findings.
      model: [:pure, :unknown, :exception],
      heex: [:pure, :unknown, :exception],
      elixir_front: [:pure, :unknown],
      beam: [:pure, :unknown, :read],
      js: [:pure, :unknown],
      mix_tasks: [:pure, :unknown, :exception, :read, :write, :io]
    ]
  ],
  checks: [
    # Fixed source set so the verdict does not depend on MIX_ENV.
    source_paths: ["lib", "dev"],
    layer_coverage: [require_all_modules: true, forbid_multiple_matches: true]
  ],
  smells: [strict: true]
]
