defmodule Soundcheck.Analysis.Traverse do
  @moduledoc false
  # Graph walks that several analyses share, and the fold that combines
  # the results of walking each hop.

  @doc """
  Every node reachable from `starts` through `next`, `starts` first, then
  the rest depth first in visit order. `id` decides which nodes count as
  the same.
  """
  @spec reachable([node], (node -> [node]), (node -> term())) :: [node] when node: term()
  def reachable(starts, next, id \\ & &1) do
    starts = Enum.uniq_by(starts, id)
    acc = {Enum.reverse(starts), MapSet.new(starts, id)}
    {order, _seen} = Enum.reduce(starts, acc, &visit(next.(&1), next, id, &2))
    Enum.reverse(order)
  end

  defp visit(nodes, next, id, acc) do
    Enum.reduce(nodes, acc, fn node, {order, seen} = acc ->
      if MapSet.member?(seen, id.(node)),
        do: acc,
        else: visit(next.(node), next, id, {[node | order], MapSet.put(seen, id.(node))})
    end)
  end

  @doc """
  Folds the `{:ok, value}` results into `acc` with `merge`, or returns the
  first other result. Stops reading `results` there.
  """
  @spec all_ok(Enumerable.t(), acc, (acc, term() -> acc)) :: {:ok, acc} | term() when acc: term()
  def all_ok(results, acc, merge) do
    Enum.reduce_while(results, {:ok, acc}, fn
      {:ok, value}, {:ok, acc} -> {:cont, {:ok, merge.(acc, value)}}
      other, _acc -> {:halt, other}
    end)
  end
end
