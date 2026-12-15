defmodule Soundcheck.Rules.Templates.ExpensiveCallInTemplate do
  use Soundcheck.Rule,
    id: "SC0304",
    name: "ExpensiveCallInTemplate",
    base_priority: :normal,
    category: :refactor,
    confidence: :medium,
    tier: :syntactic,
    default: false,
    summary: "Database, HTTP, context, and expensive `Enum` calls inside template expressions",
    param_defaults: [
      expensive_modules: [~r/\.Repo$/, ~r/^(Req|Finch|HTTPoison|Tesla)$/],
      context_functions: [~r/\.list_\w+$/, ~r/\.get_\w+!?$/, ~r/\.fetch_\w+!?$/],
      expensive_functions: [
        {Enum, :sort},
        {Enum, :sort_by},
        {Enum, :group_by},
        {Enum, :frequencies}
      ]
    ],
    explanations: [
      check: """
      Flags database and HTTP calls and expensive `Enum` operations such as
      sorting, grouping, and counting frequencies in template expressions.
      LiveView repeats the work whenever an assign the expression reads
      changes. An expression that reads no assigns runs only on a full
      render, such as a mount or reconnect. The count below can go stale
      when someone adds a post.

      Before:

          <p>{Repo.aggregate(Post, :count)} posts</p>

      After:

          # in mount/3 or the event that changes the count
          assign(socket, :post_count, Repo.aggregate(Post, :count))

          <p>{@post_count} posts</p>

      Modules match `expensive_modules` (atoms or regexes on the
      alias-expanded name); `{Module, :function}` pairs in
      `expensive_functions` add individual functions. `Ecto.Query` only
      builds queries, so it does not count by default.

      `context_functions` matches calls into the project's own modules.
      By default, `Blog.list_posts()` counts even when the template never
      calls the repo directly.
      """,
      params: [
        expensive_modules: "Modules whose calls count as expensive: atoms or regexes.",
        expensive_functions: "`{Module, :function}` pairs that count as expensive.",
        context_functions:
          "Expensive calls in the project's own modules: `Mod.fun` names, regexes or exact."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Diagnostic
  alias Soundcheck.Elixir.Scope
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Reads
  alias Soundcheck.NameFilter
  alias Soundcheck.Rules.Helpers
  alias Soundcheck.Span

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, params) do
    contexts = Helpers.context_modules(graph)

    for template <- graph.templates,
        aliases = aliases(graph, template),
        expression <- Reads.expressions(template),
        {module, fun, meta, written} <- remote_calls(expression, aliases),
        expensive?(module, fun, contexts, params) do
      span = Span.covering(template.file, meta, written)

      Diagnostic.new(
        __MODULE__,
        span,
        "`#{written}` runs again when an assign it reads changes and can go stale otherwise. " <>
          "Compute it in a callback and assign the result.",
        anchor: Anchors.for_template(graph, template, span)
      )
    end
  end

  defp aliases(graph, %{owner: {module, _fun}}), do: Helpers.aliases_of(graph, module)

  defp aliases(_graph, _template), do: %{}

  defp expensive?(module, fun, contexts, params) do
    NameFilter.matches_any?(module, Keyword.fetch!(params, :expensive_modules)) or
      {module, fun} in Keyword.fetch!(params, :expensive_functions) or
      Helpers.context_call?(contexts, module, fun, Keyword.fetch!(params, :context_functions))
  end

  defp remote_calls(ast, aliases) do
    for {{:., _, [{:__aliases__, meta, _} = alias_ast, fun]}, _, args} <- Macro.prewalker(ast),
        is_atom(fun) and is_list(args),
        module <- [Scope.expand(alias_ast, aliases)],
        is_atom(module),
        do: {module, fun, meta, "#{Macro.to_string(alias_ast)}.#{fun}"}
  end
end
