defmodule Soundcheck.Rule do
  @moduledoc false
  # Keep analysis and suppression common to both entry points. Credo needs
  # one issue per finding, while standalone reports can show every span.

  alias Soundcheck.Baseline
  alias Soundcheck.Diagnostic
  alias Soundcheck.Suppression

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

  @doc """
  Drops the diagnostics a `soundcheck:disable-*` comment suppresses, then
  those whose fingerprint is in `baseline`. `load` returns the suppression
  directives of a file.

  Suppression comes first: a fingerprint counts a finding's position among
  identical findings in its file, and a baseline records that count
  without the suppressed ones.
  """
  @spec drop_silenced(
          [Diagnostic.t()],
          MapSet.t(String.t()),
          (Path.t() -> [Suppression.directive()])
        ) :: [Diagnostic.t()]
  def drop_silenced(diagnostics, baseline, load \\ &Suppression.file_directives/1) do
    diagnostics
    |> Suppression.reject(load)
    |> Baseline.reject(baseline)
  end
end
