defmodule Soundcheck.Rule do
  @moduledoc false
  # Keep analysis common to both entry points: `Soundcheck.Rule.Config`
  # resolves params and `Soundcheck.Reporting` decides what gets reported.
  # Credo needs one issue per finding, while standalone reports can show
  # every span.

  alias Soundcheck.Diagnostic

  @type confidence :: Soundcheck.Diagnostic.confidence()
  @type tier :: :syntactic | :semantic

  @callback confidence() :: confidence()

  @callback tier() :: tier()

  @doc "Whether the check runs by default."
  @callback default?() :: boolean()

  @doc "One line on what the check catches, as the README's check table shows it."
  @callback summary() :: String.t()

  @doc "The links `analyze/3` reads, from `Soundcheck.Graph.Links.all/0`."
  @callback needs() :: [Soundcheck.Graph.Links.link()]

  @callback analyze(Soundcheck.Graph.t(), Soundcheck.Graph.Links.t(), params :: keyword()) :: [
              Soundcheck.Diagnostic.t()
            ]

  @doc "The union of the links `checks` need."
  @spec needs([module()]) :: [Soundcheck.Graph.Links.link()]
  def needs(checks), do: checks |> Enum.flat_map(& &1.needs()) |> Enum.uniq()

  @doc """
  Runs `check` over `graph` and `links` and returns its diagnostics without duplicates,
  sorted by location. `params` must hold `:strict`; unverifiable
  diagnostics are kept only when it is `true`.
  """
  @spec run(module(), Soundcheck.Graph.t(), Soundcheck.Graph.Links.t(), keyword()) ::
          [Diagnostic.t()]
  def run(check, graph, links, params) do
    strict? = Keyword.fetch!(params, :strict)

    graph
    |> check.analyze(links, params)
    |> Diagnostic.normalize()
    |> Enum.reject(&(Diagnostic.unverifiable?(&1) and not strict?))
  end
end
