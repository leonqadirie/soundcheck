defmodule Soundcheck.CheckCase do
  @moduledoc false
  # `analyze/4` passes a private graph and can share cached fixture facts
  # across async tests. Use `async: false` for `run_check/4` or
  # `Graph.Current.prepare/2`: they set the shared graph and need a fresh
  # cache.

  alias Soundcheck.Cache
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.Linker
  alias Soundcheck.Rule

  defmacro __using__(opts) do
    async? = Keyword.get(opts, :async, true)

    quote do
      use ExUnit.Case, async: unquote(async?)

      import Soundcheck.CheckCase

      if not unquote(async?) do
        setup do
          Cache.clear()
          :ok
        end
      end
    end
  end

  @doc "Parses `sources` (`{file, source}` pairs or one source) into graph inputs."
  def inputs(sources) do
    for {file, source} <- List.wrap(normalize(sources)) do
      {:ok, input} = Input.parse(file, source)
      input
    end
  end

  defp normalize(source) when is_binary(source), do: [{"lib/demo.ex", source}]
  defp normalize(sources), do: sources

  @doc """
  Runs `rule`'s analysis over a graph built from `sources`, with only the
  links the rule declares, so a rule that reads an undeclared link
  raises. `params` override the rule's defaults as under
  `Soundcheck.Rule.Config.resolve/3`. `graph_opts` go to
  `Soundcheck.Graph.build/2` (default: no JavaScript).
  """
  def analyze(rule, sources, params \\ [], graph_opts \\ []) do
    graph = sources |> inputs() |> Graph.build(Keyword.merge([js_paths: []], graph_opts))
    links = Linker.link(graph, rule.needs())
    params = Rule.Config.resolve(rule, params)
    graph |> rule.analyze(links, params) |> Soundcheck.Diagnostic.normalize()
  end

  @doc "Runs `rule`'s Credo check through Credo's `run/2` on the file `file` of `sources`."
  def run_check(rule, sources, file \\ "lib/demo.ex", params \\ []) do
    inputs = inputs(sources)
    Graph.Current.prepare(inputs, js_paths: [])
    %{source: source} = Enum.find(inputs, &(&1.file == file))
    Soundcheck.Rules.credo_check(rule).run(Credo.SourceFile.parse(source, file), params)
  end
end
