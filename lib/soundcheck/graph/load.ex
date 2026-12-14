defmodule Soundcheck.Graph.Load do
  @moduledoc false

  @doc "Reads files in parallel and returns the collected items and unreadable paths in input order."
  @spec files([Path.t()], (Path.t(), String.t() -> [item])) :: {[item], [Path.t()]}
        when item: term()
  def files(paths, extract) do
    results =
      parallel_map(paths, fn path ->
        case File.read(path) do
          {:ok, source} -> {:ok, extract.(path, source)}
          {:error, _reason} -> {:unreadable, path}
        end
      end)

    items = for {:ok, batch} <- results, item <- batch, do: item
    unreadable = for {:unreadable, path} <- results, do: path
    {items, unreadable}
  end

  @doc "Maps independent graph inputs concurrently, preserving their order."
  @spec parallel_map(Enumerable.t(input), (input -> result)) :: [result]
        when input: term(), result: term()
  def parallel_map(items, fun) do
    items
    |> Task.async_stream(fun, ordered: true, timeout: :infinity)
    |> Enum.map(fn {:ok, result} -> result end)
  end
end
