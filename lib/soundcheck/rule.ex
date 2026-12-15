defmodule Soundcheck.Rule do
  @moduledoc false
  # A rule owns its metadata, params and explanation, and supplies
  # `analyze/3`. `use Soundcheck.Rule` derives the metadata callbacks from
  # its options; nothing here depends on Credo. `Soundcheck.Rules` lists
  # the rules, and `Soundcheck.Credo.Checks` generates a Credo check for
  # each one.
  #
  # Both entry points run a rule through `run/4`, resolve its params with
  # `Soundcheck.Rule.Config` and filter its findings with
  # `Soundcheck.Reporting`. Credo needs one issue per finding, while
  # standalone reports can show every span.

  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph

  @type confidence :: Soundcheck.Diagnostic.confidence()
  @type tier :: :syntactic | :semantic
  @type category :: :consistency | :design | :readability | :refactor | :warning

  @doc "The rule id, such as `\"SC0101\"`, that reports, baselines and suppressions use."
  @callback id() :: String.t()

  @doc "The short name suppressions accept, such as `\"UnhandledEvent\"`."
  @callback name() :: String.t()

  @doc "The kind of problem the rule reports, in Credo's categories."
  @callback category() :: category()

  @doc "The priority Credo starts the rule's issues at."
  @callback base_priority() :: atom() | integer()

  @callback confidence() :: confidence()

  @callback tier() :: tier()

  @doc "Whether the rule runs by default."
  @callback default?() :: boolean()

  @doc "One line on what the rule catches, as the README's check table shows it."
  @callback summary() :: String.t()

  @doc "The links `analyze/3` reads, from `Soundcheck.Graph.Links.all/0`."
  @callback needs() :: [Soundcheck.Graph.Links.link()]

  @doc "The rule's params and their defaults, shared params included."
  @callback param_defaults() :: keyword()

  @doc "`:check` describes the rule; `:params` describes each param."
  @callback explanations() :: [check: String.t(), params: keyword(String.t())]

  @callback analyze(Soundcheck.Graph.t(), Soundcheck.Graph.Links.t(), params :: keyword()) :: [
              Soundcheck.Diagnostic.t()
            ]

  @categories [:consistency, :design, :readability, :refactor, :warning]
  @required_options [
    :id,
    :name,
    :category,
    :base_priority,
    :confidence,
    :tier,
    :default,
    :summary
  ]
  @optional_options [tier_note: nil, needs: [], param_defaults: [], explanations: []]

  @param_docs [
    excluded_paths:
      "Paths the check does not report in (binaries as path segments, or regexes). " <>
        "The files still feed the analysis; the plugin's `graph_excluded_paths` leaves files out of it. " <>
        "`mix soundcheck` applies it only where it is set.",
    strict: "Has no effect on this check."
  ]

  @tier_notes [
    syntactic: "syntactic (works without compiling)",
    semantic: "semantic (run `mix compile` before `mix credo`)"
  ]

  defmacro __using__(opts) do
    opts = validate_options!(opts)

    # Both sides are keyword-list ASTs; the rule's own defaults win.
    shared =
      quote do: [excluded_paths: Soundcheck.PathFilter.default_excluded_paths(), strict: false]

    param_defaults = Keyword.merge(shared, opts[:param_defaults])

    quote do
      # The rule's documentation lives on its Credo check's page.
      @moduledoc false

      @behaviour Soundcheck.Rule

      @impl Soundcheck.Rule
      def id, do: unquote(opts[:id])

      @impl Soundcheck.Rule
      def name, do: unquote(opts[:name])

      @impl Soundcheck.Rule
      def category, do: unquote(opts[:category])

      @impl Soundcheck.Rule
      def base_priority, do: unquote(opts[:base_priority])

      @impl Soundcheck.Rule
      def confidence, do: unquote(opts[:confidence])

      @impl Soundcheck.Rule
      def tier, do: unquote(opts[:tier])

      @impl Soundcheck.Rule
      def default?, do: unquote(opts[:default])

      @impl Soundcheck.Rule
      def summary, do: unquote(opts[:summary])

      @impl Soundcheck.Rule
      def needs, do: unquote(opts[:needs])

      @impl Soundcheck.Rule
      def param_defaults, do: unquote(param_defaults)

      @impl Soundcheck.Rule
      def explanations, do: unquote(explanations(opts))
    end
  end

  # Validate at the `use` site so errors name the rule and its bad options
  # rather than pointing into generated code.
  defp validate_options!(opts) do
    case @required_options -- Keyword.keys(opts) do
      [] ->
        opts
        |> Keyword.validate!(@optional_options ++ @required_options)
        |> tap(&validate_needs!(&1[:needs]))
        |> tap(&validate_category!(&1[:category]))
        |> tap(&validate_explanations!(&1[:explanations]))

      missing ->
        raise ArgumentError,
              "use Soundcheck.Rule is missing required options: #{inspect(missing)}"
    end
  end

  defp validate_needs!(needs) do
    case needs -- Graph.Links.all() do
      [] -> :ok
      unknown -> raise ArgumentError, "use Soundcheck.Rule got unknown needs: #{inspect(unknown)}"
    end
  end

  defp validate_category!(category) when category in @categories, do: :ok

  defp validate_category!(category),
    do:
      raise(
        ArgumentError,
        "use Soundcheck.Rule got category #{inspect(category)}; use one of #{inspect(@categories)}"
      )

  defp validate_explanations!(explanations) do
    if Keyword.has_key?(explanations, :check),
      do: :ok,
      else: raise(ArgumentError, "use Soundcheck.Rule needs explanations: [check: ...]")
  end

  # `explanations` is the keyword list AST from the rule's `use` call; the
  # `:check` text may be a sigil, so the footer joins it at runtime.
  defp explanations(opts) do
    tier = opts[:tier_note] || @tier_notes[opts[:tier]]
    footer = "\nConfidence: #{opts[:confidence]}. Tier: #{tier}.\n"

    opts[:explanations]
    |> Keyword.update!(:check, &quote(do: unquote(&1) <> unquote(footer)))
    |> Keyword.update(:params, @param_docs, &Keyword.merge(@param_docs, &1))
  end

  @doc "The union of the links `rules` need."
  @spec needs([module()]) :: [Soundcheck.Graph.Links.link()]
  def needs(rules), do: rules |> Enum.flat_map(& &1.needs()) |> Enum.uniq()

  @doc """
  Runs `rule` over `graph` and `links` and returns its diagnostics without duplicates,
  sorted by location. `params` must hold `:strict`; unverifiable
  diagnostics are kept only when it is `true`.
  """
  @spec run(module(), Soundcheck.Graph.t(), Soundcheck.Graph.Links.t(), keyword()) ::
          [Diagnostic.t()]
  def run(rule, graph, links, params) do
    strict? = Keyword.fetch!(params, :strict)

    graph
    |> rule.analyze(links, params)
    |> Diagnostic.normalize()
    |> Enum.reject(&(Diagnostic.unverifiable?(&1) and not strict?))
  end
end
