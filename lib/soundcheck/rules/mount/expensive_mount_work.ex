defmodule Soundcheck.Rules.Mount.ExpensiveMountWork do
  use Soundcheck.Rule,
    id: "SC0502",
    name: "ExpensiveMountWork",
    base_priority: :normal,
    category: :refactor,
    confidence: :medium,
    tier: :syntactic,
    default: false,
    summary: "Database, HTTP, and context calls in `mount/3` that run for both mounts",
    param_defaults: [
      expensive_modules: [~r/\.Repo$/, ~r/^(Req|Finch|HTTPoison|Tesla)$/],
      context_functions: [~r/\.list_\w+$/, ~r/\.get_\w+!?$/, ~r/\.fetch_\w+!?$/]
    ],
    explanations: [
      check: """
      Flags database, HTTP, and context calls that both runs of `mount/3`
      can reach. `mount/3` runs twice per page load, once
      for the disconnected HTTP render and once when the socket connects, so
      the work runs twice.

      Before:

          def mount(_params, _session, socket) do
            {:ok, assign(socket, :posts, Repo.all(Post))}
          end

      After:

          def mount(_params, _session, socket) do
            {:ok, assign_async(socket, :posts, fn -> {:ok, %{posts: Repo.all(Post)}} end)}
          end

      Use `assign_async/3` and render the result with `<.async_result>`.
      If you load the data only when connected, assign a placeholder such
      as `[]` for the disconnected render so the template can read `@posts`.

      Calls inside closures (`assign_async/3`, `start_async/3`) do not count,
      nor do calls that `connected?(socket)` limits to one of the two runs,
      in either branch (see `UnguardedSubscribe`, SC0501). Modules match
      `expensive_modules` (atoms or regexes on the alias-expanded name).
      `context_functions` matches calls into the project's own modules.
      By default, `Blog.list_posts()` counts even when `mount/3` never
      calls the repo directly.

      Pages that must render the data on the first, disconnected response
      (for search engines) load it in both mounts on purpose; leave this
      check off for them.
      """,
      params: [
        expensive_modules: "Modules whose calls count as expensive: atoms or regexes.",
        context_functions:
          "Expensive calls in the project's own modules: `Mod.fun` names, regexes or exact."
      ]
    ]

  alias Soundcheck.Analysis.Calls
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.NameFilter
  alias Soundcheck.Rules.Helpers
  alias Soundcheck.Span

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, params) do
    contexts = Helpers.context_modules(graph)

    for %{kind: :live_view} = entry <- graph.modules,
        clause <- Helpers.clauses(entry, :mount, 3),
        %{module: module} = call <- Calls.remote(clause.body, entry.aliases, [false, true]),
        module != nil,
        expensive?(call, contexts, params) do
      span = Span.covering(entry.file, call.start, call.written)

      Diagnostic.new(
        __MODULE__,
        span,
        "`#{call.written}` in `mount/3` runs for both the disconnected and the connected mount; " <>
          "use `assign_async/3` or load the data when connected and assign a placeholder " <>
          "when disconnected."
      )
    end
  end

  defp expensive?(call, contexts, params) do
    NameFilter.matches_any?(call.module, Keyword.fetch!(params, :expensive_modules)) or
      Helpers.context_call?(
        contexts,
        call.module,
        call.fun,
        Keyword.fetch!(params, :context_functions)
      )
  end
end
